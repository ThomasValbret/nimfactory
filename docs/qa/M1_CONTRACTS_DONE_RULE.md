# M1 — Contrats v0.2, règle `done` transactionnelle et requalification Vague A (`contracts_done_rule`)

Date : 2026-11-28  
SHA source de référence (`HEAD`) : `72dbd5ba6943f9b6d2dc82396ef280900904995a` (travail local M1a + M1b)  
Licence dépôt : `Apache-2.0` (`nimfactory.nimble`)  
Appels LLM payants durant M1 : **0** (`0` EUR, suite 100 % hors ligne)

---

## 1. Synthèse des capacités livrées (F-04, F-05, F-06)

### 1.1 M1a (`F-04`) — Contrats normatifs v0.2 et découplage Ports & Adapters
- **Contrats v0.2 (`src/nimfactory/contracts/`)** : `ids.nim` (`CheckId`, `TreeId`, `MissionId`, `StepId`, `AttemptId`, `ReservationId`, `CommandId`, `RoleId`, etc.), `errors.nim` (`fecCheckFailed`, `fecLeaseConflict`, `fecPlanVersionConflict`, `fecOracleBoundaryViolation`, `fecSafetyGateDenied`), `validate.nim` (`acceptSchemaMajor`, `requireNonEmptyString`, `requireIntField`, `requireBoolField`, `requireStringSeqField`, `parseJsonStrict` anti-doublons `\uXXXX`/surrogates et `NaN`/`Inf`/`1e999`), `checks.nim` (`CheckSpec`, `CheckResult`, `Expectation`, `VerdictLedger`, `evaluateDone`), `ports.nim` (`RunStore`, `BrokerPort`, `AgentBuilderPort`, `ExecutorPort`, `EvidencePort`, `CheckRunnerPort`, `CommandEnvelope`), et `stubs.nim` (`MemoryRunStore`).
- **Schémas et fixtures (`schemas/`, `tests/fixtures/contracts/`)** : `nimfactory.{check-spec,check-result,verdict-ledger,command-envelope}.0.2.json` (`additionalProperties: false`).
- **Découplage P2 (`adapters/nimagent/`, `application/compose.nim`)** : suppression de tout import direct vers `NimAgentLibrary`, `nimgraph`, `sqlite_ffi`, `runtime/journal`, `asynchttpserver` ou `application/compose` dans `contracts/`, `artifacts/`, `budget/`, `graph/`, `project/`, `mission/`, `runtime/executor/`, `application/project_view.nim` et `application/project_command.nim`.
- **Directives prioritaires utilisateur** :
  - **Modules en Nim (`2026-11-28T16:09:26Z`)** : 100 % des nouveaux modules, adaptateurs, vérificateurs et tests NimFactory sont écrits en Nim (`0` nouveau script `.py` ou `.sh` créé).
  - **Réutilisation des fournisseurs `nimagent` (`2026-11-28T16:19:58Z`)** : `NimAgentBrokerAdapter` (`src/nimfactory/adapters/nimagent/broker_adapter.nim`) délègue à `newOpenAIProvider`, `newOllamaProvider`, `newAgent` et `runSync` derrière `BrokerPort`.

