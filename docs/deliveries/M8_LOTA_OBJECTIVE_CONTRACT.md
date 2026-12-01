# Livraison M8 Lot A — Contrat d'objectif structuré

Date : 2026-12-01  
Branche : `cursor/m8-lotA-objective-contract`  
Base : `251955d` (M7 tip)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, vendor porcelain vide)

## Objectif

Négocier au plan un `ObjectiveContract` (`nimfactory.objective/0.1`) : goal, checks
exécutables, expected_files, excluded_paths, toolchain. La vérification consomme
ces checks (plus de prose-match nominal) ; `apply` refuse les `excluded_paths`.
Absence / invalidité → synthèse heuristique + événement `objective_contract_fallback`.

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/planning.nim` | Schéma `ObjectiveContract` + validation F0 + codecs |
| `project/types.nim` | Persistance `objective_contract` / `mandatory_check_ids` |
| `project/plan_context.nim` | Prompts plan/revise ; resolve / synthesize / attach ; extracteurs stdout/script |
| `project/pipeline.nim` | ask/revise émettent le contrat ; `allowProseHeuristics` ; verify/apply branchés |
| fixtures MockLlm | Plans dédiés + `py_app_sequence` / `nim_app_sequence` avec contrat |

## Preuve avant `done`

Aucune voie rapide. Les témoins T1/T2/T3 restent bloqués. Les checks du contrat
sont des tokens exécutables ; le prose-match ne tourne qu'en repli de synthèse.

## Fréquence de repli (mesurée hors ligne)

| Source | Nominal (contrat plan) | Repli `objective_contract_fallback` |
| :--- | ---: | ---: |
| `test_objective_pipeline` ask nominal | 1 | 0 |
| `test_objective_pipeline` ask legacy | 0 | 1 |
| MockLlm `tier3_4` planner contents | 2 | 7 (fixtures sans `objective_contract` → synthèse) |

Les inject `fixtures/demo_tasks_cli/inject/plan_v*.json` sans contrat continuent
de passer par le repli (comportement attendu, métrique event).

## Tests / réqualif (sorties réelles)

| Commande | Statut |
| :--- | :---: |
| `nimble testf0` | **OK** (8/8, dont vecteurs ObjectiveContract dans `test_contracts_v02`) |
| `bash scripts/test_wave_a.sh` | **OK** (`WAVE_A_TESTS_OK count=17 sdk=2c8972af pin_verified=yes`) |
| `tests/project/test_objective_contract.nim` | **OK** |
| `tests/project/test_objective_pipeline.nim` | **OK** |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |
| `tests/project/test_truncation_noop_recovery.nim` | **OK** |
| `tests/context/test_planner_v2.nim` | **OK** |
| `build/run_e2e --verify-coverage --strict-binaries --json` | **OK** (`PASS=98`, `SKIP_REAL_API_DISABLED=2`, `ok=true`, run `e2e_8f0fc4f882`) |

Empreintes binaires (build local de réqualif) :

- `build/nimfactory_cli` : `422b61508f953837031cd4377ec66b4ff7116bb28b2879b4c67818a307f42f41`
- `build/nimfactory-studio` : `783f5432f49d2cbae52233563fa068acad0debf420b0527015c2c8243427fb77`

## Limites

- Les fixtures inject CSV / legacy sans `objective_contract` restent en repli
  heuristique (event + synthèse) jusqu'à migration progressive.
- Le superviseur (lot B) n'est pas démarré ; `done` reste soumis à la preuve
  CheckRunner / VerdictLedger existante.

## Suite

Lot B — superviseur `objective_met` (`M8_LOTB_SUPERVISOR.md`) ; lot D Studio
dès fin A.
