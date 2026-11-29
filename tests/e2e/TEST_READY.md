# E2E Test Suite Ready (`M6_FINAL_DELIVERY`)

The opaque-box, pure-Nim 4-tier End-to-End (E2E) test suite for **NimFactory** (`tests/e2e/`) is complete, coverage-verified (`100` cases across Tiers 1–4), and green across both the offline sweep and real-API Gemini verification.

## Test Runner & Commands

- **Harness Self-Tests (Pure-Nim `std/unittest`, Zero Product Binaries Required)**:
  ```bash
  source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 nim c -r --threads:on --nimcache:/tmp/nf_e2e_m3_test -o:/tmp/nf_e2e_m3_test_bin tests/e2e/self_tests/test_harness.nim
  source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 build/run_e2e --self-test --json
  ```
- **Canonical Full 4-Tier Suite + Coverage Gate (Offline Default, Strict Binaries)**:
  ```bash
  source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 nim c -r --threads:on --nimcache:/tmp/nf_e2e_run_cache -o:build/run_e2e tests/e2e/run_e2e.nim --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary.json
  ```
- **JSON Report & Non-Strict Default**:
  ```bash
  # Write deterministic sorted-key JSON report while printing SuiteSummary JSON on stdout
  source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 build/run_e2e --verify-coverage --json --json-out build/e2e_offline_summary.json
  ```
  *(Without `--strict-binaries`, missing `nimfactory_cli` or `nimfactory-studio` binaries report `SKIP_BINARY_MISSING`; with `--strict-binaries`, missing binaries fail with exit `3`.)*
- **Real-API Execution (Double-Locked, Gemini `.keys`, `<= 10.00 EUR` Cap)**:
  Real-API tests (`E2E-T4-FA1-007`, `E2E-T4-FA4-008`) are **never** executed in default offline runs (`SKIP_REAL_API_DISABLED`). Enabling them requires **both** `NIMFACTORY_E2E_REAL_API=1` in the environment and `--real-api` on the command line, plus a valid key in `GEMINI_API_KEY`, `OPENAI_API_KEY`, or `.keys`, guarded by the `flock`-locked integer micro-USD `BudgetGuard` (`<= 10.00 EUR` cumulative spend):
  ```bash
  source scripts/env_toolchains.sh && NIMFACTORY_E2E_REAL_API=1 NIMFACTORY_PROVIDER=gemini NIMFACTORY_MODEL=gemini-3.8-flash build/run_e2e --mode real_api --real-api --strict-binaries --json --json-out build/e2e_real_api_summary.json
  ```
- **Runner Exit Codes (`run_e2e.nim`)**:
  - `0`: All runnable tests passed and `--verify-coverage` / `--self-test` succeeded (in default offline runs, `real_api` cases are skipped as `SKIP_REAL_API_DISABLED` and missing browser tests as `SKIP_BROWSER_MISSING` without failing the run).
  - `1`: One or more executed tests reported `FAIL` or `ERROR` (or `--self-test` failed).
  - `2`: Invalid CLI arguments, invalid case schema, `--verify-coverage` threshold violation, or `--real-api` / `--mode real_api` invoked without both `NIMFACTORY_E2E_REAL_API=1` and `--real-api` (or missing API key).
  - `3`: Real-API `<= 10.00 EUR` budget cap exceeded, or missing binary under `--strict-binaries`.

## Authoritative `PROJECT.md §3` CLI Exit Codes (Tested Product Contract)

| Exit Code | Meaning | Typical Outcomes / Reasons |
|---|---|---|
| `0` | Success | `ok=true` |
| `2` | Validation / Missing | Invalid args, schema error, `not_found`, unknown `run_id` (`fecMissingRequiredInput`), `command_conflict` |
| `3` | Domain Blocked | `blocked`, `stale_plan_version`, `already_running`, `lease_conflict`, `aborted` |
| `4` | Infra / Execution Failure | `api_unavailable`, `failed` |
| `5` | Checkpoint | `paused` / `paused_after_step` (when applicable) |
| `130` | Interrupted | `SIGINT` |

## R3 Gemini `.keys`, Offline Isolation & `<= 10.00 EUR` Budget Guard

