# TEST_INFRA.md — NimFactory Opaque-Box E2E Test Infrastructure

## 1. Scope & Opaque-Box Boundary

This document defines the requirement-driven End-to-End (E2E) testing infrastructure under `tests/e2e/` for **NimFactory**.

- **Strict Opaque-Box Rule**: E2E tests interact with NimFactory **exclusively** through external entrypoints:
  - Compiled CLI binaries (`build/nimfactory_cli`, `build/nimfactory`, `NIMFACTORY_CLI_BIN`)
  - Studio HTTP/SPA server (`build/nimfactory-studio`, `NIMFACTORY_STUDIO_BIN`)
  - `nimble` tasks (`nimble build`, `nimble test`, `nimble testf0`)
  - Generated workspace files, Git state, license manifests, and integer micro-USD budget ledgers
- **Nim-Only Modules Directive**: All harness modules (`run_e2e.nim`, `lib/*.nim`, `self_tests/test_harness.nim`) and executable E2E test cases (`nim_case`) are implemented in **100% pure Nim stdlib** (no external Nimble packages, no `std/re`, `std/nre`, `std/nre2`, and no deprecated `std/htmlparser`).
- **Zero Internal Imports**: `tests/e2e/` never imports internal `src/nimfactory/` modules or `NimAgentLibrary` / `nimgraph` (enforced by compiling `nim_case` binaries inside an isolated temporary directory without loading `<repo_root>/config.nims`), never calls SDK `registry.callTool`, and never injects stubs into `src/`.
- **Provider Reuse vs Read-Only SDK Boundary**: Production NimFactory may reuse `nimagent` (`NimAgentLibrary`) providers (`newGeminiProvider`, `newOpenAIProvider`, `newOllamaProvider`, `newAnthropicProvider`, `newLMStudioProvider`, `newLlamaCppProvider`) behind `adapters/nimagent/` / `BrokerPort` while keeping `vendor/NimAgentLibrary` and `vendor/nimgraph` strictly read-only/unmodified. `mock_llm.nim` maintains opaque-box HTTP compatibility with OpenAI/Ollama providers (`OPENAI_BASE_URL`, `OPENAI_API_BASE`, `OLLAMA_HOST`), sets `NIMFACTORY_PROVIDER="openai"`, clears `GEMINI_API_KEY=""`, and sets `NIMFACTORY_DISABLE_KEYS_FILE="1"` in `envOverrides()` so offline runs never accidentally read `.keys` on disk; `security_checks.nim` enforces `nimagent`/`nimgraph` read-only status without flagging `adapters/nimagent/` provider reuse.

---

## 2. Host Environment & Toolchain Matrix

Verified baseline environment on the host (`source scripts/env_toolchains.sh`):

| Component | Observed Baseline | Notes |
|---|---|---|
| Nim | `2.4.2` (`source scripts/env_toolchains.sh`) | System `/usr/bin/nim` is `2.2.10`; `nimfactory.nimble` declares `requires "nim >= 2.4.0"` |
| C Compiler | `gcc` `16.2.0` | System C toolchain |
| Git / Curl | `git 2.53.0`, `curl 8.21.0` | Available |
| Target Project Toolchains | `python3` (`3.14.7`), `nim` (`2.4.2`), `gcc` (`16.2.0`), `node`, `go`, `rustc` | All present under `source scripts/env_toolchains.sh`; missing toolchains handled via `SKIP_TOOLCHAIN_MISSING` |
| Browsers | `chromium`, `firefox`, `playwright` | Absent in sandbox -> handled via `SKIP_BROWSER_MISSING` |
| Compiled Binaries | `build/nimfactory`, `build/nimfactory_cli`, `build/nimfactory-studio` present | Missing binaries handled via `SKIP_BINARY_MISSING` (default) or `FAIL` (`--strict-binaries`, exit `3`) |

---

## 3. Feature Inventory (`E2E-FA1`..`E2E-FA7`, `N = 7`)

Every requirement from `ORIGINAL_REQUEST.md` (`R1`–`R4`) and `PROJECT.md § Feature Inventory` (`#1`–`#15`, cross-referenced with legacy `F-01`–`F-18`) is mapped to an E2E Feature Area:

