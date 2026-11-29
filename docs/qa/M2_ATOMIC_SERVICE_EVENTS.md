# M2 — Attribution atomique par bail/époque, CommandEnvelope unifié, flux d'événements v0.2 et contrat CLI (`atomic_service_events`)

Date : 2026-11-28  
SHA source de référence (`HEAD`) : `72dbd5ba6943f9b6d2dc82396ef280900904995a` (travail local M1 + M2a + M2b)  
Licence dépôt : `Apache-2.0` (`nimfactory.nimble`)  
Appels LLM payants durant M2 : **0** (`0` EUR, suite 100 % hors ligne)

---

## 1. Synthèse des capacités livrées (F-07, F-08)

### 1.1 M2a (`F-07`) — Attribution atomique par bail SQLite et escrime d'époque (`atomic_step_attribution`)
- **Contrats et parité `MemoryRunStore` (`src/nimfactory/contracts/{ports.nim,stubs.nim}`)** :
  - Ajout de `LeaseSnapshot`, encodage canonique `activationKeyString` (tableau JSON sans collision sur `:`), `peekLease`, `commitProjectState` et `readEvents` sur le port `RunStore` (`contracts.nim` reste 100 % pur).
  - Parité complète sur `MemoryRunStore` : garde d'expiration sur `heartbeat` (`expiresAt <= nowMs` → `false`), événements d'audit (`lease.acquired`, `lease.recovered`, `lease.released`, `lease.stale_rejected`), `release` idempotent à époque égale, `commitProjectState` (`fecLeaseConflict` + `lease.stale_rejected`, `fecPlanVersionConflict`, garde `done` `fecCheckFailed`), pagination `readEvents`, et baux d'exécution `nf_leases` avec TTL (`__run__`).
- **Contention SQLite et baux atomiques (`src/nimfactory/runtime/journal/{sqlite_ffi.nim,run_store.nim}`)** :
  - Configuration de `sqlite3_busy_timeout(db, 5000'i32)` dans `openDb` avant `applySchema` et dans `openReadonlyDb`, enveloppe `safeRollback`, ajout de `SQLITE_BUSY`, `queryRows`, `queryRow`.
  - Suppression intégrale de `std/posix` et `kill(pid, 0)` (`pidIsAlive`) dans `run_store.nim` et `project/pipeline.nim` : la vivacité d'un propriétaire d'étape repose exclusivement sur les baux SQLite à TTL et époque monotone (`nf_leases`, schéma 10 colonnes inchangé).
  - `commitProjectState` vérifie atomiquement sous `BEGIN IMMEDIATE` l'époque, l'identifiant d'tentative, l'expiration, `expectedPlanVersion` (`fecPlanVersionConflict`) et la règle `done` (`fecCheckFailed`), tout en journalisant `lease.stale_rejected` avant de lever `fecLeaseConflict`.
- **Domaine projet et projections (`src/nimfactory/project/{store.nim,pipeline.nim}`, `src/nimfactory/application/project_view.nim`)** :
  - Baux dédiés (`stepActivationKey`, `runActivationKey`, `reviseActivationKey`, `askActivationKey`), rechargement `loadProject` post-acquisition, clôtures `heartbeat`, propagation `runOwnerToken`, remplacement des écritures directes `saveProject` par `commitProjectDoc`, et projection `run_lease` sans `holder_pid`.
  - Suite permanente pure Nim `tests/project/test_atomic_step_attribution.nim` (4/4 : concurrence multi-processus sans `SQLITE_BUSY`, reprise à l'époque 2 et rejet de l'époque 1 périmée, reprise TTL après `SIGKILL` sans `kill(pid, 0)`, rejet `expected_plan_version`).

