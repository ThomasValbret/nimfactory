#!/usr/bin/env bash
# M7 Lot 4 — transfer qualification runner (real API only; no inject).
# Prerequisites:
#   - Frozen binaries under GEL_DIR with published fingerprints
#   - GEMINI_API_KEY or OPENAI_API_KEY (env or repo .keys)
#   - External oracles under EVAL_ROOT (never copied into builder cwd)
# Usage:
#   bash scripts/m7_transfer_run.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck disable=SC1091
source "$ROOT/scripts/env_toolchains.sh"
# shellcheck disable=SC1091
source "$ROOT/scripts/lib_load_openai_key.sh" || true

TRANSFER_ROOT="${TRANSFER_ROOT:-/tmp/m7_transfer}"
GEL_DIR="${GEL_DIR:-$TRANSFER_ROOT/gel}"
EVAL_ROOT="${EVAL_ROOT:-$TRANSFER_ROOT/eval}"
CLI="${CLI:-$GEL_DIR/nimfactory_cli}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
LOG_DIR="$TRANSFER_ROOT/logs/$STAMP"
mkdir -p "$LOG_DIR"

if [[ ! -x "$CLI" ]]; then
  echo "FAIL: frozen CLI missing: $CLI" >&2
  exit 2
fi

# Fingerprint gate
{
  echo "source_sha=$(git rev-parse HEAD)"
  echo "cli_path=$CLI"
  sha256sum "$CLI" "$GEL_DIR/nimfactory-studio" 2>/dev/null || sha256sum "$CLI"
  echo "expected_cli=$(awk '/nimfactory_cli/{print $1}' "$GEL_DIR/FINGERPRINTS.txt")"
} | tee "$LOG_DIR/preflight_gel.txt"
CLI_HASH="$(sha256sum "$CLI" | awk '{print $1}')"
EXP_HASH="$(awk '/nimfactory_cli/{print $1; exit}' "$GEL_DIR/FINGERPRINTS.txt")"
if [[ -n "$EXP_HASH" && "$CLI_HASH" != "$EXP_HASH" ]]; then
  echo "FAIL: CLI fingerprint mismatch (gel broken)" >&2
  exit 3
fi

# Load keys (Gemini preferred for this host; OpenAI accepted)
if [[ -z "${GEMINI_API_KEY:-}" && -z "${OPENAI_API_KEY:-}" ]]; then
  load_openai_key || true
fi
if [[ -z "${GEMINI_API_KEY:-}" && -z "${OPENAI_API_KEY:-}" ]]; then
  if [[ -f "$ROOT/.keys" ]] || [[ -f "$ROOT/.keys/api_provider_key" ]]; then
    # provider.nim loads .keys itself when cwd is ROOT
    :
  else
    echo "FAIL: no GEMINI_API_KEY / OPENAI_API_KEY / .keys" >&2
    exit 4
  fi
fi

export NIMFACTORY_ALLOW_NETWORK=1
export NIMFACTORY_MODEL="${NIMFACTORY_MODEL:-gemini-3.8-flash}"
unset NIMFACTORY_DISABLE_KEYS_FILE || true
unset NIMFACTORY_E2E_REAL_API || true

