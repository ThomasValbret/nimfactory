# Livraison Finale M6 — NimFactory autonome, frugal et vérifié (`M6_FINAL_DELIVERY`)

Date : 2026-11-29  
SHA source de référence (`HEAD`) : `72dbd5ba6943f9b6d2dc82396ef280900904995a` (`72dbd5b`, base de départ `72dbd5b`, jalons M0–M6 intégrés et publiés sur `main`)  
Dépendances figées en lecture seule (`SOURCE_REVISION`) :
- `NimAgentLibrary` : `bf22665ece77d7149dbe61df959a6024bf6b26f3` (`Apache-2.0`, `vendor/NimAgentLibrary`, strictement non modifié — `git status --porcelain` vide)
- `nimgraph` : `436d079f1a172d6732a9be5f2cf93b32d309e608` (`MIT`, `vendor/nimgraph`, strictement non modifié — `git status --porcelain` vide)  
Chaîne d'outils : `source scripts/env_toolchains.sh` (Nim `2.4.2`, Nimble, GCC, Python 3, Go, Node.js, SQLite)

---

## 1. Synthèse des capacités livrées (M0–M6)

1. **Contrats v0.2 purs & Ports/Adapters (`M1a`)** :
   - `src/nimfactory/contracts.nim` et `src/nimfactory/contracts/*.nim` compilent en pur `std/*` sans `NimAgentLibrary`, `nimgraph`, SQLite ni HTTP.
   - Découplage P2 strict : les domaines métier (`application/`, `project/`, `mission/`, `context/`, `budget/`, `artifacts/`, `graph/`, `runtime/executor/`) n'importent que `contracts/`, avec adaptateurs concentrés sous `adapters/{nimagent,nimgraph,checks}` et assemblage dans `application/compose.nim`.
2. **Preuve avant verdict, `CheckRunner` & Témoins T1/T2/T3 (`M1b`)** :
   - `LocalCheckRunner` (`ckCommand`, `ckStructural`, `ckOracle`) exécute les contrôles sur l'arbre candidat, sépare stdout/stderr sans blocage, applique `Expectation` strictement et isole les oracles hors arbre (` art-*`).
   - Empreinte arbre canonique SHA-256 (`project/tree_id.nim`) et règle transactionnelle `done` (`run_store.nim` `enforceDoneInTxn`, `tryMarkDone`) avec parité `MemoryRunStore`.
   - Diff non-commentaire obligatoire agnostique du langage (`hasNonCommentDiff` + `enforceNonCommentDiff` dans `project/{verify,pipeline}.nim`). Les trois témoins défectueux T1 (commentaires/chaînes seuls), T2 (HTTP 200 / stdout non vide sans expectation) et T3 (`done` sans arbre ni contrôles) restent bloqués (`WITNESSES_GREEN`).
3. **Attribution atomique par bail/époque & CLI/Événements v0.2 (`M2`)** :
   - Suppression totale de `kill(pid, 0)` au profit de baux SQLite à TTL et époque monotone (`nf_leases`, `busy_timeout=15000 ms`, boucles de réessai SQLite sur contention) et d'événements `nimfactory.event/0.2` dédupliqués par `(run_id, message_id)`.
   - Unification de `CommandEnvelope` (`commandRequestFingerprint` SHA-256 JCS, `expected_plan_version`, `command_conflict`, idempotence multi-surface CLI/Studio) et codes de sortie CLI `0 / 2 / 3 / 4 / 5 / 130` avec NDJSON strict sur `stdout`.
4. **Moteur multi-langages généralisé & support Gemini live (`M3`, `M6`)** :
   - Routage modèle unique via `BrokerPort` (`NimAgentBrokerAdapter`) prenant en charge Gemini (`AIza...`, `AQ.`, `generativelanguage.googleapis.com/v1beta` par défaut ou `GEMINI_BASE_URL` explicite, retry borné 429), OpenAI, Anthropic, Ollama, LM Studio et llama.cpp.
   - Comptabilité entière en micro-USD (`cost_microusd`, `accounting_kind`, tarification `gemini-3.8-flash` / `gemini-3-flash` / `gemini-2.5-*` / `2.0` / `1.5`, somme `_total` par rôle avec persistance sticky de `unknown`).
