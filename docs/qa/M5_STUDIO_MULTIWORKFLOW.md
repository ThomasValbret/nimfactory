# M5 QA — Studio IDE multi-projets, multi-workflows et projection pure

## Capacités livrées et vérifiées

- **Découverte et isolation multi-projets (`ports.nim`, `stubs.nim`, `run_store.nim`, `project_view.nim`, `compose.nim`)** :
  - Ajout de `listProjectIds*(RunStore)` sur `MemoryRunStore` et `SqliteRunStore` (`run_id LIKE 'project:%'`).
  - Ajout de `listProjectSummaries` (`schema="nimfactory.studio-projects/v1"`) et extension de `projectCapabilities` exposant `create_project`, `ask_plan`, `run`, `pause_after_step`, `pause`, `resume`, `revise_plan`, `reassign_step`, `abort`, `confirm_response` selon l'état moteur réel.
  - Gestion propre des documents `{}` en attente dans `readProjectView` et préservation transactionnelle de `final_tree` et `mandatory_check_ids` dans `ProjectDoc` et `tryMarkDone`.
- **Serveur `nimfactory-studio` (`src/nimfactory_studio.nim`, `src/nimfactory/studio/sources.nim`)** :
  - Ajout de `GET /api/projects`, support `?project_id=...` sur `GET /api/snapshot`, `GET /api/command` et `GET /api/source`.
  - Allocation heap sûre des threads workers (`seq[ptr Thread[ptr WorkerArgs]]` via `createShared`), isolation par projet des répertoires `artifact_dir` et `worktree` pour l'exécution parallèle, et support `ChangeSetProposal` v0.2 dans `readAcceptedSourceFromDirs` avec rejet strict `404` sur traversal (`..`, `/`, `\`).
- **SPA Studio (`src/nimfactory/studio/{shell.html,studio.css,client.nim}`)** :
  - Sélecteur de workflows multi-projets (`/api/projects`), création de workflow (`create_project` + `ask_plan`), contrôles complets (`run`, `pause_after_step`, `pause`, `resume`, `revise_plan`, `reassign_step`, `abort`), approbation/refus `confirm_response`, détail jetons et coût en `µUSD` (`cost_microusd`, `accounting_kind`).
  - Projection 100 % pure côté client (0 violation détectée par `verifyClientNoVerdictLogic`).

## Vérifications exécutées

| Suite / Scénario | Résultat observé |
| :--- | :--- |
| `nimble studio && nimble build -y` | Exit 0 (`build/studio/client.js`, `build/nimfactory-studio`, `build/nimfactory_cli`) |
| `tests/studio/test_project_view.nim` | PASS (5/5 cas) |
| `tests/studio/test_project_command.nim` | PASS |
| `tests/studio/test_studio_command.nim` | PASS (`16` runs concurrents sans crash + boucle HTTP multi-projets + `abort`) |
| `E2E-T3-FA3-FA4-006` | PASS (14 assertions) |
| `E2E-T3-FA3-FA5-007` | PASS (8 assertions : visibilité `http_500` + `confirm_response`) |
| `E2E-T3-FA3-FA6-008` | PASS (15 assertions : idempotence + projection micro-USD) |
| `E2E-T4-FA3-004` | PASS (101 assertions : SPA, zéro logique de verdict client, multi-workflows parallèles, `/api/source`, télémetrie) |

Dépense API réelle engagée à cette étape : `0.00 EUR`.
