# M4 QA — Assembleur de contexte frugal (`SeedAssembler`), cache read-set et `AgentBuilderPort`

## Capacités livrées et vérifiées

- **`SeedAssembler` (`src/nimfactory/context/assembler.nim`)** :
  - Estimation conservatrice des jetons (`estimateTokens`, ~4 octets/jeton), assemblage déterministe d'un `Seed` validé dans `(max_input_tokens - output_reserve_tokens)`.
  - Refus strict (`FactoryError(fecBudgetExhausted)`) si les fragments requis dépassent le budget disponible — aucune troncature silencieuse.
  - Journalisation complète des omissions optionnelles dans `PreparationReceipt.omitted` (`reason="budget_exceeded"`) et identifiant déterministe `seed_id` par canonicalisation JCS + SHA-256.
- **`PreparationCache` (`src/nimfactory/context/cache.nim`)** :
  - Cache indexé par `(cacheKey, orderHash)` vérifiant à chaque lecture l'empreinte SHA-256 de tout le read-set et l'absence de chaque dépendance négative (`negativePaths`).
  - Câblage dans `src/nimfactory/project/plan_context.nim` via `assemblePlanSeed`, `assembleStepSeed` et renseignement de `PlanContext.seed` (avec sélection ciblée du mandat + `RepoMap` compact).
- **`NimagentAgentBuilder` (`src/nimfactory/adapters/nimagent/agent_builder.nim`, réexporté par `adapters/nimagent.nim`)** :
  - Implémente `AgentBuilderPort` en encapsulant `vendor/NimAgentLibrary` (`newAgent`, `runSync`, `ToolRegistry`, `setToolSecurity`) sans jamais appeler `registry.callTool` directement hors de la boucle agent.
  - Délègue toute inférence via `BrokerLlmProvider` vers `BrokerPort`, applique le cycle `BudgetLedger` (`reserve`, `settle`, `releaseBeforeSend`, `markUnknown`) et relie `ConfirmationCallback` à `HostServices.confirm` (fail-closed si absent, idempotent par `(commandId, toolName)`).

## Banc de mesure reproductible : Naïf vs Frugal (`test_frugal_context_bench`)

Commande : `nim c -r --threads:on --path:src -o:build/test_frugal_context_bench tests/context/test_frugal_context_bench.nim`

| Corpus multi-langages | Fichiers naïfs | Tokens naïfs | Tokens frugaux (`Seed`) | Fragments inclus / omis | Économie mesurée |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `demo_tasks_cli` (Nim) | 6 | 1524 | 489 | 4 / 0 | **67.9 %** |
| `loan_notebook` (Python) | 7 | 2500 | 1358 | 4 / 0 | **45.7 %** |
| `industrial_suite` (Multi-lang) | 6 | 1033 | 424 | 3 / 0 | **59.0 %** |
| `oversized_context_py` (Python) | 4 | 662 | 371 | 4 / 0 | **44.0 %** |
| **Total agrégé** | **23** | **5719** | **2642** | — | **53.8 %** |

## Contrôles de sûreté et non-régression exécutés

| Contrôle | Résultat |
| :--- | :--- |
| `nim check --noNimblePath -d:nimagentSrc=/nonexistent --path:src src/nimfactory/contracts.nim` | PASS (`73962 lines [SuccessX]`) |
| `tests/service/test_agent_builder_safety.nim` | PASS (`static_zero_direct_callTool: ok`, `confirm_nil_fail_closed: ok`, `confirm_deny_allow_idempotent: ok`, `budget_ledger_lifecycle: ok`) |
| `tests/context/test_frugal_context_bench.nim` | PASS (`seed_assembler_contract: ok`, `cache_read_set_and_negative_deps: ok`, `frugal_benchmark: ok`) |
| `nimble build -y && nimble testf0 && nimble test` | PASS (exit 0, `WAVE_A_TESTS_OK count=17`, `test_contracts_purity: ok`) |

Dépense API réelle engagée à cette étape : `0.00 EUR`.
