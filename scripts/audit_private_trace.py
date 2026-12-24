#!/usr/bin/env python3
"""Read-only qualification gate for a fresh, stopped private project campaign.

Outputs counts and issue codes, never prompts, responses or tool arguments.
Trace completeness is distinct from business success and billing settlement.
"""
import argparse
import collections
import hashlib
import json
import re
import sqlite3
import stat
from pathlib import Path


def audit(root, db, project_id, ledger=None, artifacts=None):
    issues = []
    counts = collections.Counter()
    projects, planned, brokers, agents = {}, {}, {}, {}
    rid = "project:" + project_id

    def issue(code, ref=""):
        issues.append({"code": code, "ref": ref})

    def read_json(path):
        if not path.is_file() or path.is_symlink():
            issue("missing_or_unsafe_file", path.name)
            return {}
        try:
            v = json.loads(path.read_text(encoding="utf-8"))
            if not isinstance(v, dict):
                raise ValueError()
            return v
        except (OSError, ValueError, UnicodeError):
            issue("invalid_json", path.name)
            return {}

    def lines(path):
        if not path.is_file() or path.is_symlink():
            issue("missing_or_unsafe_file", path.name)
            return []
        rows = []
        try:
            with path.open("rb") as stream:
                for line in stream:
                    if not line.endswith(b"\n"):
                        issue("truncated_jsonl", path.name)
                    try:
                        row = json.loads(line)
                        if not isinstance(row, dict):
                            raise ValueError()
                        rows.append(row)
                    except (ValueError, UnicodeError):
                        issue("invalid_jsonl", path.name)
        except OSError:
            issue("read_failed", path.name)
        return rows

    def verify_hash(path, expected, ref):
        if not isinstance(expected, str) or not re.fullmatch(r"[a-f0-9]{64}", expected):
            issue("missing_file_hash", ref + "/" + path.name)
            return
        if not path.is_file() or path.is_symlink():
            issue("missing_or_unsafe_file", ref + "/" + path.name)
            return
        h = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                h.update(chunk)
        if h.hexdigest() != expected:
            issue("file_hash_mismatch", ref + "/" + path.name)

    def tree_fingerprint(path):
        # Same tracked-content manifest as project/tree_id.nim.
        skipped = {"nimcache", "build", ".git", "inject", ".nimfactory", "__pycache__"}
        files = []
        if not path.is_dir() or path.is_symlink():
            return ""
        for item in path.rglob("*"):
            rel = item.relative_to(path)
            if any(part in skipped for part in rel.parts):
                continue
            if item.is_symlink():
                issue("snapshot_symlink_unqualified")
                continue
            if item.is_file():
                files.append((rel.as_posix(), item))
        h = hashlib.sha256(b"nimfactory.tree-manifest/0.2\n")
        for rel, item in sorted(files):
            b = item.read_bytes()
            h.update((rel + "\t" + str(len(b)) + "\t" + hashlib.sha256(b).hexdigest() + "\n").encode())
        return h.hexdigest()

    def private(path, directory=False):
        if path.is_symlink():
            issue("symlink_refused", path.name)
            return False
        mode = stat.S_IMODE(path.stat().st_mode)
        if mode != (0o700 if directory else 0o600):
            issue("unsafe_permissions", path.name)
        return True

    if not root.is_dir() or root.is_symlink():
        issue("invalid_trace_root")
        return {"complete": False, "counts": {}, "issues": issues}
    private(root, True)
    for folder in sorted(root.iterdir()):
        tag = folder.name
        kind = tag.split("-", 1)[0]
        if kind not in {"project", "planned", "broker", "agent"} or not folder.is_dir():
            issue("unexpected_trace_entry", tag)
            continue
        if not private(folder, True):
            continue
        for child in folder.iterdir():
            if child.is_file() or child.is_symlink():
                private(child)
                if child.name.endswith(".tmp"):
                    issue("unfinished_write", tag)
            else:
                issue("unexpected_nested_entry", tag)
        start_name = "agent.json" if kind == "agent" else "intent.json"
        start = read_json(folder / start_name)
        end = read_json(folder / "completion.json")
        corr = start.get("correlation")
        if not isinstance(corr, dict) or corr.get("project_id") != project_id:
            issue("uncorrelated_or_foreign_trace", tag)
            continue
        aid = corr.get("trace_activation_id", "")
        if not aid:
            issue("missing_activation_id", tag)
        counts[kind + "_records"] += 1
        verify_hash(folder / start_name, end.get("agent_sha256" if kind == "agent" else "intent_sha256"), tag)
        if kind == "project":
            if aid != tag or aid in projects:
                issue("invalid_activation_identity", tag)
            projects[aid] = (corr, end)
            if not end.get("verdict"):
                issue("activation_outcome_unknown", tag)
        elif kind == "planned":
            att = start.get("factory_attempt_id")
            if not att or att in planned:
                issue("duplicate_or_missing_planned_attempt", tag)
            planned[att] = (corr, start, end)
        elif kind == "broker":
            att = start.get("factory_attempt_id")
            if not att or att in brokers:
                issue("duplicate_or_missing_broker_attempt", tag)
            brokers[att] = (corr, start, end)
            verify_hash(folder / "exchanges.jsonl", end.get("exchanges_sha256"), tag)
            rows = lines(folder / "exchanges.jsonl")
            counts["physical_exchanges_observed"] += len(rows)
            if end.get("capture_status") != "captured" or end.get("capture_errors") != 0:
                issue("transport_capture_incomplete", tag)
            if len(rows) != end.get("captured_exchanges") or len(rows) != 1:
                issue("transport_count_mismatch", tag)
            for row in rows:
                if row.get("runId") != att or row.get("sessionId", "") != start.get("trace_agent_id", ""):
                    issue("transport_identity_mismatch", tag)
                if row.get("outcome") != "sent" or not row.get("httpCode") or not row.get("requestBody") or not row.get("responseBody"):
                    issue("transport_outcome_or_body_unknown", tag)
                if not row.get("attemptId"):
                    counts["missing_transport_attempt_id"] += 1
            if end.get("cost_known") is not True:
                issue("cost_unknown", tag)
        else:
            if tag != start.get("trace_agent_id"):
                issue("agent_identity_mismatch", tag)
            agents[tag] = (corr, start, end)
            verify_hash(folder / "journal.jsonl", end.get("journal_sha256"), tag)
            for name in ("context", "capabilities"):
                verify_hash(folder / (name + ".json"), end.get(name + "_sha256"), tag)
                read_json(folder / (name + ".json"))
            # Lot 1a adds optional evidence files; old captures remain readable.
            # A present file or declared digest must be checked, never ignored.
            for name, field in (("normalization.json", "normalization_sha256"),
                                ("provider-executions.json", "provider_executions_sha256")):
                path = folder / name
                if end.get(field) or path.exists() or path.is_symlink():
                    verify_hash(path, end.get(field), tag)
            rows = lines(folder / "journal.jsonl")
            kinds = collections.Counter(x.get("kind") for x in rows)
            counts["native_journal_events"] += len(rows)
            if not kinds["jekRunStarted"] or not any(k in kinds for k in ("jekRunCompleted", "jekRunFinished", "jekRunFailed", "jekRunCancelled", "jekRunEnded", "jekRunStopped")):
                issue("native_journal_boundary_missing", tag)
            if kinds["jekToolCompleted"] != end.get("tool_invocations"):
                issue("native_tool_count_mismatch", tag)
            if any(row.get("diagnosticMode") != "full" for row in rows):
                issue("native_journal_not_full", tag)

    direct_counts, native_counts = collections.Counter(), collections.Counter()
    for att, (corr, start, end) in planned.items():
        aid = corr["trace_activation_id"]
        direct_counts[aid] += 1
        if aid not in projects or projects[aid][0] != corr:
            issue("planned_activation_missing", str(att))
        if end.get("broker_invoked"):
            if att not in brokers:
                issue("planned_broker_missing", str(att))
            elif brokers[att][0] != corr or brokers[att][1].get("budget_scope") != start.get("budget_scope"):
                issue("planned_broker_correlation_mismatch", str(att))
            elif end.get("cost_microusd") != brokers[att][2].get("cost_microusd"):
                issue("planned_broker_cost_mismatch", str(att))
        elif att in brokers or end.get("ok"):
            issue("planned_dispatch_mismatch", str(att))
    for att, (corr, start, end) in brokers.items():
        aid = corr["trace_activation_id"]
        if aid not in projects or projects[aid][0] != corr:
            issue("broker_activation_missing", str(att))
        agent_id = start.get("trace_agent_id")
        if agent_id:
            if agent_id not in agents or agents[agent_id][0] != corr:
                issue("broker_agent_missing_or_mismatch", str(att))
        elif att not in planned:
            issue("unaccounted_direct_broker", str(att))
    for tag, (corr, start, end) in agents.items():
        aid = corr["trace_activation_id"]
        if aid not in projects or projects[aid][0] != corr:
            issue("agent_activation_missing", tag)
        observed = sum(row[1].get("trace_agent_id") == tag for row in brokers.values())
        if observed != end.get("broker_invocations"):
            issue("agent_broker_count_mismatch", tag)
        native_counts[aid] += observed
    for aid, (corr, end) in projects.items():
        parent = corr.get("parent_activation_id")
        if parent and (parent not in projects or projects[parent][0].get("operation") != "run"):
            issue("parent_activation_missing", aid)
        expected = direct_counts[aid] + native_counts[aid]
        if corr.get("operation") == "run":
            expected += sum(child.get("provider_calls", 0) for c, child in projects.values() if c.get("parent_activation_id") == aid)
        if expected != end.get("provider_calls"):
            issue("activation_provider_count_mismatch", aid)
    if not projects:
        issue("no_project_activations")
    if not brokers:
        issue("no_physical_broker_witness")

    try:
        # mode=ro reads the actual SQLite WAL-aware snapshot without modifying it.
        with sqlite3.connect(db.resolve().as_uri() + "?mode=ro", uri=True) as conn:
            conn.execute("BEGIN")
            row = conn.execute("SELECT event_seq, state_json FROM nf_runs WHERE run_id=?", (rid,)).fetchone()
            rows = conn.execute("SELECT seq,event_json FROM nf_events WHERE run_id=? ORDER BY seq", (rid,)).fetchall()
            counts["sqlite_events"] = len(rows)
            if not row or [seq for seq, _ in rows] != list(range(1, row[0] + 1)):
                issue("sqlite_event_sequence_gap")
            acquired, released = {}, {}
            checkpoint = {}
            observation_refs = set()
            committed_snapshots = set()
            for seq, raw in rows:
                ev = json.loads(raw)
                payload = ev.get("payload", {})
                # attempt_id is only unique within an activation key.
                key = (ev.get("run_id"), ev.get("plan_version"), ev.get("step_id"),
                       payload.get("branch"), ev.get("attempt_id"), ev.get("epoch"))
                if ev.get("kind") in ("lease.acquired", "lease.recovered"):
                    if key in acquired:
                        issue("duplicate_lease_acquisition", str(seq))
                    acquired[key] = ev
                elif ev.get("kind") == "lease.released":
                    if key in released:
                        issue("duplicate_lease_release", str(seq))
                    released[key] = ev
                correlation = payload.get("trace_correlation")
                if isinstance(correlation, dict):
                    aid = correlation.get("trace_activation_id")
                    if aid not in projects or projects[aid][0] != correlation:
                        issue("sqlite_trace_correlation_missing", str(seq))
                    if payload.get("state_sha256"):
                        checkpoint[aid] = payload
                        digest = payload["state_sha256"]
                        if aid in projects and isinstance(digest, str) and re.fullmatch(r"[a-f0-9]{64}", digest):
                            path = root / aid / ("state-" + digest + ".json")
                            verify_hash(path, digest, aid)
                            saved = read_json(path)
                            committed_snapshots.add(str(path))
                            if (saved.get("current_plan_version") != payload.get("state_plan_version")
                                    or saved.get("last_verdict") != payload.get("state_verdict")
                                    or saved.get("accepted_tree_hash") != payload.get("state_accepted_tree_hash")):
                                issue("checkpoint_projection_mismatch", str(seq))
                            for step in saved.get("steps", []):
                                verify = step.get("result", {}).get("verify") or {}
                                for cr in verify.get("check_results", []):
                                    ref = cr.get("observation")
                                    if ref:
                                        observation_refs.add(ref)
                        else:
                            issue("checkpoint_identity_invalid", str(seq))
            covered = set()
            for aid, (corr, end) in projects.items():
                key = (corr.get("run_id"), corr.get("plan_version"), corr.get("step_id"),
                       corr.get("branch"), corr.get("lease_attempt_id"), corr.get("lease_epoch"))
                if key in covered:
                    issue("duplicate_trace_lease", aid)
                covered.add(key)
                if key not in acquired or key not in released:
                    issue("sqlite_lease_boundary_missing", aid)
                elif released[key].get("payload", {}).get("outcome") != end.get("lease_outcome"):
                    issue("lease_outcome_mismatch", aid)
                if end.get("ok") and aid not in checkpoint:
                    issue("state_checkpoint_missing", aid)
            for key, ev in acquired.items():
                if ev.get("step_id") in ("__ask__", "__revise__", "__run__") or not str(ev.get("step_id", "")).startswith("__"):
                    if key not in covered:
                        issue("untraced_lease", str(key))
            if row:
                state = json.loads(row[1])
                counts["current_plan_version"] = state.get("current_plan_version", 0)
                verdicts = conn.execute("SELECT check_id,tree_ref,status,outcome,result_json FROM nf_verdicts WHERE run_id=?", (rid,)).fetchall()
                counts["recorded_verdicts"] = len(verdicts)
                for cid, tid, status, outcome, raw in verdicts:
                    check = json.loads(raw)
                    if (check.get("check_id"), check.get("tree_ref"), check.get("status"), check.get("outcome")) != (cid, tid, status, outcome):
                        issue("verdict_projection_mismatch")
                    if check.get("observation"):
                        observation_refs.add(check["observation"])
                    else:
                        issue("verdict_observation_missing")
                if state.get("accepted_tree_hash"):
                    if tree_fingerprint(Path(state.get("accepted_tree_ref", ""))) != state["accepted_tree_hash"]:
                        issue("accepted_tree_hash_mismatch")
                counts["committed_state_snapshots"] = len(committed_snapshots)
                counts["check_observations"] = len(observation_refs)
                if artifacts is None:
                    issue("artifact_store_required")
                else:
                    for ref in sorted(observation_refs):
                        if not isinstance(ref, str) or not re.fullmatch(r"art-sha256-[a-f0-9]{64}", ref):
                            issue("unqualified_observation_ref")
                            continue
                        digest = ref.removeprefix("art-sha256-")
                        manifest = read_json(artifacts / "manifests" / (ref + ".json"))
                        rel = "objects/sha256/" + digest[:2] + "/" + digest + ".bin"
                        if (manifest.get("id"), manifest.get("hash"), manifest.get("object_relpath")) != (ref, digest, rel):
                            issue("observation_manifest_mismatch", ref)
                        obj = artifacts / rel
                        verify_hash(obj, digest, ref)
                        if obj.is_file() and manifest.get("size") != obj.stat().st_size:
                            issue("observation_size_mismatch", ref)
    except (sqlite3.Error, OSError, ValueError, TypeError):
        issue("sqlite_audit_failed")

    # Dedicated campaign ledger; do not guess a successful send from a reserve.
    if ledger is None:
        ledger = db.resolve().parent / "budgets" / (re.sub(r"[^a-zA-Z0-9_.-]", "_", project_id) + ".ledger")
    state = read_json(ledger / "state.json")
    reservations = state.get("reservations", {})
    settles = state.get("settles", {})
    if not isinstance(reservations, dict) or not isinstance(settles, dict):
        issue("ledger_invalid")
        reservations, settles = {}, {}
    journal = lines(ledger / "journal.ndjson")
    if len(journal) != state.get("journal_line_count"):
        issue("ledger_snapshot_tail_unreconciled")
    counts["ledger_reservations"] = len(reservations)
    counts["ledger_settlements"] = len(settles)
    journal_settles = collections.defaultdict(list)
    for event in journal:
        if event.get("op") == "settle":
            journal_settles[event.get("attempt_id")].append(event.get("actual_microusd"))
    for att, (_, start, end) in brokers.items():
        res = reservations.get(att)
        settlement = settles.get(att)
        if not res or res.get("state") != "settled" or not settlement:
            issue("broker_ledger_unsettled", str(att))
        else:
            cost = settlement.get("cost_microusd", settlement.get("provider_cost_microusd", settlement.get("actual_microusd")))
            if (res.get("scope_path") != start.get("budget_scope") or cost != end.get("cost_microusd")
                    or journal_settles[att] != [cost]):
                issue("broker_ledger_mismatch", str(att))
            if settlement.get("inference_attempt_id", att) != att or settlement.get("reservation_id", res.get("reservation_id")) != res.get("reservation_id"):
                issue("ledger_receipt_identity_mismatch", str(att))
            if "input_tokens" in settlement and settlement["input_tokens"] != end.get("prompt_tokens"):
                issue("ledger_input_usage_mismatch", str(att))
            if "output_tokens" in settlement and settlement["output_tokens"] != end.get("completion_tokens"):
                issue("ledger_output_usage_mismatch", str(att))
    for att, res in reservations.items():
        if res.get("state") != "settled" or att not in brokers:
            issue("ledger_attempt_unreconciled", str(att))
    return {"schema": "nimfactory.trace-audit/0.1", "project_id": project_id,
            "complete": not issues, "counts": dict(counts), "issues": issues,
            "scope": "observed_sync_project_activations_and_physical_exchanges",
            "limitations": ["not a proof of semantic correctness", "not a cryptographic signature",
                            "SDK post-response capture cannot prove physical send after abrupt death"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--trace-dir", type=Path, required=True)
    parser.add_argument("--store", type=Path, required=True)
    parser.add_argument("--project", required=True)
    parser.add_argument("--ledger", type=Path)
    parser.add_argument("--artifacts", type=Path, required=True,
                        help="DirectoryArtifactStore root, normally ARTIFACT_DIR/check_artifacts")
    args = parser.parse_args()
    try:
        result = audit(args.trace_dir, args.store, args.project, args.ledger, args.artifacts)
    except (OSError, ValueError, TypeError, KeyError):
        result = {"complete": False, "issues": [{"code": "audit_input_invalid"}]}
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return 0 if result["complete"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
