# Livraison M10 Lot A — Vérité de livraison et commande Studio

Date : 2026-12-03  
Branche : `cursor/m10-lota-delivery-studio-bf02`  
Base auditée : `6b51132b6700b8fd35530aca79048e2c5a06ddd1`  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` (v0.3.0) / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` (v0.2.2) — `vendor/` RO, non modifié  
SDK bump : **non**  
Nim : `Nim Compiler Version 2.4.2 [Linux: amd64]`  
Mode codeur : **explicite** dans les reçus de qualification (`coder_mode=coder` sur status CSV ; obligations/finals via parcours codeur production)

## Objectif

Lot A uniquement (A1 + A2). Lots B/C/D hors périmètre.

## Code

| Zone | Changement |
| :--- | :--- |
| `project/delivery.nim` | `ActiveRequirements` (obligations explicites / hypothèses / `files_likely`) ; obligations **indépendantes** de `files_likely` ; causes `missing`/`failed`/`unknown`/`stale`/`absent_tree` ; `candidate_only` |
| `project/plan_context.nim` | Heuristiques prose filtrées à la synthèse quand `files_likely` est déclaré (préserve E2E M9 sans filtrer les obligations explicites) |
| `project/pipeline.nim` | Status CLI expose `requirements` + `revision_id` |
| `application/project_view.nim` | Même projection Studio (requirements, fraîcheur, `candidate_only`) |
| `application/project_command.nim` | `plan_delta` / `active_step` = `null` sur reçus génériques |
| `studio/client.nim` | `isPlainObject` — null `plan_delta` / `active_step` sans exception JS |
| `tests/project/test_m10_lota_delivery.nim` | Vecteurs A1 |
| `tests/studio/test_m10_lota_studio.nim` | Vecteurs A2 + Chromium contre serveur production |
| `scripts/m10_lota_chromium_studio.py` | Clics Chromium (create/ask/run/reload/2e onglet/erreur serveur) |
| `scripts/repro_revise_equivalent_model_failed.nim` | Reproducteur d’antériorité (hors A1/A2) |
| CI / `scripts/test_wave_b_m1.sh` | Inclut les suites M10 Lot A ; **build `nimfactory-studio` avant** le témoin A2 production |
| `tests/studio/test_m10_lota_studio.nim` (garde) | `skip()` Nim n’interrompt pas le corps → garde `if studioOpt.isSome` ; Chromium soft-skip si Playwright absent |

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| A1 programme+guide ; `files_likely` ± guide → même id obligation échouée, pas de sceau | UT production `deriveFinalObligations` / `runFinalChecksOnFrozen` | `nim c -r … tests/project/test_m10_lota_delivery.nim` | **OK** | `a1_program_guide_files_likely_independent` |
| A1 brief amendé traçable | plan_v1→v2 + refinements | idem | **OK** | `a1_amended_brief_traceable` |
| A1 sceller, diverger module, arbre manquant ; consultation sans modèle ; recontrôle | tip figé + status store | idem | **OK** | `a1_seal_diverge_missing_recheck` |
| A1 même projection CLI/HTTP/Studio | ask_plan + status + `readProjectView` | idem | **OK** | `a1_same_projection_cli_http_studio` |
| A1 postconditions ≠ finals ; `candidate_only` | obligations vs criteria | idem | **OK** | `a1_postconditions_vs_finals_candidate` |
| A1 CSV + mode codeur | RunCommand CSV + status stale | idem | **OK** | `a1_csv_coder_mode_receipt` |
| A1 T1/T2/T3 | témoins | `tests/project/test_witnesses_t1_t2_t3.nim` | **WITNESSES_GREEN** | sortie suite |
| A2 `plan_delta`/`active_step` null sans exception | client + create receipt | `tests/studio/test_m10_lota_studio.nim` | **OK** | suite codec |
| A2 create+planif HTTP = CLI ; rejeu id ; 2e même id ; révision ancienne | `nimfactory-studio` production + mock | idem | **OK** | suite production |
| A2 Chromium create/ask/run/reload/2e onglet/erreur serveur | Playwright headless → serveur prod | `scripts/m10_lota_chromium_studio.py` via suite | **OK local** ; CI soft-skip si Playwright absent (`SKIP_CHROMIUM_MISSING`) — témoin HTTP A2 reste en CI | reçu JSON suite / CI |
| A2 binaire Studio en CI offline | `nim e scripts/build_studio.nims` avant M10 | `ci.yml` step M10 + `test_wave_b_m1.sh` | **corrigé** | plus de `BinaryMissingError` après faux skip |
| Contracts purity | F0 | `tests/f0/test_contracts_purity.nim` | **OK** | |
| M9 Lot1 régression | closure + studio | suites M9 | **OK** | non-régression |

## Antériorité hors A1/A2 (non corrigée — décision mandat)

| Item | Statut |
| :--- | :--- |
| `equivalentRunKeepsAcceptedStep` (~l.870) attend `revise_equivalent`, observe `model_failed` | **Antériorité documentée** — hors critères A1/A2 |
| Reproducteur | `scripts/repro_revise_equivalent_model_failed.nim` → `ANTERIORITY_CONFIRMED model_failed_not_revise_equivalent` |
| Cause | auto-revise accepte `plan_v2` comme `plan_revised` v3 (empreinte divergée par localisation de critères) ; step suivant sans règle mock → HTTP 500 → `model_failed` |
| Réf. antérieure | `docs/deliveries/M9_LOT1_DELIVERY_TRUTH.md` (limite connue sur cette suite) |

## Non qualifié / hors lot

| Item | Statut |
| :--- | :--- |
| Lots B/C/D | **non qualifié** (lots suivants) |
| Campagne fournisseur payée | **non lancée** |
| Correctif `revise_equivalent` | **non fait** (décision Lot A) |

## SHA

| Ref | SHA |
| :--- | :--- |
| Base | `6b51132b6700b8fd35530aca79048e2c5a06ddd1` |
| Tip testé | `4ead7df1d57918c22b28a4f726fa0358705c46a6` |
