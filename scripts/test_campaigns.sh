#!/usr/bin/env bash
# Offline campaign contracts, accounting, persistence and real-engine protocols.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
source "$ROOT/scripts/env_toolchains.sh"
export NIMFACTORY_ALLOW_NETWORK=0
export NIMFACTORY_DISABLE_KEYS_FILE=1
unset NIMFACTORY_E2E_REAL_API || true
mkdir -p build/campaign-tests/logs build/nimcache-campaigns
python3 tests/service/test_campaign_build_identity.py \
  2>&1 | tee build/campaign-tests/logs/test_campaign_build_identity.log
python3 -B tests/service/test_lot4_protocol.py \
  2>&1 | tee build/campaign-tests/logs/test_lot4_protocol.log
python3 -B tests/service/test_omnitest_recipe.py \
  2>&1 | tee build/campaign-tests/logs/test_omnitest_recipe.log
python3 -B tests/service/test_campaign_case_bundle.py \
  2>&1 | tee build/campaign-tests/logs/test_campaign_case_bundle.log
tests=(
  tests/f0/test_campaign.nim
  tests/f0/test_command_case_guidance.nim
  tests/f0/test_unittest_selectors.nim
  tests/project/test_execution_routes.nim
  tests/project/test_compact_verifier_routes.nim
  tests/project/test_verifier_recovery_evidence.nim
  tests/budget/test_campaign_budget.nim
  tests/service/test_campaign_broker.nim
  tests/service/test_campaign_state.nim
  tests/service/test_campaign_paths.nim
  tests/service/test_campaign_ledger_resume.nim
  tests/service/test_campaign_runner.nim
)
for source in "${tests[@]}"; do
  name="$(basename "$source" .nim)"
  nim c -r --parallelBuild:2 --hints:off --warnings:off \
    --nimcache:build/nimcache-campaigns \
    -o:"build/campaign-tests/$name" "$source" \
    2>&1 | tee "build/campaign-tests/logs/$name.log"
done
nim c --parallelBuild:2 --hints:off --warnings:off \
  --nimcache:build/nimcache-campaigns \
  -o:build/campaign-tests/nimfactory src/nimfactory_cli.nim \
  2>&1 | tee build/campaign-tests/logs/cli-build.log
python3 tests/service/test_campaign_cli.py "$ROOT/build/campaign-tests/nimfactory" \
  2>&1 | tee build/campaign-tests/logs/test_campaign_cli.log
python3 -B tests/service/test_compact_verifier_cli.py "$ROOT/build/campaign-tests/nimfactory" \
  2>&1 | tee build/campaign-tests/logs/test_compact_verifier_cli.log
python3 -B tests/service/test_verifier_recovery_cli.py "$ROOT/build/campaign-tests/nimfactory" \
  2>&1 | tee build/campaign-tests/logs/test_verifier_recovery_cli.log
python3 -B tests/service/test_campaign_case_bundle_cli.py "$ROOT/build/campaign-tests/nimfactory" \
  2>&1 | tee build/campaign-tests/logs/test_campaign_case_bundle_cli.log
python3 -B tests/service/test_campaign_21_cli.py "$ROOT/build/campaign-tests/nimfactory" \
  2>&1 | tee build/campaign-tests/logs/test_campaign_21_cli.log
echo "NF_CAMPAIGN_TESTS_OK nim_suites=${#tests[@]} protocol_witnesses=5 delivery_witnesses=5 case_bundle_trajectories=4 inference_spend=0"