| Feature Area | Name | Mapped `PROJECT.md` `#` (Legacy `F-*`) | Mapped `ORIGINAL_REQUEST.md` |
|---|---|---|---|
| `E2E-FA1` | Autonomous Multi-Language Prompt-to-App Builder | `#1`, `#2`, `#4`, `#5`, `#6`, `#7`, `#8`, `#14`, `#15` (`F-09`..`F-12`) | `R1`, `R2`, `R3`, `R4` (Multi-language prompt-to-app, recipes, `RepoMap`, `TaskIntent`, reflection) |
| `E2E-FA2` | Opaque-Box CLI & Atomic Run/Command Contracts | `#1`, `#2`, `#3`, `#4`, `#5`, `#7`, `#14`, `#15` (`F-03`..`F-08`) | `R1`, `R3` (NDJSON stdout, canonical CLI exit codes `0` success / `2` validation or missing / `3` blocked / `4` infra or failed / `5` checkpoint / `130` SIGINT, `done` gate, leases) |
| `E2E-FA3` | Studio Multi-Workflow Agentic IDE & SPA Controller | `#10`, `#12`, `#13`, `#14`, `#15` (`F-17`) | `R1`, `R4` (Loopback HTTP/SPA, Host/Origin `403`, `/api/projects`, `/api/snapshot`, `/api/command`, pure projection, no `SIGSEGV`) |
| `E2E-FA4` | Industrial Multi-Workflow Coordination & Isolation | `#3`, `#7`, `#8`, `#9`, `#12`, `#13`, `#14`, `#15` (`F-07`, `F-11`, `F-12`, `F-17`) | `R1`, `R3`, `R4` (Multi-project/workflow pause, pause-after-step, revise, reassign-step, resume, abort, confirm, candidate isolation) |
| `E2E-FA5` | Single `BrokerPort`, Frugal Context & Agent Safety Gate | `#1`, `#2`, `#6`, `#9`, `#10`, `#11`, `#14`, `#15` (`F-13`..`F-15`) | `R1`, `R2`, `R3`, `R4` (Gemini/OpenAI/Ollama routes, fault handling, frugal context & read-set cache, `HostServices.confirm`) |
| `E2E-FA6` | Reproducible Token, Time & Micro-USD Telemetry | `#2`, `#9`, `#12`, `#14`, `#15` (`F-16`) | `R2`, `R3`, `R4` (Wall-clock ms, token counts, `"_total"` reconciliation, integer micro-USD strings, `unknown` state) |
| `E2E-FA7` | Security, Key Isolation, Read-Only SDKs & OSS Compliance | `#2`, `#5`, `#14`, `#15` (`F-01`, `F-02`) | `R3`, `R4` (`.keys` gitignored/untracked/redacted, read-only SDKs, OSS license, zero `inject/` & `scan_source_refs`) |

---

## 4. Four-Tier Testing Methodology (`N = 7`)

| Tier | Methodology | Formula | Minimum Required | Verified Actual Count | Coverage Rule |
|---|---|---|---|---|---|
| **Tier 1** | Category-Partition (happy-path functional coverage) | `>= 5 * N` | `35` cases | `39` cases | `>= 5` cases per `E2E-FA1`..`E2E-FA7` (`FA1:6, FA2:6, FA3:6, FA4:6, FA5:5, FA6:5, FA7:5`) |
| **Tier 2** | Boundary Value Analysis (BVA, negative, fault, concurrency, edge) | `>= 5 * N` | `35` cases | `41` cases | `>= 5` cases per `E2E-FA1`..`E2E-FA7` (`FA1:6, FA2:6, FA3:6, FA4:6, FA5:6, FA6:6, FA7:5`) |
| **Tier 3** | Pairwise Combinatorial (cross-feature interactions) | `>= N` | `7` cases | `12` cases | Primary FA counts: `FA1:3, FA2:2, FA3:4, FA4:1, FA5:1, FA6:1, FA7:0` (+3 secondary FA7 slots) |
| **Tier 4** | Real-World Workload Scenarios (end-to-end applications & workflows) | `>= max(5, N // 2)` | `5` cases | `8` cases | `FA1:3 (1 real_api), FA2:1, FA3:1, FA4:2 (1 real_api), FA7:1` |
| **Total** | Full 4-Tier Suite | — | **`>= 82` cases** | **`100` cases** | Per-FA totals: `FA1:18, FA2:15, FA3:17, FA4:15, FA5:12, FA6:12, FA7:11` (`offline:30, requires_binary:49, requires_studio:19, real_api:2`); synced in `E2E_M3` if `E2E_M2` adds cases |

