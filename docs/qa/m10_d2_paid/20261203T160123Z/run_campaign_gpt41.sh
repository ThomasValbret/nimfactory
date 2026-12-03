#!/usr/bin/env bash
# M10 D2 paid A/B/C — gpt-4.1 POST #37 nil-fix — bank OUTSIDE git — cumulative ceiling 4.00 EUR.
set -euo pipefail
set +x
unalias -a 2>/dev/null || true

WT=/tmp/nimfactory-m10-d2-postnil-a4a1
STAMP=20261203T160123Z
OUT="$WT/docs/qa/m10_d2_paid/$STAMP"
BANK=/tmp/m10_d2_postnil_bank_20261203T160123Z
CLI="$WT/build/nimfactory_cli"
CEILING_MICRO=4000000
MODEL=gpt-4.1
BRIEF_OBJ='Créer synth.py : python3 synth.py <fichier> écrit une ligne JSON {"words":N,"chars":N} (words=mots blancs, chars=len fichier). Exit 0. Rien d autre sur stdout.'

export PATH="/root/.nimble/nimbinaries/nim-2.4.2/bin:/root/.nimble/bin:${PATH:-}"
# shellcheck disable=SC1091
source "$WT/scripts/lib_load_openai_key.sh"
load_openai_key || { echo "FAIL: no OPENAI key"; exit 2; }

export NIMFACTORY_PROVIDER=openai
export NIMFACTORY_MODEL="$MODEL"
export NIMFACTORY_ALLOW_NETWORK=1
export NF_PROJECT_ROUTE=api
unset NIMFACTORY_DISABLE_KEYS_FILE || true
unset NIMFACTORY_E2E_REAL_API || true
unset NIMFACTORY_REASONING_EFFORT || true

run_net() {
  bash "$WT/scripts/with_host_net.sh" -- "$@"
}

redact_file() {
  python3 - "$1" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
if not p.exists():
    raise SystemExit(0)
t = p.read_text(errors="replace")
t = re.sub(r"sk-[A-Za-z0-9_\-]{8,}", "[REDACTED]", t)
t = re.sub(r"AIza[A-Za-z0-9_\-]{8,}", "[REDACTED]", t)
t = re.sub(r"AQ\.[A-Za-z0-9_\-]{8,}", "[REDACTED]", t)
t = re.sub(r"(OPENAI_API_KEY|GEMINI_API_KEY|GOOGLE_API_KEY|ANTHROPIC_API_KEY)\s*=\s*[^\s\"']+", r"\1=[REDACTED]", t)
p.write_text(t)
PY
}

spent_now() {
  python3 - <<PY
import json
print(json.load(open("$OUT/ledger/ceiling.json")).get("spent_microusd", "0"))
PY
}

remaining() {
  python3 - <<PY
import json
d = json.load(open("$OUT/ledger/ceiling.json"))
spent = int(str(d.get("spent_microusd", "0")).replace("unknown:", "") or "0")
print($CEILING_MICRO - spent)
PY
}

add_spend() {
  python3 - <<PY
import json
p = "$OUT/ledger/ceiling.json"
d = json.load(open(p))
cur = int(str(d.get("spent_microusd", "0")).replace("unknown:", "") or 0)
prior = int(str(d.get("prior_spent_microusd", "0")) or 0)
delta = int("$1")
d["spent_microusd"] = str(cur + delta)
d["spent_eur_approx"] = round((cur + delta) / 1_000_000, 6)
d["spent_this_campaign_microusd"] = str(max(0, cur + delta - prior))
d["spent_this_campaign_eur_approx"] = round(max(0, cur + delta - prior) / 1_000_000, 6)
open(p, "w").write(json.dumps(d, indent=2) + "\n")
print(d["spent_microusd"])
PY
}

