# Livraison M9 Lot 4 — Course → amélioration testable

Date : 2026-12-02  
Branche : `cursor/m9-lot4-race-improve-ad19`  
Base : `4e4a9dad4d2ff8ade84e755c21db1c658a882ad1` (main post Lot 3 / PR #28)  
Pins : NimAgent `2c8972af` (tag `v0.3.0`) / nimgraph `ea802b77` (tag `v0.2.2`) — `vendor/` non modifié

## Objectif

Reçu de course depuis les events ; proposition d’amélioration de recette + fixture ;
qualification A/B/C offline (même entrées/modèle/oracle) ; critères pilote livrables.

## Code

| Zone | Changement |
| :--- | :--- |
| `contracts/race_receipt.nim` | Schéma `nimfactory.race-receipt/0.1` ; buckets observed/estimated/unknown |
| `contracts/recipe_improvement.nim` | Schéma `nimfactory.recipe-improvement/0.1` ; auto-promote interdit |
| `project/race_receipt.nim` | Projection events → reçu ; replay inert (pas d’effets outils) |
| `project/recipe_improvement.nim` | Propose `test_command` en prep ; évalue cas distinct ; promote explicite |
| `adapters/nimagent/specialist_runner.nim` | DecisionContext pack + `startDelegation` Qual C ; coût spécialiste |
| `application/project_view.nim` | Surface `race_receipt` / `recipe_improvement` Studio↔CLI |
| `studio/client.nim` | Bandeau course + amélioration (auto-promote interdit) |
| `tests/project/test_m9_lot4_race_improve.nim` | Campagne A/B/C + critères pilote |
| `tests/fixtures/m9_lot4/` | Oracles externes, ChangeSet, réponses simulées documentées |
| CI / Wave B | Étape M9 Lot 4 |

## Commandes / résultats observés

```text
nim c -r … tests/project/test_m9_lot4_race_improve.nim
→ qual_A oracle=true cost_obs=120 calls=1
→ qual_B oracle=true cost_obs=480 calls=5 wasted_probes=3
→ qual_C oracle=true coder=350 specialist=75 attributed
→ M9_LOT4_RACE_IMPROVE_OK

nim c -r … tests/f0/test_contracts_purity.nim → ok
nim c -r … tests/project/test_m9_lot3_typed_recipe.nim → M9_LOT3_TYPED_RECIPE_OK
nim e scripts/build_studio.nims --js-only → SuccessX
```

Pins observés : `2c8972af…` / `ea802b77…`. Aucune campagne fournisseur payante.

## Qualification A/B/C (offline, même périmètre)

| Track | Mode | Oracle | Appels | Coût µUSD (reported) | Notes |
| :--- | :--- | :---: | ---: | ---: | :--- |
| A | JSON-patch ChangeSet | PASS | 1 | 120 observed | Comparateur ; 2 fichiers |
| B | tooled | PASS | 5 | 480 observed | 3 probes `workCommand` gaspillés |
| C | tooled + specialist RO | PASS | 4 (+1 spéc.) | 350 + 75 = 425 | `startDelegation` + DecisionContext ; coût spéc. dans C |

Comparaison : **B défavorable vs A** (plus d’appels pour le même oracle) — accepté et expliqué (découverte tardive de `test_command`). **C** ajoute le coût spécialiste au total de piste.

Portée de comparaison : même brief multifichier, modèle `sim`, oracle `oracle_greeter.py` hors arbre, dossier builder vide. Réponses fournisseur documentées dans `tests/fixtures/m9_lot4/SIMULATED_PROVIDER.md`. Premier résultat conservé même en échec.

## Amélioration de recette

Pilot : `pilot-greeter-empty` — coder gaspille 3 tours à découvrir `python -m pytest -q`.  
Proposition : prep expose `test_command` (contrainte + evidence port) ; coder en dépend.  
Évaluation distincte : `eval-pair-sum-nimble` + `oracle_pair_sum.py` **PASS** → statut `evaluated`.  
Promotion : refusée depuis une trace seule ; acceptée seulement avec autorisation explicite.  
Replay fixture : `auto_promoted=false`, `tool_side_effects=false`.

## Critères pilote (couverts)

| Critère | Status |
| :--- | :--- |
| Édites outils ≥2 fichiers | **Covered** (A ChangeSet ; B/C arbres) |
| Oracle indépendant PASS | **Covered** |
| Checkout utilisateur intact | **Covered** (B) |
| Artefact manquant bloque done | **Covered** |
| Preuve stale bloque | **Covered** |
| Resume préserve l’arbre | **Covered** |
| Studio↔CLI mêmes IDs/evidence | **Covered** (race_receipt dans view) |
| Spécialiste sans write | **Covered** (`startDelegation` + refuse write) |
| Candidate+fixture sans auto-promotion | **Covered** |

## Covered vs hypothetical

| Claim | Status |
| :--- | :--- |
| Race receipt + replay inert | **Covered** |
| Amélioration + éval distincte + promote explicite | **Covered** |
| Qual A/B/C offline mesurée | **Covered** (sim) |
| SDK `startDelegation` + DecisionContext | **Covered** (fixture provider offline) |
| Campagne fournisseur réelle A/B/C | **Hypothetical** (hors enveloppe) |
| Driver live `projectStep` par recette typée améliorée | **Partial** — proposition/fixture ; pas de promotion auto en prod |

## Limites

- Offline / simulated only.
- Qual B tool path is observation-faithful (wasted probes + real ≥2-file tree) rather than a full ReAct `projectStep` multi-file loop under the typed recipe driver.
- Recovery pack residual remaining beyond DecisionContext specialist pack.