---

## 5. Test Case Schemas (`suites/tier{1,2,3,4}/`)

### 5.1 Declarative JSON Case (`*.json`)

```json
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA2-001",
  "tier": 1,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-08", "F-16"],
  "title": "CLI validate emits valid NDJSON and exit 0",
  "mode": "requires_binary",
  "requires_toolchains": ["nim"],
  "runner_kind": "declarative_cli",
  "timeout_sec": 30,
  "entrypoint": "nimfactory_cli",
  "steps": [
    {
      "kind": "cli",
      "args": ["validate", "--graph", "{repo_root}/recipes/m1_diamond.json"],
      "env": {},
      "use_mock_llm": false
    }
  ],
  "expected": {
    "exit_code": 0,
    "stdout_ndjson": true,
    "json_assertions": [{"path": "status", "equals": "rsOk"}],
    "stderr_absent": ["SIGSEGV", "Traceback"],
    "files_exist": [],
    "telemetry_present": false
  }
}
```

- **Strict Numeric Configuration**: `timeout_sec`, `step.timeout_sec`, `expected.exit_code`, `expected.exit_codes`, and `studio_e2e` status/timeout fields are validated strictly (`cfgFloat` rejects `NaN`/`Inf`/`-Inf`/`<=0`/booleans/non-finite strings such as `1e500`; `cfgInt` rejects floats/booleans/non-integer strings). Malformed configuration returns `TestStatus.ERROR`.
- **Multi-step `declarative_cli` rules**:
  - Intermediate steps (`step 1 .. N-1`) must exit `0` and emit zero NDJSON parse errors unless the step sets `"allow_nonzero": true` or supplies its own `"expected"` sub-dictionary (evaluated with `exit_code`, `exit_codes`, `stdout_ndjson`, `json_assertions`, `stderr_absent`, `files_exist`).
  - Top-level `expected` is evaluated against the final step's output (and aggregated `telemetry_present` across all steps).
  - Cases with `"mode": "real_api"` must never set `"use_mock_llm": true` on any step (rejected as `ERROR`).
- **`studio_e2e` rules**:
  - When `steps` is empty, `studio_e2e` starts `nimfactory-studio` and verifies SPA shell/assets (`http_status`, default `200`, CSS/JS `200`, all 6 SPA DOM IDs via pure-Nim HTML attribute scanning), `GET /api/snapshot` (`snapshot_schema`, default `"nimfactory.studio/v1"`), and foreign `Host` rejection (`bad_host_status`, default `403`).
  - When `steps` is non-empty, supported step kinds are `"spa_shell"`, `"get_snapshot"`, `"command"` (`command`, `command_id`, `expected_status`, `wait_done`, `expected_command_status`, `json_assertions`), `"get_source"`, and `"probe_raw"`.
  - Setting `"requires_browser": true` (or `"expected": {"require_browser": true}`) skips with `SKIP_BROWSER_MISSING` if no headless browser is installed.

### 5.2 Nim Case (`*.nim`, `runner_kind = "nim_case"`)

Single-file pure-Nim E2E case compiled on demand into an isolated `/tmp` directory (with `workingDir = tmpDir` so `<repo_root>/config.nims` is not loaded) using `--path:<repo_root>/tests/e2e`:

```nim
import lib/e2e_lib

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA1-001",
  "tier": 4,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-10"],
  "title": "Prompt-to-app workload",
  "mode": "requires_binary",
  "runner_kind": "nim_case"
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  initTestOutcome(
    caseId = ctx.caseSpec.id,
    tier = ctx.caseSpec.tier,
    featureArea = ctx.caseSpec.featureArea,
    status = tsPass,
    message = "OK",
  )

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
```

- **Discovery**: `discovery.nim` parses `const CaseSpecJson` statically via `parseJsonStrict` (rejecting duplicate keys) without invoking `nim c`.
- **Execution IPC**: Compiled binaries support `--describe` (prints `CaseSpecJson` and exits `0`) and `--ctx:<path> --out:<path>` (reads `CaseContext` JSON, executes `runCase(ctx)`, redacts secrets, and writes `TestOutcome` JSON).