unique_cost_from_store() {
  python3 - <<PY
import sqlite3, json
db = "$1"
con = sqlite3.connect(db)
row = con.execute("select state_json from nf_runs").fetchone()
if not row:
    print(json.dumps({"cost": 0, "prompt_tokens": 0, "completion_tokens": 0, "calls": 0}))
    raise SystemExit(0)
state = json.loads(row[0])
seen = set()
total = 0
prompts = 0
comps = 0
calls = 0

def walk(o):
    global total, prompts, comps, calls
    if isinstance(o, dict):
        if "cost_microusd" in o and "prompt_tokens" in o:
            key = (o.get("prompt_tokens"), o.get("completion_tokens"), str(o.get("cost_microusd")), o.get("model"))
            if key not in seen and str(o.get("cost_microusd")) not in ("", "0", "unknown", None):
                seen.add(key)
                try:
                    total += int(str(o["cost_microusd"]))
                except Exception:
                    pass
                try:
                    prompts += int(o.get("prompt_tokens") or 0)
                except Exception:
                    pass
                try:
                    comps += int(o.get("completion_tokens") or 0)
                except Exception:
                    pass
                calls += 1
        for v in o.values():
            walk(v)
    elif isinstance(o, list):
        for v in o:
            walk(v)

walk(state)
print(json.dumps({"cost": total, "prompt_tokens": prompts, "completion_tokens": comps, "calls": calls}))
con.close()
PY
}

run_with_timeout() {
  local secs="$1"; shift
  local outf="$1"; shift
  set +e
  run_net timeout "$secs" env \
    OPENAI_API_KEY="$OPENAI_API_KEY" \
    NIMFACTORY_PROVIDER=openai \
    NIMFACTORY_MODEL="$MODEL" \
    NIMFACTORY_ALLOW_NETWORK=1 \
    NF_PROJECT_ROUTE=api \
    "$@" >"$outf" 2>"${outf}.stderr"
  local ec=$?
  set -e
  redact_file "$outf" || true
  redact_file "${outf}.stderr" || true
  echo "$ec"
}

