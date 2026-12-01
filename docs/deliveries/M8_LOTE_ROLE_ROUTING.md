# Livraison M8 Lot E — Routage par rôle

Date : 2026-12-01  
Branche : `cursor/m8-lotE-role-routing`  
Base : `97f2c34` (main tip, Lot B live receipt mergé)  
Pins : NimAgent `2c8972af` / nimgraph `ea802b77` (inchangés, `vendor/` porcelain vide)

## Objectif

Résoudre un `ModelBinding` par rôle avec précédence **env par rôle → global → défauts**,
et exposer la comptabilité **par tâche et par rôle** (`usage_by_task`) sans casser
`usage_by_role` / `_total`.

## Code

| Zone | Changement |
| :--- | :--- |
| `mission/provider.nim` | `RoleBinding`, `normalizeRoleEnvToken`, `roleEnvKey`, `resolveRoleBinding`, `roleBindingToJson` ; `callPlannedApi(..., role=, bindingOverride=)` |
| `project/pipeline.nim` | Appels provider avec rôle explicite (`planner` / `implementer` / `reviser` / `recovery` / `repair`) ; `recordUsage(..., taskId=)` ; `usageByTaskJson` dans les rapports |
| `project/types.nim` + `store.nim` | `usageByTask` persisté (`usage_by_task` JSON) |
| `application/project_view.nim` | Projection `usage_by_task` (vue pure, pas de verdict) |
| `application/project_command.nim` | Relais `usage_by_task` dans les clés de reçu |
| `tests/mission/test_role_routing.nim` | Vecteurs précédence + compta tâche/rôle |
| CI | Étape `M8 Lot E role routing` |

## Contrat d'env

| Clé | Effet |
| :--- | :--- |
| `NIMFACTORY_ROLE_<ROLE>_PROVIDER` | Fournisseur du rôle (ex. `PLANNER`, `IMPLEMENTER`) |
| `NIMFACTORY_ROLE_<ROLE>_MODEL` | Modèle du rôle |
| `NIMFACTORY_ROLE_<ROLE>_BASE_URL` | Base URL du rôle |
| `NIMFACTORY_PROVIDER` / `_MODEL` / `_BASE_URL` | Global (repli) |
| défauts | `resolvePlannedBinding` / `defaultModelForProvider` |

Exemple : planner Anthropic, reste sur global Gemini :

```bash
export NIMFACTORY_PROVIDER=gemini NIMFACTORY_MODEL=gemini-3.8-flash
export NIMFACTORY_ROLE_PLANNER_PROVIDER=anthropic
export NIMFACTORY_ROLE_PLANNER_MODEL=claude-3-5-haiku-latest
```

## Comptabilité

- `usage_by_role` : agrégat mission (inchangé + sticky `unknown`).
- `usage_by_task` : `task_id → { role → rollup, _total }` — `ask_plan`, `revise`, ids d'étapes.
- Un appel `provider_unavailable` / `broker_not_configured` ne pollue pas les totaux.

## Preuve avant `done`

Aucune voie rapide. Les témoins T1/T2/T3 restent bloqués. `vendor/` non modifié.

## Tests / réqualif (sorties réelles)

| Commande | Statut | Sortie |
| :--- | :---: | :--- |
| `tests/mission/test_role_routing.nim` | **OK** | `test_role_routing: ok` |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** | `WITNESSES_GREEN all T1/T2/T3 blocked` |
| `tests/project/test_supervisor.nim` | **OK** | `ALL supervisor tests passed` |
| `nimble testf0` | **OK** | 8/8 dont `test_contracts_purity: ok` |

Empreinte binaire de réqualif :

- `build/test_role_routing` : `3036ed77d064db5188089ac005e2fdcce972cebed3ae044860e0797d7033f682`

Vendor : `git status --porcelain` vide sous `vendor/NimAgentLibrary` et `vendor/nimgraph` ;
SHA = pins `SOURCE_REVISION`.

## Limites

- Les rôles de recovery/repair ont leurs propres clés d'env ; sans override ils héritent du global.
- La projection Studio affiche déjà `usage_by_role` ; `usage_by_task` est exposé dans snapshot/reçus (UI dédiée hors lot).
- Pas de campagne fournisseur live dans ce lot (coût réel = Lot F / enveloppe).

## Suite

Lot C — bornage plan / `truncated_output` ; Lot F — rejeu A/B + mission inconnue.