run_mission() {
  local mid="$1" # mission_a | mission_b
  local cwd="$2"
  local objective="$3"
  local store="$LOG_DIR/${mid}.sqlite"
  local art="$TRANSFER_ROOT/art/${mid}_$STAMP"
  local wt="$TRANSFER_ROOT/wt/${mid}_$STAMP"
  local oracle="$EVAL_ROOT/${mid}/oracle_assert.py"
  mkdir -p "$art" "$wt"
  local cmd_id="m7-transfer-${mid}-${STAMP}"

  echo "=== RUN $mid ===" | tee -a "$LOG_DIR/summary.txt"
  echo "cwd=$cwd" | tee -a "$LOG_DIR/summary.txt"
  echo "command_id=$cmd_id" | tee -a "$LOG_DIR/summary.txt"

  set +e
  "$CLI" project run \
    --store "$store" \
    --project-id "m7_${mid}" \
    --cwd "$cwd" \
    --objective "$objective" \
    --route api \
    --artifact-dir "$art" \
    --worktree "$wt" \
    --command-id "$cmd_id" \
    --max-steps 8 \
    --json > "$LOG_DIR/${mid}_run.json" 2> "$LOG_DIR/${mid}_run.err"
  local rc=$?
  set -e
  echo "cli_exit=$rc" | tee -a "$LOG_DIR/summary.txt"

  # Extract accepted tree if any
  local tree=""
  if command -v python3 >/dev/null; then
    tree="$(python3 - <<PY
import json,sys
p="$LOG_DIR/${mid}_run.json"
try:
  d=json.load(open(p))
except Exception:
  print(""); sys.exit(0)
# envelope may nest doc
for path in [
  ["accepted_tree_ref"],
  ["doc","accepted_tree_ref"],
  ["report","accepted_tree_ref"],
]:
  cur=d
  ok=True
  for k in path:
    if isinstance(cur, dict) and k in cur:
      cur=cur[k]
    else:
      ok=False
      break
  if ok and isinstance(cur,str) and cur:
    print(cur); break
PY
)"
  fi
  echo "accepted_tree_ref=${tree:-}" | tee -a "$LOG_DIR/summary.txt"

  if [[ -n "$tree" && -d "$tree" && -f "$oracle" ]]; then
    set +e
    python3 "$oracle" "$tree" > "$LOG_DIR/${mid}_oracle.json"
    local orc=$?
    set -e
    echo "oracle_exit=$orc" | tee -a "$LOG_DIR/summary.txt"
  else
    echo "oracle_exit=skipped_no_tree" | tee -a "$LOG_DIR/summary.txt"
    echo '{"ok":false,"reason":"no_accepted_tree"}' > "$LOG_DIR/${mid}_oracle.json"
  fi
}

# --- Mission A: empty cwd, multi-file unknown ---
OBJ_A="$(cat "$EVAL_ROOT/mission_a/BRIEF.md" | sed -n '/^Objective/,/^$/p' | tail -n +2 | tr '\n' ' ')"
# Prefer the explicit French objective from BRIEF body
OBJ_A='Je veux un outil Python multi-fichiers pair_diff qui compare deux fichiers texte passés en arguments et affiche sur UNE seule ligne trois entiers séparés par des espaces : nombre de lignes du premier, nombre de lignes du second, nombre de lignes communes exactes. Exemple left 4 lignes / right 3 lignes / 1 commune → "4 3 1". Livrer aussi tests/ et README.md. Python 3 stdlib uniquement.'

mkdir -p "$TRANSFER_ROOT/builder/mission_a"
# ensure empty (no inject)
find "$TRANSFER_ROOT/builder/mission_a" -mindepth 1 -delete 2>/dev/null || true
run_mission mission_a "$TRANSFER_ROOT/builder/mission_a" "$OBJ_A"

# --- Mission B: existing repo modification ---
SEED_SRC="$TRANSFER_ROOT/builder/mission_b_seed"
SEED_RUN="$TRANSFER_ROOT/builder/mission_b_$STAMP"
rm -rf "$SEED_RUN"
cp -a "$SEED_SRC" "$SEED_RUN"
OBJ_B='Dans ce dépôt Python existant, ajoute formal_greeting(name) qui retourne exactement "Hello, <Name>!" (majuscule initiale) et fais utiliser cette fonction par main.py. Conserve la structure. Vérifie sur l'\''arbre entier.'
run_mission mission_b "$SEED_RUN" "$OBJ_B"

echo "LOG_DIR=$LOG_DIR"
echo "M7_TRANSFER_RUN_DONE"
