# Livraison M9 Lot 3 — Recette typée compilable

Date : 2026-12-02  
Branche : `cursor/m9-lot3-typed-recipe-ac1e`  
Base : `c4a365ede1eefb8acef498f8b577819246553c41` (main post Lot 2 / PR #27)  
Pins : NimAgent `2c8972af` (tag `v0.3.0`) / nimgraph `ea802b77` (tag `v0.2.2`) — `vendor/` non modifié

## Objectif

Types identité/version + nœuds prep/codeur/vérif/décision + ports + mandat/limites ;
compiler une première recette en exécution qualifiée ; variante spécialiste RO 1 niveau ;
Studio sur nœuds réels (deps, mandat, outils, diff, evidence, coût, stop).

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/typed_recipe.nim` | Schéma `nimfactory.typed-recipe/0.1` + `QualifiedExecution` + codecs JCS |
| `schemas/nimfactory.typed-recipe.0.1.json` | Schéma JSON |
| `project/typed_recipe_compile.nim` | Qualify (bindings/ports/budgets/framing) ; clarify + preserve |
| `project/typed_recipe_attach.nim` | Attache au `ProjectDoc` ; observation spécialiste |
| `adapters/nimagent/specialist_runner.nim` | Port RO ; refuse write tools ; scripted + live RO bind |
| `adapters/nimgraph/typed_recipe_graph.nim` | Topology → `validateProjectStepDag` / GraphDef |
| `application/project_view.nim` | `recipe_nodes`, framing, hypothesis, qualify_status |
| `studio/client.nim` | Graphe typed recipe + inspecteur outils/evidence/coût/stop |
| `tests/project/test_m9_lot3_typed_recipe.nim` | Vecteurs offline |
| CI / Wave B | Étape M9 Lot 3 |

## Commandes / résultats observés

```text
nim c -r … tests/project/test_m9_lot3_typed_recipe.nim
→ M9_LOT3_TYPED_RECIPE_OK

nim c -r … tests/f0/test_contracts_purity.nim → ok
nim c -r … tests/project/test_m9_lot2_tooled_coder.nim → M9_LOT2_TOOLED_CODER_OK
nim e scripts/build_studio.nims --js-only → SuccessX
```

Pins observés : `2c8972af…` / `ea802b77…`. Aucune campagne fournisseur payante.

## Sémantique

1. **Qualify avant dépense** : bindings, ports d’évidence, somme budgets nœuds ≤ réserve, topologie GraphDef.
2. **Framing** : questions ouvertes → `blocked_framing` ; hypothèse affichée même si bloqué.
3. **Clarify** : bump `version` recette (+ plan version à l’attache) ; préserve observations dont l’empreinte d’entrées est inchangée.
4. **Spécialiste** : allowlist `workSearch`/`workRead` uniquement ; niveau 1 ; budget borné. `startDelegation` SDK complet (parent mandate + DecisionContext) noté pour Qual C / Lot 4.
5. **Studio** : `recipe_nodes` (kind, deps, mandat, tool_calls, diff, evidence, cost, stop_reason).

## Limites / Lot 4 prep (A/B/C)

| Gap | Note |
| :--- | :--- |
| Qual A | JSON-patch comparator inchangé (Lot 2) ; pas de campagne live |
| Qual B | Coder outillé Lot 2 ; recette typée non encore pilote du `projectStep` live |
| Qual C | Spécialiste RO : port + refuse write + scripted OK ; **`startDelegation` live + DecisionContext store** + oracle externe multi-fichier → Lot 4 |
| Events → proposition d’amélioration de recette | Lot 4 |
| Schedules/cron | Hors lot ; activation hôte ne change pas les permissions de goal |
| Recovery pack résiduel typé | Partiel (hypothesis/framing) ; pack oracle/outils → Lot 4 |

## Covered vs hypothetical

| Claim | Status |
| :--- | :--- |
| Types + canonical serialize | **Covered** |
| Compile 1re recette → ready | **Covered** (fixture hello.typed.v1) |
| Framing block + clarify version + preserve | **Covered** |
| Specialist RO refuse write / bounded | **Covered** (scripted) |
| GraphDef topology reuse | **Covered** |
| Studio recipe_nodes projection | **Covered** |
| SDK startDelegation live Qual C | **Hypothetical / Lot 4** |