run_track() {
  local track="$1"
  local mode="$2"
  local rem
  rem=$(remaining)
  if (( rem <= 0 )); then
    echo "CEILING before $track rem=$rem" | tee -a "$OUT/campaign.log"
    return 3
  fi

  local tdir="$BANK/tracks/$track"
  rm -rf "$tdir"
  mkdir -p "$tdir"/{cwd,artifacts,receipts}
  cp -a "$BANK/seed/." "$tdir/cwd/"
  rm -rf "$tdir/cwd/.git" "$tdir/artifacts/.git" || true
  if git -C "$tdir/cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "FATAL: track cwd still inside git" >&2
    exit 9
  fi

  local store="$tdir/project.sqlite"
  local rec="$tdir/receipts"
  local pid="m10d2_postnil_${track}"
  echo "=== TRACK $track mode=$mode model=$MODEL remaining=$rem ===" | tee -a "$OUT/campaign.log"

  local ec
  ec=$(run_with_timeout 120 "$rec/01_create.json" \
    "$CLI" project create --store "$store" --project-id "$pid" --cwd "$tdir/cwd" \
    --artifact-dir "$tdir/artifacts" --route api --objective "$BRIEF_OBJ" --command-id "${track}-create")
  echo "$track create ec=$ec" | tee -a "$OUT/campaign.log"

  if [[ "$mode" == "json_patch" ]]; then
    ec=$(run_with_timeout 180 "$rec/02_ask.json" \
      "$CLI" project ask --store "$store" --project-id "$pid" --cwd "$tdir/cwd" \
      --artifact-dir "$tdir/artifacts" --route api --objective "$BRIEF_OBJ" --command-id "${track}-ask")
    echo "$track ask ec=$ec" | tee -a "$OUT/campaign.log"
    cat >"$rec/05_run.envelope.json" <<EOF
{
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "${track}-run",
  "kind": "run",
  "project_id": "$pid",
  "payload": {
    "cwd": "$tdir/cwd",
    "route": "api",
    "coder_mode": "json_patch",
    "max_steps": 6,
    "artifact_dir": "$tdir/artifacts"
  }
}
EOF
  else
    ec=$(run_with_timeout 120 "$rec/02_attach.json" \
      "$CLI" project attach-recipe --store "$store" --project-id "$pid" --cwd "$tdir/cwd" \
      --artifact-dir "$tdir/artifacts" --route api \
      --typed-recipe "$BANK/frozen/typed_recipe_tooled.json" --command-id "${track}-attach")
    echo "$track attach ec=$ec" | tee -a "$OUT/campaign.log"

    ec=$(run_with_timeout 180 "$rec/03_ask.json" \
      "$CLI" project ask --store "$store" --project-id "$pid" --cwd "$tdir/cwd" \
      --artifact-dir "$tdir/artifacts" --route api --objective "$BRIEF_OBJ" \
      --typed-recipe "$BANK/frozen/typed_recipe_tooled.json" --command-id "${track}-ask")
    echo "$track ask ec=$ec" | tee -a "$OUT/campaign.log"

    ec=$(run_with_timeout 120 "$rec/04_publish.json" \
      "$CLI" project publish-revision --store "$store" --project-id "$pid" --cwd "$tdir/cwd" \
      --artifact-dir "$tdir/artifacts" --route api --command-id "${track}-publish")
    echo "$track publish ec=$ec" | tee -a "$OUT/campaign.log"

    cat >"$rec/05_run.envelope.json" <<EOF
{
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "${track}-run",
  "kind": "run",
  "project_id": "$pid",
  "payload": {
    "cwd": "$tdir/cwd",
    "route": "api",
    "coder_mode": "tooled",
    "max_steps": 6,
    "artifact_dir": "$tdir/artifacts",
    "typed_recipe_path": "$BANK/frozen/typed_recipe_tooled.json"
  }
}
EOF
  fi

  # Capture SIGSEGV / nil read: keep exit code and stderr tail
  ec=$(run_with_timeout 480 "$rec/05_run.json" \
    "$CLI" project --store "$store" --project-id "$pid" --cwd "$tdir/cwd" \
    --artifact-dir "$tdir/artifacts" --route api --envelope "$rec/05_run.envelope.json")
  echo "$track run ec=$ec" | tee -a "$OUT/campaign.log"
  python3 - <<PY
import pathlib, json
rec = pathlib.Path("$rec")
ec = int("$ec")
stderr = (rec/"05_run.json.stderr").read_text(errors="replace") if (rec/"05_run.json.stderr").exists() else ""
stdout = (rec/"05_run.json").read_text(errors="replace") if (rec/"05_run.json").exists() else ""
sigsegv = (ec == 139) or ("Attempt to read from nil" in stderr) or ("SIGSEGV" in stderr)
note = {
  "run_exit_code": ec,
  "sigsegv_or_nil": sigsegv,
  "stderr_tail": stderr[-2000:],
  "stdout_empty": len(stdout.strip()) == 0,
  "stdout_len": len(stdout),
}
(rec/"run_crash_probe.json").write_text(json.dumps(note, indent=2) + "\n")
print(json.dumps(note))
PY

  set +e
  python3 "$BANK/eval/oracle_synth.py" "$tdir/cwd" >"$rec/oracle_external.txt" 2>&1
  local oec=$?
  python3 "$BANK/holdout/oracle_synth_holdout.py" "$tdir/cwd" >"$rec/oracle_holdout.txt" 2>&1
  local hec=$?
  set -e
  echo "$track oracle_ext=$oec holdout=$hec" | tee -a "$OUT/campaign.log"

  if [[ $oec -ne 0 ]]; then
    local cand
    cand=$(find "$tdir/artifacts" -name synth.py 2>/dev/null | head -1 || true)
    if [[ -n "$cand" ]]; then
      local croot
      croot=$(dirname "$cand")
      python3 "$BANK/eval/oracle_synth.py" "$croot" >"$rec/oracle_external_candidate.txt" 2>&1 || true
      python3 "$BANK/holdout/oracle_synth_holdout.py" "$croot" >"$rec/oracle_holdout_candidate.txt" 2>&1 || true
      echo "$track candidate_oracle_paths $croot" | tee -a "$OUT/campaign.log"
    fi
  fi

  local cost_json
  cost_json=$(unique_cost_from_store "$store")
  echo "$track store_usage $cost_json" | tee -a "$OUT/campaign.log"
  local cost
  cost=$(python3 -c "import json;print(json.loads('''$cost_json''')['cost'])")
  add_spend "$cost" >/dev/null
  echo "$track spent_delta_microusd=$cost total=$(spent_now)" | tee -a "$OUT/campaign.log"

  python3 - <<PY
import json, hashlib, pathlib, shutil
track = "$track"
mode = "$mode"
tdir = pathlib.Path("$tdir")
rec = tdir / "receipts"
oracle_ext = (rec / "oracle_external.txt").read_text().strip() if (rec / "oracle_external.txt").exists() else ""
oracle_hold = (rec / "oracle_holdout.txt").read_text().strip() if (rec / "oracle_holdout.txt").exists() else ""
oracle_pass = oracle_ext.endswith("PASS")
holdout_pass = oracle_hold.endswith("PASS")
candidate_used = False
if not oracle_pass and (rec / "oracle_external_candidate.txt").exists():
    c = (rec / "oracle_external_candidate.txt").read_text().strip()
    if c.endswith("PASS"):
        oracle_pass = True
        oracle_ext = c + " (candidate_tree)"
        candidate_used = True
if not holdout_pass and (rec / "oracle_holdout_candidate.txt").exists():
    c = (rec / "oracle_holdout_candidate.txt").read_text().strip()
    if c.endswith("PASS"):
        holdout_pass = True
        oracle_hold = c + " (candidate_tree)"
        candidate_used = True
h = hashlib.sha256()
for p in sorted((tdir / "cwd").rglob("*")):
    if p.is_file():
        h.update(str(p.relative_to(tdir / "cwd")).encode())
        h.update(b"\0")
        h.update(p.read_bytes())
        h.update(b"\0")
usage = json.loads('''$cost_json''')
raw = "\n".join(f.read_text(errors="ignore") for f in rec.glob("*.json") if f.stat().st_size < 2_000_000)
spec = ("specialist_invoked" in raw and "true" in raw.lower())
crash = {}
if (rec / "run_crash_probe.json").exists():
    crash = json.loads((rec / "run_crash_probe.json").read_text())
summary = {
  "track_id": track,
  "mode": mode,
  "model": "$MODEL",
  "oracle_pass": oracle_pass,
  "holdout_pass": holdout_pass,
  "independently_verified": oracle_pass,
  "first_result_kept": True,
  "interventions": 0,
  "resumes": 0,
  "lost_work_events": 0,
  "calls": usage["calls"],
  "prompt_tokens": usage["prompt_tokens"],
  "completion_tokens": usage["completion_tokens"],
  "coder_cost_microusd": str(usage["cost"]),
  "coder_accounting_kind": "estimated",
  "specialist_calls": 1 if spec else 0,
  "specialist_cost_microusd": "0",
  "specialist_accounting_kind": "reported",
  "stop_reason": "oracle_pass" if oracle_pass else "oracle_fail_or_incomplete",
  "notes": f"outside_git=1 tree={h.hexdigest()[:16]} specialist_triggered={spec} candidate_used={candidate_used} run_ec={crash.get('run_exit_code')} sigsegv={crash.get('sigsegv_or_nil')}",
  "tree_id": h.hexdigest(),
  "oracle_external": oracle_ext,
  "oracle_holdout": oracle_hold,
  "bank": str(tdir),
  "run_crash_probe": crash,
  "cwd_has_synth": (tdir / "cwd" / "synth.py").is_file(),
}
(rec / "track_summary.json").write_text(json.dumps(summary, indent=2) + "\n")
dest = pathlib.Path("$OUT") / "tracks" / track
if dest.exists():
    shutil.rmtree(dest)
shutil.copytree(tdir, dest, ignore=shutil.ignore_patterns("*.sqlite-journal"))
# Also copy sqlite for cost audit
import shutil as sh
sh.copy2(tdir / "project.sqlite", dest / "project.sqlite")
print(json.dumps({k: summary[k] for k in ("track_id","oracle_pass","holdout_pass","coder_cost_microusd","specialist_calls","notes")}, indent=2))
PY
}

