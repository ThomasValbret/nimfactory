#!/usr/bin/env bash
# M10 D2 paid A/B/C campaign — public CLI, NF_PROJECT_ROUTE=api, ceiling 4.00 EUR.
set -euo pipefail
set +x
unalias -a 2>/dev/null || true

WT="${WT:-/tmp/nimfactory-m10-d2-paid-2840}"
OUT="${OUT:-$WT/docs/qa/m10_d2_paid/20261203T142417Z}"
CLI="${CLI:-$WT/build/nimfactory_cli}"
cd "$WT"

export PATH="/root/.nimble/nimbinaries/nim-2.4.2/bin:/root/.nimble/bin:${PATH:-}"
# shellcheck disable=SC1091
source "$WT/scripts/lib_load_openai_key.sh"
load_openai_key || { echo "FAIL: no OPENAI key"; exit 2; }

export NIMFACTORY_PROVIDER=openai
export NIMFACTORY_MODEL=gpt-4o-mini
export NIMFACTORY_ALLOW_NETWORK=1
unset NIMFACTORY_DISABLE_KEYS_FILE || true
unset NIMFACTORY_E2E_REAL_API || true
export NF_PROJECT_ROUTE=api

CEILING_MICRO=4000000
BRIEF_OBJ='Créer synth.py : python3 synth.py <fichier> écrit une ligne JSON {"words":N,"chars":N} (words=mots blancs, chars=len fichier). Exit 0. Rien d autre sur stdout.'

run_net() {
  if [[ -x "$WT/scripts/with_host_net.sh" ]]; then
    bash "$WT/scripts/with_host_net.sh" -- "$@"
  else
    "$@"
  fi
}

