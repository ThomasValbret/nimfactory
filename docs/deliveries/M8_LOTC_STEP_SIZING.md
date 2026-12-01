# Livraison M8 Lot C — Dimensionnement d'étapes

Date : 2026-12-01  
Branche : `cursor/m8-lotC-step-sizing`  
Base : `e4e9065` (main tip, Lot E role routing mergé — rebase post-CI)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, `vendor/` porcelain vide)

## Objectif

Dimensionner les étapes face au budget de sortie effectif du fournisseur :
éviter le défaut Mission A (ChangeSet multi-fichiers tronqué après reasoning)
sans hausse aveugle de `max_tokens`. Bornage plan + scission mono-fichier ;
`truncated_output` → révision bornée via le superviseur (Lot B).

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/output_budget.nim` | Budget effectif : `providerMaxOutputTokens`, `effectiveOutputBudgetTokens`, `step_exceeds_output_budget` |
| `mission/provider.nim` | `withEffectiveOutputBudget` / `callPlannedApi(..., role)` pose `binding.maxTokens` (8192 implementer, 4096 planner) |
| `project/step_sizing.nim` | Bornage plan, scission mono-fichier, `boundedRevisionAfterTruncation` |
| `project/supervisor.nim` | `relayTruncatedOutput` enrichi + `applyBoundedTruncationRevision` (split local) |
| `project/pipeline.nim` | ask/revise appliquent le bornage ; troncature → `plan_sized` si split local |
| `project/plan_context.nim` | Prompts plan/revise : étapes mono-fichier / motif `step_exceeds_output_budget` |
| `tests/project/test_step_sizing.nim` | Vecteurs budget, scission, revise bornée, ask mock, témoins |
| CI / `scripts/test_wave_b_m1.sh` | Inclut `test_step_sizing` |

## Preuve avant `done`

- Aucune voie rapide : le split local change le plan, pas le verdict `done`.
- `objective_met` (Lot B) reste soumis à des contrôles exécutés.
- Témoins T1/T2/T3 : **GREEN**.

## Events

| Kind | Quand |
| :--- | :--- |
| `plan.step_sizing_bound` | Scission après ask/revise ou après troncature |
| `supervisor.bounded_truncation_revise` | Split local déterministe post-`truncated_output` |
| `supervisor.needs_reflection` | Taxonomie `truncated_output` + payload `step_exceeds_output_budget` (Lot B) |

## Budget effectif (chiffres)

| Rôle / fournisseur | `maxTokens` wire | Réserve reasoning | Budget utile |
| :--- | ---: | ---: | ---: |
| implementer / Gemini | 8192 | 2048 | 6144 |
| implementer / OpenAI | 8192 | 512 | 7680 |
| planner / reviser | 4096 | (idem) | — |

Estimation plan : `400 + N×2500` jetons ; 2 fichiers restent sous budget, 3+ déclenchent `step_exceeds_output_budget`.

## Tests / réqualif (sorties réelles)

| Commande | Statut |
| :--- | :---: |
| `tests/f0/*` (8 programmes) | **OK** |
| `bash scripts/test_wave_a.sh` | **OK** (`WAVE_A_TESTS_OK count=17`) |
| `tests/project/test_step_sizing.nim` | **OK** |
| `tests/project/test_truncation_noop_recovery.nim` | **OK** |
| `tests/project/test_supervisor.nim` | **OK** |
| `tests/project/test_objective_pipeline.nim` | **OK** |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |

Empreinte binaire (build local de réqualif) :

- `build/nimfactory_cli` : `161ef1900e0e565bc897b429b2c18b6361582c06d879d38f1b14be452c84fc7a`

## Correctif CI (rebase Lot E)

`E2E-T4-FA1-002` échouait : fixtures Go/Node listaient 3 `files_likely` → scission
plan-time, mock implementer mono-réponse incompatible. Aligné sur 2 fichiers
cibles (modules seed déjà présents hors `files_likely`). Requalif locale :
`build/run_e2e --id E2E-T4-FA1-002 --strict-binaries` → **PASS**.

Fusion RoleBinding (Lot E) : `callPlannedApi(role=, bindingOverride=)` conserve
la résolution par rôle ; `withEffectiveOutputBudget` s’applique ensuite.

## Limites

- Rejeu live Mission A (Gemini) : optionnel si CI offline verte ; enveloppe autorisée par mandat lot C.
- Le bornage plan s’appuie sur `target_files` / `files_likely` / critères `file_exists:` — un plan sans ces signaux ne scinde pas avant troncature.
- Split local post-troncature exige ≥2 fichiers inférés ; sinon revise LLM bornée (motif mono-fichier).

## Suite

Lot E — RoleBinding ; Lot F — rejeu A/B live + mission inconnue + `M8_TRANSFER.md`.