### 5.3 Enumerations & Rules
- `tier`: `1 | 2 | 3 | 4` (must match containing `tier{1,2,3,4}` directory)
- `feature_area`: `"E2E-FA1"` .. `"E2E-FA7"`
- `mode`: `"offline" | "requires_binary" | "requires_studio" | "real_api"`
- `runner_kind`: `"declarative_cli" | "studio_e2e" | "security_audit" | "nim_case"`
- Case `id` must be globally unique across all tiers.

---

## 6. Runner CLI (`tests/e2e/run_e2e.nim`)

### Clean Invocation (Zero Untracked Repo Artifacts)
```bash
source scripts/env_toolchains.sh
nim c -r --threads:on --nimcache:/tmp/nf_e2e_run_cache -o:/tmp/nf_e2e_run tests/e2e/run_e2e.nim --self-test
nim c -r --threads:on --nimcache:/tmp/nf_e2e_test_cache -o:/tmp/nf_e2e_test tests/e2e/self_tests/test_harness.nim
```
Or compile once into gitignored `build/`:
```bash
source scripts/env_toolchains.sh
nim c -d:release --threads:on --nimcache:build/nimcache-e2e -o:build/e2e/run_e2e tests/e2e/run_e2e.nim
./build/e2e/run_e2e --self-test
```

### Flags
- `--tier {1,2,3,4,all}` (repeatable or comma-separated)
- `--feature {E2E-FA1..E2E-FA7,all}` (repeatable or comma-separated)
- `--mode {offline,real_api,all}` (default `offline`)
- `--id CASE_ID` (repeatable)
- `--real-api` (requires `NIMFACTORY_E2E_REAL_API=1`)
- `--strict-binaries` (missing binaries fail with exit `3` instead of `SKIP_BINARY_MISSING`)
- `--verify-coverage` (enforces Tier 1–4 minimums; exits `2` on violation)
- `--json` (prints `nimfactory.e2e-summary/0.1` JSON to `stdout`, human summary to `stderr`)
- `--json-out PATH` (writes deterministic sorted-key JSON summary to `PATH`)
- `--self-test` (compiles and runs `tests/e2e/self_tests/test_harness.nim` in `/tmp`)
- `--repo-root PATH`, `--suites-dir PATH`, `--ledger-path PATH`

### Exit Codes
- `0`: All runnable tests passed (and `--verify-coverage` / `--self-test` succeeded if requested)
- `1`: One or more executed tests reported `FAIL` or `ERROR` (or `--self-test` failed)
- `2`: Invalid CLI args, invalid case schema, `--verify-coverage` violation, or `--real-api` without `NIMFACTORY_E2E_REAL_API=1` / API key
- `3`: Real-API `<= 10.00 EUR` budget exceeded, or missing binary under `--strict-binaries`

### `TestStatus` Values
`PASS`, `FAIL`, `SKIP_BINARY_MISSING`, `SKIP_TOOLCHAIN_MISSING`, `SKIP_BROWSER_MISSING`, `SKIP_REAL_API_DISABLED`, `ERROR`.

---

## 7. Offline Mock/Replay vs Real-API (`<= 10.00 EUR`) Safeguard

- **Offline Mode & `.keys` Isolation (Default)**: `lib/mock_llm.nim` runs a thread-safe pure-Nim `std/net` HTTP/1.1 server on `127.0.0.1:0` exposing `OPENAI_BASE_URL`, `OPENAI_API_BASE`, and `OLLAMA_HOST`, while `envOverrides()` explicitly sets `NIMFACTORY_PROVIDER="openai"`, `GEMINI_API_KEY=""`, and `NIMFACTORY_DISABLE_KEYS_FILE="1"`. `cli_driver.nim` (`runCli`) and `run_e2e.nim` (for offline `declarative_cli` and `studio_e2e` runs) also default `NIMFACTORY_DISABLE_KEYS_FILE="1"` so offline runs never read `.keys` on disk. `MockLlmServer` supports OpenAI (`/v1/chat/completions`, `/chat/completions`, `/v1/models`, `/models`, `/v1/responses`) and Ollama (`/api/chat`, `/api/generate`, `/api/tags`, `/api/version`), deterministic role-based responses, FIFO queues, fault injection (`http_401`, `http_429`, `http_500`, `malformed_json`, `empty_content`, `drop_connection`, `slow_timeout`), and redacted request journals (`sanitizeHeaders` redacts `authorization`, `x-api-key`, `api-key`, `x-goog-api-key`).
- **Real-API Double-Lock**: Real API calls require **both**:
  1. Environment variable `NIMFACTORY_E2E_REAL_API=1`
  2. CLI flag `--real-api`
  Plus a valid key discovered via `GEMINI_API_KEY`, `OPENAI_API_KEY`, or `.keys` in memory (`loadApiKeysSafely`, supporting `GEMINI_API_KEY=...`, `OPENAI_API_KEY=...`, `export ...`, and raw `AIza...`/`sk-...`; `loadOpenaiKeySafely` remains isolated and never loads `GEMINI_API_KEY` into `OPENAI_API_KEY`). Real-API mode explicitly sets `NIMFACTORY_DISABLE_KEYS_FILE=""`.