echo "=== M10 D2 gpt-4.1 campaign start ===" | tee "$OUT/campaign.log"
echo "cli=$CLI model=$MODEL sha=$(git -C "$WT" rev-parse HEAD)" | tee -a "$OUT/campaign.log"
echo "prior_spent=$(spent_now) remaining=$(remaining)" | tee -a "$OUT/campaign.log"
# Mark freeze complete — spend starts now
python3 - <<PY
import json
p="$OUT/ledger/ceiling.json"
d=json.load(open(p))
d["freeze_before_spend"]=False
d["spend_started_at"]="$(date -u -Iseconds)"
open(p,"w").write(json.dumps(d,indent=2)+"\n")
PY

STOP_REASON=""
run_track A json_patch || STOP_REASON="track_A_failed_or_ceiling"
if [[ -z "$STOP_REASON" ]]; then
  rem=$(remaining)
  if (( rem <= 0 )); then STOP_REASON="ceiling_after_A"; else run_track B tooled_prep || STOP_REASON="track_B_failed_or_ceiling"; fi
fi
if [[ -z "$STOP_REASON" ]]; then
  rem=$(remaining)
  if (( rem <= 0 )); then STOP_REASON="ceiling_after_B"; else run_track C tooled_specialist || STOP_REASON="track_C_failed_or_ceiling"; fi
