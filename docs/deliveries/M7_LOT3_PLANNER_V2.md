# Livraison M7 Lot 3 — Planificateur v2

Date : 2026-12-01  
Branche : `cursor/m7-lot3-planner-v2-87a0`  
Base : `6d6e0d9` (lot 2 mergé)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, vendor porcelain vide)

## Objectif

Supprimer la contrainte une étape = un fichier / `target_file` unique ; persister objectifs et exigences de mission ; explorer de façon ciblée (RepoMap + retrieval borné) ; garder `done` soumis à la preuve ; publier un banc v1 vs v2.

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/planning.nim` | Champ optionnel `exclusions` sur `TaskIntent` (codec + validation) |
| `context/explore.nim` | Exploration POSIX bornée dérivée du TaskIntent ; recherches vides → négatifs `.nimfactory/explore_miss/…` |
| `context/planner_bench.nim` | Banc offline v1 (alpha) vs v2 (RepoMap + explore) |
| `project/plan_context.nim` | Intent mission + contrôles persistants ; état des étapes sœurs ; explore dans focus/seed ; prompts multi-fichiers |
| `project/pipeline.nim` | `buildImplementContext(..., doc)` ; exclusions appliquées à l’apply/repair |
| `project/reflection.nim` | `mandate_sketch.exclusions` par défaut |
| `mission/apply.nim` | `pathMatchesExclusion` ; refuse `excluded_path` ; message multi-proposition = un ChangeSet multi-fichiers |

## Preuve avant `done`

Aucune voie rapide ajoutée. Les témoins T1/T2/T3 restent bloqués. Un ChangeSet vide refuse (`missing_patch`). La vérification porte toujours sur l’arbre candidat (empreinte `tree-sha256-…`) via CheckRunner / fraîcheur / recontrôle existants.

## Banc v1 vs v2 (collecte initiale)

Commande : `nim c -r --path:src --path:vendor/NimAgentLibrary/src -o:build/run_planner_bench` (driver local du module `planner_bench`).

| Corpus | v1 first / rank cible | v2 first / rank cible | empty searches v2 |
| :--- | :--- | :--- | ---: |
| `demo_tasks_cli` | `AGENTS.md` / 5 | `src/demo_tasks.nim` / **1** | 0 |
| `loan_notebook` | `.gitignore` / 0 | `skeleton/app.py` / 0 | 1 |
| `noise_corpus` | `src/aaa_noise_0.py` / 0 | `src/zeta_target.py` / **1** | 3 |

Lecture : sur corpus bruité et `demo_tasks_cli`, v2 place la cible fonctionnelle en tête ; v1 reste alphabétique. Les recherches vides sont consignées (négatifs PreparationCache). Le banc mesure le rang / latence de collecte (pas encore le coût micro-USD par tâche livrée en live — hors enveloppe API de ce lot).

## Tests

| Commande | Statut |
| :--- | :---: |
| `tests/context/test_planner_v2.nim` | **OK** (persist / explore / bench / multi-file+exclusion / proof gate) |
| `tests/project/test_project_run_regressions.nim` | **OK** (matchers mock `Étape:` pour coexister avec l’état sœurs) |
| `tests/mission/test_changeset_proposal.nim` | **OK** |
| `tests/project/test_repomap.nim` | **OK** |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`WITNESSES_GREEN`) |
| `tests/project/test_step_contract.nim` | **OK** |
| `nimble testf0` | **OK** (8/8) |
| `scripts/test_wave_a.sh` | **OK** (`WAVE_A_TESTS_OK count=17` sdk=`2c8972af`) |

## Correctif CI

CI `offline-suites` sur `07e345e` : 4 FAIL E2E (`T3-FA1-FA2-001`, `T3-FA1-FA5-002`, `T4-FA1-001`, `T4-FA1-002`). Cause : `ImplementSystemPrompt` contenait `(planificateur v2)`, ce qui faisait matcher le MockLlm sur la règle planner (réponse plan JSON → `parse_error`). Correctif : libellé `contrat v2` + garde `implement_prompt_not_planner` dans `test_planner_v2`.

## Limites

- Exploration POSIX (rg/grep) bornée ; découverte de symboles Nim reste dans RepoMap (contrat NimAgent).
- Banc hors ligne : rang/latence de collecte, pas de campagne fournisseur live (coût/tâche livrée reporté au lot 4 transfert).
- Corpus `loan_notebook` : cible `app/main.py` absente du squelette → rang 0 des deux côtés (fixture, pas régression v2).

## Suite

Lot 4 — qualification de transfert (`M7_TRANSFER.md`) sur mission inconnue + dépôt existant, oracles externes, sans inject.