- **Secret Hygiene**: `.keys` contents are never printed, logged, or included in summaries. `registerSecret` registers only secret keys (`GEMINI_API_KEY`, `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `NIMFACTORY_API_KEY`), never config vars (`NIMFACTORY_PROVIDER`, `NIMFACTORY_MODEL`). `redactSecrets()` strips loaded keys, `AIza[A-Za-z0-9_-]{6,}`, `sk-[A-Za-z0-9_-]{10,}`, `Bearer` tokens, `x-goog-api-key` (`:`/`=`/JSON), and `OPENAI_API_KEY`/`GEMINI_API_KEY`/`ANTHROPIC_API_KEY` assignments from captured stdout/stderr/HTTP headers.
- **Integer Micro-USD Ledger (`<= 10.00 EUR`)**: `lib/budget_guard.nim` maintains an `flock`-locked atomic JSON ledger (`nimfactory.e2e-budget-ledger/0.1`) using exact fixed-point integer arithmetic (`MaxRealApiEurCents = 1000`, `max_eur <= 10.00`, default `NIMFACTORY_E2E_USD_TO_EUR=0.95`), reserving upper-bound cost prior to execution, settling actual tokens/cost afterward using Gemini (`gemini-2.5-flash-lite`, `gemini-2.5-flash`, `gemini-2.5-pro`, `gemini-2.0-flash-lite`, `gemini-2.0-flash`, `gemini-1.5-flash`, `gemini-1.5-pro`) and OpenAI (`gpt-4o-mini`, `gpt-4o`) integer micro-USD pricing (`tryEstimateModelMicroUsd` / `estimateModelMicroUsd` / `estimateGeminiMicroUsd`), and recording interrupted/timed-out/zero-detail/unpriced failures as `unknown` (retained against the `10.00 EUR` cap, never zeroed).

---

## 8. Telemetry & Security Audits

- **Telemetry (`lib/telemetry.nim`)**: Records monotonic `wall_clock_ms`, `prompt_tokens`, `completion_tokens`, `cached_tokens`, `reasoning_tokens`, `total_tokens`, integer string `cost_micro_usd`, and `accounting_kind` (`reported | estimated | unknown | none`), serialized as deterministic sorted-key JSON. `extractTelemetryFromNdjson` skips `"_total"` inside `usage_by_role` (tracking `roleCount` so `usedRoles = (roleCount > 0)`), runs `verifyUsageByRoleTotal` when `roleCount > 0 and usage_by_role.hasKey("_total")` (appending mismatches to `notes` without raising), and supports `"_total"`-only fallback when `roleCount == 0` and no top-level `usage`/`cost` exists.
- **Security Checks (`lib/security_checks.nim`)**:
  - `checkKeysSecurity`: `.keys` present in `.gitignore`, empty `git ls-files .keys`, empty `git log --all --full-history --oneline -- .keys` (never reads `.keys`).
  - `checkSdkReadonly`: checks `vendor/{NimAgentLibrary,nimgraph}` and `/opt/{NimAgentLibrary,nimgraph}` when present for clean `git status` and `SOURCE_REVISION` SHA alignment.
  - `checkOssLicense`: verifies OSI-approved license in `nimfactory.nimble` (`Apache-2.0`), checks `LICENSE*` and dependency markers free of proprietary terms, and notes `docs/WORKING_DOCUMENT.md §10.1` separately.
  - `checkNoInjectInProduction`: verifies zero `inject/` files/dirs in `src/` and flags production `inject` routing references in `src/` when `scan_source_refs: true` (`E2E_T1_FA7_004.json` and `E2E_T3_FA1_FA7_003.nim` enforce `scan_source_refs: true`, which fails `SEC-INJECT-04` until `M2_ENGINE` removes legacy `inject` references from `src/`).