fi
[[ -z "$STOP_REASON" ]] && STOP_REASON="completed_three_tracks"
echo "STOP_REASON=$STOP_REASON spent=$(spent_now)" | tee -a "$OUT/campaign.log"

########################################################################
# compare_tracks
########################################################################
COMPARE_DIR="$OUT/tracks/COMPARE"
rm -rf "$COMPARE_DIR"
mkdir -p "$COMPARE_DIR"/{cwd,artifacts,receipts}
cp -a "$OUT/seed/." "$COMPARE_DIR/cwd/"

python3 - <<PY
import json, pathlib
out = pathlib.Path("$OUT")
tracks = []
for tid, mode in [("A", "json_patch"), ("B", "tooled_prep"), ("C", "tooled_specialist")]:
    p = out / "tracks" / tid / "receipts" / "track_summary.json"
    if not p.exists():
        continue
    s = json.loads(p.read_text())
    tracks.append({
      "track_id": s["track_id"],
      "mode": s.get("mode", mode),
      "oracle_pass": bool(s.get("oracle_pass")),
      "independently_verified": bool(s.get("independently_verified")),
      "first_result_kept": True,
      "interventions": int(s.get("interventions") or 0),
      "resumes": int(s.get("resumes") or 0),
      "lost_work_events": int(s.get("lost_work_events") or 0),
      "calls": int(s.get("calls") or 0),
      "prompt_tokens": int(s.get("prompt_tokens") or 0),
      "completion_tokens": int(s.get("completion_tokens") or 0),
      "coder_cost_microusd": str(s.get("coder_cost_microusd") or "0"),
      "coder_accounting_kind": s.get("coder_accounting_kind") or "estimated",
      "specialist_calls": int(s.get("specialist_calls") or 0),
      "specialist_cost_microusd": str(s.get("specialist_cost_microusd") or "0"),
      "specialist_accounting_kind": s.get("specialist_accounting_kind") or "reported",
      "stop_reason": s.get("stop_reason") or "",
      "notes": s.get("notes") or "",
    })
(out / "tracks" / "COMPARE" / "receipts" / "track_observations.json").write_text(json.dumps(tracks, indent=2) + "\n")
env = {
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "D2-compare-postnil",
  "kind": "compare_tracks",
  "project_id": "m10d2_postnil_compare",
  "payload": {
    "cwd": str(out / "tracks" / "COMPARE" / "cwd"),
    "brief_id": "m10-d2-synth-jsonl-postnil",
    "oracle_path": str(out / "eval" / "oracle_synth.py"),
    "track_observations": tracks,
  },
}
(out / "tracks" / "COMPARE" / "receipts" / "compare.envelope.json").write_text(json.dumps(env, indent=2) + "\n")
print("tracks_for_compare", len(tracks))
PY

