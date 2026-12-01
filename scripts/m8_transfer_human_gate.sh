#!/usr/bin/env bash
# M8 Lot F — same unknown mission C with mid-run human gate (Lot D).
# Proves deep path: pause_after_step → approve_step → resume --execute
# without doubling ask_plan costs (usage_by_task.ask_plan stays single).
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
LOG_DIR="$TRANSFER_ROOT/logs/${STAMP}_human_gate"
mkdir -p "$LOG_DIR"

CLI_HASH="$(sha256sum "$CLI" | awk '{print $1}')"
EXP_HASH="$(awk '/nimfactory_cli/{print $1; exit}' "$GEL_DIR/FINGERPRINTS.txt")"
if [[ -n "$EXP_HASH" && "$CLI_HASH" != "$EXP_HASH" ]]; then
  echo "FAIL: CLI fingerprint mismatch" >&2
  exit 3
fi

export NIMFACTORY_ALLOW_NETWORK=1
export NIMFACTORY_MODEL="${NIMFACTORY_MODEL:-gemini-3.8-flash}"

OBJ_C='Je veux un outil Node.js multi-fichiers line_merge (stdlib uniquement, aucune dépendance npm) qui compare deux fichiers texte passés en arguments et affiche sur UNE seule ligne trois entiers séparés par des espaces : nombre de lignes non vides du premier, nombre de lignes non vides du second, nombre de lignes non vides communes exactes (égalité après trim). Exemple left 3 non-vides / right 2 / 1 commune → "3 2 1". Livrer aussi test/ et README.md.'

CWD="$TRANSFER_ROOT/builder/mission_c_gate_$STAMP"
STORE="$LOG_DIR/mission_c_gate.sqlite"
ART="$TRANSFER_ROOT/art/mission_c_gate_$STAMP"
WT="$TRANSFER_ROOT/wt/mission_c_gate_$STAMP"
PID="m8_mission_c_gate"
mkdir -p "$CWD" "$ART" "$WT"
find "$CWD" -mindepth 1 -delete 2>/dev/null || true

echo "=== HUMAN GATE mission_c ===" | tee "$LOG_DIR/summary.txt"
echo "command_id=m8-transfer-c-gate-pause-$STAMP" | tee -a "$LOG_DIR/summary.txt"

set +e
"$CLI" project run \
  --store "$STORE" \
  --project-id "$PID" \
  --cwd "$CWD" \
  --objective "$OBJ_C" \
  --route api \
  --artifact-dir "$ART" \
  --worktree "$WT" \
  --command-id "m8-transfer-c-gate-pause-$STAMP" \
  --max-steps 10 \
  --pause-after-step \
  --json > "$LOG_DIR/pause_run.json" 2> "$LOG_DIR/pause_run.err"
rc_pause=$?
set -e
echo "pause_cli_exit=$rc_pause" | tee -a "$LOG_DIR/summary.txt"

python3 - "$LOG_DIR/pause_run.json" <<'PY' > "$LOG_DIR/pause_extract.json"
import json,sys
d=json.load(open(sys.argv[1]))
rep=d.get("report", d)
doc=d.get("doc", {})
out={
  "verdict": d.get("verdict") or rep.get("verdict"),
  "ok": d.get("ok"),
  "pending_human_gates": doc.get("pending_human_gates") or rep.get("pending_human_gates") or d.get("pending_human_gates") or [],
  "usage_by_task": rep.get("usage_by_task") or d.get("usage_by_task") or doc.get("usage_by_task") or {},
  "usage_by_role": rep.get("usage_by_role") or d.get("usage_by_role") or {},
  "accepted_tree_ref": d.get("accepted_tree_ref") or rep.get("accepted_tree_ref") or doc.get("accepted_tree_ref") or "",
  "plan_version": doc.get("plan_version") or rep.get("plan_version"),
}
print(json.dumps(out, indent=2))
PY
python3 - <<PY
import json
d=json.load(open("$LOG_DIR/pause_extract.json"))
print("pause_verdict="+str(d.get("verdict")))
print("ask_plan_in_usage="+str("ask_plan" in (d.get("usage_by_task") or {})))
gates=d.get("pending_human_gates") or []
print("pending_gates="+str(len(gates)))
if gates:
  print("step_id="+str(gates[0].get("step_id") if isinstance(gates[0], dict) else gates[0]))
PY

# Prefer snapshot for pending gates (authoritative projection)
set +e
"$CLI" project snapshot --store "$STORE" --project-id "$PID" --json \
  > "$LOG_DIR/snapshot_paused.json" 2> "$LOG_DIR/snapshot_paused.err"
set -e

STEP_ID="$(python3 - <<PY
import json
for path in ["$LOG_DIR/snapshot_paused.json", "$LOG_DIR/pause_extract.json", "$LOG_DIR/pause_run.json"]:
  try:
    d=json.load(open(path))
  except Exception:
    continue
  gates = (
    d.get("pending_human_gates")
    or (d.get("doc") or {}).get("pending_human_gates")
    or (d.get("report") or {}).get("pending_human_gates")
    or []
  )
  if gates:
    g=gates[0]
    print(g.get("step_id") if isinstance(g, dict) else g)
    break
PY
)"
echo "approve_step_id=${STEP_ID:-}" | tee -a "$LOG_DIR/summary.txt"
if [[ -z "${STEP_ID:-}" ]]; then
  echo "FAIL: no pending human gate after pause_after_step" | tee -a "$LOG_DIR/summary.txt"
  echo "LOG_DIR=$LOG_DIR"
  exit 5
fi