5. **Contexte frugal mesuré & Sûreté agent (`M4`)** :
   - `SeedAssembler` (`src/nimfactory/context/assembler.nim`) avec refus strict `fecBudgetExhausted` sur dépassement de budget requis (zéro troncature silencieuse) et `PreparationCache` (`cache.nim`) invalidé sur hash SHA-256 du read-set et dépendances négatives, câblés dans `project/plan_context.nim`.
   - `NimagentAgentBuilder` (`adapters/nimagent/agent_builder.nim`) encapsulant `NimAgentLibrary` via `BrokerLlmProvider`, cycle `BudgetLedger` (`reserve`/`settle`/`releaseBeforeSend`/`markUnknown`), confirmation `HostServices.confirm` fail-closed et idempotente, et **zéro** appel direct `.callTool(` dans `src/`.
6. **Studio IDE multi-workflows & Projection pure (`M5`)** :
   - Serveur `nimfactory-studio` multi-projets (`/api/projects`, `?project_id=`, exécutions concurrentes thread-safe, `ResumeCommand` à `execute=true`, isolation par projet des worktrees/artefacts, `/api/source` sécurisé contre traversal).
   - Client SPA compilé Nim → JS (`src/nimfactory/studio/client.nim`, `shell.html`, `studio.css`) 100 % pure projection sans aucune logique de verdict côté navigateur.
7. **Suite E2E opaque-box à 4 niveaux en pur Nim stdlib (`E2E`, `M6`)** :
   - `100` cas couverts sur 7 domaines fonctionnels et 4 niveaux (Tier 1 : `39`, Tier 2 : `41`, Tier 3 : `12`, Tier 4 : `8`), `MockLlmServer` local, garde-fou budget `flock` en micro-USD (`<= 10.00 EUR`), et isolation stricte des registres entre cas hors ligne et API réelle (`run_e2e.nim`).

---

## 2. Empreintes SHA-256 des artefacts compilés

```text
0e2a6a588233587fd7c5baec07cbfd1496c172ebf05fac542d79f654a52ae0c7  build/nimfactory_cli
bbcd38db6b2fec1da05c1a9386c1937847868d3975d7752ed0bf6e99245a169e  build/nimfactory-studio
287af293d259b2a73f9ea05d4c90400d34ac47667355fa8f7fc3c0eaf56697db  build/studio/client.js
68771998d495416efe7b468ed756b71421338fe3385101f8bfd5ca3c30d70d01  build/run_e2e
```

---

## 3. Commandes de reproduction et résultats vérifiés

### 3.1 Compilation et suites unitaires / contrat / régression (hors ligne)

| Vérification / Commande | Statut | Sortie clé observée |
| :--- | :---: | :--- |
| `source scripts/env_toolchains.sh && nim check --noNimblePath -d:nimagentSrc=/nonexistent --path:src src/nimfactory/contracts.nim` | **OK** (`0`) | `73982 lines [SuccessX]` (contrats purs sans SDK) |
| `source scripts/env_toolchains.sh && nimble studio && nimble build -y` | **OK** (`0`) | Compilation de `client.js`, `build/nimfactory-studio` et `build/nimfactory_cli` |
| `source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 nimble testf0` | **OK** (`0`) | 8/8 suites F0 (`test_contracts`, `test_message_roundtrip`, `test_message_codec_fidelity`, `test_fixture_consumers`, `test_validation_strict`, `test_a1_r5`, `test_contracts_v02`, `test_contracts_purity`) |
| `source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 nimble test` | **OK** (`0`) | `WAVE_A_TESTS_OK count=17 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` (incl. `a1_independent_probe` 10/10, `a1_frozen_previous_probe` 10/10, `a1r_boundary_probe` 5/5) |
| `source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 bash scripts/test_wave_b_m1.sh` | **OK** (`0`) | `WAVE_B_M1_OK count=10 sdk=bf22665ece77d7149dbe61df959a6024bf6b26f3 pin_verified=yes` |
| `tests/f0/test_contracts_purity.nim` | **OK** (`0`) | `test_contracts_purity: ok` |
| `tests/service/test_broker_gemini_pricing.nim` | **OK** (`0`) | `test_broker_gemini_pricing: ok` (6 fournisseurs, masquage `AIza`/`AQ.`/`sk-`, tarification `gemini-3.8-flash`/`gemini-3-flash`/`2.5-*`) |
| `tests/service/test_command_envelope_events.nim` | **OK** (`0`) | `test_command_envelope_events: ok` |
| `tests/service/test_agent_builder_safety.nim` | **OK** (`0`) | `static_zero_direct_callTool: ok`, `confirm_nil_fail_closed: ok`, `confirm_deny_allow_idempotent: ok`, `budget_ledger_lifecycle: ok` |
| `tests/context/test_frugal_context_bench.nim` | **OK** (`0`) | `seed_assembler_contract: ok`, `cache_read_set_and_negative_deps: ok`, `frugal_benchmark: ok` |
| `tests/f16/test_cli.nim` | **OK** (`0`) | `test_cli: ok` |
| `tests/studio/test_project_view.nim` | **OK** (`0`) | 5/5 `[OK]` (`Studio project observation`) |
| `tests/studio/test_project_command.nim` | **OK** (`0`) | 1/1 `[OK]` (`Studio revise command receipts`) |
| `tests/studio/test_studio_command.nim` | **OK** (`0`) | 16 exécutions concurrentes sans crash + boucle HTTP multi-projets + `abort`, `test_studio_command: ok` |
| `tests/f5/test_nimgraph_executor_adapter.nim` | **OK** (`0`) | `test_nimgraph_executor_adapter: ok` |
| `tests/project/test_witnesses_t1_t2_t3.nim` | **OK** (`0`) | `WITNESSES_GREEN all T1/T2/T3 blocked` |
| `tests/project/test_project_run_regressions.nim` | **OK** (`0`) | `ALL project run regression tests passed` |