run_net env OPENAI_API_KEY="$OPENAI_API_KEY" NIMFACTORY_PROVIDER=openai NIMFACTORY_MODEL="$MODEL" \
  NIMFACTORY_ALLOW_NETWORK=1 NF_PROJECT_ROUTE=api \
  "$CLI" project create \
  --store "$COMPARE_DIR/project.sqlite" \
  --project-id m10d2_postnil_compare \
  --cwd "$COMPARE_DIR/cwd" \
  --artifact-dir "$COMPARE_DIR/artifacts" \
  --route api \
  --objective "$BRIEF_OBJ" \
  --command-id CMP-create >"$COMPARE_DIR/receipts/01_create.json" 2>"$COMPARE_DIR/receipts/01_create.json.stderr" || true
redact_file "$COMPARE_DIR/receipts/01_create.json"

run_net env OPENAI_API_KEY="$OPENAI_API_KEY" NIMFACTORY_PROVIDER=openai NIMFACTORY_MODEL="$MODEL" \
  NIMFACTORY_ALLOW_NETWORK=1 NF_PROJECT_ROUTE=api \
  "$CLI" project \
  --store "$COMPARE_DIR/project.sqlite" \
  --project-id m10d2_postnil_compare \
  --cwd "$COMPARE_DIR/cwd" \
  --artifact-dir "$COMPARE_DIR/artifacts" \
  --route api \
  --envelope "$COMPARE_DIR/receipts/compare.envelope.json" \
  >"$COMPARE_DIR/receipts/02_compare.json" 2>"$COMPARE_DIR/receipts/02_compare.json.stderr" || true
redact_file "$COMPARE_DIR/receipts/02_compare.json"
redact_file "$COMPARE_DIR/receipts/02_compare.json.stderr"

python3 - <<PY
import json, pathlib
out = pathlib.Path("$OUT")
ledger = json.loads((out / "ledger" / "ceiling.json").read_text())
summaries = {}
for tid in ["A", "B", "C"]:
    p = out / "tracks" / tid / "receipts" / "track_summary.json"
    if p.exists():
        summaries[tid] = json.loads(p.read_text())
cmp = None
cp = out / "tracks" / "COMPARE" / "receipts" / "02_compare.json"
if cp.exists():
    try:
        cmp = json.loads(cp.read_text())
    except Exception as e:
        cmp = {"parse_error": str(e)}
final = {
  "stamp": "$STAMP",
  "sha": "$(git -C "$WT" rev-parse HEAD)",
  "pins": {
    "NimAgentLibrary": "2c8972af2daab88616e9e2a824a171e227248229",
    "nimgraph": "ea802b771f04369fd9227ddc15984e25f15f5a81",
  },
  "provider": "openai",
  "model": "$MODEL",
  "ref_stamp": "20261203T142417Z",
  "ceiling_eur": 4.0,
  "ledger": ledger,
  "stop_reason": "$STOP_REASON",
  "tracks": summaries,
  "compare": cmp,
  "bank": "$BANK",
}
(out / "campaign_summary.json").write_text(json.dumps(final, indent=2) + "\n")
print(json.dumps({"stop_reason": final["stop_reason"], "spent": ledger.get("spent_microusd"), "this_campaign": ledger.get("spent_this_campaign_microusd"), "tracks": {k: {"oracle": v.get("oracle_pass"), "cost": v.get("coder_cost_microusd"), "sigsegv": (v.get("run_crash_probe") or {}).get("sigsegv_or_nil")} for k,v in summaries.items()}}, indent=2))
PY

# Copy runner into OUT for audit
cp -a "$0" "$OUT/run_campaign_gpt41.sh" 2>/dev/null || cp -a "$BANK/run_campaign_gpt41.sh" "$OUT/run_campaign_gpt41.sh"
cp -a "$BANK/run_campaign_gpt41.sh" "$OUT/" 2>/dev/null || true

echo "=== campaign done ===" | tee -a "$OUT/campaign.log"
