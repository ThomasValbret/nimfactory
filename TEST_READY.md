# E2E Test Suite Ready (`M6_FINAL_DELIVERY`)

The opaque-box, pure-Nim 4-tier End-to-End (E2E) test suite for **NimFactory** (`tests/e2e/`) is complete, coverage-verified (`100` cases across Tiers 1–4), and green across both the offline sweep and real-API Gemini verification.

*(Synchronized with [`tests/e2e/TEST_READY.md`](tests/e2e/TEST_READY.md); full French delivery receipt at [`docs/deliveries/M6_FINAL_DELIVERY.md`](docs/deliveries/M6_FINAL_DELIVERY.md).)*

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
  source scripts/env_toolchains.sh && env -u NIMFACTORY_E2E_REAL_API NIMFACTORY_DISABLE_KEYS_FILE=1 build/run_e2e --verify-coverage --json --json-out build/e2e_offline_summary.json
  ```
  *(Without `--strict-binaries`, missing `nimfactory_cli` or `nimfactory-studio` binaries report `SKIP_BINARY_MISSING`; with `--strict-binaries`, missing binaries fail with exit `3`.)*
- **Real-API Execution (Double-Locked, Gemini `.keys`, `<= 10.00 EUR` Cap)**:
  Real-API tests (`E2E-T4-FA1-007`, `E2E-T4-FA4-008`) are **never** executed in default offline runs (`SKIP_REAL_API_DISABLED`). Enabling them requires **both** `NIMFACTORY_E2E_REAL_API=1` in the environment and `--real-api` on the command line, plus a valid key in `GEMINI_API_KEY`, `OPENAI_API_KEY`, or `.keys`, guarded by the `flock`-locked integer micro-USD `BudgetGuard` (`<= 10.00 EUR` cumulative spend):
  ```bash
  source scripts/env_toolchains.sh && NIMFACTORY_E2E_REAL_API=1 NIMFACTORY_PROVIDER=gemini NIMFACTORY_MODEL=gemini-3.8-flash build/run_e2e --mode real_api --real-api --strict-binaries --json --json-out build/e2e_real_api_summary.json
  ```
- **Expected Exit Codes (`run_e2e.nim`)**:
  - `0`: All runnable tests passed and `--verify-coverage` / `--self-test` succeeded (in default offline runs, `real_api` cases are skipped as `SKIP_REAL_API_DISABLED` and missing browser tests as `SKIP_BROWSER_MISSING` without failing the run).
  - `1`: One or more executed tests reported `FAIL` or `ERROR` (or `--self-test` failed).
  - `2`: Invalid CLI arguments, invalid case schema, `--verify-coverage` threshold violation, or `--real-api` / `--mode real_api` invoked without both `NIMFACTORY_E2E_REAL_API=1` and `--real-api` (or missing API key).
  - `3`: Real-API `<= 10.00 EUR` budget cap exceeded, or missing binary under `--strict-binaries`.

## Verified Coverage Summary (`tests/e2e/suites/tier1..4`)

| Tier | Methodology | Minimum Required | Cases Present | Status |
|---|---|---:|---:|---|
| Tier 1 | Category-Partition (happy-path functional coverage) | `>= 35` (`>= 5`/FA) | `39` | `PASS` |
| Tier 2 | Boundary Value Analysis (BVA, negative, fault, concurrency, edge) | `>= 35` (`>= 5`/FA) | `41` | `PASS` |
| Tier 3 | Pairwise Combinatorial (cross-feature interactions) | `>= 7` | `12` | `PASS` |
| Tier 4 | Real-World Workload Scenarios (end-to-end apps & workflows) | `>= 5` | `8` | `PASS` |
| **Total** | **Complete 4-Tier Suite** | **`>= 82`** | **`100`** | **`PASS`** |

Execution modes across all `100` cases: `offline: 30`, `requires_binary: 49`, `requires_studio: 19`, `real_api: 2`.

## Verified Results (`M6_FINAL_DELIVERY`, `repo_head=72dbd5ba6943f9b6d2dc82396ef280900904995a`)

- **Harness Self-Test (`build/run_e2e --self-test --json`)**: Exit `0`, **`46/46 [OK]`** (`1`–`41` + `4b`, `10b`, `14b`, `19b`, `28b`).
- **Full 4-Tier Offline Sweep (`build/run_e2e --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary.json`, `run_id=e2e_49b606ed84`)**:
  - Exit **`0`**, `ok = true`, **`coverage.passed = true`**, `counts_by_status = {"PASS": 97, "SKIP_BROWSER_MISSING": 1, "SKIP_REAL_API_DISABLED": 2}` (**`0 FAIL`**, **`0 ERROR`**).
  - `telemetry_totals`: `wall_clock_ms = 238345`, `prompt_tokens = 12200`, `completion_tokens = 6222`, `cached_tokens = 20`, `reasoning_tokens = 5`, `total_tokens = 18422`, `cost_micro_usd = "5888"`, `accounting_kind = "unknown"`.
- **Real-API E2E Run (`NIMFACTORY_PROVIDER=gemini NIMFACTORY_MODEL=gemini-3.8-flash`, `run_id=e2e_5d6f242578`)**:
  - Exit **`0`**, `ok = true`, `counts_by_status = {"PASS": 2}` (`E2E-T4-FA1-007`: 14 assertions `PASS`, `17733` tokens, `21660` micro-USD `estimated`; `E2E-T4-FA4-008`: 16 assertions `PASS`, `8682` tokens, `9998` micro-USD `estimated`).
  - Cumulative ledger (`tests/e2e/.e2e_budget_ledger.json`): `spent_micro_usd = "31658"`, `unknown_micro_usd = "4000000"`, `reserved_micro_usd = "0"` (~`3.83 EUR <= 10.00 EUR` cap; `0` secret leaks).
- **Unit, Contract & Frugality Suites (`exit 0` across all suites)**:
  - `contracts.nim` pure check (`73982 lines [SuccessX]`), `nimble testf0` (`8/8`), `nimble test` (`WAVE_A_TESTS_OK count=17`), `scripts/test_wave_b_m1.sh` (`WAVE_B_M1_OK count=10`), and 12/12 standalone suites including `tests/context/test_frugal_context_bench.nim` (`5719 -> 2642` tokens, **`53.8%`** measured savings).
- **Hygiene & SHA-256 Digests**:
  - `.keys` in `.gitignore` (`line 49`, `git ls-files .keys` empty); `vendor/NimAgentLibrary` (`bf22665ece77d7149dbe61df959a6024bf6b26f3`, `Apache-2.0`) and `vendor/nimgraph` (`436d079f1a172d6732a9be5f2cf93b32d309e608`, `MIT`) unmodified (`VENDORS_CLEAN_OK`); `0` forbidden imports in `tests/e2e/{run_e2e.nim,lib,self_tests,suites}`.
  - `build/nimfactory_cli`: `0e2a6a588233587fd7c5baec07cbfd1496c172ebf05fac542d79f654a52ae0c7`
  - `build/nimfactory-studio`: `bbcd38db6b2fec1da05c1a9386c1937847868d3975d7752ed0bf6e99245a169e`
  - `build/studio/client.js`: `287af293d259b2a73f9ea05d4c90400d34ac47667355fa8f7fc3c0eaf56697db`
  - `build/run_e2e`: `68771998d495416efe7b468ed756b71421338fe3385101f8bfd5ca3c30d70d01`
