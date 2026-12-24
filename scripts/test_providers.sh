#!/usr/bin/env bash
# Offline provider catalogue, transport, accounting and shared-view regression.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env_toolchains.sh"
export NIMFACTORY_ALLOW_NETWORK=0
export NIMFACTORY_DISABLE_KEYS_FILE=1
mkdir -p build/provider-tests/logs build/nimcache-providers
python3 tests/f0/test_provider_execution_wire.py
python3 tests/service/test_provider_trace.py
tests=(
  tests/f0/test_provider_catalog.nim
  tests/f0/test_provider_execution.nim
  tests/service/test_generation_configuration.nim
  tests/service/test_provider_execution.nim
  tests/service/test_native_provider_execution.nim
  tests/service/test_structured_schema_admission.nim
  tests/service/test_provider_catalog.nim
  tests/service/test_provider_identity_accounting.nim
  tests/service/test_broker_provider_transports.nim
  tests/project/test_provider_cost_receipts.nim
  tests/service/test_provider_commands.nim
  tests/service/test_broker_gemini_pricing.nim
)
for source in "${tests[@]}"; do
  name="$(basename "$source" .nim)"
  # Distinguish the pure catalogue test from the HTTP adapter test of that name.
  if [[ "$source" == tests/f0/* ]]; then name="f0_$name"; fi
  nim c -r --parallelBuild:2 --hints:off --warnings:off \
    --nimcache:build/nimcache-providers \
    -o:"build/provider-tests/$name" "$source" \
    2>&1 | tee "build/provider-tests/logs/$name.log"
done
echo "NF_PROVIDER_TESTS_OK suites=${#tests[@]} inference_spend=0"
