"""Bounded verifier repair through the compiled CLI and a loopback provider.

No production provider, weakened oracle, skipped assertion or injected success.
The original faulty snapshot, failure receipt and expectations must survive.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import test_campaign_cli as campaign
from test_compact_verifier_cli import BRIEF, compact_plan

BAD = "print('incorrect')\n"
GOOD = "print('bonjour')\n"
OTHER_BAD = "print('still incorrect')\n"


def patch(content):
    value = json.loads(campaign.STEP)
    value["patched_content"] = content
    return json.dumps(value)


def responses(policy, final):
    initial = [json.dumps(compact_plan(None))]
    if policy == "json_patch":
        return initial + [patch(BAD), patch(final)], 2
    return initial + [
        {"name": "workCreate", "arguments": {"path": "hello.py", "content": BAD}},
        "Written; the host must verify.",
        {"name": "workRead", "arguments": {"path": "hello.py"}},
        {"name": "workEdit", "arguments": {"path": "hello.py", "oldText": BAD,
            "newText": final, "expectedRevision": hashlib.sha256(BAD.encode()).hexdigest()}},
        {"name": "workRead", "arguments": {"path": "hello.py"}},
        "Edited; the unchanged host controls must decide.",
    ], 3


class VerifierRepairCLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        campaign.CampaignCLI.setUpClass.__func__(cls)

    def cli(self, env, *arguments):
        return campaign.CampaignCLI.cli(self, env, *arguments)

    def invoke(self, env, *args):
        proc = subprocess.run([str(self.binary), *map(str, args)], cwd=campaign.REPO,
                              env=env, capture_output=True, text=True, timeout=120, check=False)
        try:
            value = json.loads(proc.stdout)
        except (ValueError, TypeError) as error:
            self.fail(f"non-JSON CLI response ({proc.returncode}): {proc.stdout}\n{proc.stderr}\n{error}")
        return proc, value

    def exercise(self, policy, mode):
        with tempfile.TemporaryDirectory() as home, campaign.WireFixture("ollama-cloud") as wire:
            base = Path(home)
            env = campaign.hermetic_environment(base)
            env[wire.key_env] = "synthetic-campaign-key"
            campaign.write_json(base / "catalog.json", campaign.priced_catalog("ollama-cloud", wire.base_url))
            wire.responses, first_sends = responses(policy, OTHER_BAD if mode == "still_wrong" else GOOD)
            expected_sends = len(wire.responses)
            if mode in ("disabled", "workflow_limit", "budget"):
                expected_sends = first_sends
            if mode == "unknown":
                wire.fail_at[first_sends] = 500
                expected_sends = first_sends + 1
            oracle = {"schema":"nimfactory.check-spec/0.2", "check_id":"delivery",
                      "kind":"oracle", "oracle_ref":str(campaign.ORACLE),
                      "mandatory":True, "timeout_ms":10000,
                      "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]}}
            spec = {"schema":"nimfactory.campaign/0.1", "id":"verifier-repair", "mode":"strict",
                    "candidate_sha":self.candidate_sha, "catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000",
                              "max_sends": first_sends if mode == "budget" else len(wire.responses)},
                    "targets":[{"id":"fixture", "provider":"ollama-cloud", "model":campaign.MODEL,
                                "base_url":wire.base_url,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[{"id":"gate", "phase":"prequal", "coder_mode":policy,
                                  "objective":BRIEF, "verify_delivery":True,
                                  "verifier_repair":mode != "disabled",
                                  "max_steps":3 if mode == "workflow_limit" else 6,
                                  "max_agent_iterations":6, "oracle":oracle}]}
            manifest, root = base / "manifest.json", base / "campaign"
            campaign.write_json(manifest, spec)
            self.cli(env, "prepare", "--input", manifest, "--out", root)
            self.assertEqual(wire.records, [])
            args = ("campaign", "run", "--input", manifest, "--out", root,
                    "--authorize-candidate", self.candidate_sha, "--allow-paid")
            process, report = self.invoke(env, *args)
            successful = mode == "success"
            self.assertEqual(process.returncode == 0, successful, (mode, report, process.stderr))
            self.assertIn("cases", report, report)
            case = report["cases"][0]
            self.assertEqual(len(wire.records), expected_sends, (mode, case))
            self.assertEqual(wire.errors, [], (mode, case))
            self.assertIs(case["qualified"], successful, case)
            budget_exception = policy == "json_patch" and mode == "budget"
            if budget_exception:
                # Preserve the typed pre-send refusal and the enclosing unknown
                # command; do not invent a terminal engine or delivery receipt.
                self.assertEqual(case["case_exception"],
                                 {"stage":"engine", "code":"budget_exhausted", "phase":"budget"}, case)
                self.assertEqual(case["status"], "unknown", case)
                self.assertEqual(case["commands"], [], case)
                self.assertNotIn("destination_delivered", case)
                verdicts = []
            else:
                self.assertIs(case["destination_delivered"], successful, case)
                interventions = case["commands"][0]["interventions"]
                verdicts = [x["verdict"] for x in interventions]
                self.assertEqual(verdicts[:3], ["plan_ready", "pass", "deterministic_verify_failed"], case)
            scheduled = mode not in ("disabled", "workflow_limit")
            if not budget_exception:
                self.assertEqual(verdicts.count("verifier_repair_scheduled"), int(scheduled), case)
            if not successful:
                self.assertFalse((Path(case["case_root"]) / "cwd/hello.py").exists())
            self.assertEqual(case["persisted_progress"]["plan_version"], 2 if scheduled else 1, case)
            if successful:
                self.assertEqual(verdicts[3:], ["verifier_repair_scheduled", "pass", "pass"], case)
                self.assertEqual(case["oracle"]["outcome"], "pass")
                self.assertEqual((Path(case["case_root"]) / "cwd/hello.py").read_text(), GOOD)
                self.assertIs(case["owner_work_preserved"], True)
            elif mode == "still_wrong":
                self.assertEqual(verdicts[3:], ["verifier_repair_scheduled", "pass", "deterministic_verify_failed"], case)
                self.assertEqual(case["oracle_status"], "not_executed")
            elif not budget_exception:
                self.assertEqual(case["oracle_status"], "not_executed")
            else:
                self.assertNotIn("oracle", case)
            artifacts = Path(case["case_root"]) / "artifacts"
            if scheduled:
                receipt_path = artifacts / "verifier_repair_v2.json"
                receipt_bytes = receipt_path.read_bytes()
                receipt = json.loads(receipt_bytes)
                self.assertEqual(receipt["attempts"], 1)
                self.assertEqual(receipt["from_version"], 1)
                self.assertEqual(receipt["to_version"], 2)
                self.assertEqual(receipt["provider_calls_at_scheduling"], 0)
                self.assertIs(receipt["qualification_claim"], False)
                self.assertIs(receipt["original_verification"]["ok"], False)
                self.assertEqual(receipt["original_verification"]["check_results"][0]["outcome"], "fail")
                bad_file = Path(receipt["source_tree"]) / "hello.py"
                self.assertEqual(bad_file.read_text(), BAD)
                old_plan = json.loads((artifacts / "plan_v1.json").read_text())
                new_plan = json.loads((artifacts / "plan_v2.json").read_text())
                self.assertEqual(new_plan["objective_contract"], old_plan["objective_contract"])
                for old, new in zip(old_plan["steps"], new_plan["steps"]):
                    for key in ("id", "depends_on", "postconditions", "target_files", "execution_mode", "agent_profile"):
                        self.assertEqual(new.get(key), old.get(key), (key, old, new))
                if mode not in ("unknown", "budget"):
                    repair_body = json.dumps(wire.records[first_sends]["body"], ensure_ascii=False)
                    self.assertIn("diagnostic", repair_body.lower())
                    self.assertIn("incorrect", repair_body)
            scope = next(x for x in report["budget"]["scopes"] if x["scope"] == "default")
            if mode == "unknown":
                self.assertEqual(scope["sends_spent"], first_sends)
                self.assertEqual(scope["sends_reserved"], 1)
                self.assertTrue(case["budget_has_unresolved_reservations"])
            else:
                self.assertEqual(scope["sends_spent"], expected_sends)
                self.assertEqual(scope["sends_reserved"], 0)
            _, replay = self.invoke(env, *args)
            if case["status"] == "unknown":
                expected = json.loads(json.dumps(report["cases"]))
                expected[0]["reason"] = "interrupted_or_unknown_attempt_no_automatic_replay"
                self.assertEqual(replay["cases"], expected)
                self.assertEqual(replay["budget"], report["budget"])
                self.assertIs(replay["ok"], False)
            else:
                self.assertEqual(replay["cases"], report["cases"])
            self.assertEqual(len(wire.records), expected_sends)
            if scheduled:
                self.assertEqual(receipt_path.read_bytes(), receipt_bytes)
                self.assertEqual(bad_file.read_text(), BAD)
            if mode in ("still_wrong", "unknown", "budget"):
                # Fresh command ID and fresh process, same durable project.
                envelope = {"schema":"nimfactory.command-envelope/0.2", "command_id":"fresh-repair-run",
                            "kind":"run", "project_id":case["project_id"],
                            "expected_plan_version":2,
                            "payload":{"verifier_repair":True,"coder_mode":policy,"max_steps":6}}
                retried, refused = self.invoke(env, "project", "--store", root / "state.sqlite",
                                              "--envelope-json", json.dumps(envelope))
                self.assertNotEqual(retried.returncode, 0, refused)
                self.assertIn(refused.get("verdict"),
                              ("verifier_repair_exhausted", "reconciliation_required"), refused)
                self.assertEqual(len(wire.records), expected_sends)
                self.assertEqual(wire.errors, [])
                self.assertEqual(receipt_path.read_bytes(), receipt_bytes)

    def test_corrected_code_passes_the_unchanged_verifier_in_both_modes(self):
        for policy in ("json_patch", "tooled"):
            with self.subTest(policy=policy): self.exercise(policy, "success")

    def test_second_wrong_program_stops_without_another_cycle(self):
        for policy in ("json_patch", "tooled"):
            with self.subTest(policy=policy): self.exercise(policy, "still_wrong")

    def test_unknown_repair_send_is_reserved_and_never_automatically_replayed(self):
        for policy in ("json_patch", "tooled"):
            with self.subTest(policy=policy): self.exercise(policy, "unknown")

    def test_disabled_workflow_and_budget_boundaries(self):
        for policy in ("json_patch", "tooled"):
            for mode in ("disabled", "workflow_limit", "budget"):
                with self.subTest(policy=policy, mode=mode): self.exercise(policy, mode)


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        os.environ["NIMFACTORY_CAMPAIGN_BINARY"] = str(Path(sys.argv.pop(1)).resolve(strict=True))
    unittest.main(verbosity=2)
