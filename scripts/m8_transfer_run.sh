#!/usr/bin/env bash
# M8 Lot F — transfer qualification runner (real API only; no inject).
# Replays M7 A/B then runs unknown mission C (JS multi-file).
# Prerequisites:
#   - Frozen binaries under GEL_DIR with published fingerprints
#   - GEMINI_API_KEY or OPENAI_API_KEY
#   - External oracles under EVAL_ROOT (never copied into builder cwd)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
# shellcheck disable=SC1091
source "$ROOT/scripts/env_toolchains.sh"
# shellcheck disable=SC1091
source "$ROOT/scripts/lib_load_openai_key.sh" || true

TRANSFER_ROOT="${TRANSFER_ROOT:-/tmp/m8_transfer}"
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

if [[ -z "${GEMINI_API_KEY:-}" && -z "${OPENAI_API_KEY:-}" ]]; then
  load_openai_key || true
fi
if [[ -z "${GEMINI_API_KEY:-}" && -z "${OPENAI_API_KEY:-}" ]]; then
  if [[ -f "$ROOT/.keys" ]] || [[ -f "$ROOT/.keys/api_provider_key" ]]; then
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

extract_tree() {
  local json_path="$1"
  python3 - <<PY
import json,sys
p="$json_path"
try:
  d=json.load(open(p))
except Exception:
  print(""); sys.exit(0)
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
}

extract_field() {
  local json_path="$1" field="$2"
  python3 - <<PY
import json
p="$json_path"; f="$field"
try:
  d=json.load(open(p))
except Exception:
  print(""); raise SystemExit
for path in [[f], ["doc", f], ["report", f], ["verdict"], ["ok"]]:
  if path[-1] != f and f not in ("verdict","ok"):
    continue
  cur=d; ok=True
  keys = path if path[-1]==f else ([f] if f in d else ["doc",f] if isinstance(d.get("doc"),dict) and f in d["doc"] else ["report",f] if isinstance(d.get("report"),dict) and f in d.get("report",{}) else None)
  if keys is None:
    continue
  cur=d
  for k in keys:
    if isinstance(cur, dict) and k in cur:
      cur=cur[k]
    else:
      ok=False; break
  if ok:
    print(cur if not isinstance(cur, (dict,list)) else json.dumps(cur)); break
PY
}

run_oracle() {
  local mid="$1" tree="$2"
  local oracle="$EVAL_ROOT/${mid}/oracle_assert.py"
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

run_mission() {
  local mid="$1"
  local cwd="$2"
  local objective="$3"
  local extra_flags="${4:-}"
  local store="$LOG_DIR/${mid}.sqlite"
  local art="$TRANSFER_ROOT/art/${mid}_$STAMP"
  local wt="$TRANSFER_ROOT/wt/${mid}_$STAMP"
  mkdir -p "$art" "$wt"
  local cmd_id="m8-transfer-${mid}-${STAMP}"

  echo "=== RUN $mid ===" | tee -a "$LOG_DIR/summary.txt"
  echo "cwd=$cwd" | tee -a "$LOG_DIR/summary.txt"
  echo "command_id=$cmd_id" | tee -a "$LOG_DIR/summary.txt"

  # shellcheck disable=SC2086
  set +e
  "$CLI" project run \
    --store "$store" \
    --project-id "m8_${mid}" \
    --cwd "$cwd" \
    --objective "$objective" \
    --route api \
    --artifact-dir "$art" \
    --worktree "$wt" \
    --command-id "$cmd_id" \
    --max-steps 10 \
    $extra_flags \
    --json > "$LOG_DIR/${mid}_run.json" 2> "$LOG_DIR/${mid}_run.err"
  local rc=$?
  set -e
  echo "cli_exit=$rc" | tee -a "$LOG_DIR/summary.txt"

  local tree
  tree="$(extract_tree "$LOG_DIR/${mid}_run.json")"
  echo "accepted_tree_ref=${tree:-}" | tee -a "$LOG_DIR/summary.txt"
  run_oracle "$mid" "${tree:-}"

  # Persist usage snapshot for receipt
  python3 - <<PY >> "$LOG_DIR/summary.txt"
import json
p="$LOG_DIR/${mid}_run.json"
try:
  d=json.load(open(p))
except Exception as e:
  print("usage_parse_error", e); raise SystemExit
rep=d.get("report", d)
for key in ("verdict","ok","message","accepted_tree_hash","objective_met"):
  if key in d: print(f"{key}={d[key]}")
  elif key in rep: print(f"{key}={rep[key]}")
ubr=rep.get("usage_by_role") or d.get("usage_by_role") or {}
utt=rep.get("usage_by_task") or d.get("usage_by_task") or {}
total=ubr.get("_total", {})
print("usage_by_role_total="+json.dumps(total, sort_keys=True))
print("usage_by_task_keys="+json.dumps(sorted(utt.keys())))
print("provider_calls_this_command="+str(rep.get("provider_calls_this_command", d.get("provider_calls_this_command",""))))
PY
}

# --- Mission A: empty cwd, multi-file unknown (M7 kit) ---
OBJ_A='Je veux un outil Python multi-fichiers pair_diff qui compare deux fichiers texte passés en arguments et affiche sur UNE seule ligne trois entiers séparés par des espaces : nombre de lignes du premier, nombre de lignes du second, nombre de lignes communes exactes. Exemple left 4 lignes / right 3 lignes / 1 commune → "4 3 1". Livrer aussi tests/ et README.md. Python 3 stdlib uniquement.'
mkdir -p "$TRANSFER_ROOT/builder/mission_a"
find "$TRANSFER_ROOT/builder/mission_a" -mindepth 1 -delete 2>/dev/null || true
run_mission mission_a "$TRANSFER_ROOT/builder/mission_a" "$OBJ_A"

# --- Mission B: existing repo modification (M7 kit) ---
SEED_SRC="$TRANSFER_ROOT/builder/mission_b_seed"
SEED_RUN="$TRANSFER_ROOT/builder/mission_b_$STAMP"
rm -rf "$SEED_RUN"
cp -a "$SEED_SRC" "$SEED_RUN"
OBJ_B='Dans ce dépôt Python existant, ajoute formal_greeting(name) qui retourne exactement "Hello, <Name>!" (majuscule initiale) et fais utiliser cette fonction par main.py. Conserve la structure. Vérifie sur l'\''arbre entier.'
run_mission mission_b "$SEED_RUN" "$OBJ_B"

# --- Mission C: unknown JS multi-file, empty cwd ---
OBJ_C='Je veux un outil Node.js multi-fichiers line_merge (stdlib uniquement, aucune dépendance npm) qui compare deux fichiers texte passés en arguments et affiche sur UNE seule ligne trois entiers séparés par des espaces : nombre de lignes non vides du premier, nombre de lignes non vides du second, nombre de lignes non vides communes exactes (égalité après trim). Exemple left 3 non-vides / right 2 / 1 commune → "3 2 1". Livrer aussi test/ et README.md.'
mkdir -p "$TRANSFER_ROOT/builder/mission_c"
find "$TRANSFER_ROOT/builder/mission_c" -mindepth 1 -delete 2>/dev/null || true
run_mission mission_c "$TRANSFER_ROOT/builder/mission_c" "$OBJ_C"

echo "LOG_DIR=$LOG_DIR"
echo "M8_TRANSFER_RUN_DONE"