- **Zero Spend in Offline Runs**: `0.00 EUR` spent in default offline runs (`real_api` double-lock kept closed). `.keys` is listed in `.gitignore` (`line 49`), untracked by Git (`git ls-files .keys` empty), and never logged, printed, or passed on CLI args.
- **Offline Isolation (`NIMFACTORY_DISABLE_KEYS_FILE="1"`) & Ledger Isolation (`run_e2e.nim`)**: Both `cli_driver.nim` (`runCli`) and `studio_driver.nim` (`StudioSession.start`) default `NIMFACTORY_DISABLE_KEYS_FILE="1"` when absent from environment and caller overrides; `run_e2e.nim` sets `NIMFACTORY_DISABLE_KEYS_FILE="1"` for offline runs and isolates offline `nim_case` `ctx.ledgerPath` into each test's fresh `workdir` while enforcing shared real-API ledger immutability.
- **Redaction & Pricing (`lib/budget_guard.nim`, `src/nimfactory/contracts/pricing.nim`)**: `redactSecrets()` strips registered secrets plus `sk-...`, `AIza...`, `AQ.`, and structured tokens via the unified recursive lexical scanner `redactStructuredTokens` (`MaxRedactDepth = 64`, 3-pass idempotent `r3 == r2 == r1`). `ModelPricingTable` and `pricing.nim` enforce ceiling micro-USD rates for Gemini (`gemini-3.8-flash`, `gemini-3-flash`, `gemini-2.5-flash-lite`, `gemini-2.5-flash`, `gemini-2.5-pro`, `gemini-2.0-flash*`, `gemini-1.5-*`), OpenAI, Anthropic, and local providers under `MaxRealApiEurCents = 1000` (`10.00 EUR`).

## Verified Coverage Summary (`tests/e2e/suites/tier1..4`)

| Tier | Methodology | Minimum Required | Cases Present | Status |
|---|---|---:|---:|---|
| Tier 1 | Category-Partition (happy-path functional coverage) | `>= 35` (`>= 5`/FA) | `39` | `PASS` |
| Tier 2 | Boundary Value Analysis (BVA, negative, fault, concurrency, edge) | `>= 35` (`>= 5`/FA) | `41` | `PASS` |
| Tier 3 | Pairwise Combinatorial (cross-feature interactions) | `>= 7` | `12` | `PASS` |
| Tier 4 | Real-World Workload Scenarios (end-to-end apps & workflows) | `>= 5` | `8` | `PASS` |
| **Total** | **Complete 4-Tier Suite** | **`>= 82`** | **`100`** | **`PASS`** |

Execution modes across all `100` cases: `offline: 30`, `requires_binary: 49`, `requires_studio: 19`, `real_api: 2`.

## Feature Checklist (`E2E-FA1`..`E2E-FA7`)

Counts below reflect each case's primary `feature_area` across Tiers 1–4 (summing to `100`). For Tier 3 pairwise tests (`E2E_T3_FAx_FAy_*`), total pairwise involvement is shown in parentheses as `(P pairwise: X primary + Y secondary)`.

| Feature Area | Name | Mapped Features / Reqs | Tier 1 | Tier 2 | Tier 3 (Primary / Pairwise) | Tier 4 | Total (Primary) |
|---|---|---|---:|---:|---|---:|---:|
| `E2E-FA1` | Autonomous Multi-Language Prompt-to-App Builder | `#1`, `#2`, `#4`–`#8`, `#14`, `#15`, `R1`–`R4` | `6` | `6` | `3` (`3` pairwise: `3` primary, `0` secondary) | `3` (incl. 1 `real_api`) | `18` |
| `E2E-FA2` | Opaque-Box CLI & Atomic Run/Command Contracts | `#1`–`#5`, `#7`, `#14`, `#15`, `R1`, `R3` | `6` | `6` | `2` (`3` pairwise: `2` primary, `1` secondary) | `1` | `15` |
| `E2E-FA3` | Studio Multi-Workflow Agentic IDE & SPA Controller | `#10`, `#12`–`#15`, `R1`, `R4` | `6` | `6` | `4` (`4` pairwise: `4` primary, `0` secondary) | `1` | `17` |
| `E2E-FA4` | Industrial Multi-Workflow Coordination & Isolation | `#3`, `#7`–`#9`, `#12`–`#15`, `R1`, `R3`, `R4` | `6` | `6` | `1` (`3` pairwise: `1` primary, `2` secondary) | `2` (incl. 1 `real_api`) | `15` |
| `E2E-FA5` | Single `BrokerPort`, Frugal Context & Agent Safety Gate | `#1`, `#2`, `#6`, `#9`–`#11`, `#14`, `#15`, `R1`–`R4` | `5` | `6` | `1` (`4` pairwise: `1` primary, `3` secondary) | `0` | `12` |
| `E2E-FA6` | Reproducible Token, Time & Micro-USD Telemetry | `#2`, `#9`, `#12`, `#14`, `#15`, `R2`–`R4` | `5` | `6` | `1` (`4` pairwise: `1` primary, `3` secondary) | `0` | `12` |
| `E2E-FA7` | Security, Key Isolation, Read-Only SDKs & OSS Compliance | `#2`, `#5`, `#14`, `#15`, `R3`, `R4` | `5` | `5` | `0` (`3` pairwise: `0` primary, `3` secondary) | `1` | `11` |
| **Total** | **All 7 Feature Areas** | **`#1`–`#15`, `R1`–`R4`** | **`39`** | **`41`** | **`12` (`24` pairwise slots)** | **`8` (`6` offline/bin, `2` `real_api`)** | **`100`** |

## Verified Results (`M6_FINAL_DELIVERY`, `repo_head=72dbd5ba6943f9b6d2dc82396ef280900904995a`)