PLAN_COST_BEFORE="$(python3 - <<PY
import json
d=json.load(open("$LOG_DIR/pause_run.json"))
rep=d.get("report", d)
utt=rep.get("usage_by_task") or d.get("usage_by_task") or {}
ap=utt.get("ask_plan") or {}
# ask_plan may nest roles
total=ap.get("_total") or ap.get("planner") or ap
print(json.dumps(total, sort_keys=True))
PY
)"
echo "ask_plan_usage_before=$PLAN_COST_BEFORE" | tee -a "$LOG_DIR/summary.txt"

set +e
"$CLI" project approve-step \
  --store "$STORE" \
  --project-id "$PID" \
  --step-id "$STEP_ID" \
  --reason "m8-lotF-human-gate-approve" \
  --command-id "m8-transfer-c-gate-approve-$STAMP" \
  --json > "$LOG_DIR/approve.json" 2> "$LOG_DIR/approve.err"
rc_appr=$?
set -e
echo "approve_cli_exit=$rc_appr" | tee -a "$LOG_DIR/summary.txt"

set +e
"$CLI" project resume \
  --store "$STORE" \
  --project-id "$PID" \
  --cwd "$CWD" \
  --artifact-dir "$ART" \
  --worktree "$WT" \
  --execute \
  --command-id "m8-transfer-c-gate-resume-$STAMP" \
  --max-steps 10 \
  --json > "$LOG_DIR/resume_run.json" 2> "$LOG_DIR/resume_run.err"
rc_res=$?
set -e
echo "resume_cli_exit=$rc_res" | tee -a "$LOG_DIR/summary.txt"

python3 - <<PY | tee -a "$LOG_DIR/summary.txt"
import json
d=json.load(open("$LOG_DIR/resume_run.json"))
rep=d.get("report", d)
utt=rep.get("usage_by_task") or d.get("usage_by_task") or {}
ap=utt.get("ask_plan")
print("ask_plan_present_after="+str(ap is not None))
print("ask_plan_usage_after="+json.dumps(ap or {}, sort_keys=True))
# Count ask_plan planner calls if structured
def calls(node):
  if not isinstance(node, dict):
    return None
  if "calls" in node: return node.get("calls")
  if "planner" in node and isinstance(node["planner"], dict):
    return node["planner"].get("calls")
  if "_total" in node and isinstance(node["_total"], dict):
    return node["_total"].get("calls")
  return None
print("ask_plan_calls_after="+str(calls(ap)))
ubr=rep.get("usage_by_role") or {}
print("usage_by_role_total="+json.dumps(ubr.get("_total", {}), sort_keys=True))
print("verdict="+str(d.get("verdict") or rep.get("verdict")))
print("ok="+str(d.get("ok")))
print("objective_met="+str(d.get("objective_met") or rep.get("objective_met") or (d.get("doc") or {}).get("objective_met")))
tree=d.get("accepted_tree_ref") or rep.get("accepted_tree_ref") or (d.get("doc") or {}).get("accepted_tree_ref") or ""
print("accepted_tree_ref="+tree)
open("$LOG_DIR/final_tree.txt","w").write(tree)
PY

TREE="$(cat "$LOG_DIR/final_tree.txt" 2>/dev/null || true)"
if [[ -z "$TREE" ]]; then
  TREE="$(python3 - <<PY
import json
d=json.load(open("$LOG_DIR/resume_run.json"))
for path in (["accepted_tree_ref"], ["report","accepted_tree_ref"], ["doc","accepted_tree_ref"]):
  cur=d; ok=True
  for k in path:
    if isinstance(cur,dict) and k in cur: cur=cur[k]
    else: ok=False; break
  if ok and isinstance(cur,str) and cur:
    print(cur); break
PY
)"
fi

if [[ -n "$TREE" && -d "$TREE" ]]; then
  set +e
  python3 "$EVAL_ROOT/mission_c/oracle_assert.py" "$TREE" > "$LOG_DIR/mission_c_gate_oracle.json"
  echo "oracle_exit=$?" | tee -a "$LOG_DIR/summary.txt"
  set -e
else
  echo '{"ok":false,"reason":"no_accepted_tree"}' > "$LOG_DIR/mission_c_gate_oracle.json"
  echo "oracle_exit=skipped_no_tree" | tee -a "$LOG_DIR/summary.txt"
fi

# Plan-cost doubling check
python3 - <<PY | tee -a "$LOG_DIR/summary.txt"
import json
before=json.loads('''$PLAN_COST_BEFORE''') if '''$PLAN_COST_BEFORE'''.strip().startswith('{') else {}
d=json.load(open("$LOG_DIR/resume_run.json"))
rep=d.get("report", d)
utt=rep.get("usage_by_task") or {}
ap=utt.get("ask_plan") or {}
def calls(node):
  if not isinstance(node, dict):
    return None
  if "calls" in node: return node.get("calls")
  if "planner" in node and isinstance(node["planner"], dict):
    return node["planner"].get("calls")
  if "_total" in node and isinstance(node["_total"], dict):
    return node["_total"].get("calls")
  return None
c_after = calls(ap)
c_before = calls(before) if before else calls(ap)
# Also: ask_plan should appear at most once as a task key; resume must not add a second ask_plan_* task
ask_keys=[k for k in utt if k=="ask_plan" or k.startswith("ask_plan")]
print("ask_plan_task_keys="+json.dumps(ask_keys))
print("plan_calls_before="+str(c_before))
print("plan_calls_after="+str(c_after))
doubled = False
if c_after is not None and c_before is not None and c_after > max(c_before, 1):
  doubled = True
if len(ask_keys) > 1:
  doubled = True
print("plan_cost_doubled="+str(doubled).lower())
PY

echo "LOG_DIR=$LOG_DIR"
echo "M8_TRANSFER_HUMAN_GATE_DONE"