### 1.2 M2b (`F-08`) — Flux d'événements v0.2, `CommandEnvelope` unifié et contrat CLI
- **Schéma d'événements versionné v0.2 et flux normatif (`schemas/nimfactory.event.0.2.json`, `contracts/{canonical,events}.nim`, `contracts.nim`, `runtime/journal/run_store.nim`, `contracts/stubs.nim`, `project/store.nim`)** :
  - Création de `schemas/nimfactory.event.0.2.json` (`additionalProperties: false`, `"schema": "nimfactory.event/0.2"`, champs requis `schema`, `seq`, `run_id`, `kind`, `ts` UTC ISO-8601, champs optionnels typés et objet `payload`) avec fixtures positive (`event_ok.json`) et négative (`event_bad_unknown.json`).
  - Ajout de `contracts/canonical.nim` (`sha256Hex`, `canonicalJson` RFC 8785) et `contracts/events.nim` (`EventSchema`, `RunEvent`, `utcIsoNow`, `isValidUtcIso8601`, `runEventToJson`, `runEventFromJson`, `runEventFromJsonStrict`, `normalizeRunEvent`) compilant sans dépendance SDK (`contracts.nim` 100 % pur).
  - `SqliteRunStore.appendEvent` et `MemoryRunStore.appendEvent` exécutent la déduplication `message_id` (scopée par `run_id`) et la garde d'époque (`fecStaleSnapshot`) de manière atomique sous `BEGIN IMMEDIATE` (SQLite), injectent `schema`/`seq`/`run_id`/`ts` UTC ISO-8601, et `readEvents(runId, afterSeq, limit)` normalise 100 % des événements retournés via `normalizeRunEvent` (tout en préservant `final_tree` sur `tryMarkDone` pour `recover()`).
  - `project/store.nim` (`commitProjectDoc`, `emitProjectEvent`) émet exclusivement des événements horodatés UTC ISO-8601 conformes à `nimfactory.event/0.2`.
