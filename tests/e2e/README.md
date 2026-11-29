# NimFactory Opaque-Box E2E Test Suite (`tests/e2e`)

100% pure Nim stdlib (zero external Nimble packages, zero `src/` or `NimAgentLibrary` imports) opaque-box end-to-end test harness for NimFactory CLI, Studio IDE, security compliance, mock/replay LLM execution, and bounded real-API validation.

See [`TEST_INFRA.md`](TEST_INFRA.md) for the complete architecture, feature inventory (`E2E-FA1`..`E2E-FA7`), 4-tier methodology, and case schemas (including `nim_case`).

---

## Quick Start

Always load the Nim `2.4.2` toolchain environment first (`source scripts/env_toolchains.sh`), and place build caches/binaries under `/tmp` or gitignored `build/` so no untracked build artifacts remain in the repository.

### 1. Run Harness Self-Tests (Offline, Zero Binaries Required)
```bash
source scripts/env_toolchains.sh
nim c -r --threads:on --nimcache:/tmp/nf_e2e_test_cache -o:/tmp/nf_e2e_test tests/e2e/self_tests/test_harness.nim
# or via runner:
nim c -r --threads:on --nimcache:/tmp/nf_e2e_run_cache -o:/tmp/nf_e2e_run tests/e2e/run_e2e.nim --self-test
```

### 2. Compile Once into `build/` & Run Offline E2E Suite
```bash
source scripts/env_toolchains.sh
nim c -d:release --threads:on --nimcache:build/nimcache-e2e -o:build/e2e/run_e2e tests/e2e/run_e2e.nim
./build/e2e/run_e2e
./build/e2e/run_e2e --json --json-out build/e2e_summary.json
```

### 3. Filter by Tier, Feature Area, Mode, or Case ID
```bash
./build/e2e/run_e2e --tier 1 --tier 2 --feature E2E-FA2
./build/e2e/run_e2e --id E2E-T1-FA2-001
./build/e2e/run_e2e --mode all
```

### 4. Enforce Coverage & Binary Presence
```bash
# Require Tier 1 >= 35 (>=5/FA), Tier 2 >= 35 (>=5/FA), Tier 3 >= 7, Tier 4 >= 5
./build/e2e/run_e2e --verify-coverage

# Fail (exit 3) instead of skipping if Nim binaries are not compiled
./build/e2e/run_e2e --strict-binaries
```

### 5. Real-API Validation (Double-Locked, `<= 10.00 EUR` Cap)
Real-API execution requires **both** `NIMFACTORY_E2E_REAL_API=1` in the environment and `--real-api` on the command line, plus a valid key in `OPENAI_API_KEY` or `.keys`:
```bash
NIMFACTORY_E2E_REAL_API=1 ./build/e2e/run_e2e --mode real_api --real-api
```
Without both locks, `run_e2e --real-api` exits `2`, and `real_api` cases under default offline runs report `SKIP_REAL_API_DISABLED`.

---

## Binary Discovery & Status Meanings

- **CLI binary**: probes `NIMFACTORY_CLI_BIN`, `build/nimfactory_cli`, `build/nimfactory`, `bin/nimfactory_cli`, `bin/nimfactory`, then `PATH`.
- **Studio binary**: probes `NIMFACTORY_STUDIO_BIN`, `build/nimfactory-studio`, `build/nimfactory_studio`, `bin/nimfactory-studio`, `bin/nimfactory_studio`, then `PATH`.

| Status | Meaning |
|---|---|
| `PASS` | Case assertions succeeded |
| `FAIL` | Functional/assertion failure, crash (`SIGSEGV`), or `--strict-binaries` missing binary |
| `ERROR` | Unexpected runner, compilation, or configuration exception |
| `SKIP_BINARY_MISSING` | Required Nim binary not built yet (default non-strict mode) |
| `SKIP_TOOLCHAIN_MISSING` | Optional language toolchain (`node`, `go`, etc.) absent on host |
| `SKIP_BROWSER_MISSING` | Headless browser (`playwright`/`chromium`/`firefox`) absent on host |
| `SKIP_REAL_API_DISABLED` | `real_api` case skipped during offline run |
