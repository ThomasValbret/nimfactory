"""Real-engine witnesses: compact verifier omissions never call a verifier LLM.

Uses the existing campaign wire fixture; only a loopback server is contacted.
Run with the same clean, compiled CLI as test_campaign_cli.py.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import test_campaign_cli as campaign


BRIEF = "Create hello.py that prints bonjour and verify its exact output."


def compact_plan(omitted):
    verifier = {"id": "verify", "title": "Verify the exact output", "depends_on": ["write"],
                "assigned_role": "verifier", "execution_mode": "deterministic_verify",
                "postconditions": ["@check:run"]}
    if omitted:
        del verifier[omitted]
    return {
        "schema": "nimfactory.plan-wire/0.1", "summary": BRIEF,
        "check_catalog": {
            "file": "file_exists:hello.py",
            "run": {"argv": ["python3", "hello.py"], "exit_code": 0,
                    "stdout_exact": "bonjour\n"}},
        "objective_contract": {"checks": ["@check:file", "@check:run"],
                               "expected_files": ["hello.py"], "excluded_paths": []},
        "steps": [{"id": "write", "title": "Write hello.py", "depends_on": [],
                   "assigned_role": "coder", "target_files": ["hello.py"],
                   "postconditions": ["@check:file"]}, verifier],
    }


class CompactVerifierCLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        campaign.CampaignCLI.setUpClass.__func__(cls)

    def cli(self, env, *arguments):
        return campaign.CampaignCLI.cli(self, env, *arguments)

    def exercise(self, policy, omitted, faulty=False):
        provider = "ollama-cloud"
        with tempfile.TemporaryDirectory() as home, campaign.WireFixture(provider) as wire:
            base = Path(home)
            env = campaign.hermetic_environment(base)
            env[wire.key_env] = "synthetic-campaign-key"
            env["NIMFACTORY_COMPACT_PLANNING"] = "1"
            campaign.write_json(base / "catalog.json", campaign.priced_catalog(provider, wire.base_url))
            plan = compact_plan(omitted)
            content = "print('incorrect')\n" if faulty else "print('bonjour')\n"
            patch = json.loads(campaign.STEP)
            patch["patched_content"] = content
            writes = [json.dumps(patch)] if policy == "json_patch" else [
                {"name": "workCreate", "arguments": {"path": "hello.py", "content": content}},
                "File written; the host must verify its output."]
            wire.responses = [json.dumps(plan)] + writes
            sends = len(wire.responses)
            manifest, root = base / "manifest.json", base / "campaign"
            campaign.write_json(manifest, {
                "schema": "nimfactory.campaign/0.1", "id": "compact-verifier", "mode": "strict",
                "candidate_sha": self.candidate_sha, "catalog_path": "catalog.json",
                "budget": {"ceiling_microusd": "1000000", "max_sends": sends},
                "targets": [{"id": "fixture", "provider": provider, "model": campaign.MODEL,
                             "base_url": wire.base_url,
                             "generation": {"temperature": 0, "max_retries": 0}}],
                "scenarios": [{"id": "gate", "phase": "prequal", "coder_mode": policy,
                               "objective": BRIEF, "verify_delivery": True,
                               "max_steps": 4, "max_agent_iterations": 6,
                               "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "delivery",
                                          "kind": "oracle", "oracle_ref": str(campaign.ORACLE),
                                          "mandatory": True, "timeout_ms": 10000,
                                          "expect": {"exit_code": 0,
                                                     "stdout_contains": ["PASS campaign hello oracle"]}}}],
            })
            self.cli(env, "prepare", "--input", manifest, "--out", root)
            self.assertEqual(wire.records, [])
            args = ("run", "--input", manifest, "--out", root,
                    "--authorize-candidate", self.candidate_sha, "--allow-paid")

            def run_failure():
                proc = subprocess.run([str(self.binary), "campaign", *map(str, args)],
                                      cwd=campaign.REPO, env=env, capture_output=True,
                                      text=True, timeout=90, check=False)
                self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
                return json.loads(proc.stdout)

            report = run_failure() if faulty else self.cli(env, *args)
            case = report["cases"][0]
            interventions = case["commands"][0]["interventions"]
            verdicts = [row["verdict"] for row in interventions]
            self.assertEqual(verdicts[:2], ["plan_ready", "pass"], verdicts)
            self.assertEqual(verdicts[2:], ["deterministic_verify_failed"] if faulty else ["pass"])
            self.assertEqual(case["metrics"]["plan_format_repairs"], 0)
            self.assertEqual(case["metrics"]["physical_exchanges"], sends)
            self.assertIs(case["trace"]["complete"], True)
            self.assertEqual(case["persisted_progress"]["plan_version"], 1)
            self.assertEqual(case["persisted_progress"]["step_counts"]["done"], 1 if faulty else 2)
            self.assertIs(case["qualified"], not faulty)
            self.assertIs(case["destination_delivered"], not faulty)
            if faulty:
                self.assertEqual(case["oracle_status"], "not_executed")
            else:
                self.assertEqual(case["oracle"]["outcome"], "pass")
                self.assertIs(case["owner_work_preserved"], True)
                self.assertEqual((Path(case["case_root"]) / "cwd" / "hello.py").read_text(), content)
            if faulty:
                # Native evidence is persisted before returning the original failure.
                verification_path = Path(case["case_root"]) / "artifacts/verify.json"
                verification_bytes = verification_path.read_bytes()
                verification = json.loads(verification_bytes)
                evidence = verification["details"]["deterministic_recovery"]
                self.assertIs(verification["ok"], False)
                self.assertEqual(evidence["schema"], "nimfactory.deterministic-recovery/0.1")
                self.assertEqual(evidence["plan_version"], 1)
                self.assertEqual(evidence["step_id"], "verify")
                self.assertEqual(evidence["source_hash"], case["tree_hash"])
                self.assertIs(evidence["integrity_verified"], True)
                self.assertIs(evidence["revision_candidate"], True)
                self.assertEqual(evidence["reason"], "executed_behavior_failure")
                self.assertEqual(evidence["failed_checks"], 1)
                self.assertIs(evidence["automatic_model_retry"], False)
                self.assertIs(evidence["qualification_claim"], False)
                self.assertRegex(evidence["evidence_sha256"], r"^[0-9a-f]{64}$")
                self.assertEqual(verification["check_results"][0]["status"], "executed")
                self.assertEqual(verification["check_results"][0]["outcome"], "fail")
                self.assertTrue(verification["check_results"][0]["observation"])
                source_file = Path(case["accepted_tree"]) / "hello.py"
                self.assertEqual(source_file.read_text(), content)
            scope = next(row for row in report["budget"]["scopes"] if row["scope"] == "default")
            self.assertEqual(scope["sends_spent"], sends)
            self.assertEqual(scope["sends_reserved"], 0)
            replay = run_failure() if faulty else self.cli(env, *args)
            self.assertEqual(replay["cases"], report["cases"])
            self.assertEqual(len(wire.records), sends)
            self.assertEqual(wire.errors, [])
            if faulty:
                self.assertEqual(verification_path.read_bytes(), verification_bytes)
                self.assertEqual(source_file.read_text(), content)

    def test_campaign_host_authorization_reaches_real_verifier_recovery_and_oracle(self):
        for policy in ("json_patch", "tooled"):
            for mode in ("fixed", "incorrect", "already_correct", "unknown"):
                with self.subTest(policy=policy, mode=mode), tempfile.TemporaryDirectory() as home, campaign.WireFixture("ollama-cloud") as wire:
                    base = Path(home)
                    env = campaign.hermetic_environment(base)
                    env[wire.key_env] = "synthetic-campaign-key"
                    campaign.write_json(base/"catalog.json", campaign.priced_catalog("ollama-cloud", wire.base_url))
                    good = "print('bonjour')\n"
                    wrong = "print('incorrect')\n"
                    initial = good if mode == "already_correct" else wrong
                    patch = json.loads(campaign.STEP)
                    patch["patched_content"] = initial
                    writes = [json.dumps(patch)] if policy == "json_patch" else [
                        {"name":"workCreate","arguments":{"path":"hello.py","content":initial}},
                        "File written; the host must verify its output."]
                    wire.responses = [json.dumps(compact_plan(None)), *writes]
                    if mode != "already_correct":
                        wire.responses.append(json.dumps({"target_file":"hello.py",
                            "decision":"Correct implementation only",
                            "patched_content":wrong.replace("incorrect","still wrong") if mode=="incorrect" else good}))
                    sends = len(wire.responses)
                    if mode == "unknown":
                        wire.fail_at[sends-1] = 500
                    manifest, root = base/"manifest.json", base/"campaign"
                    campaign.write_json(manifest, {
                        "schema":"nimfactory.campaign/0.1","id":"authorized-verifier","mode":"strict",
                        "candidate_sha":self.candidate_sha,"catalog_path":"catalog.json",
                        "budget":{"ceiling_microusd":"1000000","max_sends":sends,
                                  "series":[{"scenario_id":"gate","ceiling_microusd":"1000000","max_sends":sends}],
                                  "isolate_targets":True},
                        "targets":[{"id":"fixture","provider":"ollama-cloud","model":campaign.MODEL,
                                    "base_url":wire.base_url,"generation":{"temperature":0,"max_retries":0}}],
                        "scenarios":[{"id":"gate","phase":"prequal","coder_mode":policy,"objective":BRIEF,
                                      "verify_delivery":True,"verifier_repair":True,"max_steps":8,
                                      "max_agent_iterations":6,
                                      "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"delivery",
                                                "kind":"oracle","oracle_ref":str(campaign.ORACLE),
                                                "mandatory":True,"timeout_ms":10000,
                                                "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]}}}]})
                    prepared = self.cli(env,"prepare","--input",manifest,"--out",root)
                    self.assertIs(prepared["cases"][0]["verifier_repair_authorized"],True)
                    self.assertEqual(wire.records,[])
                    args = ("run","--input",manifest,"--out",root,
                            "--authorize-candidate",self.candidate_sha,"--allow-paid")
                    expected_ok = mode in ("fixed","already_correct")
                    def run():
                        proc = subprocess.run([str(self.binary),"campaign",*map(str,args)],
                                              cwd=campaign.REPO,env=env,capture_output=True,text=True,timeout=90,check=False)
                        self.assertEqual(proc.returncode==0,expected_ok,proc.stdout+proc.stderr)
                        return json.loads(proc.stdout)
                    report = run()
                    case = report["cases"][0]
                    self.assertIs(case["verifier_repair_authorized"],True)
                    command = json.loads((Path(case["case_root"])/"command.json").read_text())
                    self.assertEqual(command["payload"]["explicit_authorization"],"deterministic_repair_once")
                    actions = case["commands"][0]["interventions"]
                    repairs = [a for a in actions if a["kind"]=="repair:deterministic"]
                    self.assertEqual(len(repairs),0 if mode=="already_correct" else 1,case)
                    if repairs:
                        self.assertIn("deterministic_verify_failed",[a["verdict"] for a in actions])
                        self.assertEqual(repairs[0]["provider_calls"],1)
                        self.assertEqual(repairs[0]["diagnostic"]["attempts"],1)
                        self.assertEqual(repairs[0]["diagnostic"]["limit"],1)
                        self.assertIs(repairs[0]["diagnostic"]["unknown"],mode=="unknown")
                        expected = {"fixed":"verifier_recovery_pass",
                                    "incorrect":"verifier_recovery_verification_failed",
                                    "unknown":"reconciliation_required"}
                        self.assertEqual(repairs[0]["verdict"],expected[mode],case)
                    self.assertIs(case["qualified"],expected_ok,case)
                    self.assertIs(case["destination_delivered"],expected_ok,case)
                    if expected_ok:
                        self.assertEqual(case["oracle"]["outcome"],"pass")
                        self.assertEqual((Path(case["case_root"])/"cwd"/"hello.py").read_text(),good)
                    else:
                        self.assertEqual(case["oracle_status"],"not_executed")
                        self.assertFalse((Path(case["case_root"])/"cwd"/"hello.py").exists())
                    self.assertIs(case["owner_work_preserved"],True)
                    self.assertEqual(case["status"],"unknown" if mode=="unknown" else ("qualified" if expected_ok else "failed"))
                    scope = next(row for row in report["budget"]["scopes"] if row["scope"]=="default")
                    self.assertEqual(scope["sends_reserved"],1 if mode=="unknown" else 0)
                    self.assertEqual(scope["sends_spent"]+scope["sends_reserved"],sends)
                    again = run()
                    self.assertEqual(again["budget"],report["budget"])
                    self.assertEqual(len(wire.records),sends)
                    self.assertEqual(wire.errors,[])

    def test_explicit_and_completed_routes_execute_without_extra_model_calls(self):
        for policy in ("json_patch", "tooled"):
            for omitted in (None, "execution_mode", "assigned_role"):
                with self.subTest(policy=policy, omitted=omitted):
                    self.exercise(policy, omitted)

    def test_completed_route_rejects_wrong_behavior_and_replays_without_sends(self):
        self.exercise("json_patch", "execution_mode", faulty=True)
        self.exercise("tooled", "execution_mode", faulty=True)


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        os.environ["NIMFACTORY_CAMPAIGN_BINARY"] = str(Path(sys.argv.pop(1)).resolve(strict=True))
    unittest.main(verbosity=2)