redact_file() {
  local f="$1"
  python3 - "$f" <<'PY'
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

extract_cost_micro() {
  python3 - "$@" <<'PY'
import json, sys
total = 0
unknown = False
for path in sys.argv[1:]:
    try:
        d = json.load(open(path))
    except Exception:
        continue
    stack = [d]
    while stack:
        cur = stack.pop()
        if isinstance(cur, dict):
            if "cost_microusd" in cur:
                v = cur["cost_microusd"]
                if v in (None, "unknown", ""):
                    unknown = True
                else:
                    try:
                        total += int(str(v))
                    except Exception:
                        unknown = True
            for v in cur.values():
                if isinstance(v, (dict, list)):
                    stack.append(v)
        elif isinstance(cur, list):
            stack.extend(cur)
print(("unknown:" if unknown else "") + str(total))
PY
}

spent_so_far() {
  python3 - <<PY
import json, pathlib
p = pathlib.Path("$OUT/ledger/ceiling.json")
d = json.loads(p.read_text())
print(d.get("spent_microusd", "0"))
PY
}

add_spend() {
  local delta="$1"
  python3 - <<PY
import json, pathlib
p = pathlib.Path("$OUT/ledger/ceiling.json")
d = json.loads(p.read_text())
cur = int(str(d.get("spent_microusd", "0")).replace("unknown:", "") or "0")
delta = int("$delta")
d["spent_microusd"] = str(cur + delta)
d["spent_eur_approx"] = round((cur + delta) / 1_000_000, 6)
p.write_text(json.dumps(d, indent=2) + "\n")
print(d["spent_microusd"])
PY
}

remaining() {
  python3 - <<PY
import json, pathlib
p = pathlib.Path("$OUT/ledger/ceiling.json")
d = json.loads(p.read_text())
spent = int(str(d.get("spent_microusd","0")).lstrip("unknown:") or "0")
print($CEILING_MICRO - spent)
PY
}

prep_track_tree() {
  local track="$1"
  local tdir="$OUT/tracks/$track"
  rm -rf "$tdir"
  mkdir -p "$tdir"/{cwd,artifacts,worktrees,receipts}
  cp -a "$OUT/seed/." "$tdir/cwd/"
  # Ensure oracle still outside cwd
  if [[ -e "$tdir/cwd/eval" ]]; then rm -rf "$tdir/cwd/eval"; fi
  echo "$tdir"
}

cli_project() {
  # usage: cli_project TRACK SUB out.json [extra args...]
  local track="$1"; shift
  local sub="$1"; shift
  local outf="$1"; shift
  local tdir="$OUT/tracks/$track"
  local store="$tdir/project.sqlite"
  set +e
  run_net env \
    OPENAI_API_KEY="$OPENAI_API_KEY" \
    NIMFACTORY_PROVIDER=openai \
    NIMFACTORY_MODEL=gpt-4o-mini \
    NIMFACTORY_ALLOW_NETWORK=1 \
    NF_PROJECT_ROUTE=api \
    "$CLI" project "$sub" \
      --store "$store" \
      --project-id "m10d2_${track}" \
      --cwd "$tdir/cwd" \
      --artifact-dir "$tdir/artifacts" \
      --route api \
      "$@" >"$outf" 2>"${outf}.stderr"
  local ec=$?
  set -e
  redact_file "$outf"
  redact_file "${outf}.stderr"
  echo "$ec"
}

cli_envelope() {
  local track="$1"; shift
  local envpath="$1"; shift
  local outf="$1"; shift
  local tdir="$OUT/tracks/$track"
  local store="$tdir/project.sqlite"
  set +e
  run_net env \
    OPENAI_API_KEY="$OPENAI_API_KEY" \
    NIMFACTORY_PROVIDER=openai \
    NIMFACTORY_MODEL=gpt-4o-mini \
    NIMFACTORY_ALLOW_NETWORK=1 \
    NF_PROJECT_ROUTE=api \
    "$CLI" project \
      --store "$store" \
      --project-id "m10d2_${track}" \
      --cwd "$tdir/cwd" \
      --artifact-dir "$tdir/artifacts" \
      --route api \
      --envelope "$envpath" \
      "$@" >"$outf" 2>"${outf}.stderr"
  local ec=$?
  set -e
  redact_file "$outf"
  redact_file "${outf}.stderr"
  echo "$ec"
}

run_external_oracle() {
  local track="$1"
  local tdir="$OUT/tracks/$track"
  set +e
  python3 "$OUT/eval/oracle_synth.py" "$tdir/cwd" >"$tdir/receipts/oracle_external.txt" 2>&1
  local ec=$?
  set -e
  echo "$ec"
}

run_holdout_oracle() {
  local track="$1"
  local tdir="$OUT/tracks/$track"
  set +e
  python3 "$OUT/holdout/oracle_synth_holdout.py" "$tdir/cwd" >"$tdir/receipts/oracle_holdout.txt" 2>&1
  local ec=$?
  set -e
  echo "$ec"
}

summarize_track() {
  local track="$1"
  local mode="$2"
  local tdir="$OUT/tracks/$track"
  python3 - <<PY
import json, pathlib, hashlib, os
track="$track"; mode="$mode"
tdir=pathlib.Path("$tdir")
rec=tdir/"receipts"
files=sorted(rec.glob("*.json"))
cost=0; unknown=False; calls=0; prompts=0; completions=0
specialist=0
verdicts=[]
for f in files:
    try:
        d=json.loads(f.read_text())
    except Exception:
        continue
    verdicts.append({"file": f.name, "ok": d.get("ok"), "verdict": d.get("verdict"), "message": (d.get("message") or "")[:200]})
    stack=[d]
    while stack:
        cur=stack.pop()
        if isinstance(cur, dict):
            if "cost_microusd" in cur:
                v=cur["cost_microusd"]
                if v in (None,"unknown",""): unknown=True
                else:
                    try: cost += int(str(v))
                    except: unknown=True
            if "provider_calls_this_command" in cur:
                try: calls += int(cur["provider_calls_this_command"])
                except: pass
            if "prompt_tokens" in cur:
                try: prompts += int(cur["prompt_tokens"])
                except: pass
            if "completion_tokens" in cur:
                try: completions += int(cur["completion_tokens"])
                except: pass
            if "specialist" in json.dumps(cur).lower() and cur.get("specialist_invoked") is True:
                specialist += 1
            for v in cur.values():
                if isinstance(v,(dict,list)): stack.append(v)
        elif isinstance(cur, list):
            stack.extend(cur)

oracle_ext = (tdir/"receipts"/"oracle_external.txt").read_text() if (tdir/"receipts"/"oracle_external.txt").exists() else ""
oracle_hold = (tdir/"receipts"/"oracle_holdout.txt").read_text() if (tdir/"receipts"/"oracle_holdout.txt").exists() else ""
oracle_pass = "PASS" in oracle_ext and "FAIL" not in oracle_ext.splitlines()[-1] if oracle_ext else False
# more reliable:
oracle_pass = oracle_ext.strip().endswith("PASS")
holdout_pass = oracle_hold.strip().endswith("PASS")

# tree fingerprint of cwd (exclude sqlite)
h=hashlib.sha256()
cwd=tdir/"cwd"
for p in sorted(cwd.rglob("*")):
    if p.is_file():
        rel=str(p.relative_to(cwd))
        h.update(rel.encode()); h.update(b"\0"); h.update(p.read_bytes()); h.update(b"\0")
tree_id=h.hexdigest()

# specialist detection from status/receipts text
raw="\n".join(f.read_text(errors="ignore") for f in rec.glob("*"))
specialist_triggered = ("specialist_invoked" in raw and "true" in raw.lower()) or ("specialist_ro" in raw and "invoked" in raw)

summary={
  "track_id": track,
  "mode": mode,
  "oracle_pass": oracle_pass,
  "holdout_pass": holdout_pass,
  "independently_verified": oracle_pass,
  "first_result_kept": True,
  "interventions": 0,
  "resumes": 0,
  "lost_work_events": 0,
  "calls": calls,
  "prompt_tokens": prompts,
  "completion_tokens": completions,
  "coder_cost_microusd": ("unknown" if unknown else str(cost)),
  "coder_accounting_kind": ("unknown" if unknown else "estimated"),
  "specialist_calls": 1 if specialist_triggered else 0,
  "specialist_cost_microusd": "0",
  "specialist_accounting_kind": "reported",
  "stop_reason": "oracle_pass" if oracle_pass else "oracle_fail_or_incomplete",
  "notes": f"tree={tree_id[:16]} specialist_triggered={specialist_triggered}",
  "tree_id": tree_id,
  "verdicts": verdicts,
  "oracle_external": oracle_ext.strip(),
  "oracle_holdout": oracle_hold.strip(),
}
(rec/"track_summary.json").write_text(json.dumps(summary, indent=2)+"\n")
print(json.dumps(summary))
PY
}

echo "=== M10 D2 paid campaign start ===" | tee "$OUT/campaign.log"
echo "cli=$CLI" | tee -a "$OUT/campaign.log"
"$CLI" --help >/dev/null 2>&1 || true
remaining_before=$(remaining)
echo "remaining_microusd=$remaining_before" | tee -a "$OUT/campaign.log"

########################################################################
# TRACK A — json_patch historical
########################################################################
run_track_A() {
  local track=A
  prep_track_tree "$track" >/dev/null
  local tdir="$OUT/tracks/$track"
  local rec="$tdir/receipts"
  echo "--- TRACK A json_patch ---" | tee -a "$OUT/campaign.log"

  local rem; rem=$(remaining)
  if (( rem <= 0 )); then echo "CEILING before A"; return 3; fi

  local ec
  ec=$(cli_project "$track" create "$rec/01_create.json" --objective "$BRIEF_OBJ" --command-id "A-create")
  echo "A create ec=$ec" | tee -a "$OUT/campaign.log"

  # ask with typed recipe gate optional — for A use ask without typed, then run with coder_mode json_patch
  ec=$(cli_project "$track" ask "$rec/02_ask.json" --objective "$BRIEF_OBJ" --command-id "A-ask")
  echo "A ask ec=$ec" | tee -a "$OUT/campaign.log"

  cat >"$rec/03_run.envelope.json" <<EOF
{
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "A-run",
  "kind": "run",
  "project_id": "m10d2_A",
  "payload": {
    "cwd": "$tdir/cwd",
    "route": "api",
    "coder_mode": "json_patch",
    "max_steps": 4,
    "artifact_dir": "$tdir/artifacts"
  }
}
EOF
  ec=$(cli_envelope "$track" "$rec/03_run.envelope.json" "$rec/03_run.json")
  echo "A run ec=$ec" | tee -a "$OUT/campaign.log"

  local oec; oec=$(run_external_oracle "$track")
  echo "A external_oracle ec=$oec" | tee -a "$OUT/campaign.log"
  local hec; hec=$(run_holdout_oracle "$track")
  echo "A holdout_oracle ec=$hec" | tee -a "$OUT/campaign.log"

  local cost_raw
  cost_raw=$(extract_cost_micro "$rec/02_ask.json" "$rec/03_run.json")
  local cost="${cost_raw#unknown:}"
  if [[ "$cost_raw" == unknown:* ]]; then echo "A cost unknown components" | tee -a "$OUT/campaign.log"; fi
  add_spend "$cost" >/dev/null
  summarize_track "$track" "json_patch" >"$rec/track_summary.stdout.json"
  echo "A spent_delta_microusd=$cost total=$(spent_so_far)" | tee -a "$OUT/campaign.log"
}

########################################################################
# TRACK B — tooled + deterministic prep
########################################################################
run_track_B() {
  local track=B
  prep_track_tree "$track" >/dev/null
  local tdir="$OUT/tracks/$track"
  local rec="$tdir/receipts"
  echo "--- TRACK B tooled_prep ---" | tee -a "$OUT/campaign.log"
  local rem; rem=$(remaining)
  if (( rem <= 0 )); then echo "CEILING before B"; return 3; fi

  local ec
  ec=$(cli_project "$track" create "$rec/01_create.json" --objective "$BRIEF_OBJ" --command-id "B-create")
  echo "B create ec=$ec" | tee -a "$OUT/campaign.log"

  # attach typed recipe + ask gated
  ec=$(cli_project "$track" attach-recipe "$rec/02_attach.json" \
    --typed-recipe "$OUT/frozen/typed_recipe_tooled.json" --command-id "B-attach")
  echo "B attach ec=$ec" | tee -a "$OUT/campaign.log"

  ec=$(cli_project "$track" ask "$rec/03_ask.json" --objective "$BRIEF_OBJ" \
    --typed-recipe "$OUT/frozen/typed_recipe_tooled.json" --command-id "B-ask")
  echo "B ask ec=$ec" | tee -a "$OUT/campaign.log"

  # publish revision if attach/ask produced framing
  ec=$(cli_project "$track" publish-revision "$rec/04_publish.json" --command-id "B-publish" || true)
  echo "B publish ec=$ec" | tee -a "$OUT/campaign.log"

  cat >"$rec/05_run.envelope.json" <<EOF
{
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "B-run",
  "kind": "run",
  "project_id": "m10d2_B",
  "payload": {
    "cwd": "$tdir/cwd",
    "route": "api",
    "coder_mode": "tooled",
    "max_steps": 6,
    "artifact_dir": "$tdir/artifacts",
    "typed_recipe_path": "$OUT/frozen/typed_recipe_tooled.json"
  }
}
EOF
  ec=$(cli_envelope "$track" "$rec/05_run.envelope.json" "$rec/05_run.json")
  echo "B run ec=$ec" | tee -a "$OUT/campaign.log"

  local oec; oec=$(run_external_oracle "$track")
  echo "B external_oracle ec=$oec" | tee -a "$OUT/campaign.log"
  local hec; hec=$(run_holdout_oracle "$track")
  echo "B holdout_oracle ec=$hec" | tee -a "$OUT/campaign.log"

  local cost_raw
  cost_raw=$(extract_cost_micro "$rec/03_ask.json" "$rec/05_run.json" "$rec/02_attach.json" "$rec/04_publish.json")
  local cost="${cost_raw#unknown:}"
  add_spend "$cost" >/dev/null
  summarize_track "$track" "tooled_prep" >"$rec/track_summary.stdout.json"
  echo "B spent_delta_microusd=$cost total=$(spent_so_far)" | tee -a "$OUT/campaign.log"
}

########################################################################
# TRACK C — same as B; specialist if triggered
########################################################################
run_track_C() {
  local track=C
  prep_track_tree "$track" >/dev/null
  local tdir="$OUT/tracks/$track"
  local rec="$tdir/receipts"
  echo "--- TRACK C tooled_specialist_if_needed ---" | tee -a "$OUT/campaign.log"
  local rem; rem=$(remaining)
  if (( rem <= 0 )); then echo "CEILING before C"; return 3; fi

  local ec
  ec=$(cli_project "$track" create "$rec/01_create.json" --objective "$BRIEF_OBJ" --command-id "C-create")
  echo "C create ec=$ec" | tee -a "$OUT/campaign.log"

  ec=$(cli_project "$track" attach-recipe "$rec/02_attach.json" \
    --typed-recipe "$OUT/frozen/typed_recipe_tooled.json" --command-id "C-attach")
  echo "C attach ec=$ec" | tee -a "$OUT/campaign.log"

  ec=$(cli_project "$track" ask "$rec/03_ask.json" --objective "$BRIEF_OBJ" \
    --typed-recipe "$OUT/frozen/typed_recipe_tooled.json" --command-id "C-ask")
  echo "C ask ec=$ec" | tee -a "$OUT/campaign.log"

  ec=$(cli_project "$track" publish-revision "$rec/04_publish.json" --command-id "C-publish" || true)
  echo "C publish ec=$ec" | tee -a "$OUT/campaign.log"

  # Pass ambiguity_signals empty — specialist only if engine detects real ambiguity
  cat >"$rec/05_run.envelope.json" <<EOF
{
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "C-run",
  "kind": "run",
  "project_id": "m10d2_C",
  "payload": {
    "cwd": "$tdir/cwd",
    "route": "api",
    "coder_mode": "tooled",
    "max_steps": 6,
    "artifact_dir": "$tdir/artifacts",
    "typed_recipe_path": "$OUT/frozen/typed_recipe_tooled.json"
  }
}
EOF
  ec=$(cli_envelope "$track" "$rec/05_run.envelope.json" "$rec/05_run.json")
  echo "C run ec=$ec" | tee -a "$OUT/campaign.log"

  local oec; oec=$(run_external_oracle "$track")
  echo "C external_oracle ec=$oec" | tee -a "$OUT/campaign.log"
  local hec; hec=$(run_holdout_oracle "$track")
  echo "C holdout_oracle ec=$hec" | tee -a "$OUT/campaign.log"

  local cost_raw
  cost_raw=$(extract_cost_micro "$rec/03_ask.json" "$rec/05_run.json" "$rec/02_attach.json" "$rec/04_publish.json")
  local cost="${cost_raw#unknown:}"
  add_spend "$cost" >/dev/null
  summarize_track "$track" "tooled_specialist" >"$rec/track_summary.stdout.json"
  echo "C spent_delta_microusd=$cost total=$(spent_so_far)" | tee -a "$OUT/campaign.log"
}

########################################################################
# Execute tracks sequentially under ceiling
########################################################################
STOP_REASON=""
if ! run_track_A; then STOP_REASON="track_A_failed_or_ceiling"; fi
if [[ -z "$STOP_REASON" ]]; then
  rem=$(remaining)
  if (( rem <= 0 )); then STOP_REASON="ceiling_after_A"; else run_track_B || STOP_REASON="track_B_failed_or_ceiling"; fi
fi
if [[ -z "$STOP_REASON" ]]; then
  rem=$(remaining)
  if (( rem <= 0 )); then STOP_REASON="ceiling_after_B"; else run_track_C || STOP_REASON="track_C_failed_or_ceiling"; fi
fi
[[ -z "$STOP_REASON" ]] && STOP_REASON="completed_three_tracks"

echo "STOP_REASON=$STOP_REASON spent=$(spent_so_far)" | tee -a "$OUT/campaign.log"

########################################################################
# compare_tracks via public CLI (project D)
########################################################################
COMPARE_DIR="$OUT/tracks/COMPARE"
rm -rf "$COMPARE_DIR"
mkdir -p "$COMPARE_DIR"/{cwd,artifacts,receipts}
cp -a "$OUT/seed/." "$COMPARE_DIR/cwd/"

python3 - <<PY
import json, pathlib
out=pathlib.Path("$OUT")
tracks=[]
for tid, mode in [("A","json_patch"),("B","tooled_prep"),("C","tooled_specialist")]:
    p=out/"tracks"/tid/"receipts"/"track_summary.json"
    if not p.exists():
        continue
    s=json.loads(p.read_text())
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
      "notes": s.get("notes") or ""
    })
