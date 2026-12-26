#!/usr/bin/env bash
# Wave B M1 reception: F5/F16/F17 tests + CLI resume recipe.
# Does not replace scripts/test_wave_a.sh (A.1 remains mandatory separately).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck source=env_toolchains.sh
source "$ROOT/scripts/env_toolchains.sh"

source "$ROOT/scripts/vendor_pins.sh"
PIN_SDK="${NIMAGENT_PIN:-$(read_vendor_pin NimAgentLibrary)}"
if [ ! -d vendor/NimAgentLibrary/src ]; then
  ./scripts/fetch_sdk.sh
fi
SDK_SHA="$(git -C vendor/NimAgentLibrary rev-parse HEAD)"
if [ "$SDK_SHA" != "$PIN_SDK" ]; then
  echo "SDK SHA mismatch: got ${SDK_SHA} expected ${PIN_SDK}" >&2
  exit 2
fi

echo "nimfactory=$(git rev-parse HEAD)"
echo "nimagent=${SDK_SHA}"
echo "nimagent_pin_verified=yes"
echo "base_expected=ae331bd57f7db6cbfdde8d02a74e6b819be7e872"

PATHS=(--path:src --path:vendor/NimAgentLibrary/src)
CACHE=build/nimcache-waveb
mkdir -p "$CACHE" build/logs docs/qa

TESTS=(
  tests/f5/test_executor.nim
  tests/f5/test_pending_resume.nim
  tests/f5/test_resume_saturation_start_legacy.nim
  tests/f16/test_cli.nim
  tests/f17/test_m1_resume_recipe.nim
  tests/project/test_check_runner.nim
  tests/project/test_witnesses_t1_t2_t3.nim
  tests/project/test_truncation_noop_recovery.nim
  tests/project/test_supervisor.nim
  tests/project/test_step_sizing.nim
  tests/project/test_m9_lot1_closure.nim
  tests/studio/test_m9_lot1_studio.nim
  tests/project/test_m9_lot2_tooled_coder.nim
  tests/project/test_m9_lot3_typed_recipe.nim
  tests/project/test_m9_lot4_race_improve.nim
  tests/project/test_m10_lota_delivery.nim
  tests/studio/test_m10_lota_studio.nim
  tests/project/test_m10_lotb_tooled_coder.nim
  tests/project/test_m10_lotc_typed_workflow.nim
  tests/studio/test_m10_lotc_studio.nim
  tests/project/test_collect_controls_nil_attempt.nim
  tests/project/test_m11_etape1_checks.nim
  tests/project/test_m10_lotd_product_catalog.nim
  tests/studio/test_m10_lotd_studio.nim
  tests/service/test_agent_builder_safety.nim
  tests/project/test_objective_pipeline.nim
  tests/studio/test_lot3_control.nim
  tests/project/test_reflection_loop.nim
)

# Explicit disjoint partition; default remains the complete local suite.
SHARD="${1:-all}"
case "$SHARD" in
  all|core|engine|studio) ;;
  *) echo "Unknown Wave B shard: $SHARD" >&2; exit 2 ;;
esac
ok=0
for i in "${!TESTS[@]}"; do
  t="${TESTS[$i]}"
  case "$i" in
    0|1|2|3|4|5|6|7|8|9|27) group=core ;;
    16|19|23|26) group=studio ;;
    *) group=engine ;;
  esac
  if [ "$SHARD" != all ] && [ "$SHARD" != "$group" ]; then continue; fi
  [ -f "$t" ] || { echo "MISSING $t" >&2; exit 3; }
  name="$(basename "$t" .nim)"
  # A2 Studio production witness requires nimfactory-studio (build once before).
  if [ "$t" = "tests/studio/test_m10_lota_studio.nim" ] && { [ ! -x build/nimfactory-studio ] || [ "${NIMFACTORY_REQUIRE_CHROMIUM:-0}" = 1 ]; }; then
    echo "=== BUILD nimfactory-studio (M10 Lot A2) ==="
    nim e scripts/build_studio.nims
    test -x build/nimfactory-studio
  fi
  echo "=== RUN $t ==="
  nim c -r --hints:off --warnings:off \
    --nimcache:"$CACHE/$name" -o:"build/$name" \
    "${PATHS[@]}" "$t" | tee "build/logs/${name}.log"
  if [ "$t" = "tests/studio/test_m10_lota_studio.nim" ] && [ "${NIMFACTORY_REQUIRE_CHROMIUM:-0}" = 1 ]; then
    grep -qx 'NF_R6_STUDIO_CHROMIUM_RUN_OK' "build/logs/${name}.log"
    "${NIMFACTORY_CHROMIUM_PYTHON:-python3}" tests/studio/lot3_browser.py | tee build/logs/lot3_browser.log
    grep -qx 'LOT3_BROWSER_OK' build/logs/lot3_browser.log
  fi
  ok=$((ok+1))
done

if [ "$SHARD" = all ] || [ "$SHARD" = core ]; then
echo "=== RUN scripts/m1_resume_recipe.sh ==="
chmod +x scripts/m1_resume_recipe.sh
./scripts/m1_resume_recipe.sh | tee docs/qa/m1_resume_recipe.log
ok=$((ok+1))

echo "=== RUN scripts/m1_pipe_backpressure_cli.sh ==="
chmod +x scripts/m1_pipe_backpressure_cli.sh
./scripts/m1_pipe_backpressure_cli.sh | tee docs/qa/m1_pipe_backpressure_cli.log
ok=$((ok+1))

echo "=== RUN scripts/m1_resume3_regression.sh ==="
chmod +x scripts/m1_resume3_regression.sh
./scripts/m1_resume3_regression.sh | tee docs/qa/m1_resume3_regression.log
ok=$((ok+1))

fi
expected=31
case "$SHARD" in core) expected=14 ;; engine) expected=13 ;; studio) expected=4 ;; esac
[ "$ok" -eq "$expected" ] || { echo "Wave B coverage mismatch: $ok != $expected" >&2; exit 3; }
echo "WAVE_B_M1_OK count=${ok} sdk=${SDK_SHA} pin_verified=yes shard=${SHARD}"
