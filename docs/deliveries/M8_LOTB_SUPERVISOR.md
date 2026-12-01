# Livraison M8 Lot B — Superviseur

Date : 2026-12-01  
Branche : `cursor/m8-lotB-supervisor`  
Base : `037d8e2` (main tip, Lot A mergé)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, `vendor/` porcelain vide)

## Objectif

Reconnaître un objectif global déjà prouvé (`ObjectiveContract`) sans voie rapide :
`SupervisorVerdict.objective_met` exige des contrôles **exécutés** sur l’arbre tip.
Couvre le défaut Mission B (sur-livraison puis `apply_failed`/`identical`) et relaie
`truncated_output` vers la taxonomie ReflectionLoop (dimensionnement = lot C).

## Code

| Zone | Changement |
| :--- | :--- |
| `project/supervisor.nim` | Module pur : `SupervisorVerdict`, taxonomie ReflectionLoop, `evaluateObjectiveOnTree`, `superviseAfterStep` / `BeforeFailure` / `BeforeClosure`, `relayTruncatedOutput`, garde `objectiveCoversPendingCriteria` |
| `project/pipeline.nim` | Points d’appel après étape (event), avant `apply_failed`/`verify_failed`/blocked run, avant clôture ; scellage `applySupervisorObjectiveMet` + events |
| `tests/project/test_supervisor.nim` | Vecteurs Mission B shape, anti-équivalence, bornes réflexion, relais truncated_output, T1/T2/T3 |
| `tests/fixtures/supervisor/` | Plan + ChangeSets sur-livraison / identical (forme Mission B) |
| CI / `scripts/test_wave_b_m1.sh` | Inclut `test_supervisor` |

## Preuve avant `done`

- Aucune voie rapide : `objective_met` appelle `verifyStepCriteria` sur les checks du contrat.
- Garde anti-contrat faible : on ne scelle pas si des critères d’étapes pending restent hors du contrat (évite un faux positif sur contrats synthétisés).
- Après étape : event `supervisor.objective_met` possible ; scellage des pending reporté à `before_failure` / `before_closure` (préserve le vecteur noop M7).
- Témoins T1/T2/T3 : **GREEN**.

## Events

| Kind | Quand |
| :--- | :--- |
| `supervisor.objective_met` | Contrats exécutés OK (après étape détecté, ou scellage avant échec/clôture) |
| `supervisor.needs_reflection` | Taxonomie (ex. `truncated_output`) vers ReflectionLoop |
| `supervisor.diagnostic` | Observation sans action (contrat absent / gap) |

## Tests / réqualif (sorties réelles)

| Commande | Statut |
| :--- | :---: |
| `tests/f0/*` (8 programmes) | **OK** |
| `bash scripts/test_wave_a.sh` | **OK** (`WAVE_A_TESTS_OK count=17`) |
| `tests/project/test_supervisor.nim` | **OK** |
| `tests/project/test_truncation_noop_recovery.nim` | **OK** |
| `tests/project/test_reflection_loop.nim` | **OK** |
| `tests/project/test_objective_pipeline.nim` | **OK** |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |

Empreinte binaire (build local de réqualif) :

- `build/nimfactory_cli` : `b3b7eff39ced9a621c86388dce3ad14686f0b79b8d810bba1cf9a119436cc2d3`

## Limites

- Rejeu live kit M7 A/B (Gemini) **non exécuté** ici : pas d’enveloppe µUSD explicite dans le mandat lot B ; couverture structurelle via `test_supervisor` (forme Mission B) + vecteurs truncation/noop M7 offline.
- `verifyGenericProgram` n’émet qu’un contrôle `file_exists:*` nommé : les contrats superviseur doivent aligner les tokens sur les noms réellement exécutés.
- Dimensionnement d’étape / budget sortie effectif = **lot C**.

## Suite

Lot C — bornage plan / `truncated_output` → révision bornée (`M8_LOTC_STEP_SIZING.md`) ;  
Lot E — RoleBinding ; Lot F — rejeu A/B live + mission inconnue.