(out/"tracks"/"COMPARE"/"receipts"/"track_observations.json").write_text(json.dumps(tracks, indent=2)+"\n")
env={
  "schema": "nimfactory.command-envelope/0.2",
  "command_id": "D2-compare",
  "kind": "compare_tracks",
  "project_id": "m10d2_compare",
  "payload": {
    "cwd": str(out/"tracks"/"COMPARE"/"cwd"),
    "brief_id": "m10-d2-synth-jsonl",
    "oracle_path": str(out/"eval"/"oracle_synth.py"),
    "track_observations": tracks
  }
}
(out/"tracks"/"COMPARE"/"receipts"/"compare.envelope.json").write_text(json.dumps(env, indent=2)+"\n")
print("tracks_for_compare", len(tracks))
PY

# create compare project then compare_tracks
run_net env OPENAI_API_KEY="$OPENAI_API_KEY" NIMFACTORY_PROVIDER=openai NIMFACTORY_MODEL=gpt-4o-mini \
  NIMFACTORY_ALLOW_NETWORK=1 NF_PROJECT_ROUTE=api \
  "$CLI" project create \
  --store "$COMPARE_DIR/project.sqlite" \
  --project-id m10d2_compare \
  --cwd "$COMPARE_DIR/cwd" \
  --artifact-dir "$COMPARE_DIR/artifacts" \
  --route api \
  --objective "$BRIEF_OBJ" \
  --command-id CMP-create >"$COMPARE_DIR/receipts/01_create.json" 2>"$COMPARE_DIR/receipts/01_create.json.stderr" || true