### 1.2 M1b (`F-05`) — `CheckRunner`, empreinte arbre SHA-256, règle `done` transactionnelle et témoins T1/T2/T3
- **`LocalCheckRunner` (`src/nimfactory/adapters/checks/check_runner.nim`, `src/nimfactory/adapters/checks.nim`)** :
  - `ckCommand` : exécution via `osproc.startProcess` (sans `poEvalCommand`), capture non bloquante et séparée de `stdout` et `stderr` (`posix.poll`), respect de `timeoutMs` (garde `if not exited:` + `try/except OSError` sur `terminate`/`running`/`kill`/`waitForExit` pour éviter tout crash `OSError: No such process` lorsqu'un sous-processus en arrière-plan retient les descripteurs), écriture de l'observation JSON brute dans `ArtifactStore` (`art-sha256-...`).
  - `ckStructural` : vérification stricte (`file_exists:`, `non_empty_file:`, `non_comment_code:`, `code_defines:`, `tree_manifest`), fermeture par défaut (fail-closed) sur règle inconnue ; le lexer Nim (`stripCodeComments` + `stripNimComments`) suit les règles exactes du compilateur Nim (littéraux caractère `'...'`, chaînes brutes `r"..."`/`ident"..."` sans échappement `\` avec doublon `""`, chaînes triples `"""..."""` consommant les séquences `""""`+).
  - `ckOracle` : isolation structurelle P1 sans heuristique sur le code en ligne — interdiction des interpréteurs, shells et wrappers comme `oracle_ref` (`isInterpreterOrWrapperExe` sur chemin brut et canonique), interdiction de `spec.cmd` non vide pour les oracles `art-*` (exécution directe de l'artefact matérialisé), automate déterministe à 4 états `validateAndNormalizeOracleCmd` (`[env (SAFE_KEY=VALUE)*]* -> [AllowlistedNonShellInterpreter]? -> <oraclePath> -> [DataArgs]*`, rejet inconditionnel de tout drapeau `-...` avant `<oraclePath>`, liaison canonique stricte vers `oraclePath`, seuls les arguments de données et la racine exacte `treeDir` autorisés après `<oraclePath>`), exécution dans un répertoire de travail temporaire isolé hors arbre (`oracleWorkDir`, `0700`, consigné dans `working_dir` de l'observation), assainissement de l'environnement hérité (`stripDangerEnv`, filtrage `PATH`/`LD_*`/`PYTHON*`/`NODE_*`/`LUA_*`/`PERL*`/`RUBY*`/`PHP*`/`BASH_ENV`/`ENV`, `PYTHONDONTWRITEBYTECODE=1`, `PYTHONNOUSERSITE=1`, isolation `TMPDIR`/`TEMP`/`TMP`/`HOME`), et exécution par défaut des scripts `.py` via `python3 -E -s`.
  - Évaluation stricte de `Expectation` : `hasAssertions()` obligatoire, aiguilles vides ou uniquement blanches (`needle.strip().len == 0`) interdites sur `stdout_contains`/`stdout_absent`/`stderr_contains`/`stderr_absent`, sortie non vide sans `Expectation` satisfaite refusée, `exitCode == 0` requis par défaut sur `ckCommand`/`ckOracle`.
- **Empreinte arbre SHA-256 (`src/nimfactory/project/tree_id.nim`, `verify.nim`)** :
  - Remplacement de FNV-1a 64-bit par manifeste canonique **SHA-256** (`treeFingerprint`, `treeIdForDir` = `tree-sha256-<64 hex>`, `servedTreeManifest` avec `"alg": "sha256"`, `"tree_id"`, `"file_hashes"`), en conservant `SkipTreeNames` intact pour `tests/e2e/lib/security_checks.*` et `fixtures/loan_notebook/oracle/verify_studio_change.py` gelé (`served_tree_oracle` conservé à titre informatif ; `served_tree` porte le manifeste SHA-256 Nim).
- **Règle `done` transactionnelle unique & parité M1a** :
  - `contracts/checks.nim` : rejet des espaces de bord sur `check_id`, `mission_id`, `tree_ref`, `observation`, `final_tree` et `mandatory_check_ids` (`validateCheckResult` rejette les espaces de bord ou valeurs uniquement blanches sur `tree_ref` et `observation` pour tous les `CheckStatus`, tout en conservant `""` sur les statuts non exécutés) ; rejet indépendant de l'ordre des `check_id` dupliqués sur `final_tree`.
  - `runtime/journal/run_store.nim` : `enforceDoneInTxn` dans `BEGIN IMMEDIATE` partagé par `tryMarkDone`, `commitTransition` (refus `fecCheckFailed` + `ROLLBACK` sur toute tentative `"done"` sans verdict exécuté/réussi sur `final_tree`) et `putRunState`.
  - `contracts/stubs.nim` (`MemoryRunStore`) : parité complète (`validateCheckResult` + upsert `(checkId, treeRef)` dans `recordVerdict`, `missingChecks`/`deferredChecks`/`failedChecks` + événement `run.done` dans `tryMarkDone`, garde `"done"` dans `commitTransition` et `putRunState`, `schema`/`finished_ts` dans `finishCommand`) ; `CheckRunnerPort.readObservation` implémenté sur `LocalCheckRunner`.
  - `application/` : `compose.loadCommandReceipt` n'ouvre plus en écriture sur store absent (`openAppReadonlyStore` après `fileExists`), et 0 avertissement `UnusedImport` dans `application/`.
- **Câblage `verify.nim` + `pipeline.nim` + `compose.nim` & Témoins T1 / T2 / T3** :
  - T1 bloqué : `csvHelpersPresent` (`stripNimComments`) supprime commentaires, littéraux caractère et toutes chaînes Nim (`r"\"`, `""""`, `"""..."""`) avant de vérifier `proc csvQuote` / `proc formatCsv` ; `verifyGenericProgram` exige `non_comment_code` sur le script exécuté.
  - T2 bloqué : `stdoutRuleFromCriterion("run_stdout")` (et `stdout_exact:`/`stdout_contains:` vides) retourne `"missing_expectation"` ; `"contains_nonempty"` supprimé ; `cliCaseFromCriterion` rejette `expected.strip().len == 0` ; `verifyGenericProgram` (et `verifyCsvJourney`/`runLoanOracleAdapter`) exécute `effRunner` même lorsque `gDefaultArtifactStore` est `nil` (lecture via `CheckRunnerPort.readObservation`).
  - T3 bloqué : `pipeline.nim` enregistre les `CheckResult` via `store.recordVerdict` et scelle `"done"` exclusivement via `store.tryMarkDone` ; `SqliteRunStore.commitTransition` bloque tout contournement (`tests/project/test_witnesses_t1_t2_t3.nim` passe **rouge -> vert**, code de sortie `0`, `WITNESSES_GREEN`).
  - `tests/project/test_step_contract.nim` mis à jour sur les évolutions préexistantes de `pipeline.nim` (ligne 109 `"recovery_exhausted"`, ligne 169 `plan_revise_postconditions.json`).

### 1.3 M1b (`F-06`) — Requalification Vague A (F0–F14)
- **Correctifs F14 (`src/nimfactory/budget/{types,file_ledger}.nim`, `src/nimfactory/contracts/stubs.nim`)** : rejet des chaînes vides, espacées ou non entières dans `parseBigIntStr` et `validateNonNegativeAmount` (y compris `cost_microusd: ""` dans `settle`) avec `fecValidationFailed` ; rejet explicite (`fecValidationFailed`) des champs `cost_microusd` / `provider_cost_microusd` présents non nuls de type `JFloat`, `JBool`, etc. y compris sous `accounting_kind == "estimated"` ; garde anti-débordement `int64` sans `OverflowDefect` dans `wouldExceed` (`reserve`), `settle`/`applySpend` (`actual > high(int64) - spent`) et `MemoryBudgetLedger`.
- **Correctifs F0 (`src/nimfactory/contracts/{meta,result,validate,ports}.nim`)** : `rejectNonFiniteNumbers` appliqué directement dans `metaFromJson` / `resultFromJson`, rejet des identifiants blancs ou entourés d'espaces dans `validateMeta` (`message_id`, `run_id`, `activation_id`, `attempt_id`, `correlation_id`, `causation_id`) et dans `commandEnvelopeFromJsonStrict` (`requireTrimmedId` sur `schema`, `command_id`, `kind`, `project_id`).
- **Vecteurs permanents ajoutés en pur Nim** :
  - `tests/project/test_check_runner.nim` (tests unitaires et adversariaux `LocalCheckRunner` : flux séparés sans blocage sur gros volumes, `Expectation` vide / aiguilles vides ou blanches, timeout classique + timeout avec processus enfant en arrière-plan `/bin/sh -c "sleep 5 &"`, `non_comment_code`, `code_defines` y compris pièges `r"\"` et `""""`, `ckOracle` hors arbre + traversée `..` + symlinks + `ArtifactRef` + interdiction `spec.cmd` sur `art-*` et `oracle_ref` interpréteur/wrapper + blocage des 9 vecteurs de contournement `-ce`/`-cx`/`env -S`/`-c...`/`-m...`/espaces/tabulations/obfuscation `pathlib` + blocage `node`/`perl`/`ruby`/`lua`/`php`/`nim`/`timeout`/`env LUA_PATH`/`PYTHONPATH`/`NODE_OPTIONS` sur `art-*` et oracle externe + vérification d'isolation `os.getcwd() != treeDir` et nettoyage env + autorisation `treeDir` en argument de données et parité `env LOAN_*`).
  - `tests/project/test_witnesses_t1_t2_t3.nim` (témoins T1/T2/T3 incluant pièges `r"\"`/`""""` et `cli_case:in.txt::   ` avec et sans `CheckRunner` explicite).
  - `tests/f0/test_contracts_v02.nim` (doublons `check_id` indépendants de l'ordre, espaces de bord sur `validateMeta`, `commandEnvelopeFromJsonStrict` et `validateCheckResult` sur tous les `CheckStatus`, parité `MemoryRunStore`, `NaN`/`Inf` directs).
  - `tests/f1/test_artifacts.nim` (recapture après `appendRead` A1-R2 ; séparation d'identité `indexRevisions`/`chamberRevisions`/`sourceId`).
  - `tests/f3/test_journal.nim` (`epoch` absent/non entier A1-R4 ; `tryMarkDone`, `commitTransition` et `putRunState` gate `done`).
  - `tests/f4/test_graph.nim` (ports requis non alimentés, cycle parasite avec boucle valide, cycle résiduel contournant `loop` A1-R3).
  - `tests/f14/test_budget.nim` (alias lexical `./` avant réservation A1-R1, montants vides/malformés, `cost_microusd: ""` et `JFloat`/`JBool` dans `settle`, plafond `high(int64)` et `settle` sans `OverflowDefect`, parité `MemoryBudgetLedger`).
  - Câblage de `tests/f0/test_message_codec_fidelity.nim` dans `scripts/test_wave_a.sh` (17 programmes) et de `tests/project/{test_check_runner,test_witnesses_t1_t2_t3}.nim` dans `scripts/test_wave_b_m1.sh` (10 étapes).

---

## 2. Empreintes SHA-256 des binaires compilés

Note : `nimble build` compile `build/nimfactory_cli` avec les options par défaut de Nimble (sans `-d:release` sauf indication explicite), tandis que `scripts/test_wave_b_m1.sh` (via `scripts/m1_resume_recipe.sh`) recompile `build/nimfactory_cli` avec `--nimcache:build/nimcache-cli --threads:on` (non-release). Les deux empreintes post-correctif sont consignées ci-dessous :

```text
# Après `nimble build` + `nimble studio` :
032fba8acaed0ffb824730c3578f9a6a5dff69a77e97afcdf22f884462ec4b31  build/nimfactory_cli
b4650d2275a14fd90a25388e1973e4eb507af45b1b8d2438cfb2111d5df6daef  build/nimfactory-studio
db90a3b872ed4c2d44953de54189ebc0659727d5242316e2a4adfac5c4d08557  build/studio/client.js

# Après `bash scripts/test_wave_b_m1.sh` (`scripts/m1_resume_recipe.sh` recompile `build/nimfactory_cli`) :
dfdd8dbf4c95061070c1d2032cb1ece1f8d906de7dce4c780b1bbb98fc43ee7f  build/nimfactory_cli
b4650d2275a14fd90a25388e1973e4eb507af45b1b8d2438cfb2111d5df6daef  build/nimfactory-studio
db90a3b872ed4c2d44953de54189ebc0659727d5242316e2a4adfac5c4d08557  build/studio/client.js
```

---

## 3. Commandes de reproduction et résultats observés

Toutes les commandes sont exécutées après `source /home/nimFactory/nimfactory/scripts/env_toolchains.sh` (vérifié le 2026-11-28T18:41Z, code de sortie `0` pour toutes les commandes) :

| Commande | Verdict | Sortie clé observée |
| --- | --- | --- |
| `nimble build` | **OK** (exit 0) | `build/studio/client.js`, `build/nimfactory-studio`, `build/nimfactory_cli` générés |
| `nimble studio` | **OK** (exit 0) | `build/studio/client.js` + `build/nimfactory-studio` compilés |
| `nimble test` | **OK** (exit 0) | `WAVE_A_TESTS_OK count=17 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` |
| `nimble testf0` | **OK** (exit 0) | 8/8 suites F0 (`test_contracts`, `test_message_roundtrip`, `test_message_codec_fidelity`, `test_fixture_consumers`, `test_validation_strict`, `test_a1_r5`, `test_contracts_v02`, `test_contracts_purity`) |
| `bash scripts/test_wave_b_m1.sh` | **OK** (exit 0) | `WAVE_B_M1_OK count=10 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` |
| `nim c -r --hints:off --warnings:off tests/project/test_check_runner.nim` | **OK** (exit 0) | `test_check_runner: ok` |
| `nim c -r --hints:off --warnings:off tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (exit 0) | `[GREEN T1]`, `[GREEN T2]`, `[GREEN T3]`, `WITNESSES_GREEN all T1/T2/T3 blocked` |
| `nim c -r --hints:off --warnings:off tests/project/test_loan_adapter.nim` | **OK** (exit 0) | 5/5 cas `[OK]` (hash SHA-256 de longueur 64) |
| `python3 -m unittest tests.project.test_loan_oracle -v` | **OK** (exit 0) | `Ran 1 test — OK` (`fixtures/loan_notebook/` intact) |
| `nim c -r --hints:off --warnings:off tests/studio/test_project_view.nim` | **OK** (exit 0) | 5/5 `[OK]` |
| `nim c -r --hints:off --warnings:off tests/studio/test_project_command.nim` | **OK** (exit 0) | 1/1 `[OK]` (inclut non-création DB sur `loadCommandReceipt` absent) |
| `nim c -r --hints:off --warnings:off tests/project/test_project_run_regressions.nim` | **OK** (exit 0) | `ALL project run regression tests passed` (37/37) |
| `nim c -r --hints:off --warnings:off tests/project/test_step_contract.nim` | **OK** (exit 0) | `ALL project step contract offline tests passed` (5/5) |
| `nim check --hints:off src/nimfactory/application/compose.nim` | **OK** (exit 0) | `0` avertissement `UnusedImport` dans `src/nimfactory/application/` |
| `nim c --noNimblePath -d:nimagentSrc=/nonexistent --hints:off --out:/dev/null src/nimfactory/contracts.nim` | **OK** (exit 0) | Compilation pure de `contracts/` sans SDK |

---

## 4. Conformité sécurité, dépendances et limites connues

- **Conformité** : `vendor/NimAgentLibrary` (`bf22665ece77d7149dbe61df959a6024bf6b26f3`, `Apache-2.0`) et `vendor/nimgraph` (`436d079f1a172d6732a9be5f2cf93b32d309e608`, `MIT`) non modifiés (`git status --porcelain` vide) ; `fixtures/loan_notebook/` et `tests/e2e/` intacts ; `.keys` ignoré (`.gitignore`), non suivi et non lu.
- **Limites connues** :
  1. `nimble.paths` reste suivi dans l'index Git car `.git/` est monté en lecture seule dans le bac à sable (`git rm --cached nimble.paths` à exécuter hors bac à sable avant commit).
  2. Le verrouillage multi-processus de `FileBudgetLedger` reste explicitement hors périmètre M1 (`multiProcessLock == false` ; traitement prévu à partir de M4).
  3. L'attribution atomique d'étape par `RunStore.acquire`/`heartbeat`/`release` (`epoch` sans `posix.kill(pid, 0)`) et le flux unifié `CommandEnvelope`/NDJSON relèvent du jalon M2 (`F-07`, `F-08`).