All checks ran under `source scripts/env_toolchains.sh` (Nim `2.4.2`) against compiled product binaries (`nimble studio && nimble build -y`) with temporary `/tmp/nf_*` directories cleaned up post-run:

1. **Harness Self-Test (`build/run_e2e --self-test --json`)**:
   - Exit `0`, `{"ok":true,"returncode":0,"schema":"nimfactory.e2e-selftest/0.1"}`, **`46/46 [OK]`** across 10 suites (`1`–`41` + `4b`, `10b`, `14b`, `19b`, `28b`), including test `40` (nested JSON redaction fuzzing) and test `41` (offline `nim_case` ledger isolation + shared-ledger mutation detection).

2. **Full 4-Tier Offline Coverage & E2E Sweep (`run_e2e --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary.json`, `run_id=e2e_49b606ed84`, `2026-11-29T09:25:00Z`)**:
   - Exit **`0`**, `ok = true`, **`coverage.passed = true`**, `total_by_tier = {"1": 39, "2": 41, "3": 12, "4": 8}` (`total = 100`, `violations = []`).
   - **`counts_by_status`**: `{"PASS": 97, "SKIP_BROWSER_MISSING": 1, "SKIP_REAL_API_DISABLED": 2}` (**`0 FAIL`**, **`0 ERROR`**).
   - **`telemetry_totals`**: `wall_clock_ms = 238345`, `prompt_tokens = 12200`, `completion_tokens = 6222`, `cached_tokens = 20`, `reasoning_tokens = 5`, `total_tokens = 18422`, `cost_micro_usd = "5888"`, `accounting_kind = "unknown"`.
   - Note: `E2E-T1-FA3-006` reports `SKIP_BROWSER_MISSING` because no headless browser (`playwright`/`chromium`/`firefox`) is installed on the host.

3. **Real-API E2E Verification (`run_e2e --mode real_api --real-api --strict-binaries --json --json-out build/e2e_real_api_summary.json`, `NIMFACTORY_PROVIDER=gemini NIMFACTORY_MODEL=gemini-3.8-flash`, `run_id=e2e_5d6f242578`, `2026-11-29T08:54:45Z`)**:
   - Exit **`0`**, `ok = true`, **`counts_by_status`**: `{"PASS": 2}` (**`0 FAIL`**, **`0 ERROR`**):
     - `E2E-T4-FA1-007`: **`PASS`** (`14` assertions; Python + Nim CLI apps compiled/executed; `total_tokens = 17733`, `cost_micro_usd = "21660"`, `accounting_kind = "estimated"`).
     - `E2E-T4-FA4-008`: **`PASS`** (`16` assertions; Studio `ask_plan`, replay `new_api_calls == 0`, `pause_after_step`, `revise_plan`, `resume`, `usage_by_role._total`; `total_tokens = 8682`, `cost_micro_usd = "9998"`, `accounting_kind = "estimated"`).
   - **`telemetry_totals`**: `wall_clock_ms = 110689`, `prompt_tokens = 22467`, `completion_tokens = 3948`, `total_tokens = 26415`, `cost_micro_usd = "31658"`, `accounting_kind = "estimated"`.
   - **Budget Ledger (`tests/e2e/.e2e_budget_ledger.json`)**: `spent_micro_usd = "31658"`, `unknown_micro_usd = "4000000"` (retained from the initial `e2e_3d11d70bf0` trial before `AQ.`/`gemini-3.8-flash` support), `reserved_micro_usd = "0"` (~`3.83 EUR` cumulative <= `10.00 EUR` cap; `0` secret leaks).

4. **Hygiene, Pure-Nim & Binary SHA-256 Digests**:
   - **Pure-Nim & Stdlib Audit**: `9` `.py` files only inside `tests/e2e/fixtures/tier3_4/{oracles,workspaces}/`, `0` `.py`/`.sh`/`.js`/`__pycache__` in `{run_e2e.nim,lib,self_tests,suites}`, `NO_FORBIDDEN_IMPORTS`.
   - **Git & Vendor Cleanliness**: `.keys` in `.gitignore` (`line 49`, `git ls-files .keys` empty); `vendor/NimAgentLibrary` (`bf22665ece77d7149dbe61df959a6024bf6b26f3`) and `vendor/nimgraph` (`436d079f1a172d6732a9be5f2cf93b32d309e608`) strictly unmodified (`VENDORS_CLEAN_OK`).
   - **Verified SHA-256 Digests**:
     - `build/nimfactory_cli`: `0e2a6a588233587fd7c5baec07cbfd1496c172ebf05fac542d79f654a52ae0c7`
     - `build/nimfactory-studio`: `bbcd38db6b2fec1da05c1a9386c1937847868d3975d7752ed0bf6e99245a169e`
     - `build/studio/client.js`: `287af293d259b2a73f9ea05d4c90400d34ac47667355fa8f7fc3c0eaf56697db`
     - `build/run_e2e`: `68771998d495416efe7b468ed756b71421338fe3385101f8bfd5ca3c30d70d01`
