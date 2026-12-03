# Livraison M10 Lot C — Workflow typé chemin public

Date : 2026-12-03  
Branche : `cursor/m10-lotc-typed-workflow-1d05`  
Base : `76ed37f10b96f86370a877a39f472ab11287a308` (main post Lot B / PR #31)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` (v0.3.0) / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` (v0.2.2) — `vendor/` RO, non modifié  
SDK bump : **non**  
Nim : `Nim Compiler Version 2.4.2 [Linux: amd64]`  
Campagne payée : **non**

## Objectif

Lot C uniquement. Exposer rattachement/sélection recette, cadrage, publication de révision et exécution sur le trajet public (CLI + Studio). Lots D hors périmètre.

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/ports.nim` | Commandes `attach_typed_recipe` / `clarify_framing` / `publish_revision` |
| `project/typed_recipe_workflow.nim` | Matérialisation graphe→étapes, prep déterministe, réutilisation, invalidation deps, AGENTS.md imbriqué |
| `project/pipeline.nim` | `projectAttachTypedRecipe` / `Clarify` / `Publish` ; ask gate avant dépense ; prep déterministe en `projectStep` ; spécialiste RO si ambiguïté |
| `application/project_command.nim` | Dispatch + payload `typed_recipe_path` / `clarify_answers` |
| `application/project_view.nim` | Capacités Studio pour attach/clarify/publish |
| `cli/cli.nim` | Sous-commandes + `--typed-recipe` / `--clarify-answers` |
| `studio/client.nim` | Boutons attach / cadrage / publier |
| `tests/project/test_m10_lotc_typed_workflow.nim` | Vecteurs C offline |
| `tests/studio/test_m10_lotc_studio.nim` | Projection Studio + mêmes ids CLI |
| `tests/fixtures/m10_lotc/oracle_hello.py` | Oracle externe publié d’avance |
| CI / Wave B | Étape M10 Lot C |
| `adapters/checks/check_runner.nim` | Correctif flake E2E-T1-FA2-006 : cache `unshare -n` sous `spawnLock` (plus de `execCmdEx` concurrent hors lock) |

## Correctif CI (E2E-T1-FA2-006)

| Item | Détail |
| :--- | :--- |
| Symptôme CI | `test_check_runner` rc=1, stdout vide ; unit `test_check_runner` OK plus tôt dans le job |
| Repro local | `multithreadedConcurrentRunCheckStress` ~60–80 % flake : exit 120 / stdout vide / `Bad file descriptor` / timeout |
| Cause | Lot B : `unshareNetAvailable()` appelait `execCmdEx` **à chaque** `ckCommand` **hors** `spawnLock` → course FD avec `startProcess`/`close` multithread |
| Isolation Lot C | Lot C n’a pas touché `check_runner` ; échec = flake Lot B exposé sous charge E2E |
| Fix | Probe `unshare -n` une fois, sous `spawnLock` ; API publique `unshareNetAvailable*` thread-safe |
| Preuve locale | 25/25 `test_check_runner` OK post-fix (0 flake) ; `NF_CHECK_NETWORK=open` (skip probe) était déjà 15/15 |

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| Brief CLI create (vide) + ask recette imposée ; 0 dépense planif | `create_project` + `ask_plan` + `typed_recipe_path` | `nim c -r … test_m10_lotc_typed_workflow.nim` | **OK** | `testBriefCliAndAskTyped` |
| Oracles publiés d’avance (hors arbre) | `oracle_hello.py` | idem | **OK** | FAIL avant livraison |
| Graphe causal prep→coder→verify→decision | topology materialize | idem | **OK** | depends_on réels |
| Hypothèse acceptée + question bloquante → même mission | framing fixture | idem | **OK** | `testFramingClarifyPublish` |
| Graphe illégal / format inconnu avant appel | cycle + kind weird | idem | **OK** | `illegal_graph` / `invalid_recipe` |
| Prep déterministe ; AGENTS.md imbriqué | `step` sur `prep_1` | idem | **OK** | `prep_done`, mandate nest |
| Spécialiste si ambiguïté build/test ; pas si déterministe | `ambiguityNeedsSpecialist` | idem | **OK** | gate unit + scripted |
| Invalidation réutilisation / nœuds dépendants | fingerprints | idem | **OK** | `testReuseInvalidation` |
| Studio : recette, nœuds, arêtes, état, events ; même id CLI | `readProjectView` | `test_m10_lotc_studio.nim` | **OK** | suite Studio |
| Events persistés survivent reload | events view ×2 | idem | **OK** | `typed_recipe.published` |
| Pureté `project/` | F0 | `test_contracts_purity.nim` | **OK** | |
| Non-régression M9 Lot3 / T1–T3 / F0 v02 | suites | commandes ci-dessous | **OK** | |

## Commandes / résultats observés

```text
nim c -r … tests/project/test_m10_lotc_typed_workflow.nim → M10_LOTC_TYPED_WORKFLOW_OK
nim c -r … tests/studio/test_m10_lotc_studio.nim → suites OK
nim c -r … tests/f0/test_contracts_purity.nim → ok
nim c -r … tests/project/test_m9_lot3_typed_recipe.nim → M9_LOT3_TYPED_RECIPE_OK
nim c -r … tests/project/test_witnesses_t1_t2_t3.nim → WITNESSES_GREEN
nim c -r … tests/f0/test_contracts_v02.nim → ok
```

## Limites / non qualifié

| Item | Statut |
| :--- | :--- |
| Chromium bout-en-bout attach/clarify/publish | **non qualifié** — projection Studio + commandes production HTTP/CLI couvertes ; clic Chromium reporté Lot D / soft-skip binaire |
| Exécution tooled complète coder+verify sous driver recette (oracle PASS E2E) | **partiel** — prep déterministe + graphe publié + gate spécialiste ; boucle tooled coder reste Lot B path |
| Campagne fournisseur payée | non lancée |
| Lot D | hors lot |

## SHA

| Ref | SHA |
| :--- | :--- |
| Base main | `76ed37f10b96f86370a877a39f472ab11287a308` |
| Tip testé (Lot C feature) | `df5c687c222a3f128d8620a41de89eeb06efd92b` |
| Tip CI flake fix | `d07ee4e6db07610fec366208c9da548e2b99ec6e` |
| NimAgentLibrary | `2c8972af2daab88616e9e2a824a171e227248229` |
| nimgraph | `ea802b771f04369fd9227ddc15984e25f15f5a81` |
