"""Offline acceptance vectors for the private, read-only campaign exporter."""
import hashlib
import io
import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("bundle", REPO / "scripts/qa/campaign_case_bundle.py")
bundle = importlib.util.module_from_spec(spec)
if spec.loader:
    spec.loader.exec_module(bundle)


def encoded(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()


def put(path, content):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(content if isinstance(content, bytes) else encoded(content))


def inventory(path):
    return [{"path": p.relative_to(path).as_posix(), "bytes": p.stat().st_size,
             "sha256": hashlib.sha256(p.read_bytes()).hexdigest(),
             "executable": bool(p.stat().st_mode & stat.S_IXUSR)}
            for p in sorted(path.rglob("*")) if p.is_file()]


class BundleTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / "recipe"
        native = self.root / "native"
        self.key = hashlib.sha256(b"a1/sample").hexdigest()[:24]
        self.case = native / "cases" / self.key
        put(native / "campaign.lock", b"")
        put(native / "state.sqlite", b"database sentinel")
        put(native / "budget.ledger/state.json", b"ledger sentinel")
        put(native / "budget.ledger/journal.ndjson", b"journal sentinel")
        put(self.root / "frozen/nimfactory", b"binary sentinel")
        put(self.case / "command.json", {"kind": "run", "private": "private-secret-marker"})
        put(self.case / "project.json", {"verdict": "delivered_local", "plan": {"version": 2}})
        put(self.case / "cwd/app.py", b"print('wrong')\n")
        put(self.case / "cwd/.git/config", b"must-not-export-git")
        (self.case / "worktrees").mkdir()
        put(self.case / "artifacts/plan.json", {"checks": ["original expectation"]})
        put(self.case / "artifacts/tree/app.py", b"print('wrong')\n")
        put(self.case / "oracle-observations/failure.txt", b"private oracle failure detail")
        put(self.case / "trace/exchanges.jsonl", b"private-provider-prompt\n")
        put(native / "inputs/oracle-sample.py", b"raise SystemExit(1)\n")
        (native / "inputs/seed-sample").mkdir()
        self.plan = {"source_sha": "a" * 40,
                     "binary_sha256": hashlib.sha256(b"binary sentinel").hexdigest(),
                     "native_fingerprint": "b" * 64,
                     "jobs": [{"target_id": "a1", "scenario_id": "sample", "phase": "main"}]}
        self.plan_digest = hashlib.sha256(encoded(self.plan)).hexdigest()
        put(self.root / "plan.json", self.plan)
        oracle_file = native / "inputs/oracle-sample.py"
        self.row = {"id": self.key, "target_id": "a1", "scenario_id": "sample", "phase": "main",
                    "case_root": str(self.case), "status": "failed", "qualified": False,
                    "engine_verdict": "delivered_local", "reason": "independent_oracle_failed",
                    "verify_delivery": True, "destination_delivered": True,
                    "destination_files": inventory(self.case / "cwd")[:0],
                    "accepted_tree": str(self.case / "artifacts/tree"),
                    "tree_files": inventory(self.case / "artifacts/tree"),
                    "oracle_files": inventory(self.case / "oracle-observations"),
                    "trace_files": inventory(self.case / "trace"),
                    "commands": [{"kind": "run"}], "oracle_status": "executed"}
        self.row["destination_files"] = [x for x in inventory(self.case / "cwd") if not x["path"].startswith(".git/")]
        self.envelope = {"schema": "nimfactory.campaign-state/0.1", "revision": 9,
                         "root": str(native),
                         "identity": {"candidate_sha": self.plan["source_sha"],
                                      "binary_sha256": self.plan["binary_sha256"],
                                      "fingerprint": self.plan["native_fingerprint"],
                                      "inputs": {"scenarios": {"sample": {
                                          "seed_files": [], "oracle": {
                                              "path": "/original/private/oracle.py",
                                              "bytes": oracle_file.stat().st_size,
                                              "sha256": hashlib.sha256(oracle_file.read_bytes()).hexdigest()}}}}},
                         "state": {"schema": "nimfactory.campaign-report/0.1", "status": "unknown",
                                   "candidate_sha": self.plan["source_sha"],
                                   "binary_sha256": self.plan["binary_sha256"],
                                   "fingerprint": self.plan["native_fingerprint"],
                                   "root": str(native), "cases": [self.row],
                                   "budget": {"reserved_microusd": "7373"}}}
        self.out = self.base / "export"
        self.inspect = mock.patch.object(bundle, "inspect_native", return_value=self.envelope)
        self.inspector = self.inspect.start()
        self.addCleanup(self.inspect.stop)

    def export(self, **kw):
        return bundle.export_bundle(self.root, self.out, self.plan_digest, [1],
                                    acknowledge_private_content=True, **kw)

    def refusal(self, code, action=None):
        with self.assertRaises(bundle.Refusal) as caught:
            (action or self.export)()
        self.assertEqual(caught.exception.code, code)
        self.assertFalse(self.out.exists())

    def test_refuses_without_private_consent_before_inspection(self):
        self.refusal("private_consent_required", lambda: bundle.export_bundle(
            self.root, self.out, self.plan_digest, [1]))
        self.inspector.assert_not_called()

    def test_exports_original_failure_and_preserves_every_source_byte(self):
        before = inventory(self.root)
        receipt = self.export()
        manifest = bundle.verify_bundle(self.out, receipt["manifest_sha256"])
        self.assertEqual(before, inventory(self.root))
        self.assertFalse(receipt["qualification_claim"])
        self.assertEqual(manifest["cases"][0]["recorded_status"], "failed")
        self.assertEqual(manifest["cases"][0]["recorded_qualified"], False)
        self.assertTrue((self.out / "cases/job-000001/cwd/app.py").is_file())
        state = json.loads((self.out / "selected-state.json").read_text())
        self.assertEqual(state["budget_observation"]["reserved_microusd"], "7373")
        names = [entry["path"] for entry in manifest["files"]]
        self.assertFalse(any("/.git/" in p or "/trace/" in p for p in names))
        self.assertEqual((self.out / "cases/job-000001/oracle-observations/failure.txt").read_bytes(),
                         b"private oracle failure detail")
        for path in [self.out, *self.out.rglob("*")]:
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700 if path.is_dir() else 0o600)
        public = json.dumps(receipt)
        for secret in ("private-secret-marker", "private oracle", "private-provider-prompt", str(self.case)):
            self.assertNotIn(secret, public)

    def test_trace_contents_require_separate_opt_in(self):
        receipt = self.export(include_provider_traces=True)
        self.assertEqual((self.out / "cases/job-000001/trace/exchanges.jsonl").read_bytes(),
                         b"private-provider-prompt\n")
        self.assertEqual(bundle.verify_bundle(self.out, receipt["manifest_sha256"])["provider_traces"], "included")

    def test_missing_evidence_is_partial_not_zero_or_success(self):
        (self.case / "project.json").unlink()
        receipt = self.export()
        self.assertEqual(receipt["status"], "partial")
        manifest = bundle.verify_bundle(self.out, receipt["manifest_sha256"])
        self.assertIn("project.json", manifest["cases"][0]["missing"])
        self.assertFalse(manifest["qualification_claim"])

    def test_missing_recorded_oracle_is_partial(self):
        (self.case / "oracle-observations/failure.txt").unlink()
        receipt = self.export()
        self.assertEqual(receipt["status"], "partial")

    def test_unknown_attempt_is_not_replayed_or_reclassified(self):
        self.row.update(status="unknown", engine_verdict="apply_failed", destination_delivered=False)
        receipt = self.export()
        manifest = bundle.verify_bundle(self.out, receipt["manifest_sha256"])
        self.assertEqual(manifest["cases"][0]["recorded_status"], "unknown")
        self.assertEqual(self.inspector.call_count, 2)

    def test_refuses_running_controller(self):
        import fcntl
        with (self.root / "native/campaign.lock").open("rb") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            self.refusal("campaign_busy")
        self.inspector.assert_not_called()

    def test_does_not_create_a_missing_journal(self):
        (self.root / "native/state.sqlite").unlink()
        self.refusal("journal_missing")
        self.inspector.assert_not_called()

    def test_plan_and_binary_identity_required(self):
        for changed in ("plan", "binary"):
            with self.subTest(changed=changed):
                path = self.root / ("plan.json" if changed == "plan" else "frozen/nimfactory")
                original = path.read_bytes()
                path.write_bytes(b"{}" if changed == "plan" else b"other binary")
                self.refusal("plan_mismatch" if changed == "plan" else "binary_mismatch")
                path.write_bytes(original)
        self.inspector.assert_not_called()

    def test_native_identity_and_case_binding_required(self):
        for key, value in (("id", "c" * 24), ("target_id", "b1"),
                           ("case_root", str(self.base)), ("accepted_tree", str(self.base))):
            with self.subTest(key=key):
                original = self.row[key]
                self.row[key] = value
                self.refusal("case_identity" if key != "accepted_tree" else "path_escape")
                self.row[key] = original

    def test_inventory_mismatch_fails_closed(self):
        (self.case / "cwd/app.py").write_bytes(b"later unrelated code")
        self.refusal("evidence_changed")

    def test_rejects_symlink_and_hardlink_sources(self):
        path = self.case / "artifacts/unsafe"
        outside = self.base / "outside"
        outside.write_bytes(b"private unrelated file")
        for make in (lambda: path.symlink_to(outside), lambda: os.link(outside, path)):
            make()
            self.refusal("unsafe_file")
            path.unlink()

    def test_rejects_symlink_parent(self):
        other = self.base / "linked"
        other.symlink_to(self.root, target_is_directory=True)
        self.refusal("unsafe_path", lambda: bundle.export_bundle(
            other, self.out, self.plan_digest, [1], acknowledge_private_content=True))

    def test_invalid_selection_before_inspection(self):
        for jobs in ([0], [2], [1, 1], [True], []):
            with self.subTest(jobs=jobs):
                self.refusal("invalid_jobs", lambda: bundle.export_bundle(
                    self.root, self.out, self.plan_digest, jobs, acknowledge_private_content=True))
        self.inspector.assert_not_called()

    def test_output_must_be_disjoint_and_new(self):
        self.refusal("output_overlap", lambda: bundle.export_bundle(
            self.root, self.root / "new", self.plan_digest, [1], acknowledge_private_content=True))
        self.out.mkdir()
        marker = self.out / "owner.txt"
        marker.write_text("owner content")
        with self.assertRaises(bundle.Refusal) as caught:
            self.export()
        self.assertEqual(caught.exception.code, "output_exists")
        self.assertEqual(marker.read_text(), "owner content")

    def test_state_change_during_export_refused(self):
        changed = json.loads(json.dumps(self.envelope))
        changed["revision"] += 1
        self.inspector.side_effect = [self.envelope, changed]
        self.refusal("state_changed")

    def test_source_change_after_inspect_refused(self):
        def inspect_again(*_):
            if self.inspector.call_count == 2:
                (self.case / "artifacts/plan.json").write_bytes(b"changed")
            return self.envelope
        self.inspector.side_effect = inspect_again
        self.refusal("evidence_changed")

    def test_refuses_oversized_file(self):
        with mock.patch.object(bundle, "MAX_FILE_BYTES", 8):
            self.refusal("size_limit")

    def test_refuses_duplicate_json_keys(self):
        put(self.root / "plan.json", b'{"source_sha":"x","source_sha":"y"}')
        self.refusal("invalid_json")

    def test_bundle_integrity_and_extra_file(self):
        receipt = self.export()
        path = self.out / "cases/job-000001/cwd/app.py"
        original = path.read_bytes()
        path.write_bytes(b"tampered")
        with self.assertRaises(bundle.Refusal):
            bundle.verify_bundle(self.out, receipt["manifest_sha256"])
        path.write_bytes(original)
        (self.out / "extra.txt").write_text("unlisted")
        with self.assertRaises(bundle.Refusal):
            bundle.verify_bundle(self.out, receipt["manifest_sha256"])

    def test_unselected_case_private_contents_are_not_exported(self):
        self.plan["jobs"].append({"target_id":"b1", "scenario_id":"other", "phase":"main"})
        self.plan_digest = hashlib.sha256(encoded(self.plan)).hexdigest()
        put(self.root / "plan.json", self.plan)
        self.envelope["state"]["cases"].append({"private": "unrelated-private-sentinel"})
        self.export()
        for path in self.out.rglob("*"):
            if path.is_file():
                self.assertNotIn(b"unrelated-private-sentinel", path.read_bytes())

    def test_manifest_is_deterministic_for_identical_sources(self):
        first = self.export()
        self.out = self.base / "export-again"
        second = self.export()
        self.assertEqual(first, second)

    def test_new_bundle_schema_rejects_unknown_field(self):
        receipt = self.export()
        manifest_path = self.out / "manifest.json"
        manifest = json.loads(manifest_path.read_text())
        manifest["invented_authority"] = True
        put(manifest_path, manifest)
        with self.assertRaises(bundle.Refusal):
            bundle.verify_bundle(self.out, hashlib.sha256(manifest_path.read_bytes()).hexdigest())

    def test_special_file_is_refused_without_blocking(self):
        os.mkfifo(self.case / "artifacts/fifo")
        self.refusal("unsafe_file")

    def test_failed_write_leaves_no_apparently_complete_bundle(self):
        with mock.patch.object(bundle.Directory, "write_new", side_effect=OSError("private failure")):
            with self.assertRaises(OSError):
                self.export()
        self.assertFalse(self.out.exists())

    def test_replaced_output_parent_cannot_redirect_private_writes(self):
        parent = self.base / "parent"
        parent.mkdir()
        outside = self.base / "unrelated"
        outside.mkdir()
        self.out = parent / "export"
        def replace_parent(*_):
            if self.inspector.call_count == 2:
                parent.rename(self.base / "parent-original")
                parent.symlink_to(outside, target_is_directory=True)
            return self.envelope
        self.inspector.side_effect = replace_parent
        with self.assertRaises(bundle.Refusal):
            self.export()
        self.assertEqual(list(outside.iterdir()), [])
        self.assertEqual(list((self.base / "parent-original").iterdir()), [])

    def test_inspector_uses_only_readonly_command_without_inherited_credentials(self):
        # Exercise the actual subprocess boundary (not a model or the Nim engine).
        binary = self.base / "scripted-inspector"
        binary.write_text("#!/usr/bin/python3\nimport json, os, sys\n"
                          "print(json.dumps({'args':sys.argv[1:], 'env':dict(os.environ)}))\n")
        binary.chmod(0o700)
        fd = os.open(binary, os.O_RDONLY)
        try:
            with mock.patch.dict(os.environ, {"OLLAMA_API_KEY":"must-not-forward", "HTTP_PROXY":"secret-proxy"}):
                with tempfile.TemporaryDirectory() as home:
                    # Stop only this patch, preserving the actual boundary under test.
                    self.inspect.stop()
                    result = bundle.inspect_native(fd, self.root / "native", Path(home))
                    self.inspect.start()
            self.assertEqual(result["args"], ["campaign", "inspect", "--out", str(self.root / "native")])
            self.assertNotIn("OLLAMA_API_KEY", result["env"])
            self.assertNotIn("HTTP_PROXY", result["env"])
            self.assertEqual(result["env"]["NIMFACTORY_ALLOW_NETWORK"], "0")
            self.assertEqual(result["env"]["NIMFACTORY_DISABLE_KEYS_FILE"], "1")
        finally:
            os.close(fd)

    def test_unexpected_error_is_a_fixed_secret_free_cli_refusal(self):
        output = io.StringIO()
        with mock.patch.object(bundle, "export_bundle", side_effect=AttributeError("private-secret-marker")):
            with mock.patch("sys.stdout", output):
                code = bundle.main(["export", "--recipe-output", str(self.root), "--out", str(self.out),
                                    "--authorize-plan", self.plan_digest, "--jobs", "1",
                                    "--acknowledge-private-content"])
        self.assertEqual(code, 2)
        self.assertEqual(json.loads(output.getvalue()), {"schema": bundle.RECEIPT_SCHEMA,
                         "status": "refused", "code": "export_unavailable"})

    def test_cannot_execute_an_oracle_during_export(self):
        # Export has a single command boundary: the supplied native inspector.
        with mock.patch.object(subprocess, "run", side_effect=AssertionError("unexpected execution")):
            self.export()


if __name__ == "__main__":
    unittest.main(verbosity=2)
