# Livraison M9 Lot 1 — Vérité livraison + Studio

Date : 2026-12-02  
Branche : `cursor/m9-lot1-delivery-truth-6105`  
PR : [#26](https://github.com/ThomasValbret/nimfactory/pull/26)  
SHA testé : `ef304de9e9334e92e25bde6b7225cdb3814bcdb5`  
Base : `b5d5e24997248812f625f9238ce85e87444e852e` (main)  
Pins : NimAgent `2c8972af` (tag `v0.3.0`) / nimgraph `ea802b77` (tag `v0.2.2`) — `vendor/` porcelain vide, non modifié  
SDK bump : **non** (qualifié sur le pin Factory déjà en place)

## Objectif

Trois régressions de clôture + contrôles finaux dérivés des obligations versionnées du plan + alignement codec Studio / reprise async / compteurs CLI·HTTP·rejeu. Hors Lot 2 (agent code dans `projectStep`).

## Code

| Zone | Changement |
| :--- | :--- |
| `project/delivery.nim` | **Nouveau** : `deriveFinalObligations`, `runFinalChecksOnFrozen`, `publishDeliveryVerdict`, `sealBlockedByObligations` ; fraîcheur `fresh`/`stale`/`absent` vs reçus historiques |
| `project/pipeline.nim` | Tip / clôture : finals sur candidat figé ; `expected_files` dans incomplete plan ; invalidation + delivery quand preuve stale ; `deliveryNode` / ledger avant sceau |
| `runtime/journal/run_store.nim` + `contracts/stubs.nim` | `planVersion` porté depuis l’état projet |
| `application/project_command.nim` | `coerceCommandEnvelopeSchema` : legacy `nimfactory.command/0.2` → `nimfactory.command-envelope/0.2` |
| `studio/client.nim` | Même `CommandSchema` que le service ; champs absents tolérés ; `create`→`thenAskPlan` ; `sessionStorage` reprise commande async après reload |
| `tests/project/test_m9_lot1_closure.nim` | Vecteurs (a)(b)(c) + obligations + compteurs |
| `tests/studio/test_m9_lot1_studio.nim` | Codec, snapshot mince, boutons `data-action`, clés resume |
| CI / `scripts/test_wave_b_m1.sh` | Inclut les deux suites M9 Lot 1 |

## Preuve avant `done`

- Obligations finales ≠ postconditions d’étape : dérivées de `ObjectiveContract` / `expected_files` / critères finaux versionnés.
- Finals exécutés sur arbre tip figé (identité + `plan_version`) ; obligation absente / échouée / inconnue → `block` (pas de sceau).
- CSV muté après vérification → invalidation du verdict courant + échec contrôle de comportement (parcours CSV conservé).
- Témoins T1/T2/T3 : **GREEN**.

## Tests / réqualif offline (sorties réelles)

| Commande | Statut |
| :--- | :---: |
| `tests/project/test_m9_lot1_closure.nim` | **OK** (a/b/c + obligations + compteurs) |
| `tests/studio/test_m9_lot1_studio.nim` | **OK** |
| `bash scripts/test_wave_b_m1.sh` | **OK** (`WAVE_B_M1_OK count=15`, pin vérifié) |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |
| E2E `E2E-T1-FA3-006` (browser) | **PASS** |
| E2E `E2E-T1-FA3-001` (Studio SPA) | **PASS** |

## Correctif CI (post-`594a3fc`)

Échec `offline-suites` : `E2E-T1-FA1-002` / `E2E-T1-FA4-002` / `E2E-T4-FA1-002` bloqués par des `expected_files` heuristiques (`formal_greeting.py`, `main.py`) hors `files_likely` du plan.  
`deriveFinalObligations` ancre désormais les obligations fichier sur `mandate_sketch.files_likely` quand le plan les déclare. Les trois E2E + `test_m9_lot1_closure` repassent offline.

## Limites connues

- Suite lourde `test_project_run_regressions.nim` : cas `equivalentRunKeepsAcceptedStep` peut échouer quand une étape réécrit les critères (`file_exists` → `file_exists:…`) et fait diverger `planStepsFingerprint` ; reproduit aussi avec `pipeline.nim` de `origin/main` — **hors CI Wave B / offline-suites M9**, non introduit par Lot 1. À traiter en lot distinct si la suite complète redevient gate.
- Pas de bump SDK ; Lot 2 (session NimAgent outillée dans `projectStep`) non démarré.

## Intégration suivante

1. Merger cette PR dès CI verte (préférence Projet).
2. Lot 2 : agent code dans `projectStep` (bail+mandat, outils work*, Message structuré) — bloqué seulement par merge Lot 1 + mandat Lot 2.
