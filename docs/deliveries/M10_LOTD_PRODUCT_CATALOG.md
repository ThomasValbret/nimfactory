# Livraison M10 Lot D — Usage produit et catalogue

Date : 2026-12-03  
Branche : `cursor/m10-lotd-product-catalog-9303`  
Base : `1ffc44a188ca7bc28d9c20c0445070597a564bcd` (main post Lot C / PR #32)  
Pins : NimAgent `2c8972af2daab88616e9e2a824a171e227248229` (v0.3.0) / nimgraph `ea802b771f04369fd9227ddc15984e25f15f5a81` (v0.2.2) — `vendor/` RO, non modifié  
SDK bump : **non**  
Nim : `Nim Compiler Version 2.4.2 [Linux: amd64]`  
Campagne payée : **non**

## Objectif

Lot D uniquement (D1 + D2). IDE/aperçu/livraison locale + comparaison A/B/C honnête et mémoire/recettes versionnées. Lots A–C hors périmètre de modification fonctionnelle (correctif nil-safe `topology` dans `project_view` pour projection sans graphe typé).

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/local_delivery.nim` | Schéma sceau inspecté/exécuté/accepté/livré |
| `contracts/catalog_memory.nim` | Faits, conventions, décisions de promotion |
| `project/local_delivery.nim` | Diff multifichier, preview runner temp, accept exact, Git contrôlé, rollback protégé |
| `project/catalog_memory.nim` | Contexte actif, invalidation, compare A/B/C, promotion persistée |
| `project/product_commands.nim` | Commandes publiques D1/D2 (0 dépense fournisseur) |
| `contracts/ports.nim` | 8 kinds ValidCommandKinds |
| `application/project_command.nim` / `cli` / `project_view` / `studio/client` | Dispatch + capacités + bandeau sceau/diff |
| `tests/project/test_m10_lotd_product_catalog.nim` | Vecteurs D1+D2 offline |
| `tests/studio/test_m10_lotd_studio.nim` | Projection Studio = CLI |
| CI / Wave B | Étape M10 Lot D |

## Tableau de qualification

| Critère | Entrée | Commande | Résultat | Preuve |
| :--- | :--- | :--- | :--- | :--- |
| D1 inspecter diff multifichier + liens obligations | `inspect_candidate` CLI/Studio | `nim c -r … test_m10_lotd_product_catalog.nim` | **OK** | `d1_inspect_preview_accept` |
| D1 preview runner temp vs oracle externe | `preview_candidate` + `oracle_hello.py` | idem | **OK** | seal `executed`, oracle_ok |
| D1 accepter candidat exact | `accept_candidate` | idem | **OK** | hash preview = accept |
| D1 modifier entre preview et accept → refus | mutate `hello.txt` | idem | **OK** | `refused` |
| D1 livrer puis rollback ; état user | `deliver_local` / `rollback_local` | idem | **OK** | `d1_deliver_rollback` ; untracked conservé |
| D1 branche avancée → remise en vérif | empty commit après deliver | idem | **OK** | `remit_verification` |
| D2 compare A/B/C parcours public ; défavorable conservé | `compare_tracks` | idem | **OK** | C `oracle_pass=false` gardé |
| D2 holdout + effet oracle | évaluation distincte | idem | **OK** | `d2_holdout` |
| D2 tamper → promotion refusée ; promote explicite | `promote_recipe` | idem | **OK** | `promotion_refused` puis `promoted` |
| D2 restart → identité décision | reload store | idem | **OK** | même `decision_id` |
| D2 invalider convention → hors contexte | `invalidate_convention` | idem | **OK** | absente de `active_context` / Studio |
| Studio = CLI ids / sceau | `readProjectView` | `test_m10_lotd_studio.nim` | **OK** | |
| Pureté `project/` / contrats | F0 | `test_contracts_purity` / `v02` | **OK** | |
| T1/T2/T3 | témoins | `test_witnesses_t1_t2_t3` | **OK** | WITNESSES_GREEN |
| Non-régression M9 Lot4 / M10 Lot C | suites | commandes ci-dessous | **OK** | |

## Commandes / résultats observés

```text
nim c -r … tests/project/test_m10_lotd_product_catalog.nim → M10_LOTD_PRODUCT_CATALOG_OK
nim c -r … tests/studio/test_m10_lotd_studio.nim → test_m10_lotd_studio: ok
nim c -r … tests/f0/test_contracts_purity.nim → ok
nim c -r … tests/f0/test_contracts_v02.nim → ok
nim c -r … tests/project/test_witnesses_t1_t2_t3.nim → WITNESSES_GREEN
nim c -r … tests/project/test_m9_lot4_race_improve.nim → M9_LOT4_RACE_IMPROVE_OK
nim c -r … tests/project/test_m10_lotc_typed_workflow.nim → M10_LOTC_TYPED_WORKFLOW_OK
nim e scripts/build_studio.nims --js-only → SuccessX
```

Pins observés : `2c8972af…` / `ea802b77…`. Aucune campagne fournisseur payante.

## Limites / non qualifié

| Item | Statut |
| :--- | :--- |
| Chromium bout-en-bout clics inspect/preview/accept/deliver | **non qualifié** — projection Studio + commandes production HTTP/CLI ; soft-skip navigateur |
| Campagne fournisseur réelle A/B/C (gain stratégie / holdout payé) | **non qualifié** — hors mandat budget ; offline scripté seulement |
| Livraison Git remote (push/PR) | hors lot — livraison **locale** contrôlée uniquement |

## SHA

| Ref | SHA |
| :--- | :--- |
| Base main | `1ffc44a188ca7bc28d9c20c0445070597a564bcd` |
| Tip testé | `ea3871d89f0fd8d93c1909cbdd5319bb0b740dad` |
| NimAgentLibrary | `2c8972af2daab88616e9e2a824a171e227248229` |
| nimgraph | `ea802b771f04369fd9227ddc15984e25f15f5a81` |
