"""Public CLI witnesses for opt-in verifier repair; loopback models only.

The first process creates an accepted but behaviorally incorrect candidate.
Subsequent processes use the same RunStore, artifact store and budget ledger.
No test relaxes the verifier's original expectations or rewrites its oracle.
"""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

import test_campaign_cli as campaign
from test_compact_verifier_cli import BRIEF, compact_plan

AUTHORIZATION = "deterministic_repair_once"
WRONG = "print('incorrect')\n"
CORRECT = "print('bonjour')\n"


class VerifierRecoveryCLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        campaign.CampaignCLI.setUpClass.__func__(cls)

    def args(self, context, command_id, *, authorized=False, kind="run", **payload):
        body = dict(cwd=str(context["cwd"]), artifact_dir=str(context["artifacts"]),
                    worktree=str(context["base"] / "work"), objective=context.get("objective", BRIEF),
                    coder_mode=context["policy"], max_steps=8,
                    max_agent_iterations=6, delivery_policy="build_and_verify")
        body.update(payload)
        if authorized:
            body["explicit_authorization"] = AUTHORIZATION
        envelope = {"schema": "nimfactory.command-envelope/0.2", "kind": kind,
                    "command_id": command_id, "project_id": "verifier-repair-fixture",
                    "payload": body}
        return [str(self.binary), "project", "--store", str(context["store"]),
                "--cwd", str(context["cwd"]), "--artifact-dir", str(context["artifacts"]),
                "--worktree", str(context["base"] / "work"),
                "--envelope-json", json.dumps(envelope)]

    def call(self, context, command_id, *, success=False, **kwargs):
        proc = subprocess.run(self.args(context, command_id, **kwargs),
                              cwd=campaign.REPO, env=context["env"],
                              text=True, capture_output=True, timeout=120, check=False)
        try:
            report = json.loads(proc.stdout)
        except json.JSONDecodeError:
            self.fail(f"non-JSON CLI result ({proc.returncode}): {proc.stdout}\n{proc.stderr}")
        if success:
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            self.assertIs(report["ok"], True)
        else:
            self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            self.assertGreater(proc.returncode, 0, "refusal must not terminate by signal")
            self.assertIs(report["ok"], False)
        return report

    @contextmanager
    def fixture(self, policy="json_patch", graph=False):
        with tempfile.TemporaryDirectory(prefix="nf-verifier-repair-") as temporary, \
                campaign.WireFixture("ollama-cloud") as wire:
            base = Path(temporary)
            cwd = base / "cwd"
            cwd.mkdir()
            (cwd / "notes.txt").write_text("owner material, unchanged\n", encoding="utf-8")
            env = campaign.hermetic_environment(base)
            env.update(NIMFACTORY_PROVIDER="ollama-cloud", NIMFACTORY_MODEL=campaign.MODEL,
                       NIMFACTORY_BASE_URL=wire.base_url, OLLAMA_HOST=wire.base_url,
                       NIMFACTORY_PROVIDER_CATALOG=str(base / "catalog.json"),
                       NIMFACTORY_COMPACT_PLANNING="1")
            env[wire.key_env] = "synthetic-fixture-key"
            campaign.write_json(base / "catalog.json", campaign.priced_catalog("ollama-cloud", wire.base_url))
            for arguments in (["init", "-q"], ["add", "notes.txt"], ["commit", "-qm", "seed"]):
                subprocess.run(["git", *arguments], cwd=cwd, env=env, check=True,
                               text=True, capture_output=True, timeout=10)
            bad = json.loads(campaign.STEP)
            bad["patched_content"] = WRONG
            writes = [json.dumps(bad)] if policy == "json_patch" else [
                {"name": "workCreate", "arguments": {"path": "hello.py", "content": WRONG}},
                "File written. The host must check its behavior."]
            plan = compact_plan(None)
            objective = BRIEF
            entry_content = WRONG
            if graph:
                objective = ("Create helper.py exposing the function message() that returns bonjour, "
                             "and hello.py importing message() and printing bonjour followed by a newline. "
                             "Verify the exact output.")
                plan["summary"] = objective
                plan["check_catalog"].update(helper="file_exists:helper.py",
                                             defines="python_defines:helper.py::message")
                plan["objective_contract"]["checks"][:0] = ["@check:helper","@check:defines"]
                plan["objective_contract"]["expected_files"].insert(0,"helper.py")
                plan["steps"].insert(0, {"id":"helper","title":"Write helper.py with message",
                    "assigned_role":"coder","target_files":["helper.py"],"depends_on":[],
                    "postconditions":["@check:helper","@check:defines"]})
                plan["steps"][1]["depends_on"] = ["helper"]
                entry_content = "from helper import message\nprint(message())\n"
                sources = [("helper.py","def message():\n    return 'incorrect'\n"),
                           ("hello.py",entry_content)]
                writes = []
                for target, content in sources:
                    if policy == "json_patch":
                        proposal = json.loads(campaign.STEP)
                        proposal.update(target_file=target,patched_content=content)
                        writes.append(json.dumps(proposal))
                    else:
                        writes.extend([{"name":"workCreate","arguments":{"path":target,"content":content}},
                                       "File written. The host must check its behavior."])
            wire.responses = [json.dumps(plan), *writes]
            context = {"base": base, "cwd": cwd, "env": env, "wire": wire, "policy": policy,
                       "objective":objective,"store": base / "project.sqlite", "artifacts": base / "artifacts"}
            initial = self.call(context, "initial")
            self.assertEqual(initial["verdict"], "deterministic_verify_failed", initial)
            self.assertEqual(len(wire.records), len(wire.responses))
            self.assertEqual(wire.errors, [])
            context["initial"] = initial
            context["initial_sends"] = len(wire.records)
            context["source"] = Path(initial["accepted_tree_ref"])
            self.assertEqual((context["source"] / "hello.py").read_text(), entry_content)
            if graph:
                self.assertEqual((context["source"] / "helper.py").read_text(),
                                 "def message():\n    return 'incorrect'\n")
            yield context
            self.assertEqual(wire.errors, [])
            self.assertEqual((cwd / "notes.txt").read_text(), "owner material, unchanged\n")
            self.assertFalse((cwd / "hello.py").exists(), "build_and_verify must not deliver")

    def offer(self, context, content=CORRECT, **extra):
        reply = {"target_file": "hello.py", "decision": "Correct the implementation only",
                 "patched_content": content}
        reply.update(extra)
        context["wire"].responses.append(json.dumps(reply))

    def ledger(self, context):
        path = context["base"] / "budgets/verifier-repair-fixture.ledger/state.json"
        return path, json.loads(path.read_text(encoding="utf-8"))

    def assert_no_replay(self, context, command_id, expected):
        before = len(context["wire"].records)
        report = self.call(context, command_id, authorized=True)
        self.assertEqual(report["verdict"], expected, report)
        self.assertEqual(len(context["wire"].records), before)
        self.assertEqual(report["new_provider_calls"], 0)
        return report

    def test_correct_repairs_preserve_original_and_reprove_every_done_step(self):
        for policy in ("json_patch", "tooled"):
            with self.subTest(policy=policy), self.fixture(policy) as context:
                self.offer(context)
                report = self.call(context, "repair", authorized=True, success=True)
                self.assertIn(report["verdict"], ("done", "objective_met"), report)
                self.assertEqual(report["new_provider_calls"], 1)
                self.assertEqual(len(context["wire"].records), context["initial_sends"] + 1)
                self.assertEqual(report["current_plan_version"], 1)
                self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)
                tree = Path(report["accepted_tree_ref"])
                self.assertNotEqual(tree, context["source"])
                self.assertEqual((tree / "hello.py").read_text(), CORRECT)
                self.assertEqual((tree / "notes.txt").read_text(), "owner material, unchanged\n")
                run = subprocess.run([sys.executable, str(tree / "hello.py")], cwd=tree,
                                     capture_output=True, text=True, timeout=10, check=True)
                self.assertEqual(run.stdout, "bonjour\n")
                before = {s["id"]: s for s in context["initial"]["steps"]}
                for step in report["steps"]:
                    self.assertEqual(step["status"], "done")
                    self.assertEqual(step["criteria"], before[step["id"]]["criteria"])
                    self.assertEqual(step["result"]["proof_origin"], "verifier_repair_recheck")
                    for proof in step["result"]["verify"]["check_results"]:
                        self.assertEqual(proof["tree_ref"], "tree-sha256-" + report["accepted_tree_hash"])
                        self.assertEqual(proof["status"], "executed")
                        self.assertEqual(proof["outcome"], "pass")
                verify = next(s for s in report["steps"] if s["id"] == "verify")
                receipt = verify["result"]["verifier_repair"]
                self.assertEqual(receipt["attempts"], 1)
                self.assertIs(receipt["original_failure"]["verify"]["ok"], False)
                self.assertEqual(receipt["prior_steps"], context["initial"]["steps"])
                _, ledger = self.ledger(context)
                self.assertEqual(ledger["scopes"]["default"]["sends_spent"], len(context["wire"].records))
                self.assertEqual(ledger["scopes"]["default"]["sends_reserved"], 0)
                replay = self.call(context, "repair", authorized=True, success=True)
                self.assertIs(replay["replayed"], True)
                self.assertEqual(replay["new_provider_calls"], 0)
                self.assertEqual(len(context["wire"].records), context["initial_sends"] + 1)

    def test_transitive_module_repair_keeps_entry_and_all_previous_checks(self):
        for policy in ("json_patch", "tooled"):
            with self.subTest(policy=policy), self.fixture(policy, graph=True) as context:
                original = context["source"]
                entry = (original/"hello.py").read_bytes()
                helper = (original/"helper.py").read_bytes()
                self.offer(context, "def message():\n    return 'bonjour'\n", target_file="helper.py")
                report = self.call(context,"repair",authorized=True,success=True)
                self.assertIn(report["verdict"],("done","objective_met"),report)
                self.assertEqual(report["new_provider_calls"],1)
                self.assertEqual(report["current_plan_version"],1)
                candidate = Path(report["accepted_tree_ref"])
                self.assertNotEqual(candidate,original)
                self.assertEqual((original/"hello.py").read_bytes(),entry)
                self.assertEqual((original/"helper.py").read_bytes(),helper)
                self.assertEqual((candidate/"hello.py").read_bytes(),entry)
                self.assertEqual((candidate/"helper.py").read_text(),"def message():\n    return 'bonjour'\n")
                actions = [a for a in report["interventions"] if a["kind"]=="repair:deterministic"]
                self.assertEqual(len(actions),1)
                self.assertEqual(actions[0]["diagnostic"]["scope_kind"],"dependency_cone")
                self.assertEqual(actions[0]["diagnostic"]["target_count"],2)
                self.assertEqual(actions[0]["provider_calls"],1)
                before = {s["id"]:s for s in context["initial"]["steps"]}
                for step in report["steps"]:
                    self.assertEqual(step["criteria"],before[step["id"]]["criteria"])
                    self.assertEqual(step["status"],"done")
                    for proof in step["result"]["verify"]["check_results"]:
                        self.assertEqual(proof["tree_ref"],"tree-sha256-"+report["accepted_tree_hash"])
                        self.assertEqual(proof["status"],"executed")
                        self.assertEqual(proof["outcome"],"pass")
                receipt = next(s for s in report["steps"] if s["id"]=="verify")["result"]["verifier_repair"]
                self.assertEqual(receipt["selected_target"],"helper.py")
                self.assertEqual(receipt["selected_writer"],"helper")
                self.assertEqual(receipt["attempts"],1)
                self.assertEqual(receipt["prior_steps"],context["initial"]["steps"])
                self.assertEqual({x["path"] for x in receipt["repair_scope"]},{"hello.py","helper.py"})
                actual = subprocess.run([sys.executable,str(candidate/"hello.py")],cwd=candidate,
                                        capture_output=True,text=True,timeout=10,check=True)
                self.assertEqual(actual.stdout,"bonjour\n")
                self.assertEqual(len(context["wire"].records),context["initial_sends"]+1)
                replay = self.call(context,"repair",authorized=True,success=True)
                self.assertIs(replay["replayed"],True)
                self.assertEqual(replay["new_provider_calls"],0)
                self.assertEqual(len(context["wire"].records),context["initial_sends"]+1)

    def test_cone_cannot_write_a_file_outside_its_mandates(self):
        with self.fixture(graph=True) as context:
            self.offer(context,"changed owner content\n",target_file="notes.txt")
            failed = self.call(context,"repair",authorized=True)
            self.assertEqual(failed["verdict"],"verifier_recovery_patch_refused",failed)
            self.assertEqual(failed["accepted_tree_ref"],str(context["source"]))
            self.assertEqual((context["source"]/"notes.txt").read_text(),"owner material, unchanged\n")
            self.assert_no_replay(context,"other-key","verifier_recovery_exhausted")

    def test_one_action_ceiling_counts_only_the_new_repair(self):
        with self.fixture() as context:
            self.offer(context)
            report = self.call(context, "single-action", authorized=True, success=True, max_steps=1)
            self.assertEqual(report["verdict"], "verifier_recovery_pass", report)
            self.assertEqual(report["max_workflow_steps"], 1)
            self.assertEqual([row["kind"] for row in report["interventions"]],
                             ["repair:deterministic"])
            self.assertEqual(report["new_provider_calls"], 1)
            self.assertEqual(len(context["wire"].records), context["initial_sends"] + 1)
            self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)
            self.assertEqual(Path(report["accepted_tree_ref"], "hello.py").read_text(), CORRECT)
            replay = self.call(context, "single-action", authorized=True, success=True, max_steps=1)
            self.assertIs(replay["replayed"], True)
            self.assertEqual(replay["new_provider_calls"], 0)
            self.assertEqual(len(context["wire"].records), context["initial_sends"] + 1)

    def test_wrong_repair_exhausts_durable_allowance_even_with_new_command_ids(self):
        with self.fixture() as context:
            self.offer(context, "print('still incorrect')\n")
            failed = self.call(context, "repair", authorized=True)
            self.assertEqual(failed["verdict"], "verifier_recovery_verification_failed", failed)
            self.assertEqual(failed["accepted_tree_ref"], str(context["source"]))
            self.assert_no_replay(context, "repair-again", "verifier_recovery_exhausted")
            replay = self.call(context, "repair", authorized=True)
            self.assertEqual(replay["new_provider_calls"], 0)
            self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)

    def test_model_cannot_rewrite_expectations_or_expand_target(self):
        for extra in ({"checks": []}, {"target_file": "notes.txt"}):
            with self.subTest(extra=extra), self.fixture() as context:
                self.offer(context, **extra)
                failed = self.call(context, "repair", authorized=True)
                self.assertEqual(failed["verdict"], "verifier_recovery_patch_refused", failed)
                self.assert_no_replay(context, "new-key", "verifier_recovery_exhausted")
                self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)

    def test_stale_tree_or_missing_observation_never_sends(self):
        for damage in ("tree", "observations"):
            with self.subTest(damage=damage), self.fixture() as context:
                if damage == "tree":
                    (context["source"] / "hello.py").write_text("print('tampered')\n")
                    expected = "verifier_recovery_stale_source"
                else:
                    shutil.rmtree(context["artifacts"] / "check_artifacts")
                    expected = "verifier_recovery_evidence_refused"
                refused = self.assert_no_replay(context, "repair", expected)
                admission = refused["verifier_repair_admission"]
                self.assertEqual(admission["status"],"refused_before_claim")
                self.assertIs(admission["claimed"],False)
                self.assertEqual(admission["provider_calls"],0)
                self.assertEqual(admission["reason"],"source_changed" if damage=="tree" else "evidence_refused")

    def test_operator_control_and_missing_authorization_never_send(self):
        for control in ("pause", "abort", "no-authorization"):
            with self.subTest(control=control), self.fixture() as context:
                before = len(context["wire"].records)
                if control != "no-authorization":
                    self.call(context, "operator", kind=control, success=True, reason="fixture stop")
                    if control == "pause":
                        # Pausing succeeds; attempting a run while paused is a
                        # refusal, not a successful execution or implicit resume.
                        paused = self.assert_no_replay(context, "repair", "paused")
                        self.assertIs(paused["paused"], True)
                        self.assertEqual(paused["next_action"], "resume")
                        self.assertEqual(paused["new_provider_calls"], 0)
                        self.assertEqual(len(context["wire"].records), before)
                    else:
                        self.assert_no_replay(context, "repair", "aborted")
                else:
                    self.call(context, "repair")
                    self.assertEqual(len(context["wire"].records), before)

    def test_budget_ceiling_refuses_before_claim_and_send(self):
        with self.fixture() as context:
            path, ledger = self.ledger(context)
            ledger["scopes"]["default"]["max_sends"] = context["initial_sends"]
            campaign.write_json(path, ledger)  # Test-only host envelope reduction.
            self.assert_no_replay(context, "repair", "verifier_recovery_budget_blocked")

    def test_unknown_provider_cost_stays_reserved_across_processes(self):
        with self.fixture() as context:
            self.offer(context)
            context["wire"].fail_at[context["initial_sends"]] = 500
            failed = self.call(context, "repair", authorized=True)
            self.assertEqual(failed["verdict"], "reconciliation_required", failed)
            path, ledger = self.ledger(context)
            self.assertEqual(ledger["scopes"]["default"]["sends_reserved"], 1)
            self.assertTrue(any(r["state"] == "unknown" for r in ledger["reservations"].values()))
            original = path.read_bytes()
            self.assert_no_replay(context, "new-key", "reconciliation_required")
            self.assertEqual(path.read_bytes(), original)
            self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)

    def late_response(self, context, intervention):
        self.offer(context)
        entered, release = threading.Event(), threading.Event()
        original_response = campaign.response_body

        def delayed(*args, **kwargs):
            entered.set()
            if not release.wait(40):
                raise RuntimeError("fixture response was not released")
            return original_response(*args, **kwargs)

        with patch.object(campaign, "response_body", delayed):
            process = subprocess.Popen(self.args(context, "late-repair", authorized=True),
                                       cwd=campaign.REPO, env=context["env"],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            try:
                self.assertTrue(entered.wait(15), "repair did not reach physical send")
                # A separate process acts after the real HTTP request and
                # before its response. No sleep-based concurrency assumption.
                intervention()
                release.set()
                stdout, stderr = process.communicate(timeout=120)
            finally:
                release.set()
                if process.poll() is None:
                    process.kill()
                process.communicate(timeout=10)
        self.assertGreater(process.returncode, 0, stdout + stderr)
        report = json.loads(stdout)
        self.assertIs(report["ok"], False)
        self.assertEqual(report["verdict"], "stale_project_state", report)
        self.assertEqual(report["accepted_tree_ref"], str(context["source"]))
        self.assertEqual(len(context["wire"].records), context["initial_sends"] + 1)
        self.assertEqual(report["new_provider_calls"], 1)
        path, ledger = self.ledger(context)
        self.assertEqual(ledger["scopes"]["default"]["sends_spent"], context["initial_sends"] + 1)
        self.assertEqual(ledger["scopes"]["default"]["sends_reserved"], 0)
        ledger_bytes = path.read_bytes()
        replay = self.assert_no_replay(context, "late-repair", "stale_project_state")
        self.assertIs(replay["replayed"], True)
        self.assertEqual(path.read_bytes(), ledger_bytes)
        return report

    def test_operator_pause_during_send_fences_the_late_result(self):
        for policy in ("json_patch", "tooled"):
            with self.subTest(policy=policy), self.fixture(policy) as context:
                def request_pause():
                    pending = self.call(context, "concurrent-pause", kind="pause",
                                        success=True, reason="hold late repair")
                    self.assertEqual(pending["verdict"], "pause_requested", pending)
                    self.assertIs(pending["pause_requested"], True)
                    self.assertIs(pending["paused"], False)

                report = self.late_response(context, request_pause)
                self.assertIs(report["paused"], True)
                self.assertIs(report["pause_requested"], False)
                self.assertEqual(report["next_action"], "resume")
                self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)
                # Independently inspect the durable state after the worker exits.
                # The rejection and pause must not replace the original proof tree.
                with sqlite3.connect(context["store"].resolve().as_uri() + "?mode=ro",
                                     uri=True) as db:
                    row = db.execute("SELECT state_json FROM nf_runs WHERE run_id=?",
                                     ("project:verifier-repair-fixture",)).fetchone()
                self.assertIsNotNone(row)
                state = json.loads(row[0])
                for field in ("paused", "pause_requested", "next_action", "accepted_tree_ref",
                              "accepted_tree_hash", "last_verdict"):
                    self.assertEqual(report[field], state[field], field)
                self.assertEqual(state["last_verdict"], "deterministic_verify_failed")
                self.assertEqual(state["steps"], context["initial"]["steps"])
                replay = self.assert_no_replay(context, "late-repair", "stale_project_state")
                self.assertIs(replay["replayed"], True)
                self.assertIs(replay["paused"], True)
                self.assertIs(replay["pause_requested"], False)
                self.assertEqual(replay["next_action"], "resume")
                self.assert_no_replay(context, "new-while-paused", "paused")

    def test_source_change_during_send_fences_the_late_result(self):
        with self.fixture() as context:
            tampered = "print('changed while provider active')\n"
            self.late_response(context, lambda: (context["source"] / "hello.py").write_text(tampered))
            self.assertEqual((context["source"] / "hello.py").read_text(), tampered)
            self.assert_no_replay(context, "new-after-mutation", "verifier_recovery_exhausted")

    def test_killed_process_cannot_reopen_repair_allowance(self):
        with self.fixture() as context:
            self.offer(context)
            entered, release = threading.Event(), threading.Event()
            original_response = campaign.response_body

            def delayed(*args, **kwargs):
                entered.set()
                if not release.wait(20):
                    raise RuntimeError("fixture response was not released")
                return original_response(*args, **kwargs)

            with patch.object(campaign, "response_body", delayed):
                process = subprocess.Popen(self.args(context, "killed", authorized=True),
                                           cwd=campaign.REPO, env=context["env"],
                                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                try:
                    reached_send = entered.wait(15)
                finally:
                    if process.poll() is None:
                        process.kill()
                    stdout, stderr = process.communicate(timeout=10)
                    release.set()
                self.assertTrue(reached_send,
                                f"repair did not reach physical send: {stdout}\n{stderr}")
            self.assert_no_replay(context, "after-kill", "reconciliation_required")
            self.assertEqual(len(context["wire"].records), context["initial_sends"] + 1)
            self.assertEqual((context["source"] / "hello.py").read_text(), WRONG)


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        os.environ["NIMFACTORY_CAMPAIGN_BINARY"] = str(Path(sys.argv.pop(1)).resolve(strict=True))
    unittest.main(verbosity=2)