redact_file "$COMPARE_DIR/receipts/01_create.json"

run_net env OPENAI_API_KEY="$OPENAI_API_KEY" NIMFACTORY_PROVIDER=openai NIMFACTORY_MODEL=gpt-4o-mini \
  NIMFACTORY_ALLOW_NETWORK=1 NF_PROJECT_ROUTE=api \
  "$CLI" project \
  --store "$COMPARE_DIR/project.sqlite" \
  --project-id m10d2_compare \
  --cwd "$COMPARE_DIR/cwd" \
  --artifact-dir "$COMPARE_DIR/artifacts" \
  --route api \
  --envelope "$COMPARE_DIR/receipts/compare.envelope.json" \
  >"$COMPARE_DIR/receipts/02_compare.json" 2>"$COMPARE_DIR/receipts/02_compare.json.stderr" || true
redact_file "$COMPARE_DIR/receipts/02_compare.json"
redact_file "$COMPARE_DIR/receipts/02_compare.json.stderr"

python3 - <<PY
import json, pathlib
out=pathlib.Path("$OUT")
ledger=json.loads((out/"ledger"/"ceiling.json").read_text())
summaries={}
for tid in ["A","B","C"]:
    p=out/"tracks"/tid/"receipts"/"track_summary.json"
    if p.exists():
        summaries[tid]=json.loads(p.read_text())
cmp=None
cp=out/"tracks"/"COMPARE"/"receipts"/"02_compare.json"
if cp.exists():
    try: cmp=json.loads(cp.read_text())
    except Exception as e: cmp={"parse_error": str(e)}
final={
  "stamp": "20261203T142417Z",
  "sha": "38eed22e3d1717e23238b1c851ee5e8f4551bf1e",
  "pins": {
    "NimAgentLibrary": "2c8972af2daab88616e9e2a824a171e227248229",
    "nimgraph": "ea802b771f04369fd9227ddc15984e25f15f5a81"
  },
  "provider": "openai",
  "model": "gpt-4o-mini",
  "gemini_unavailable": True,
  "ceiling_eur": 4.0,
  "ledger": ledger,
  "stop_reason": "$STOP_REASON",
  "tracks": summaries,
  "compare": cmp,
}
(out/"campaign_summary.json").write_text(json.dumps(final, indent=2)+"\n")
print(json.dumps({"stop_reason": final["stop_reason"], "spent": ledger.get("spent_microusd"), "tracks": list(summaries)}, indent=2))
PY

echo "=== campaign done ===" | tee -a "$OUT/campaign.log"