- **`CommandEnvelope` unifié, empreinte canonique et `expected_plan_version` (`schemas/nimfactory.command-envelope.0.2.json`, `contracts/ports.nim`, `project/`, `application/`, `nimfactory_studio.nim`)** :
  - Restriction de `kind` aux 10 commandes mutantes (`create_project`, `ask_plan`, `revise_plan`, `step`, `run`, `pause`, `resume`, `abort`, `reassign_step`, `confirm_response`) + `pause_after_step` (`ValidCommandKinds` et fixture négative `command_envelope_bad_kind.json`).
  - `commandRequestFingerprint` (SHA-256 canonique sur `(kind, project_id, has_expected_plan_version, expected_plan_version, payload)`).
  - `SqliteRunStore.beginCommand` / `finishCommand` et `MemoryRunStore.beginCommand` / `finishCommand` alignés sur `CommandEnvelopeSchema` (`"nimfactory.command-envelope/0.2"`), rejet des réutilisations conflictuelles de `command_id` (`fecValidationFailed`, sans mutation), préservation des métadonnées sur `finishCommand` (et de la clé `nf_transitions` `"project.cmd:" & commandId`), et émission d'événements `command.completed` / `command.rejected`.
  - Implémentation dans `project/{types,store,pipeline}.nim` de `createProject`, `projectPause`, `projectAbort`, `projectReassignStep`, `projectConfirmResponse` (baux atomiques, `0` appel fournisseur) ainsi que des gardes `aborted`/`pauseRequested` et fusions d'état pré-commit sur `projectAsk`, `projectRevise`, `projectStep`, `projectResume`, `projectRun`.
  - Unification de `application/project_command.nim` et `compose.executeCommand` sur les 10+1 commandes, garde pré-dispatch `expected_plan_version` (`fecPlanVersionConflict` / `stale_plan_version`, `0` appel fournisseur, bootstrap v0 toléré pour `create_project` et `ask_plan`), préservation intégrale des champs `step`/`verify`/`apply`/`diff`/baux dans `buildGenericReceipt`, correction en lecture seule de `compose.inspectRun` et `compose.listEvents(storePath, runId, afterSeq, limit)`, et repli `payload` dans `project_view.nim`.
  - Durcissement de `src/nimfactory_studio.nim` (`POST /api/command` via `parseJsonStrict`, normalisation bidirectionnelle `client.nim` / `nimfactory.command-envelope/0.2`, `WorkerArgs` sûr vis-à-vis du GC via `envJson: string`, clôture garantie de `cpActive` en cas d'exception dans `workerThread`).
- **Contrat CLI mince et codes de sortie (`src/nimfactory/cli/cli.nim`, `src/nimfactory_cli.nim`)** :
  - Séparation stricte NDJSON sur `stdout` et diagnostics/aide sur `stderr`.
  - Validation sûre des drapeaux numériques (`parseIntFlag`/`parseBiggestIntFlag` → `ExitInvalid = 2`), validation stricte `JsonParsingError` et `project snapshot` sans création de base, pagination `events --after-seq --limit`, sous-commandes `create`, `pause`, `abort`, `reassign`, `confirm`, `--envelope`, `--envelope-json`, `--execute` (conservant `project resume` sans `--execute` en mode réhydratation seule pour compatibilité).
  - Codes de sortie exacts : `0` (succès), `2` (usage/validation/`command_conflict`/JSON invalide), `3` (bloqué/conflit/`stale_plan_version`/`already_running`/`aborted`/`fecCheckFailed`/`fecLeaseConflict`/`fecPlanVersionConflict`), `4` (infrastructure/`api_unavailable`/saturation `pipe full`/échec interne), `5` (`--checkpoint-after` Wave B M1), et `130` (gestionnaire POSIX `sigaction(SIGINT)` → `_exit(130)` dans `src/nimfactory_cli.nim` pour contourner le bridage Nim `quit(>127)` à `127`).

---

## 2. Empreintes SHA-256 des binaires compilés

Note : `nimble build` compile `build/nimfactory_cli` avec les options par défaut de Nimble, tandis que `scripts/test_wave_b_m1.sh` (via `scripts/m1_resume_recipe.sh`) recompile `build/nimfactory_cli` avec `--nimcache:build/nimcache-cli --threads:on`. Les deux empreintes post-correctif sont consignées ci-dessous :

```text
# Après `nimble build` + `nimble studio` :
2bd0200ebfd71cd31671bfd23ccb85f256228185f5c4ee5342fad8632575583d  build/nimfactory_cli
60acc85834913f2d5d60d20f0a21cf70ce724fbbfd134206a6b4f6e444614e43  build/nimfactory-studio
db90a3b872ed4c2d44953de54189ebc0659727d5242316e2a4adfac5c4d08557  build/studio/client.js

# Après `bash scripts/test_wave_b_m1.sh` (`scripts/m1_resume_recipe.sh` recompile `build/nimfactory_cli`) :
625337dc9e891045ff9fd732e29261dc7d617a829c45e4bae19db0c6a274d742  build/nimfactory_cli
60acc85834913f2d5d60d20f0a21cf70ce724fbbfd134206a6b4f6e444614e43  build/nimfactory-studio
db90a3b872ed4c2d44953de54189ebc0659727d5242316e2a4adfac5c4d08557  build/studio/client.js
```

---

## 3. Commandes de reproduction et résultats observés

Toutes les commandes ont été exécutées après la dernière modification de code, avec `source /home/nimFactory/nimfactory/scripts/env_toolchains.sh` (vérifié le 2026-11-28, code de sortie `0` pour toutes les commandes) :

| Commande | Verdict | Sortie clé observée |
| --- | --- | --- |
| `nimble build` | **OK** (exit 0) | `build/studio/client.js`, `build/nimfactory-studio`, `build/nimfactory_cli` générés |
| `nimble studio` | **OK** (exit 0) | `build/studio/client.js` + `build/nimfactory-studio` compilés |
| `nimble testf0` | **OK** (exit 0) | 8/8 suites F0 (`test_contracts`, `test_message_roundtrip`, `test_message_codec_fidelity`, `test_fixture_consumers`, `test_validation_strict`, `test_a1_r5`, `test_contracts_v02` incl. M2b `RunEvent`/`CommandEnvelope`/`MemoryRunStore`, `test_contracts_purity`) |
| `nimble test` | **OK** (exit 0) | `WAVE_A_TESTS_OK count=17 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` (incl. `test_journal` avec M2a + M2b) |
| `bash scripts/test_wave_b_m1.sh` | **OK** (exit 0) | `WAVE_B_M1_OK count=10 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` |
| `nim c -r --hints:off --warnings:off tests/f16/test_cli.nim` | **OK** (exit 0) | `test_cli: ok` (NDJSON stdout, codes `0/2/3/4/5/130`, `--envelope-json` rejeu, `events --after-seq --limit`) |
| `nim c -r --hints:off --warnings:off tests/service/test_command_envelope_events.nim` | **OK** (exit 0) | `test_command_envelope_events: ok` (10+1 commandes, idempotence, conflit, `expected_plan_version`, `confirm_response`, flux `nimfactory.event/0.2`) |
| `nim c -r --hints:off --warnings:off tests/studio/test_project_command.nim` | **OK** (exit 0) | 1/1 `[OK]` (rejeu idempotent, `command_conflict`, `stale_plan_version`, normalisation Studio) |
| `nim c -r --hints:off --warnings:off tests/studio/test_project_view.nim` | **OK** (exit 0) | 5/5 `[OK]` |
| `nim c -r --hints:off --warnings:off tests/project/test_atomic_step_attribution.nim` | **OK** (exit 0) | `ALL atomic step attribution tests passed` (4/4) |
| `nim c -r --hints:off --warnings:off tests/project/test_project_run_regressions.nim` | **OK** (exit 0) | `ALL project run regression tests passed` (37/37) |
| `nim c -r --hints:off --warnings:off tests/project/test_step_contract.nim` | **OK** (exit 0) | `ALL project step contract offline tests passed` (5/5) |
| `nim c -r --hints:off --warnings:off tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (exit 0) | `WITNESSES_GREEN all T1/T2/T3 blocked` |
| `nim c -r --hints:off --warnings:off tests/project/test_check_runner.nim` | **OK** (exit 0) | `test_check_runner: ok` |
| `nim c -r --hints:off --warnings:off tests/project/test_loan_adapter.nim` | **OK** (exit 0) | 5/5 cas `[OK]` |
| `python3 -m unittest tests.project.test_loan_oracle -v` | **OK** (exit 0) | `Ran 1 test — OK` (`fixtures/loan_notebook/` intact) |
| `nim check --hints:off src/nimfactory/application/compose.nim` | **OK** (exit 0) | Vérification statique sans erreur |
| `nim c --noNimblePath -d:nimagentSrc=/nonexistent --hints:off --out:/dev/null src/nimfactory/contracts.nim` | **OK** (exit 0) | Compilation pure de `contracts/` sans SDK |

---

## 4. Conformité sécurité, dépendances et limites connues

- **Conformité** :
  - `vendor/NimAgentLibrary` (`bf22665ece77d7149dbe61df959a6024bf6b26f3`, `Apache-2.0`) et `vendor/nimgraph` (`436d079f1a172d6732a9be5f2cf93b32d309e608`, `MIT`) non modifiés (`git status --porcelain` vide).
  - `fixtures/loan_notebook/` et `tests/e2e/` intacts ; `.keys` ignoré (`.gitignore`), non suivi et non lu (`0` EUR de dépense fournisseur réelle).
  - Directive « modules en Nim » respectée : 100 % des nouveaux modules, contrats, adaptateurs et tests M2a/M2b sont écrits en pur Nim.
  - `.gitignore` mis à jour pour les binaires compilés `tests/project/test_atomic_step_attribution`, `tests/service/test_command_envelope_events` et `tests/studio/test_studio_command`.
- **Limites connues** :
  1. La désérialisation de `project/pipeline.nim` (suppression du couplage CSV/`loan_notebook`/`inject` résiduel, dont le cas préexistant `neg_list` de `scripts/e2e_project_cli_journey.sh`) et le manifeste multi-fichiers `ChangeSetProposal` relèvent de M3 (`F-09` à `F-12`).
  2. Le routage intégral de `project/pipeline.nim` vers `BrokerPort` + `FileBudgetLedger` et `HostServices.confirm` interactif relèvent de M4 (`F-13` à `F-16`).
  3. Le contrôleur multi-projets/multi-workflows de l'interface Studio (et la migration complète des actions `pause`/`abort`/`reassign`/`confirm` dans `client.nim`) relèvent de M5 (`F-17`).