### 3.2 Banc de mesure frugalité (`test_frugal_context_bench.nim`)

| Corpus multi-langages | Fichiers naïfs | Jetons naïfs | Jetons frugaux (`Seed`) | Fragments inclus / omis | Économie mesurée |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `demo_tasks_cli` (Nim) | 6 | 1524 | 489 | 4 / 0 | **67.9 %** |
| `loan_notebook` (Python) | 7 | 2500 | 1358 | 4 / 0 | **45.7 %** |
| `industrial_suite` (Multi-langages) | 6 | 1033 | 424 | 3 / 0 | **59.0 %** |
| `oversized_context_py` (Python) | 4 | 662 | 371 | 4 / 0 | **44.0 %** |
| **Total agrégé** | **23** | **5719** | **2642** | — | **53.8 %** |

### 3.3 Suite E2E à 4 niveaux — Hors ligne (`run_id=e2e_49b606ed84`, `2026-11-29T09:25:00Z`)

- **Auto-test du harnais (`build/run_e2e --self-test --json`)** : Exit `0`, `{"ok": true, "returncode": 0}`, **46/46 `[OK]`** (suites `1`–`41` + `4b`, `10b`, `14b`, `19b`, `28b`).
- **Balayage complet 4 niveaux (`build/run_e2e --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary.json`)** :
  - Exit **`0`**, `ok = true`
  - `coverage.passed = true`, `total_by_tier = {"1": 39, "2": 41, "3": 12, "4": 8}` (`total = 100`, `violations = []`)
  - `counts_by_status = {"PASS": 97, "SKIP_BROWSER_MISSING": 1, "SKIP_REAL_API_DISABLED": 2}` (**`0 FAIL`**, **`0 ERROR`**)
  - `telemetry_totals` : `wall_clock_ms = 238345`, `prompt_tokens = 12200`, `completion_tokens = 6222`, `cached_tokens = 20`, `reasoning_tokens = 5`, `total_tokens = 18422`, `cost_micro_usd = "5888"`, `accounting_kind = "unknown"` (inclut les vecteurs de test vérifiant le repli `"unknown"`).

### 3.4 Suite E2E API réelle — Gemini `gemini-3.8-flash` (`run_id=e2e_5d6f242578`, `2026-11-29T08:54:45Z`)

Commande :
```bash
NIMFACTORY_E2E_REAL_API=1 NIMFACTORY_PROVIDER=gemini NIMFACTORY_MODEL=gemini-3.8-flash build/run_e2e --mode real_api --real-api --strict-binaries --json --json-out build/e2e_real_api_summary.json
```

