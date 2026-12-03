# M11 Étape 5 — Studio cohérent (pilotage)

Date : 2026-12-03  
Base main : `a33b38a35695c080acda380d559012865ae7e247` (merge #43)  
Branche : `cursor/m11-etape5-studio-coherence-4028`  
Pins : NimAgent `2c8972af…` / nimgraph `ea802b77…` · Nim 2.4.2  
Offline uniquement (0 €).

## Périmètre réalisé

### 5.1.1 Fusion nœuds / exécution
- `project_view` fusionne `steps[]` (status, trees, change, controls, verify) dans `recipe_nodes`.
- Client `graphNodes()` consomme la projection fusionnée ; refuse de préférer des nœuds `pending` sans exécution si `steps` est plus riche.
- `/api/source` résout aussi via `recipe_nodes` fusionnés.

### 5.1.2 Workspace par projet
- Studio `baseProjectRequestFor` : worktree/artefacts dédiés par projet ; `--cwd` reste source partagée de session (surcharge payload possible).
- Snapshot expose `cwd`, `worktree`, `workspace.{source,candidate_*,destination}`, `coder_mode_*`.
- Bandeau Studio affiche source / candidat / destination / curseur.

### 5.1.3 Formulaires
- Plus de réponse silencieuse `"accepté"` : champ `framing-answer` obligatoire.
- Oracle dédié `oracle-path` (plus de partage avec revise).
- Livraison / prévisualisation refusées côté client si oracle ou capability absents.

### 5.1.4 Create → plan + refresh sûr
- Création Studio sans enchaînement client forcé ; `pending_intent` projeté quand `next_action=ask`.
- CTA « Reprendre planification » ; `refresh` ignore les snapshots hors `project_id` / génération périmée.

### 5.1.5 Blocage / sceau
- Capabilities `deliver_*` / `preview` / `accept` / `rollback` conditionnées au candidat/sceau.
- `disabled_commands[]` avec raisons ; panneau bloqué (freshness, arbre, candidate_only).
- Curseur exposé ; reconnect = snapshot complet (API `since=` reportée).

## Tableau tests

| ID | Scénario | Résultat |
| :--- | :--- | :--- |
| E5-MERGE | recipe_nodes porte accepted_tree du step | VERT |
| E5-CWD | deux projets cwd/worktree distincts + pending_intent | VERT |
| E5-GATE | deliver masqué sans candidat ; présent après inspect | VERT |
| E5-CLIENT | source client sans `accepté` ; framing/oracle/refreshGen | VERT |
| E5-BUILD | `nim e scripts/build_studio.nims` | VERT |
| E5-LOTD | `test_m10_lotd_studio` (après inspect) | VERT |
| E5-CWD-SHARE | `--cwd` session partagée + worktree/projet (anti E2E-T4-FA3-004) | VERT |
| E5-CHROMIUM | campagne Playwright complète Tests 5 | SOFT-SKIP (script M10 Lot A baseline) |
| E5-E2E-T4 | `E2E-T4-FA3-004` multi-workflow parallel run B → done | VERT (après fix cwd) |

## Commandes

```bash
export PATH=/root/.nimble/nimbinaries/nim-2.4.2/bin:$PATH
nim e scripts/build_studio.nims
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/studio/test_m11_etape5_studio.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/studio/test_project_view.nim
nim c -r --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src \
  tests/studio/test_m10_lotd_studio.nim
```

## Limites restantes
- Campagne Chromium Tests 5 complète (human-gate / reassign / abort mid-coder) non étendue — baseline `scripts/m10_lota_chromium_studio.py`.
- API incrémentale `GET /api/snapshot?since=cursor` non livrée ; reconnect = snapshot plein.
- Wizard Nouveau multi-étapes (recette avant plan) minimal : create séparé + attach via revise path.
- Étape 6 composeur / édition IDE hors périmètre.
