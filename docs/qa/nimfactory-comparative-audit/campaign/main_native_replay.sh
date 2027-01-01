#!/bin/bash
# Linux x86_64. Usage: bash main_native_replay.sh /absolute/path/to/empty/workdir /local/path/to/repo
set -euo pipefail
umask 077
C=$(cd "$(dirname "$0")" && pwd)
WORK=$(realpath -m "${1:?Use a dedicated empty directory, or resume the same replay}")
MAIN="${2:?Local Git repository containing main}"
S="$WORK/main"
export MAIN_AUDIT_OUTPUT="$WORK/audit" PYTHONDONTWRITEBYTECODE=1
mkdir -p "$WORK" "$MAIN_AUDIT_OUTPUT/evidence/builds" "$WORK/cache-main"
rev=10a1b48c9404950ad531e198e226d9785a709b24
if [[ ! -d "$S/.git" ]]; then
  git clone --quiet --no-checkout --no-local "$MAIN" "$S"
  git -C "$S" checkout --quiet --detach "$rev"
fi
test "$(git -C "$S" rev-parse HEAD)" = "$rev"
test -z "$(git -C "$S" status --porcelain --untracked-files=no)"
bash "$C/main_native_setup.sh" "$S" > "$MAIN_AUDIT_OUTPUT/evidence/builds/main-setup.log" 2>&1
# Debian Playwright 1.55 without bundled headless shell.
CH="$WORK/cache-main/.cache/ms-playwright/chromium_headless_shell-1187/chrome-linux"
mkdir -p "$CH"
if [[ ! -e "$CH/headless_shell" ]]; then ln -s /usr/lib/chromium/chromium "$CH/headless_shell"; fi
cd "$C"
python3 main_native_pure.py "$S"
python3 main_native.py "$S" build
python3 main_native_nimble.py "$S"
python3 main_native_version.py "$S"
python3 main_native_boot.py "$S"
python3 -c 'from main_native import profiles; profiles()' "$S"
python3 main_native_scale.py "$S"
python3 main_native_ablate.py "$S"
python3 main_native_race.py "$S"
python3 main_native_outage.py "$S"
python3 main_native_recipe.py "$S"
python3 main_native.py "$S" suites
python3 main_native_extra.py "$S"
python3 main_native_probes.py "$S"
python3 main_native_followthrough.py "$S"
python3 main_native_recheck.py "$S" 1 2 3 4
if python3 -c 'from main_native import *; sys.exit(not json.loads((D/"self_test.json").read_text())["rc"])' "$S"; then
  python3 main_native_recheck.py "$S" self
fi
python3 main_native_repeat_build.py "$S" "$WORK/rebuild"
python3 main_native_summary.py "$S"