- Exit **`0`**, `ok = true`, `counts_by_status = {"PASS": 2}` (`0 FAIL`, `0 ERROR`) :
  - `E2E-T4-FA1-007` : **`PASS`** (`14` assertions), builds autonomes Python et Nim exécutés et vérifiés de manière indépendante (`prompt_tokens = 14947`, `completion_tokens = 2786`, `total_tokens = 17733`, `cost_micro_usd = "21660"`, `accounting_kind = "estimated"`, `wall_clock_ms = 84106`).
  - `E2E-T4-FA4-008` : **`PASS`** (`16` assertions), pilotage Studio (`ask_plan`, rejeu idempotent `new_api_calls == 0`, `pause_after_step`, `revise_plan`, `resume`, `usage_by_role._total`) (`prompt_tokens = 7520`, `completion_tokens = 1162`, `total_tokens = 8682`, `cost_micro_usd = "9998"`, `accounting_kind = "estimated"`, `wall_clock_ms = 26583`).
- `telemetry_totals` : `wall_clock_ms = 110689`, `prompt_tokens = 22467`, `completion_tokens = 3948`, `total_tokens = 26415`, `cost_micro_usd = "31658"`, `accounting_kind = "estimated"`.

---

## 4. Décompte exact du registre budget API réelle (`tests/e2e/.e2e_budget_ledger.json`)

- `schema` : `nimfactory.e2e-budget-ledger/0.1` (`max_eur = "10.00"`, `usd_to_eur = "0.95"`)
- `spent_micro_usd` : **`"31658"`** (~`0.03 EUR` réglés pour `res_2502853866e5` + `res_8722b93dee1a` lors de `e2e_5d6f242578`)
- `unknown_micro_usd` : **`"4000000"`** (`3.80 EUR` conservés de façon immuable suite à la tentative initiale `e2e_3d11d70bf0` antérieure à l'ajout de `gemini-3.8-flash` / routage `AQ.` → `v1beta`, conformément à l'invariant 5 « `unknown` reste `unknown` »)
- `reserved_micro_usd` : `"0"`
- **Cumul engagé (`spent + unknown`)** : `4031658` micro-USD (~**`3.83 EUR`** <= `10.00 EUR`) ; **aucune fuite de secret**.

---

## 5. Conformité sécurité, architecture et code libre

- **Isolation des clés** : `.keys` est présent dans `.gitignore` (ligne 49), absent de l'index Git (`git ls-files .keys` vide), chargé uniquement en mémoire et jamais journalisé ni passé en argument CLI.
- **Portée Nim & code libre** :
  - Tout le cœur NimFactory est écrit en Nim (`src/nimfactory/**`) et `tests/e2e/{run_e2e.nim,lib,self_tests,suites}` ne contient aucun import interdit (`NO_FORBIDDEN_IMPORTS`) et zéro script `.py`/`.sh`/`.js` hors `fixtures/tier3_4/{oracles,workspaces}/` (`9` fichiers cibles/oracles Python).
  - `vendor/NimAgentLibrary` (`Apache-2.0`) et `vendor/nimgraph` (`MIT`) sont strictement intacts.
  - Zéro appel direct `.callTool(` dans `src/` hors boucle NimAgent (`NimagentAgentBuilder`).

---

## 6. Limites connues

1. **Navigateur headless absent (`E2E-T1-FA3-006`)** : aucun binaire `playwright`, `chromium`, `google-chrome` ou `firefox` n'est installé sur l'hôte, ce qui produit `SKIP_BROWSER_MISSING` (non bloquant pour le code de sortie `0`).
2. **Modèle Gemini par défaut** : `DefaultGeminiModel` reste `"gemini-2.5-flash"` dans `mission/provider.nim`, `adapters/nimagent/broker_adapter.nim` et `tests/e2e/run_e2e.nim` pour préserver la compatibilité des tests unitaires existants ; la clé `.keys` fournie sur cet hôte nécessitant `models/gemini-3.8-flash`, l'appel live Gemini utilise `NIMFACTORY_MODEL=gemini-3.8-flash` sur `https://generativelanguage.googleapis.com/v1beta`.
3. **Sous-test amont SDK dans `test_message_codec_fidelity`** : conserve la mention informative `skip: linked nimagent lacks protocol/parts/counterPresence` tout en passant avec `ok` dans `nimble testf0` et `nimble test`.
4. **Rapports et registre local ignorés** : les rapports JSON générés (`build/e2e_offline_summary.json`, `build/e2e_real_api_summary.json`), `nimble.paths` et le registre local de budget (`tests/e2e/.e2e_budget_ledger.json`) restent volontairement ignorés via `.gitignore`.
