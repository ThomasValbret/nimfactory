"""Private export through real native RunStore after oracle failure or HTTP 500.

No paid service: the actual engine talks only to the existing loopback fixture.
The exporter must preserve the authoritative status, open reservations and all
recorded model-send counts. No oracle or candidate is re-executed by export.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import test_campaign_cli as campaign
from test_compact_verifier_cli import BRIEF, compact_plan

spec = importlib.util.spec_from_file_location("case_bundle", campaign.REPO / "scripts/qa/campaign_case_bundle.py")
bundle = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bundle)


class CaseBundleCLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        campaign.CampaignCLI.setUpClass.__func__(cls)

    def cli(self, env, *arguments):
        return campaign.CampaignCLI.cli(self, env, *arguments)

    def inspect_failed_campaign(self, env, root, expected_status):
        # Reading the journal succeeds even when the campaign did not qualify.
        # Keep CampaignCLI.cli's success assertions for prepare/positive cases;
        # this negative witness must instead retain the recorded failure.
        proc = subprocess.run([str(self.binary), "campaign", "inspect", "--out", str(root)],
                              cwd=campaign.REPO, env=env, capture_output=True,
                              text=True, timeout=90, check=False)
        self.assertEqual(proc.returncode, 0, proc.stdout + "\n" + proc.stderr)
        envelope = json.loads(proc.stdout)
        self.assertEqual(envelope["schema"], "nimfactory.campaign-state/0.1")
        self.assertEqual(envelope["root"], str(root))
        self.assertEqual(envelope["state"]["schema"], "nimfactory.campaign-report/0.1")
        self.assertIs(envelope["state"]["ok"], False)
        self.assertEqual(envelope["state"]["status"], expected_status)
        return envelope

    def exercise(self, mode, transport_failure):
        with tempfile.TemporaryDirectory() as home, campaign.WireFixture("ollama-cloud") as wire:
            base = Path(home)
            env = campaign.hermetic_environment(base)
            env[wire.key_env] = "synthetic-campaign-key"
            env["NIMFACTORY_COMPACT_PLANNING"] = "1"
            recipe = base / "recipe"
            (recipe / "frozen").mkdir(parents=True)
            frozen = recipe / "frozen/nimfactory"
            shutil.copyfile(self.binary, frozen)
            frozen.chmod(0o700)
            binary_hash = hashlib.sha256(frozen.read_bytes()).hexdigest()
            root = recipe / "native"
            catalog = base / "catalog.json"
            campaign.write_json(catalog, campaign.priced_catalog("ollama-cloud", wire.base_url))
            oracle = base / "refusing_oracle.py"
            oracle.write_text("print('private-oracle-observation-sentinel')\nraise SystemExit(1)\n")
            content = "print('bonjour')\n"
            patch = json.loads(campaign.STEP)
            patch["patched_content"] = content
            writes = [json.dumps(patch)] if mode == "json_patch" else [
                {"name": "workCreate", "arguments": {"path": "hello.py", "content": content}},
                "Implementation finished; host checks remain authoritative."]
            wire.responses = [json.dumps(compact_plan(None))] + writes
            if transport_failure:
                wire.fail_at[1] = 500
            manifest = base / "manifest.json"
            campaign.write_json(manifest, {
                "schema": "nimfactory.campaign/0.1", "id": "case-bundle", "mode": "strict",
                "candidate_sha": self.candidate_sha, "catalog_path": str(catalog),
                "budget": {"ceiling_microusd": "1000000", "max_sends": 16},
                "targets": [{"id": "a1", "provider": "ollama-cloud", "model": campaign.MODEL,
                             "base_url": wire.base_url,
                             "generation": {"temperature": 0, "max_retries": 0}}],
                "scenarios": [{"id": "gate", "phase": "prequal", "coder_mode": mode,
                               "objective": BRIEF, "verify_delivery": True,
                               "max_steps": 4, "max_agent_iterations": 6,
                               "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "independent",
                                          "kind": "oracle", "oracle_ref": str(oracle),
                                          "mandatory": True, "timeout_ms": 10000,
                                          "expect": {"exit_code": 0, "stdout_contains": ["PASS"]}}}],
            })
            self.cli(env, "prepare", "--input", manifest, "--out", root)
            self.assertEqual(wire.records, [])
            proc = subprocess.run([str(self.binary), "campaign", "run", "--input", str(manifest),
                                   "--out", str(root), "--authorize-candidate", self.candidate_sha,
                                   "--allow-paid"], cwd=campaign.REPO, env=env, capture_output=True,
                                  text=True, timeout=90, check=False)
            self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            report = json.loads(proc.stdout)
            expected_status = "unknown" if transport_failure else "completed"
            self.assertIs(report["ok"], False)
            self.assertEqual(report["status"], expected_status)
            case = report["cases"][0]
            self.assertFalse(case["qualified"])
            if transport_failure:
                self.assertEqual(case["status"], "unknown")
                self.assertFalse(case["trace"]["complete"])
                self.assertIs(case["budget_has_unresolved_reservations"], True)
                self.assertEqual(case["oracle_status"], "not_executed")
                self.assertFalse(case["destination_delivered"])
            else:
                self.assertEqual(case["engine_verdict"], "delivered_local")
                self.assertEqual(case["reason"], "independent_oracle_failed")
                self.assertEqual(case["oracle"]["outcome"], "fail")
                self.assertEqual(case["status"], "failed")
            scope = next(row for row in report["budget"]["scopes"] if row["scope"] == "default")
            self.assertEqual(scope["sends_reserved"], 1 if transport_failure else 0)
            if transport_failure:
                self.assertGreater(int(scope["reserved_microusd"]), 0)
                self.assertEqual(sum(row["state"] == "unknown"
                                     for row in report["budget"]["reservations"]), 1)
            plan = {"source_sha": self.candidate_sha, "binary_sha256": binary_hash,
                    "native_fingerprint": report["fingerprint"],
                    "jobs": [{"target_id": "a1", "scenario_id": "gate", "phase": "prequal"}]}
            campaign.write_json(recipe / "plan.json", plan)
            approval = bundle.sha(bundle.canonical(plan))
            before = self.inspect_failed_campaign(env, root, expected_status)
            self.assertEqual(before["state"], report)
            authority = {name: (root / name).read_bytes() for name in (
                "state.sqlite", "budget.ledger/state.json", "budget.ledger/journal.ndjson")}
            send_count = len(wire.records)
            self.assertEqual(send_count, 2 if transport_failure else len(wire.responses))
            out = base / "private-bundle"
            receipt = bundle.export_bundle(recipe, out, approval, [1], acknowledge_private_content=True)
            checked = bundle.verify_bundle(out, receipt["manifest_sha256"])
            self.assertEqual(checked["cases"][0]["recorded_status"], case["status"])
            self.assertFalse(checked["cases"][0]["recorded_qualified"])
            self.assertFalse(receipt["qualification_claim"])
            selected = json.loads((out / "selected-state.json").read_text())
            self.assertEqual(selected["source_envelope_sha256"], bundle.sha(bundle.canonical(before)))
            self.assertEqual(selected["cases"][0]["row"], before["state"]["cases"][0])
            self.assertEqual(selected["budget_observation"], before["state"]["budget"])
            self.assertEqual(self.inspect_failed_campaign(env, root, expected_status), before)
            self.assertEqual({name: (root / name).read_bytes() for name in authority}, authority)
            self.assertEqual(len(wire.records), send_count)
            self.assertEqual(wire.errors, [])
            self.assertNotIn("private-oracle-observation-sentinel", json.dumps(receipt))
            self.assertNotIn("synthetic-campaign-key", json.dumps(receipt))
            if not transport_failure:
                self.assertEqual(receipt["status"], "collected", checked["cases"])
                self.assertEqual((out / "cases/job-000001/cwd/hello.py").read_text(), content)
                observations = out / "cases/job-000001/oracle-observations"
                self.assertTrue(any(b"private-oracle-observation-sentinel" in p.read_bytes()
                                    for p in observations.rglob("*") if p.is_file()))
            second = bundle.export_bundle(recipe, base / "second-bundle", approval, [1],
                                          acknowledge_private_content=True)
            self.assertEqual(second, receipt)
            self.assertEqual(len(wire.records), send_count)
            self.assertEqual(self.inspect_failed_campaign(env, root, expected_status), before)
            self.assertEqual({name: (root / name).read_bytes() for name in authority}, authority)
            self.assertEqual(wire.errors, [])

    def test_refused_delivery_exports_evidence_without_reexecution(self):
        for mode in ("json_patch", "tooled"):
            with self.subTest(mode=mode):
                self.exercise(mode, False)

    def test_http500_keeps_unknown_and_reserved_cost_unchanged(self):
        for mode in ("json_patch", "tooled"):
            with self.subTest(mode=mode):
                self.exercise(mode, True)


class CaseBundleInspection(unittest.TestCase):
    """The test helper must not conflate an inspection with a qualification."""

    def inspect_result(self, status, *, ok=False, returncode=0, expected_status=None):
        root = Path("/fixture/native")
        envelope = {"schema": "nimfactory.campaign-state/0.1", "root": str(root),
                    "state": {"schema": "nimfactory.campaign-report/0.1", "status": status, "ok": ok}}
        witness = CaseBundleCLI("test_refused_delivery_exports_evidence_without_reexecution")
        witness.binary = Path("/fixture/nimfactory")
        env = {"NIMFACTORY_ALLOW_NETWORK": "0"}
        process = subprocess.CompletedProcess([], returncode, json.dumps(envelope), "")
        with mock.patch.object(subprocess, "run", return_value=process) as run:
            observed = witness.inspect_failed_campaign(env, root, expected_status or status)
        run.assert_called_once_with([str(witness.binary), "campaign", "inspect", "--out", str(root)],
                                    cwd=campaign.REPO, env=env, capture_output=True,
                                    text=True, timeout=90, check=False)
        self.assertEqual(observed, envelope)

    def test_readable_negative_states_remain_negative(self):
        for status in ("completed", "unknown"):
            with self.subTest(status=status):
                self.inspect_result(status)

    def test_failed_inspection_cannot_count_as_success(self):
        with self.assertRaises(AssertionError):
            self.inspect_result("unknown", returncode=2)

    def test_changed_verdict_cannot_pass_negative_witness(self):
        for ok, status in ((True, "unknown"), (False, "completed")):
            with self.subTest(ok=ok, status=status), self.assertRaises(AssertionError):
                self.inspect_result(status, ok=ok, expected_status="unknown")


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        os.environ["NIMFACTORY_CAMPAIGN_BINARY"] = str(Path(sys.argv.pop(1)).resolve(strict=True))
    unittest.main(verbosity=2)
