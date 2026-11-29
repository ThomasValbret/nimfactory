# M3 QA — Généralisation du moteur, concurrence SQLite, retry 429 et comptabilité micro-USD

## Périmètre vérifié

- **Concurrence SQLite (`run_store.nim`, `schema.nim`)** : passage de `sqlite3_busy_timeout` à `15000 ms` dans `openDb` et `openReadonlyDb`, plus boucle de nouvelle tentative (25x, backoff 25 ms) sur `database is locked` / `database is busy` dans `applySchema`.
- **Retry borné HTTP 429 dans `BrokerPort` (`adapters/nimagent/broker_adapter.nim`)** : ajout de `isRateLimit429` et jusqu'à 2 nouvelles tentatives bornées (150 ms, 300 ms) uniquement sur erreur 429 / rate limit avec instance `newAgent` fraîche.
- **Comptabilité micro-USD, par rôle et `_total` (`project/types.nim`, `project/pipeline.nim`, `application/project_view.nim`)** :
  - Conservation de `cached_tokens`, `reasoning_tokens`, `total_tokens`, `cost_microusd` (entier en chaîne ou `"unknown"`) et `accounting_kind` sur chaque rôle.
  - Règle sticky `"unknown"` dans `addUsage` et enregistrement des tentatives échouées/inconnues dans `projectAsk`, `projectRevise`, `projectStep`.
  - Calcul exact de `_total` sans double comptage ni écrasement d'un `"unknown"`.
- **Contrôle CLI `resume` vs `--execute` (`cli/cli.nim`, `tests/e2e/suites/tier3/E2E_T3_FA2_FA6_005.nim`)** :
  - Maintien strict de la sémantique de réhydratation seule (`verdict == "resumed"`, `new_provider_calls == 0`) lorsque `project resume` est appelé sans `--execute` (y compris avec `--worktree`).
  - Ajout explicite de `--execute` dans `E2E_T3_FA2_FA6_005.nim` pour le scénario de reprise jusqu'à `done`.
- **Fixture contexte surdimensionné (`tests/e2e/fixtures/tier3_4/mock_llm/oversized_py_sequence.json`, `E2E_T3_FA1_FA5_002.nim`)** et alias `confirm_id` dans `application/project_command.nim`.

## Vérifications exécutées après corrections finales

| Vérification | Commande / Cible | Résultat observé |
| :--- | :--- | :--- |
| Compilation CLI & Studio | `source scripts/env_toolchains.sh && nimble build -y` | Exit 0 (`client.js`, `build/nimfactory-studio`, `build/nimfactory_cli`) |
| Self-test harnais E2E | `build/run_e2e --self-test` | Exit 0, 39/39 tests PASS |
| Validation E2E Step 1 (7 cas) | `build/run_e2e --strict-binaries --id E2E-T1-FA2-006,E2E-T3-FA1-FA5-002,E2E-T3-FA2-FA6-005,E2E-T3-FA4-FA5-010,E2E-T4-FA1-001,E2E-T4-FA1-002,E2E-T4-FA4-003` | Exit 0, `counts_by_status={"PASS": 7}` : `E2E-T1-FA2-006` (12 assertions), `E2E-T3-FA1-FA5-002` (13), `E2E-T3-FA2-FA6-005` (15), `E2E-T3-FA4-FA5-010` (8), `E2E-T4-FA1-001` (94), `E2E-T4-FA1-002` (58), `E2E-T4-FA4-003` (151) |

Dépense API réelle engagée à cette étape : `0.00 EUR` (`real_api_enabled=false`).
