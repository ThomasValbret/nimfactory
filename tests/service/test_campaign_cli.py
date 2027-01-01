"""Offline witnesses for the real campaign CLI, engine and four HTTP dialects.

Usage: python3 tests/service/test_campaign_cli.py /absolute/path/to/nimfactory
Or set NIMFACTORY_CAMPAIGN_BINARY when invoking unittest discovery. All model
responses and prices are synthetic; only a loopback server receives requests.
A green broker response alone is insufficient: each case must qualify through
an executed external oracle, physical exchange evidence and the shared ledger.
"""
from contextlib import closing
from datetime import datetime, timedelta, timezone
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
from urllib.parse import urlsplit


REPO = Path(__file__).resolve().parents[2]
PLAN = (REPO / "tests/fixtures/mock_llm/objective_contract_plan.json").read_text(encoding="utf-8")
STEP = (REPO / "fixtures/hello_empty/inject/step_hello.json").read_text(encoding="utf-8")
ORACLE = REPO / "tests/fixtures/campaigns/hello_oracle.py"
MODEL = "campaign-fixture-v1"
DIALECTS = {
    "openai-compatible": ("openai", "/v1", "/v1/chat/completions", "OPENAI_COMPATIBLE_API_KEY"),
    "anthropic": ("anthropic", "/v1", "/v1/messages", "ANTHROPIC_API_KEY"),
    "gemini": ("gemini", "/v1beta", "/v1beta/models/" + MODEL + ":generateContent", "GEMINI_API_KEY"),
    "ollama-cloud": ("ollama", "", "/api/chat", "OLLAMA_API_KEY"),
}


def hermetic_environment(home):
    # Do not inherit provider credentials, role overrides, HTTP proxies, SDK
    # configuration, user Git hooks or a Python module search path.
    env = {key: os.environ[key] for key in ("PATH", "LD_LIBRARY_PATH", "SYSTEMROOT")
           if key in os.environ}
    env.update({
        "HOME": str(home), "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8",
        "NIMFACTORY_ALLOW_NETWORK": "0", "NIMFACTORY_DISABLE_KEYS_FILE": "1",
        "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": os.devnull,
        "GIT_TERMINAL_PROMPT": "0", "GIT_AUTHOR_NAME": "Campaign fixture",
        "GIT_AUTHOR_EMAIL": "campaign@fixture.test", "GIT_COMMITTER_NAME": "Campaign fixture",
        "GIT_COMMITTER_EMAIL": "campaign@fixture.test",
    })
    return env


def response_body(protocol, content, input_tokens, output_tokens):
    if protocol == "gemini":
        return {
            "candidates": [{"content": {"role": "model", "parts": [{"text": content}]},
                            "finishReason": "STOP"}],
            "usageMetadata": {"promptTokenCount": input_tokens,
                              "candidatesTokenCount": output_tokens,
                              "totalTokenCount": input_tokens + output_tokens},
        }
    if protocol == "anthropic":
        return {
            "id": "synthetic-campaign", "type": "message", "role": "assistant", "model": MODEL,
            "content": [{"type": "text", "text": content}], "stop_reason": "end_turn",
            "usage": {"input_tokens": input_tokens, "output_tokens": output_tokens},
        }
    if protocol == "ollama":
        message = {"role": "assistant", "content": content}
        if isinstance(content, dict):
            message = {"role": "assistant", "content": "", "tool_calls": [{"function": content}]}
        return {
            "model": MODEL, "message": message,
            "done": True, "done_reason": "stop", "prompt_eval_count": input_tokens,
            "eval_count": output_tokens,
        }
    return {
        "id": "synthetic-campaign", "object": "chat.completion", "model": MODEL,
        "choices": [{"index": 0, "message": {"role": "assistant", "content": content},
                     "finish_reason": "stop"}],
        "usage": {"prompt_tokens": input_tokens, "completion_tokens": output_tokens,
                  "total_tokens": input_tokens + output_tokens},
    }


class WireFixture:
    """FIFO responses, with every unexpected route or excess send recorded."""

    def __init__(self, provider, usage=(100, 50), expected_authorization=None):
        self.expected_authorization = expected_authorization
        self.protocol, self.suffix, self.route, self.key_env = DIALECTS[provider]
        self.usage = usage
        self.omit_output_counter_at = None
        self.echo_request_model = False
        self.fail_at = {}
        self.responses = (PLAN, STEP, PLAN, STEP)
        self.records = []
        self.errors = []
        self.lock = threading.Lock()
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, _format, *_args):
                pass

            def reply(self, status, value):
                payload = json.dumps(value, ensure_ascii=False).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(payload)

            def do_POST(self):
                if (fixture.expected_authorization is not None and
                        self.headers.get_all("Authorization") != [fixture.expected_authorization]):
                    with fixture.lock:
                        fixture.errors.append("wrong project credential on the wire")
                    self.reply(401, {"error": "wrong fixture credential"})
                    return
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= 2_000_000:
                    with fixture.lock:
                        fixture.errors.append("invalid request body length")
                    self.reply(400, {"error": "invalid request body length"})
                    return
                raw = self.rfile.read(length)
                try:
                    body = json.loads(raw)
                except (UnicodeDecodeError, json.JSONDecodeError):
                    with fixture.lock:
                        fixture.errors.append("non-JSON request body")
                    self.reply(400, {"error": "non-JSON request body"})
                    return
                with fixture.lock:
                    index = len(fixture.records)
                    fixture.records.append({"path": self.path, "body": body})
                    error = ""
                    if urlsplit(self.path).path != fixture.route:
                        error = "unexpected inference route: " + self.path
                    elif index >= len(fixture.responses):
                        error = "unexpected extra model send after FIFO responses"
                    if error:
                        fixture.errors.append(error)
                if error:
                    self.reply(500, {"error": error})
                elif index in fixture.fail_at:
                    status = fixture.fail_at[index]
                    if status == 0:
                        self.close_connection = True
                    elif status == 204:
                        self.send_response(204)
                        self.send_header("Content-Length", "0")
                        self.end_headers()
                    else:
                        self.reply(status, {"error": "private-fixture-failure"})
                else:
                    content = fixture.responses[index]
                    reply = response_body(fixture.protocol, content, *fixture.usage)
                    if fixture.echo_request_model:
                        reply["model"] = body["model"]
                    if index == fixture.omit_output_counter_at:
                        reply.pop("eval_count")
                    self.reply(200, reply)

            def do_GET(self):
                with fixture.lock:
                    fixture.errors.append("unexpected discovery request: " + self.path)
                self.reply(500, {"error": "catalogue is supplied; discovery is not authorized"})

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.base_url = "http://127.0.0.1:" + str(self.server.server_address[1]) + self.suffix
        self.thread = threading.Thread(target=self.server.serve_forever,
                                       kwargs={"poll_interval": 0.05}, daemon=True)

    def __enter__(self):
        self.thread.start()
        return self

    def __exit__(self, *_args):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def priced_catalog(provider, base_url):
    now = datetime.now(timezone.utc)
    observed = (now - timedelta(minutes=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    expires = (now + timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return {
        "schema": "nimfactory.provider-catalog/0.1", "generated_at": observed,
        "models": [{
            "provider": provider, "id": MODEL, "name": "Synthetic campaign witness",
            "base_url": base_url, "source_url": "https://fixture.test/models",
            "observed_at": observed, "expires_at": expires,
            "pricing": {
                "status": "known", "currency": "USD", "unit": "microusd_per_million_tokens",
                "input": "1", "output": "1", "source_url": "https://fixture.test/pricing",
                "observed_at": observed, "expires_at": expires, "method": "verified_snapshot",
                "verification_ref": "offline-campaign-wire-fixture",
            },
        }],
    }


def recovery_fixture():
    packs = REPO / "tests/fixtures/campaigns"
    def scenarios(folder):
        path = packs / folder
        items = json.loads((path/"scenarios.json").read_text())["scenarios"]
        for item in items:
            oracle = item["oracle"]
            oracle["oracle_ref"] = str(path/oracle["oracle_ref"])
        return items
    recovery = scenarios("omnitest-recovery")
    gate, median, agg = [item["recovery"] for item in recovery]
    def repair(item, code):
        return json.dumps({"target_file":item["target_file"], "decision":"correct output",
                           "patched_content":code})
    fix_gate = repair(gate, "import sys\nprint(2 * int(sys.argv[1]))\n")
    fix_median = repair(median, median["initial_content"].replace(
        "import sys", "import sys\nfrom statistics import median as middle").replace(
        "values[len(values)//2]", "middle(values)"))
    checks = {"file":"file_exists:totals.py"}
    checks.update({f"c{i}":test for i,test in enumerate(agg["checks"])})
    refs = ["@check:" + key for key in checks]
    revision = {"schema":"nimfactory.plan-wire/0.1","summary":recovery[-1]["objective"],
        "change_notes":"Renommer la fonction publique et adapter son appel.",
        "check_catalog":checks,
        "objective_contract":{"checks":refs,"expected_files":["totals.py"],"excluded_paths":[]},
        "steps":[{"id":"repair","title":"Corriger totals.py","target_files":["totals.py"],
                  "task_goal":"Exposer aggregate et l'appeler depuis la CLI au lieu de summarize.",
                  "depends_on":[],"postconditions":refs}]}
    create = {"name":"workCreate","arguments":{"path":"totals.py",
              "content":agg["initial_content"].replace("summarize", "aggregate")}}
    return scenarios("omnitest")[:2] + recovery, [fix_gate,fix_median,json.dumps(revision),create,"livré"]


class CampaignCLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        configured = os.environ.get("NIMFACTORY_CAMPAIGN_BINARY", "")
        if not configured:
            raise RuntimeError("Pass the compiled binary as argv[1] or set NIMFACTORY_CAMPAIGN_BINARY")
        cls.binary = Path(configured).resolve(strict=True)
        with tempfile.TemporaryDirectory(prefix="nf-campaign-version-") as temporary:
            proc = subprocess.run([str(cls.binary), "campaign", "version"], cwd=REPO,
                                  env=hermetic_environment(temporary), capture_output=True,
                                  text=True, timeout=30, check=False)
        if proc.returncode != 0:
            raise RuntimeError("campaign version failed: " + proc.stdout + proc.stderr)
        version = json.loads(proc.stdout)
        cls.candidate_sha = version["candidate_sha"]
        if len(cls.candidate_sha) != 40 or any(c not in "0123456789abcdef" for c in cls.candidate_sha):
            raise RuntimeError("campaign version did not identify an exact candidate SHA")
        if version.get("build_clean") is not True or version.get("inference_calls") != 0:
            raise RuntimeError("campaign binary must identify a clean source tree without inference")

    def cli(self, env, *arguments):
        proc = subprocess.run([str(self.binary), "campaign", *map(str, arguments)], cwd=REPO,
                              env=env, capture_output=True, text=True, timeout=90, check=False)
        self.assertEqual(proc.returncode, 0, proc.stdout + "\n" + proc.stderr)
        value = json.loads(proc.stdout)
        state = value["state"] if arguments[0] == "inspect" else value
        self.assertIs(state["ok"], True, value)
        return value

    def assert_proofs(self, report, provider, fixture, root):
        self.assertEqual(report["schema"], "nimfactory.campaign-report/0.1")
        self.assertEqual(report["status"], "completed", report)
        self.assertIs(report["ok"], True, report)
        self.assertEqual(report["candidate_sha"], self.candidate_sha)
        self.assertEqual(report["binary_sha256"], hashlib.sha256(self.binary.read_bytes()).hexdigest())
        self.assertEqual(report["budget_authority"], "BudgetLedger")
        self.assertIs(report["invoice_claim"], False)
        self.assertFalse("inference_calls_this_command" in report,
                         "the preparation-only zero must not survive into an executed report")
        self.assertEqual(report["targets"][0]["prequalification"], "passed")
        self.assertEqual(len(report["cases"]), 2)
        self.assertEqual({row["phase"] for row in report["cases"]}, {"prequal", "main"})
        spent = 0
        attempts = set()
        for row in report["cases"]:
            with self.subTest(provider=provider, phase=row["phase"]):
                self.assertIs(row["qualified"], True, row)
                self.assertEqual(row["status"], "qualified", row)
                self.assertIs(row["engine_ok"], True)
                self.assertIn(row["engine_verdict"], ("done", "delivered_local"))
                self.assertEqual(row["verification_scope"], "accepted_immutable_tree")
                self.assertEqual(row["oracle_status"], "executed", row)
                self.assertEqual(row["oracle"]["status"], "executed")
                self.assertEqual(row["oracle"]["outcome"], "pass")
                self.assertEqual(row["oracle"]["exit_code"], 0)
                self.assertTrue(row["oracle"]["observation"])
                self.assertTrue(row["oracle_files"])
                self.assertTrue(row["tree_files"])
                self.assertIs(row["trace"]["complete"], True, row["trace"])
                self.assertEqual(row["trace"]["issues"], [])
                self.assertEqual(row["trace"]["physical_exchanges"], 2)
                self.assertEqual(row["trace"]["input_tokens"], 2 * fixture.usage[0])
                self.assertEqual(row["trace"]["output_tokens"], 2 * fixture.usage[1])
                self.assertEqual(len(row["invocations"]), 2)
                tree = Path(row["accepted_tree"])
                self.assertTrue((tree / "hello.py").is_file())
                case_root = Path(row["case_root"])
                self.assertTrue(case_root.is_relative_to(root))
                captures = list((case_root / "trace").glob("broker-*/exchanges.jsonl"))
                self.assertEqual(len(captures), 2)
                for path in captures:
                    exchanges = [json.loads(line) for line in path.read_text().splitlines() if line.strip()]
                    self.assertEqual(len(exchanges), 1)
                    self.assertEqual(exchanges[0]["outcome"], "sent")
                    self.assertEqual(exchanges[0]["httpCode"], 200)
                    self.assertTrue(exchanges[0]["requestBody"])
                    self.assertTrue(exchanges[0]["responseBody"])
                for proof in row["trace_files"]:
                    actual = (case_root / "trace" / proof["path"]).read_bytes()
                    self.assertEqual(hashlib.sha256(actual).hexdigest(), proof["sha256"])
                for invocation in row["invocations"]:
                    attempt = invocation["attempt_id"]
                    self.assertNotIn(attempt, attempts)
                    attempts.add(attempt)
                    self.assertIs(invocation["delegate_invoked"], True)
                    self.assertEqual(invocation["broker_invocations"], 1)
                    self.assertEqual(invocation["outcome"], "response_observed")
                    execution = invocation["provider_execution"]
                    self.assertEqual(execution["schema"], "nimfactory.provider-execution/0.1")
                    self.assertIs(execution["admitted"], True)
                    self.assertEqual(execution["effective"]["selection"], {
                        "provider": provider, "model": MODEL, "base_url": fixture.base_url})
                    self.assertEqual(execution["effective"]["options"]["temperature"], 0)
                    usage = invocation["provider_usage"]
                    self.assertIs(usage["reported"], True)
                    self.assertIs(usage["complete_for_token_quote"], True)
                    for counter, expected in zip(("input_tokens", "output_tokens"), fixture.usage):
                        self.assertIn(counter, usage["counter_presence"])
                        self.assertEqual(usage["counters"][counter], expected)
                    self.assertIs(invocation["cost_known"], True)
                    self.assertRegex(invocation["cost_microusd"], r"^(0|[1-9][0-9]*)$")
                    self.assertEqual(invocation["accounting_kind"], "estimated")
                    spent += int(invocation["cost_microusd"])
        scope = next(scope for scope in report["budget"]["scopes"] if scope["scope"] == "default")
        self.assertEqual(scope["sends_spent"], 4)
        self.assertEqual(scope["sends_reserved"], 0)
        self.assertEqual(scope["spent_microusd"], str(spent))
        self.assertEqual(scope["reserved_microusd"], "0")
        self.assertEqual(fixture.errors, [])
        self.assertEqual(len(fixture.records), 4)
        for request in fixture.records:
            self.assertEqual(urlsplit(request["path"]).path, fixture.route)
            body = request["body"]
            if fixture.protocol == "gemini":
                self.assertEqual(body["generationConfig"]["temperature"], 0)
            elif fixture.protocol == "ollama":
                self.assertEqual(body["options"]["temperature"], 0)
                self.assertEqual(body["model"], MODEL)
            else:
                self.assertEqual(body["temperature"], 0)
                self.assertEqual(body["model"], MODEL)
        self.assertEqual(json.loads((root / "summary.json").read_text()), report)

    def test_tooled_revision_preserves_rejected_candidate_and_reuses_step_id(self):
        provider = "ollama-cloud"
        with tempfile.TemporaryDirectory() as temporary, WireFixture(provider) as wire:
            base = Path(temporary)
            manifest, root = base / "manifest.json", base / "campaign"
            env = hermetic_environment(base)
            env[wire.key_env] = "synthetic-campaign-key"
            write_json(base / "catalog.json", priced_catalog(provider, wire.base_url))
            plan = json.loads(PLAN)
            step = plan["steps"][0]
            step.update(depends_on=["seed"], target_files=["hello.py", "extra.txt"])
            step["postconditions"].append("file_exists:extra.txt")
            plan["steps"].insert(0, {"id": "seed", "title": "Créer base.txt", "depends_on": [],
                                     "target_files": ["base.txt"], "postconditions": ["file_exists:base.txt"]})
            plan["steps"].append({"id": "notes", "title": "Créer note.txt", "depends_on": [step["id"]],
                                  "target_files": ["note.txt"], "postconditions": ["file_exists:note.txt"]})
            for paths in (plan["mandate_sketch"]["files_likely"], plan["objective_contract"]["expected_files"]):
                paths.extend(["base.txt", "note.txt", "extra.txt"])
            initial = json.dumps(plan)
            step["title"] = "Produire aussi extra.txt et corriger la sortie de hello.py"
            step["postconditions"].append("file_created:hello.py")
            plan["summary"] = "Reprendre le script incomplet en conservant la base"
            plan["change_notes"] = "Reprendre précisément le fichier omis (revision-marker)"

            def create(path, content):
                return {"name": "workCreate", "arguments": {"path": path, "content": content}}

            # Both versions acquire att-1 for the same step. V1 omits extra.txt.
            wire.responses = (initial, create("base.txt", "base\n"), "base créée",
                              create("hello.py", "print('incorrect')\n"), "script créé",
                              json.dumps(plan), create("hello.py", "print('bonjour')\n"),
                              create("extra.txt", "extra\n"), "script corrigé",
                              create("note.txt", "ok\n"), "note créée")
            write_json(manifest, {
                "schema": "nimfactory.campaign/0.1", "id": "revision", "mode": "strict",
                "candidate_sha": self.candidate_sha, "catalog_path": "catalog.json",
                "budget": {"ceiling_microusd": "1000000", "max_sends": 16},
                "targets": [{"id": provider, "provider": provider, "model": MODEL,
                             "base_url": wire.base_url, "generation": {"temperature": 0, "max_retries": 0}}],
                "scenarios": [{"id": "gate", "phase": "prequal", "coder_mode": "tooled",
                               "objective": "Créer base.txt, extra.txt, note.txt et hello.py qui affiche bonjour.",
                               "verify_delivery": True, "max_steps": 8, "max_agent_iterations": 10,
                               "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "delivery",
                                          "kind": "oracle", "oracle_ref": str(ORACLE), "mandatory": True,
                                          "expect": {"exit_code": 0, "stdout_contains": ["PASS campaign hello oracle"]},
                                          "timeout_ms": 10000}}],
            })
            self.cli(env, "prepare", "--input", manifest, "--out", root)
            args = ("run", "--input", manifest, "--out", root,
                    "--authorize-candidate", self.candidate_sha, "--allow-paid")
            report = self.cli(env, *args)
            case = report["cases"][0]
            self.assertTrue(case["qualified"] and case["destination_delivered"] and case["owner_work_preserved"])
            self.assertEqual(case["oracle"]["outcome"], "pass")
            self.assertEqual(case["persisted_progress"]["plan_version"], 2)
            self.assertEqual(case["persisted_progress"]["step_counts"]["done"], 3)
            self.assertEqual([a["verdict"] for a in case["commands"][0]["interventions"]],
                             ["plan_ready", "pass", "verify_failed", "plan_revised", "pass", "pass"])
            workspace = Path(case["case_root"])
            for name, value in (("base.txt", "base\n"), ("hello.py", "print('bonjour')\n"),
                                ("extra.txt", "extra\n"), ("note.txt", "ok\n")):
                self.assertEqual((workspace / "cwd" / name).read_text(), value)
            candidates = workspace / "worktrees" / "candidates"
            rejected = [p for p in candidates.glob("*/hello.py") if p.read_text() == "print('incorrect')\n"]
            self.assertEqual(len(rejected), 1)
            self.assertFalse((rejected[0].parent / "extra.txt").exists())
            def recovery(index):
                body = wire.records[index]["body"]["messages"]
                prompt = "\n".join(str(m.get("content")) for m in body)
                return prompt.split("## Échec éventuel / reprise\n", 1)[1]
            self.assertIn("failed_check", recovery(6))
            self.assertIn("file_exists:extra.txt", recovery(6))
            self.assertIn("revision-marker", recovery(6))
            self.assertNotIn("print('incorrect')", recovery(6))
            self.assertNotIn("revision-marker", recovery(9))
            self.assertNotIn("failed_check", recovery(9))
            self.assertEqual(case["metrics"]["local_repairs"], 0)
            self.assertEqual(self.cli(env, *args)["cases"], report["cases"])
            self.assertEqual(len(wire.records), len(wire.responses))
            self.assertEqual(wire.errors, [])

    def test_independent_recovery(self):
        provider = "ollama-cloud"
        with tempfile.TemporaryDirectory() as home, WireFixture(provider) as wire:
            base = Path(home)
            env = hermetic_environment(home)
            env[wire.key_env] = "synthetic-campaign-key"
            root, manifest = base/"out", base/"manifest.json"
            write_json(base/"catalog.json", priced_catalog(provider,wire.base_url))
            scenarios, responses = recovery_fixture()
            wire.responses = ["{}"] + responses
            write_json(manifest, {
                "schema":"nimfactory.campaign/0.1","id":"tracks","mode":"strict",
                "candidate_sha":self.candidate_sha,"catalog_path":"catalog.json",
                "budget":{"ceiling_microusd":"1000000","max_sends":10},
                "targets":[{"id":"fixture","provider":provider,"model":MODEL,
                    "base_url":wire.base_url,"generation":{"temperature":0,"max_retries":0}}],
                "scenarios":scenarios})
            self.cli(env,"prepare","--input",manifest,"--out",root)
            self.assertEqual(wire.records,[])
            command = [str(self.binary),"campaign","run","--input",str(manifest),
                       "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
            def run():
                proc = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=140)
                self.assertNotEqual(proc.returncode,0)
                return json.loads(proc.stdout)
            report = run()
            cases = {row["scenario_id"]:row for row in report["cases"]}
            self.assertFalse(cases["gate"]["qualified"])
            self.assertEqual(cases["aggregate"]["status"],"blocked")
            for name in ("recovery-double","recovery-median","recovery-aggregation"):
                case = cases[name]
                revision = name == "recovery-aggregation"
                self.assertTrue(case["qualified"], (name,case.get("reason")))
                self.assertEqual(case["track"],"recovery")
                self.assertEqual(case["observed_challenge"],"revision" if revision else "local")
                self.assertEqual(case["metrics"]["local_repairs"],int(not revision))
                self.assertEqual(case["metrics"]["auto_revisions"],int(revision))
                self.assertEqual(case["metrics"]["physical_exchanges"],3 if revision else 1)
                self.assertTrue(case["destination_delivered"] and case["trace"]["complete"])
                self.assertEqual(case["oracle"]["outcome"],"pass")
            diag = cases["recovery-aggregation"]["commands"][0]["interventions"]
            self.assertEqual(diag[1]["diagnostic"]["code"], "structural_mismatch")
            self.assertEqual(diag[1]["diagnostic"]["check_family"], "python_defines")
            self.assertEqual(diag[1]["diagnostic"]["local_repair_skip"], "not_localized_behavior")
            self.assertTrue(diag[2]["diagnostic"]["feedback_attached"])
            self.assertIn("failed_check",json.dumps(wire.records[4]["body"]))
            self.assertEqual(run()["cases"],report["cases"])
            self.assertEqual(len(wire.records),len(wire.responses))
            self.assertEqual(wire.errors,[])

            # A green proposal must not earn recovery credit or cost a send.
            # The other track's main still runs after its own successful gate.
            spec = json.loads(manifest.read_text())
            spec["scenarios"][2]["recovery"]["initial_content"] = json.loads(responses[0])["patched_content"]
            spec["scenarios"][1] = dict(spec["scenarios"][0], id="hello-main", phase="main")
            root = base/"counterexample"
            command[command.index("--out")+1] = str(root)
            write_json(manifest,spec)
            wire.records.clear()
            wire.responses = [PLAN,{"name":"workCreate","arguments":{
                "path":"hello.py","content":"print('bonjour')\n"}},"livré"] * 2
            self.cli(env,"prepare","--input",manifest,"--out",root)
            cases = {row["scenario_id"]:row for row in run()["cases"]}
            self.assertTrue(cases["gate"]["qualified"] and cases["hello-main"]["qualified"])
            self.assertEqual(cases["recovery-double"]["engine_verdict"],"challenge_not_observed")
            self.assertFalse(cases["recovery-double"]["qualified"])
            for name in ("recovery-median","recovery-aggregation"):
                self.assertEqual(cases[name]["status"],"blocked")
            self.assertEqual(len(wire.records),6)
            self.assertEqual(wire.errors,[])

    def test_strategy_revision_is_scoped_and_format_repair_bounded(self):
        # The independent recovery fixture fails on python_defines with
        # valid behavioral controls. The host already has the full plan.
        # No model should need to regenerate its controls or write scope.
        scenarios, responses = recovery_fixture()
        cases = scenarios[2:]
        strategy = {"schema": "nimfactory.strategy-revision/0.1",
                    "plan_version": 1, "step_id": "repair",
                    "task_goal": "Exposer aggregate au niveau module et appeler aggregate depuis la CLI.",
                    "change_notes": "Réparer le symbole public manquant sans modifier les contrôles."}
        # Also test the unchanged-strategy guard and one bounded reemission
        # after a known malformed revision. Neither can publish a candidate.
        for mode in ("valid", "stale", "scope", "wrong_step", "unchanged", "repair_invalidates"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base = Path(home)
                env = hermetic_environment(home)
                env[wire.key_env] = "synthetic-campaign-key"
                root, manifest = base/"out", base/"manifest.json"
                write_json(base/"catalog.json", priced_catalog("ollama-cloud",wire.base_url))
                proposed = dict(strategy)
                if mode == "stale": proposed["plan_version"] = 0
                if mode == "scope": proposed["target_files"] = ["outside.py"]
                if mode == "wrong_step": proposed["step_id"] = "not-the-failed-step"
                if mode == "unchanged": proposed["task_goal"] = cases[-1]["objective"]
                if mode == "repair_invalidates":
                    proposed = json.loads(responses[2])
                    proposed["invalidates"] = "not-an-array"
                wire.responses = responses[:2] + [json.dumps(proposed)]
                if mode == "valid":
                    wire.responses += responses[3:]
                elif mode == "repair_invalidates":
                    wire.responses += [json.dumps(dict(proposed, invalidates=["not-a-step"]))]
                write_json(manifest, {
                    "schema":"nimfactory.campaign/0.1","id":"strategy-revisions","mode":"strict",
                    "candidate_sha":self.candidate_sha,"catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":10},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                        "base_url":wire.base_url,"plan_format_repair":mode == "repair_invalidates",
                        "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":cases})
                self.cli(env,"prepare","--input",manifest,"--out",root)
                self.assertEqual(wire.records,[])
                command = [str(self.binary),"campaign","run","--input",str(manifest),
                           "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                proc = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=140)
                report = json.loads(proc.stdout)
                rows = {row["scenario_id"]:row for row in report["cases"]}
                self.assertTrue(rows["recovery-double"]["qualified"])
                self.assertTrue(rows["recovery-median"]["qualified"])
                revision = rows["recovery-aggregation"]
                self.assertEqual(revision["qualified"],mode == "valid", revision)
                self.assertIn("nimfactory.strategy-revision/0.1",
                              json.dumps(wire.records[2]["body"]))
                if mode == "valid":
                    self.assertTrue(revision["destination_delivered"] and revision["trace"]["complete"])
                    self.assertEqual(revision["oracle"]["outcome"],"pass")
                    self.assertEqual(revision["metrics"]["auto_revisions"],1)
                    self.assertIn("failed_check",json.dumps(wire.records[3]["body"]))
                    diag = revision["commands"][0]["interventions"]
                    self.assertTrue(any(x.get("diagnostic",{}).get("revision_format") == "strategy_delta"
                                        for x in diag), diag)
                else:
                    self.assertFalse(revision["destination_delivered"])
                    expected_sends = 2 if mode == "repair_invalidates" else 1
                    self.assertEqual(revision["metrics"]["physical_exchanges"],expected_sends)
                    if mode == "repair_invalidates":
                        self.assertIn("Corrige uniquement le format",
                                      json.dumps(wire.records[3]["body"],ensure_ascii=False))
                        self.assertEqual(revision["metrics"]["plan_format_repairs"],1)
                    if mode == "unchanged":
                        self.assertTrue(any(x.get("diagnostic",{}).get("progress_reason") == "unchanged_strategy"
                                            for x in revision["commands"][0]["interventions"]))
                self.assertEqual(len(wire.records),len(wire.responses))
                self.assertEqual(wire.errors,[])
                replay = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=140)
                self.assertEqual(json.loads(replay.stdout)["cases"],report["cases"])
                self.assertEqual(len(wire.records),len(wire.responses))

    def test_adaptive_known_no_write_switches_to_patch_and_replays(self):
        plan = json.loads(PLAN)
        step = plan["steps"][0]
        step.update(target_files=["hello.py"],execution_mode="tooled",assigned_role="implementer")
        strategy = {"schema":"nimfactory.strategy-revision/0.1","plan_version":1,
                    "step_id":step["id"],"task_goal":"Create hello.py with a complete print implementation.",
                    "change_notes":"The previous writer did not create its required file."}
        provider = "ollama-cloud"
        with tempfile.TemporaryDirectory() as home, WireFixture(provider) as wire:
            base = Path(home)
            env = hermetic_environment(home)
            env[wire.key_env] = "synthetic-campaign-key"
            root, manifest = base/"out", base/"manifest.json"
            write_json(base/"catalog.json", priced_catalog(provider,wire.base_url))
            # Successful transport with no write, then the host-selected patch.
            wire.responses = [json.dumps(plan),"terminé",json.dumps(strategy),STEP]
            write_json(manifest, {
                "schema":"nimfactory.campaign/0.1","id":"adaptive-no-write","mode":"strict",
                "candidate_sha":self.candidate_sha,"catalog_path":"catalog.json",
                "budget":{"ceiling_microusd":"1000000","max_sends":8},
                "targets":[{"id":"fixture","provider":provider,"model":MODEL,
                    "base_url":wire.base_url,"plan_format_repair":True,
                    "generation":{"temperature":0,"max_retries":0}}],
                "scenarios":[{"id":"gate","phase":"prequal","coder_mode":"adaptive",
                    "objective":plan["summary"],"verify_delivery":True,"max_steps":6,
                    "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"delivery",
                        "kind":"oracle","oracle_ref":str(ORACLE),"mandatory":True,
                        "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                        "timeout_ms":10000}}]})
            self.cli(env,"prepare","--input",manifest,"--out",root)
            self.assertEqual(wire.records,[])
            args=("run","--input",manifest,"--out",root,
                  "--authorize-candidate",self.candidate_sha,"--allow-paid")
            report=self.cli(env,*args)
            case=report["cases"][0]
            self.assertTrue(case["qualified"] and case["destination_delivered"],case)
            self.assertEqual(case["oracle"]["outcome"],"pass")
            self.assertTrue(case["trace"]["complete"])
            self.assertTrue(any(x.get("diagnostic",{}).get("adaptive_transition")=="tooled_to_json_patch"
                                for x in case["commands"][0]["interventions"]))
            routes = [x.get("diagnostic", {}) for x in case["commands"][0]["interventions"]
                      if x.get("diagnostic", {}).get("execution_entered") in ("tooled", "json_patch")]
            self.assertEqual([x["execution_selected"] for x in routes], ["tooled", "json_patch"])
            self.assertEqual([x["execution_entered"] for x in routes], ["tooled", "json_patch"])
            self.assertEqual(case["metrics"]["physical_exchanges"],4)
            self.assertEqual(len(wire.records),4)
            self.assertIn("mode patch JSON",json.dumps(wire.records[3]["body"],ensure_ascii=False))
            self.assertEqual(self.cli(env,*args)["cases"],report["cases"])
            self.assertEqual(len(wire.records),4)
            self.assertEqual(wire.errors,[])

    def test_adaptive_implicit_writer_switches_to_patch_and_replays(self):
        plan = json.loads(PLAN)
        step = plan["steps"][0]
        step.update(target_files=["hello.py"],assigned_role="implementer")
        step.pop("execution_mode", None)
        strategy = {"schema":"nimfactory.strategy-revision/0.1","plan_version":1,
                    "step_id":step["id"],"task_goal":"Create hello.py with a complete print implementation.",
                    "change_notes":"The previous writer did not create its required file."}
        provider = "ollama-cloud"
        with tempfile.TemporaryDirectory() as home, WireFixture(provider) as wire:
            base = Path(home)
            env = hermetic_environment(home)
            env[wire.key_env] = "synthetic-campaign-key"
            root, manifest = base/"out", base/"manifest.json"
            write_json(base/"catalog.json", priced_catalog(provider,wire.base_url))
            # Successful transport with no write, then the host-selected patch.
            wire.responses = [json.dumps(plan),"terminé",json.dumps(strategy),STEP]
            write_json(manifest, {
                "schema":"nimfactory.campaign/0.1","id":"adaptive-no-write","mode":"strict",
                "candidate_sha":self.candidate_sha,"catalog_path":"catalog.json",
                "budget":{"ceiling_microusd":"1000000","max_sends":8},
                "targets":[{"id":"fixture","provider":provider,"model":MODEL,
                    "base_url":wire.base_url,"plan_format_repair":True,
                    "generation":{"temperature":0,"max_retries":0}}],
                "scenarios":[{"id":"gate","phase":"prequal","coder_mode":"adaptive",
                    "objective":plan["summary"],"verify_delivery":True,"max_steps":6,
                    "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"delivery",
                        "kind":"oracle","oracle_ref":str(ORACLE),"mandatory":True,
                        "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                        "timeout_ms":10000}}]})
            self.cli(env,"prepare","--input",manifest,"--out",root)
            self.assertEqual(wire.records,[])
            args=("run","--input",manifest,"--out",root,
                  "--authorize-candidate",self.candidate_sha,"--allow-paid")
            report=self.cli(env,*args)
            case=report["cases"][0]
            self.assertTrue(case["qualified"] and case["destination_delivered"],case)
            self.assertEqual(case["oracle"]["outcome"],"pass")
            self.assertTrue(case["trace"]["complete"])
            self.assertTrue(any(x.get("diagnostic",{}).get("adaptive_transition")=="tooled_to_json_patch"
                                for x in case["commands"][0]["interventions"]))
            routes = [x.get("diagnostic", {}) for x in case["commands"][0]["interventions"]
                      if x.get("diagnostic", {}).get("execution_entered") in ("tooled", "json_patch")]
            self.assertEqual([x["execution_selected"] for x in routes], ["tooled", "json_patch"])
            self.assertEqual([x["execution_entered"] for x in routes], ["tooled", "json_patch"])
            self.assertEqual(case["metrics"]["physical_exchanges"],4)
            self.assertEqual(len(wire.records),4)
            self.assertIn("mode patch JSON",json.dumps(wire.records[3]["body"],ensure_ascii=False))
            self.assertEqual(self.cli(env,*args)["cases"],report["cases"])
            self.assertEqual(len(wire.records),4)
            self.assertEqual(wire.errors,[])

    def test_tooled_behavior_repair_and_revision_diagnostics(self):
        # A failed command directly names the only writable file. A rejected
        # repair may trigger revision, never a second repair of that candidate.
        provider = "ollama-cloud"
        plan = json.loads(PLAN)
        token = "command_case:" + json.dumps({"schema":"nimfactory.command-case/0.1",
            "argv":["python3","hello.py"],"exit_code":0,"stdout_exact":"bonjour\n",
            "timeout_ms":9000},separators=(",",":"))
        checks = ["file_exists:hello.py", token]
        plan["steps"][0].update(target_files=["hello.py"], postconditions=checks)
        plan["final_criteria"] = plan["objective_contract"]["checks"] = checks
        bad = {"name":"workCreate","arguments":{"path":"hello.py","content":"print('incorrect')\n"}}
        repair = {"target_file":"hello.py","decision":"correct output",
                  "patched_content":"print('bonjour')\n"}
        malformed = json.dumps({"schema":"nimfactory.plan-wire/0.1","steps":[]})
        duplicate = dict(plan, steps=plan["steps"] * 2)
        for mode, proposal, revision, outcome, final in [
                ("pass", repair, None, "verified", None),
                ("outside", dict(repair,target_file="other.py"), {}, "proposal_refused", "empty_steps"),
                ("wrong", dict(repair,patched_content="print('encore')\n"), duplicate,
                 "verification_failed", "invalid_step_id")]:
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture(provider) as wire:
                base = Path(home)
                root, manifest = base/"out", base/"manifest.json"
                env = hermetic_environment(base)
                env[wire.key_env] = "synthetic-campaign-key"
                write_json(base/"catalog.json", priced_catalog(provider,wire.base_url))
                wire.responses = [json.dumps(plan),bad,"candidat prêt",json.dumps(proposal)]
                if revision is not None:
                    wire.responses.extend([malformed,json.dumps(revision)])
                write_json(manifest, {
                    "schema":"nimfactory.campaign/0.1","id":"behavior","mode":"strict",
                    "candidate_sha":self.candidate_sha,"catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":8},
                    "targets":[{"id":"fixture","provider":provider,"model":MODEL,
                        "base_url":wire.base_url,"plan_format_repair":True,
                        "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[{"id":"gate","phase":"prequal","coder_mode":"tooled",
                        "objective":plan["summary"],"verify_delivery":True,"max_steps":6,
                        "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"delivery",
                            "kind":"oracle","oracle_ref":str(ORACLE),"mandatory":True,
                            "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                            "timeout_ms":10000}}]})
                self.cli(env,"prepare","--input",manifest,"--out",root)
                command = [str(self.binary),"campaign","run","--input",str(manifest),
                           "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                def run():
                    proc = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                    return proc.returncode, json.loads(proc.stdout)
                rc, report = run()
                case = report["cases"][0]
                self.assertEqual(case["metrics"]["local_repairs"],1)
                self.assertEqual(case["metrics"]["compile_repairs"],0)
                self.assertEqual(case["metrics"]["physical_exchanges"],len(wire.responses))
                self.assertEqual(case["metrics"]["auto_revisions"],int(final is not None))
                self.assertEqual(case["persisted_progress"]["plan_version"],1)
                actions = case["commands"][0]["interventions"]
                self.assertEqual(actions[1]["diagnostic"]["local_repair"],outcome)
                self.assertEqual(actions[1]["diagnostic"]["code"],"behavior_mismatch")
                self.assertEqual(case["qualified"],final is None)
                self.assertEqual(case["destination_delivered"],final is None)
                self.assertEqual(rc == 0,final is None)
                workspace = Path(case["case_root"])
                rejected = list((workspace/"worktrees"/"candidates").glob("*/hello.py"))
                self.assertEqual([p.read_text() for p in rejected],["print('incorrect')\n"])
                self.assertFalse(any(workspace.rglob("other.py")))
                if final is None:
                    self.assertEqual(case["oracle"]["outcome"],"pass")
                    self.assertEqual((workspace/"cwd"/"hello.py").read_text(),"print('bonjour')\n")
                else:
                    self.assertFalse((workspace/"cwd"/"hello.py").exists())
                    self.assertEqual(actions[-1]["kind"],"revise:auto")
                    self.assertEqual(actions[-1]["diagnostic"],{
                        "stage":"plan_validation","code":final,
                        "initial_plan_rejection":"revision_wire_or_json","initial_plan_detail":"check_catalog",
                        "plan_format_repair_attempted":True,
                        "revision_format":"legacy_full_plan"})
                self.assertEqual(run()[1]["cases"],report["cases"])
                self.assertEqual(len(wire.records),len(wire.responses))
                self.assertEqual(wire.errors,[])
                self.assertEqual(case["budget_after"]["sends_spent"],len(wire.responses))
                self.assertEqual(case["budget_after"]["sends_reserved"],0)

    def run_protocol(self, provider, usage=(100, 50)):
        with tempfile.TemporaryDirectory(prefix="nf-campaign-cli-") as temporary, WireFixture(provider, usage) as fixture:
            temporary = Path(temporary)
            root = temporary / "campaign"
            catalog = temporary / "catalog.json"
            manifest = temporary / "manifest.json"
            write_json(catalog, priced_catalog(provider, fixture.base_url))
            scenarios = [{
                "id": phase, "phase": phase,
                "objective": "Créer hello.py qui affiche exactement bonjour suivi de LF.",
                "seed_dir": "", "coder_mode": "json_patch", "max_steps": 4, "max_agent_iterations": 4,
                "oracle": {
                    "schema": "nimfactory.check-spec/0.2", "check_id": "hello_external_oracle",
                    "kind": "oracle", "oracle_ref": str(ORACLE), "mandatory": True,
                    "expect": {"exit_code": 0, "stdout_contains": ["PASS campaign hello oracle"]},
                    "timeout_ms": 10000,
                },
            } for phase in ("prequal", "main")]
            write_json(manifest, {
                "schema": "nimfactory.campaign/0.1", "id": "campaign-" + provider,
                "candidate_sha": self.candidate_sha, "mode": "strict", "catalog_path": str(catalog),
                "budget": {"ceiling_microusd": "1000000", "max_sends": 16},
                "targets": [{"id": provider, "provider": provider, "model": MODEL,
                             "base_url": fixture.base_url, "local_only": False,
                             "generation": {"temperature": 0, "max_retries": 0}}],
                "scenarios": scenarios,
            })
            env = hermetic_environment(temporary)
            env[fixture.key_env] = "synthetic-campaign-key"
            prepared = self.cli(env, "prepare", "--input", manifest, "--out", root)
            self.assertEqual(prepared["status"], "prepared")
            self.assertEqual(prepared["inference_calls_this_command"], 0)
            self.assertEqual(prepared["admission_blockers"], [])
            self.assertEqual(fixture.records, [])
            self.assertEqual(fixture.errors, [])
            args = ("run", "--input", manifest, "--out", root,
                    "--authorize-candidate", self.candidate_sha, "--allow-paid")
            report = self.cli(env, *args)
            self.assert_proofs(report, provider, fixture, root)
            replay = self.cli(env, *args)
            self.assert_proofs(replay, provider, fixture, root)
            self.assertEqual(replay["cases"], report["cases"], "resume rewrote completed case evidence")
            self.assertEqual(replay["budget"], report["budget"], "resume changed settled accounting")
            inspected = self.cli(env, "inspect", "--out", root)
            self.assertEqual(inspected["schema"], "nimfactory.campaign-state/0.1")
            self.assertEqual(inspected["root"], str(root))
            self.assertGreater(inspected["revision"], 0)
            self.assertEqual(inspected["identity"]["candidate_sha"], self.candidate_sha)
            self.assertEqual(inspected["identity"]["campaign_id"], replay["campaign_id"])
            self.assertEqual(inspected["identity"]["fingerprint"], replay["fingerprint"])
            self.assertEqual(inspected["identity"]["binary_sha256"], replay["binary_sha256"])
            self.assertEqual(inspected["state"], replay)
            self.assertEqual(len(fixture.records), 4, "resume or inspect made a new inference send")

    def test_delivery_amendment_dirty_worktree_oracle_and_stale_replay(self):
        provider = "openai-compatible"
        with tempfile.TemporaryDirectory(prefix="nf-delivery-") as home, WireFixture(provider) as wire:
            base = Path(home)
            env = hermetic_environment(home)
            env[wire.key_env] = "synthetic-loopback"
            env["OLLAMA_API_KEY"] = env["OLLAMA_CLOUD_API_KEY"] = "synthetic-omitted"
            env["NIMFACTORY_KEYS_FILE"] = str(base / "unused")
            env["GIT_DIR"] = str(base / "forbidden.git")
            env["GIT_INDEX_FILE"] = str(base / "forbidden-index")
            wire.responses = (PLAN, STEP, PLAN, PLAN, PLAN, STEP, PLAN, STEP, PLAN, STEP)
            root, manifest = base / "out", base / "manifest.json"
            for directory in ("seed", "edits"):
                (base / directory).mkdir()
            (base / "seed/note.txt").write_text("original")
            (base / "edits/note.txt").write_text("unsaved")
            (base / "edits/draft.txt").write_text("private")
            (base / "delivery.py").write_text(
                "import os, pathlib, subprocess\n"
                "p = pathlib.Path(os.environ['NF_CANDIDATE_TREE'])\n"
                "assert not any(k in os.environ for k in ('OLLAMA_API_KEY', 'OLLAMA_CLOUD_API_KEY', "
                "'OPENAI_COMPATIBLE_API_KEY', 'NIMFACTORY_KEYS_FILE'))\n"
                "assert (p / '.git').is_dir() and p.name == 'cwd'\n"
                "assert (p / 'note.txt').read_text() == 'original'\n"
                "assert not (p / 'draft.txt').exists()\n"
                "assert subprocess.check_output(['git', 'show', 'HEAD:note.txt'], cwd=p) == b'original'\n"
                "assert subprocess.check_output(['git', 'show', 'HEAD:hello.py'], cwd=p)\n"
                "print('PASS delivered')\n")
            write_json(base / "catalog.json", priced_catalog(provider, wire.base_url))
            scenarios = [{
                "id": name, "phase": "prequal" if name == "gate" else "main",
                "objective": "Créer hello.py qui affiche exactement bonjour suivi de LF.",
                "coder_mode": "json_patch", "verify_delivery": True, "max_steps": 4,
                "oracle": {"schema": "nimfactory.check-spec/0.2", "check_id": "delivery",
                           "kind": "oracle", "oracle_ref": str(ORACLE), "mandatory": True,
                           "expect": {"exit_code": 0, "stdout_contains": ["PASS campaign hello oracle"]},
                           "timeout_ms": 10000},
            } for name in ("gate", "dirty", "change", "reject", "mutate")]
            scenarios[1].update(seed_dir="seed", local_edits_dir="edits")
            change = scenarios[2]
            change.update(seed_dir="seed",
                          amendment="Conserver les fichiers existants. Maintenir bonjour suivi de LF.")
            change["oracle"].update(oracle_ref="delivery.py",
                                    expect={"exit_code": 0, "stdout_contains": ["PASS delivered"]})
            scenarios[3]["oracle"]["expect"]["stdout_contains"] = ["NEVER printed"]
            (base / "mutate.py").write_text(
                "import os, pathlib\n"
                "p = pathlib.Path(os.environ['NF_CANDIDATE_TREE'])\n"
                "(p / 'hello.py').write_text('tampered')\n"
                "print('PASS campaign hello oracle')\n")
            scenarios[4]["oracle"]["oracle_ref"] = "mutate.py"
            write_json(manifest, {
                "schema": "nimfactory.campaign/0.1", "id": "delivery", "mode": "strict",
                "candidate_sha": self.candidate_sha, "catalog_path": "catalog.json",
                "budget": {"ceiling_microusd": "1000000", "max_sends": 16},
                "targets": [{"id": provider, "provider": provider, "model": MODEL,
                             "base_url": wire.base_url, "generation": {"temperature": 0, "max_retries": 0}}],
                "scenarios": scenarios,
            })
            if os.name == "posix":
                # A literal backslash and a separator name different entries on POSIX.
                for directory in ("seed", "edits"):
                    sub = base / directory / "sub"
                    sub.mkdir()
                    (sub / "same.txt").write_text("nested")
                    alias = sub.parent / r"sub\same.txt"
                    alias.write_text("literal")
                    probe = subprocess.run([str(self.binary), "campaign", "prepare", "--input", manifest,
                                            "--out", root], cwd=REPO, env=env, capture_output=True,
                                           text=True, timeout=90)
                    self.assertNotEqual(probe.returncode, 0)
                    self.assertFalse(root.exists(), "ambiguous names must fail before any snapshot write")
                    self.assertEqual(wire.records, [])
                    alias.unlink()
                    (sub / "same.txt").unlink()
                    sub.rmdir()
            self.cli(env, "prepare", "--input", manifest, "--out", root)
            args = [str(self.binary), "campaign", "run", "--input", str(manifest), "--out", str(root),
                    "--authorize-candidate", self.candidate_sha, "--allow-paid"]

            def run():
                proc = subprocess.run(args, cwd=REPO, env=env, capture_output=True, text=True, timeout=90)
                self.assertNotEqual(proc.returncode, 0, "an oracle must reject the last case")
                return json.loads(proc.stdout)

            report = run()
            gate, dirty, changed, rejected, mutated = report["cases"]
            self.assertFalse((base / "forbidden.git").exists())
            self.assertFalse((base / "forbidden-index").exists())
            self.assertFalse(mutated["qualified"])
            self.assertEqual(mutated["reason"], "verification_evidence_changed")
            self.assertEqual(dirty.get("engine_verdict"), "delivery_base_refused", dirty.get("reason"))
            self.assertFalse(dirty["qualified"])
            self.assertEqual(dirty["metrics"]["physical_exchanges"], 1)
            self.assertTrue(dirty["owner_work_preserved"])
            self.assertEqual(dirty["oracle_status"], "not_executed")
            dirty_root = Path(dirty["case_root"]) / "cwd"
            self.assertEqual((dirty_root / "note.txt").read_text(), "unsaved")
            self.assertEqual((dirty_root / "draft.txt").read_text(), "private")
            self.assertFalse((dirty_root / "hello.py").exists())
            self.assertTrue(gate["qualified"], {k: v for k, v in gate.items() if k != "invocations"})
            self.assertTrue(changed["qualified"], {k: v for k, v in changed.items() if k != "invocations"})
            self.assertEqual(changed["verification_scope"], "delivered_destination")
            self.assertEqual([x["kind"] for x in changed["commands"]],
                             ["ask_plan", "revise_plan", "pause_after_step", "resume"])
            self.assertEqual(changed["commands"][2]["verdict"], "paused_after_step")
            self.assertGreater(changed["commands"][1]["plan_version"], changed["commands"][0]["plan_version"])
            self.assertEqual(changed["metrics"]["human_assists"], 0)
            self.assertEqual(changed["metrics"]["physical_exchanges"], 3)
            self.assertEqual(changed["metrics"]["input_tokens"], 300)
            self.assertTrue(changed["destination"]["head"])
            self.assertEqual(changed["metrics"]["cost_microusd"],
                             str(sum(int(i["cost_microusd"]) for i in changed["invocations"])))
            self.assertTrue(changed["managed_diff"])
            self.assertNotEqual(changed["accepted_tree"], str(Path(changed["case_root"]) / "cwd"))
            self.assertTrue(rejected["destination_delivered"])
            self.assertFalse(rejected["qualified"])
            self.assertEqual(rejected["reason"], "independent_oracle_failed")
            self.assertEqual(rejected["metrics"]["physical_exchanges"], 2)
            self.assertEqual(len(wire.records), 10)
            self.assertEqual(wire.errors, [])
            self.assertEqual(run()["cases"], report["cases"])
            (base / "edits/note.txt").write_text("different")
            other = subprocess.run(args, cwd=REPO, env=env, capture_output=True, text=True, timeout=90)
            self.assertNotEqual(other.returncode, 0)
            self.assertNotIn("cases", json.loads(other.stdout), "changed owner inputs cannot resume")
            (base / "edits/note.txt").write_text("unsaved")
            destination = Path(changed["case_root"]) / "cwd"
            (destination / "draft.txt").write_text("mutated")
            (root / "summary.json").write_text("{}")
            stale = run()
            self.assertEqual(stale["status"], "blocked")
            self.assertFalse(stale["cases"][2]["qualified"])
            self.assertEqual(stale["cases"][2]["reason"], "completed_campaign_evidence_changed_no_replay")
            self.assertEqual(len(wire.records), 10)
            self.assertEqual((base / "seed/note.txt").read_text(), "original")
            self.assertEqual((base / "edits/draft.txt").read_text(), "private")

    def test_two_unconfirmed_writes_require_a_new_plan_not_a_third_rewording(self):
        with tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
            base = Path(home)
            env = hermetic_environment(home)
            env[wire.key_env] = "synthetic-campaign-key"
            root, manifest = base/"out", base/"manifest.json"
            write_json(base/"catalog.json", priced_catalog("ollama-cloud",wire.base_url))
            scenarios, _ = recovery_fixture()
            plan = json.loads(PLAN)
            plan["steps"][0].update(target_files=["hello.py"],task_goal="Créer le programme attendu.")
            first = json.dumps(plan)
            revision = {"schema":"nimfactory.strategy-revision/0.1","step_id":"create_hello","plan_version":1,
                        "change_notes":"Corriger la stratégie sans changer de cible.",
                        "task_goal":"Créer explicitement le script avec workCreate et le relire."}
            plan["steps"][0]["task_goal"] = "Nouvelle intention, même absence d’écriture."
            plan["change_notes"] = "Même étape sans nouveau prérequis."
            wire.responses = [first,"prêt",json.dumps(revision),"livré encore",json.dumps(plan)]
            write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"repeat",
                "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                "budget":{"ceiling_microusd":"1000000","max_sends":10},
                "targets":[{"id":"trial","provider":"ollama-cloud","model":MODEL,
                            "base_url":wire.base_url,"plan_format_repair":True,
                            "generation":{"temperature":0,"max_retries":0}}],
                "scenarios":scenarios[:1]})
            self.cli(env,"prepare","--input",manifest,"--out",root)
            command = [str(self.binary),"campaign","run","--input",str(manifest),
                       "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
            for _ in range(2):
                run = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=120)
                self.assertNotEqual(run.returncode,0)
                row = json.loads(run.stdout)["cases"][0]
                self.assertEqual(row["engine_verdict"],"revise_equivalent")
                steps = row["commands"][0]["interventions"]
                self.assertEqual([steps[i]["diagnostic"]["unconfirmed_write_count"] for i in [1,3]],[1,2])
                self.assertEqual(steps[4]["diagnostic"]["progress_reason"],"unconfirmed_write_repeated")
                self.assertTrue(row["owner_work_preserved"])
                self.assertEqual(row["oracle_status"],"not_executed")
                self.assertEqual(len(wire.records),5)
                self.assertIn("workCreate",json.dumps(wire.records[3]["body"]))
                self.assertIn("Fractionne",json.dumps(wire.records[4]["body"]))
                self.assertFalse(wire.errors)

    def test_series_stop_keeps_other_modes_and_the_original_reservation(self):
        with tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
            base = Path(home)
            env = hermetic_environment(home)
            env[wire.key_env] = "synthetic-campaign-key"
            root, manifest = base/"out", base/"manifest.json"
            write_json(base/"catalog.json", priced_catalog("ollama-cloud",wire.base_url))
            scenarios, _ = recovery_fixture()
            gate = scenarios[0]
            series = [gate, dict(gate,id="patch-gate",coder_mode="json_patch"),
                      dict(gate,id="paired",phase="main",coder_mode="json_patch"),
                      dict(gate,id="tooled",phase="main")]
            self.assertEqual(gate["coder_mode"],"tooled")
            self.assertTrue(gate["verify_delivery"])
            create = {"name":"workCreate","arguments":{"path":"hello.py","content":"print('bonjour')\n"}}
            wire.responses = [PLAN,create,"lost"] + [PLAN,STEP] * 4
            wire.fail_at[2] = 500
            write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"isolate",
                "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                "budget":{"ceiling_microusd":"1000000","max_sends":20,
                          "series":[{"scenario_id":s["id"],"ceiling_microusd":"250000","max_sends":5}
                                    for s in series]},
                "targets":[{"id":key,"provider":"ollama-cloud","model":MODEL,
                            "base_url":wire.base_url,"plan_format_repair":True,
                            "generation":{"temperature":0,"max_retries":0}} for key in ["a","b"]],
                "scenarios":series})
            self.cli(env,"prepare","--input",manifest,"--out",root)
            command = [str(self.binary),"campaign","run","--input",str(manifest),
                       "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
            previous = None
            for _ in range(2):
                run = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=120)
                self.assertNotEqual(run.returncode,0)
                data = json.loads(run.stdout)
                self.assertEqual(data["status"],"unknown")
                rows = data["cases"]
                self.assertEqual(rows[0]["trace"]["transport"]["http_status"],500)
                self.assertTrue(rows[0]["owner_work_preserved"])
                self.assertEqual(rows[0].get("series_stopped"),"series_interrupted")
                self.assertEqual([r["status"] for r in rows],
                    ["unknown","qualified","qualified","blocked","blocked","qualified","qualified","blocked"])
                self.assertEqual(rows[4]["reason"],"series_interrupted")
                self.assertEqual(rows[3]["reason"],"configuration_prequalification_not_passed")
                self.assertTrue(all(rows[i]["oracle"]["outcome"]=="pass" for i in [1,2,5,6]))
                pending = [r for r in data["budget"]["reservations"] if r["state"]=="unknown"]
                self.assertEqual(len(pending),1)
                self.assertEqual(pending[0]["attempt_id"],rows[0]["invocations"][2]["attempt_id"])
                root_budget = next(b for b in data["budget"]["scopes"] if b["scope"]=="default")
                self.assertEqual((root_budget["sends_spent"],root_budget["sends_reserved"]),(10,1))
                if previous is not None:
                    self.assertEqual(previous,data["budget"])
                previous = data["budget"]
                self.assertEqual(len(wire.records),11)
                self.assertFalse(wire.errors)

    def test_opt_in_isolates_transport_targets_without_reopening_the_series_budget(self):
        for mode in ("independent_pass", "both_unknown", "shared_ceiling"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base = Path(home)
                env = hermetic_environment(home)
                env[wire.key_env] = "synthetic-campaign-key"
                root, manifest = base/"out", base/"manifest.json"
                other = MODEL + "-other"
                catalog = priced_catalog("ollama-cloud", wire.base_url)
                catalog["models"].append(dict(catalog["models"][0], id=other))
                write_json(base/"catalog.json", catalog)
                scenarios, _ = recovery_fixture()
                gate = dict(scenarios[0], coder_mode="json_patch")
                cases = [gate, dict(gate, id="paired", phase="main"),
                         dict(gate, id="later", phase="main")]
                targets = [{"id":key, "provider":"ollama-cloud", "model":model,
                            "base_url":wire.base_url, "plan_format_repair":True,
                            "generation":{"temperature":0,"max_retries":0}}
                           for key, model in (("a1", MODEL), ("b1", other), ("a2", MODEL))]
                # A different repetition ID, generation and canonical URL spelling
                # must not escape the same failed transport group.
                targets[2]["base_url"] += "/"
                targets[2]["generation"]["temperature"] = 0.1
                capped = mode == "shared_ceiling"
                wire.echo_request_model = True
                wire.responses = [PLAN, STEP] * (7 if capped else 8)
                wire.fail_at[7] = 500  # A1's main coder, after all three gates.
                if mode == "both_unknown":
                    wire.fail_at[9] = 500
                write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"target-isolation",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":20,"isolate_targets":True,
                              "series":[{"scenario_id":s["id"],"ceiling_microusd":"300000","max_sends":n}
                                        for s,n in zip(cases,(8,2 if capped else 5,7))]},
                    "targets":targets,"scenarios":cases,"scenario_rounds":["paired","later"]})
                prepared = self.cli(env,"prepare","--input",manifest,"--out",root)
                self.assertIs(prepared["isolate_targets"], True)
                command = [str(self.binary),"campaign","run","--input",str(manifest),
                           "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                previous = None
                for _ in range(2):
                    run = subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=120)
                    self.assertGreater(run.returncode,0,run.stdout+run.stderr)
                    data = json.loads(run.stdout)
                    self.assertEqual(data["status"],"unknown",data)
                    self.assertIs(data["ok"],False)
                    rows = data["cases"]
                    expected = ["qualified","unknown","qualified",
                                "qualified","blocked" if capped else
                                ("unknown" if mode == "both_unknown" else "qualified"),"qualified",
                                "qualified","blocked","qualified"]
                    self.assertEqual([r["status"] for r in rows],expected,data)
                    self.assertEqual(rows[1]["trace"]["transport"]["http_status"],500)
                    self.assertEqual(rows[1]["series_stopped"],"series_interrupted")
                    self.assertEqual(rows[1]["series_stop_scope"],"effective_target")
                    self.assertEqual(rows[1]["transport_target_fingerprint"],rows[7]["transport_target_fingerprint"])
                    self.assertNotEqual(rows[1]["transport_target_fingerprint"],rows[4]["transport_target_fingerprint"])
                    self.assertEqual(rows[7]["reason"],"series_budget_exhausted" if capped else "series_interrupted")
                    self.assertEqual(rows[7]["series_stop_scope"],"series" if capped else "effective_target")
                    if capped:
                        self.assertEqual(rows[4]["reason"],"series_budget_exhausted")
                        self.assertEqual(rows[4]["series_stop_scope"],"series")
                    if mode == "both_unknown":
                        self.assertEqual(rows[4]["series_stop_scope"],"effective_target")
                    self.assertTrue(all(r["owner_work_preserved"] for r in rows if r["status"] in ("unknown","qualified")))
                    self.assertTrue(all(r["oracle"]["outcome"]=="pass" for r in rows if r["qualified"]))
                    pending = [r for r in data["budget"]["reservations"] if r["state"]=="unknown"]
                    expected_attempts = {rows[i]["invocations"][1]["attempt_id"]
                                         for i in ([1,4] if mode=="both_unknown" else [1])}
                    self.assertEqual({r["attempt_id"] for r in pending}, expected_attempts)
                    self.assertEqual(len(pending),len(expected_attempts))
                    for scope in data["budget"]["scopes"]:
                        self.assertLessEqual(scope["sends_spent"]+scope["sends_reserved"],scope["max_sends"])
                        self.assertLessEqual(int(scope["spent_microusd"])+int(scope["reserved_microusd"]),
                                             int(scope["ceiling_microusd"]))
                    root_budget = next(b for b in data["budget"]["scopes"] if b["scope"]=="default")
                    self.assertEqual(root_budget["sends_spent"]+root_budget["sends_reserved"],len(wire.responses))
                    self.assertEqual(root_budget["sends_reserved"],len(expected_attempts))
                    expected_models = [MODEL]*2+[other]*2+[MODEL]*4
                    if not capped:
                        expected_models += [other]*2
                    expected_models += [MODEL]*2+[other]*2+[MODEL]*2
                    self.assertEqual([r["body"]["model"] for r in wire.records],expected_models)
                    if previous is not None:
                        self.assertEqual(data["budget"],previous)
                    previous = data["budget"]
                    self.assertEqual(len(wire.records),len(wire.responses))
                    self.assertFalse(wire.errors)

    def test_unsettled_transport_is_diagnosable_without_replay(self):
        for status, category in ((503,"http_error"), (429,"http_error"), (0,"transport_unknown"),
                                 (204,"empty_body"), (200,"provider_error_after_http")):
            with self.subTest(status=status), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base = Path(home)
                root, manifest = base/"out", base/"manifest.json"
                env = hermetic_environment(home)
                env[wire.key_env] = "synthetic-campaign-key"
                write_json(base/"catalog.json", priced_catalog("ollama-cloud", wire.base_url))
                cases, _ = recovery_fixture()
                gate, main = cases[:2]
                another = dict(main, id="later")
                create = {"name":"workCreate","arguments":{"path":"hello.py","content":"print('bonjour')\n"}}
                wire.responses = [PLAN, create, "never delivered"]
                wire.fail_at[2] = status
                write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"transport",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":10},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":True,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[gate,main,another]})
                self.cli(env, "prepare", "--input", manifest, "--out", root)
                command = [str(self.binary),"campaign","run","--input",str(manifest),
                           "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                for _ in range(2):
                    proc = subprocess.run(command, cwd=REPO, env=env, capture_output=True, text=True, timeout=90)
                    self.assertNotEqual(proc.returncode,0)
                    report = json.loads(proc.stdout)
                    self.assertEqual(report["status"],"unknown")
                    self.assertEqual([r["status"] for r in report["cases"]],["unknown","not_run","not_run"])
                    row = report["cases"][0]
                    self.assertFalse(row["trace"]["complete"])
                    self.assertFalse(row["qualified"])
                    self.assertEqual(row["budget_after"]["sends_spent"],2)
                    self.assertEqual(row["budget_after"]["sends_reserved"],1)
                    self.assertTrue(row["owner_work_preserved"])
                    self.assertEqual(len(wire.records),3)
                    self.assertEqual(wire.errors,[])
                    summary = row["trace"]["transport"]
                    self.assertEqual(summary["ordinal"],3)
                    self.assertEqual(summary["class"],category)
                    self.assertEqual(summary["http_status"],status or None)
                    self.assertGreater(summary["request_bytes"],0)
                    self.assertGreater(summary["message_count"],0)
                    self.assertGreater(summary["tool_count"],0)
                # Reconstruct the classification from verified captures, even for an old run.
                def diagnose():
                    result = self.cli(env,"diagnose","--out",root)
                    for secret in ("synthetic-campaign-key","private-fixture-failure","hello.py",str(root)):
                        self.assertNotIn(secret,json.dumps(result))
                    self.assertEqual(result["inference_calls"],0)
                    return result["cases"]
                before = (root/"state.sqlite").read_bytes()
                self.assertEqual(diagnose(),[{"job":1,"transport":summary}])
                self.assertEqual((root/"state.sqlite").read_bytes(),before)
                if status==503:
                    exchange = next((Path(row["case_root"])/"trace").glob("broker-*/exchanges.jsonl"))
                    exchange.write_text(exchange.read_text()+"\n")
                    self.assertEqual(diagnose(),[{"job":1,"transport":None}])
                self.assertEqual(len(wire.records),3)

    def test_empty_response_after_write_preserves_candidate_and_stops_without_replay(self):
        for mode in ("priced", "unpriced", "unpriced_plan", "oracle_refusal"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base = Path(home)
                root, manifest = base/"out", base/"manifest.json"
                env = hermetic_environment(home)
                env[wire.key_env] = "synthetic-campaign-key"
                write_json(base/"catalog.json", priced_catalog("ollama-cloud", wire.base_url))
                cases, _ = recovery_fixture()
                gate, main = cases[:2]
                create = {"name":"workCreate","arguments":{"path":"hello.py","content":"print('bonjour')\n"}}
                wire.responses = [PLAN, create, ""]
                if mode == "unpriced_plan":
                    wire.responses = ["invalid json"]
                if mode.startswith("unpriced"):
                    wire.omit_output_counter_at = len(wire.responses)-1
                if mode == "oracle_refusal":
                    # The isolated witness alone changes its expectation.
                    gate["oracle"]["expect"]["stdout_contains"] = ["intentionally unmatched"]
                    wire.responses[-1] = "done"
                write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"partial",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":10},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":True,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[gate, main]})
                self.cli(env, "prepare", "--input", manifest, "--out", root)
                command = [str(self.binary),"campaign","run","--input",str(manifest),
                           "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                unknown = mode.startswith("unpriced")
                for _ in range(2):
                    proc = subprocess.run(command, cwd=REPO, env=env, capture_output=True, text=True, timeout=90)
                    self.assertNotEqual(proc.returncode, 0)
                    report = json.loads(proc.stdout)
                    row, following = report["cases"]
                    self.assertEqual(len(wire.records), len(wire.responses))
                    self.assertEqual(wire.errors, [])
                    self.assertEqual(report["status"], "unknown" if unknown else "completed")
                    self.assertEqual(row["status"], "unknown" if unknown else "failed")
                    self.assertEqual(following["status"], "not_run" if unknown else "blocked")
                    self.assertFalse(row["qualified"])
                    self.assertEqual(row["budget_after"]["sends_spent"], len(wire.responses)-int(unknown))
                    self.assertEqual(row["budget_after"]["sends_reserved"], int(unknown))
                    self.assertEqual(row["trace"]["complete"], not unknown)
                    self.assertEqual(row["destination_delivered"], mode == "oracle_refusal")
                    if mode == "oracle_refusal":
                        self.assertEqual(row["reason"], "independent_oracle_failed")
                        self.assertEqual(row["oracle"]["outcome"], "fail")
                        continue
                    self.assertEqual(row["oracle_status"], "not_executed")
                    self.assertTrue(row["owner_work_preserved"])
                    if mode == "unpriced_plan":
                        self.assertEqual(row["invocations"][0]["code"], "structured_output_invalid")
                        continue
                    native = row["commands"][0]["native_recovery"]
                    self.assertEqual(native["code"], "empty_response")
                    self.assertEqual(native["action"], "reconcile" if unknown else "pause")
                    self.assertEqual(native["effect_status"], "indeterminate" if unknown else "confirmed")
                    self.assertEqual(row["persisted_progress"]["step_counts"]["interrupted"], 1)
                    workspace = Path(row["case_root"])
                    self.assertFalse((workspace/"cwd/hello.py").exists())
                    files = list((workspace/"worktrees/candidates").glob("*/hello.py"))
                    self.assertEqual([p.read_text() for p in files], [create["arguments"]["content"]])

    def test_initial_structured_refusal_is_bounded_and_never_used_as_a_plan(self):
        rejected = '{"summary":"private-invalid-answer","summary":"duplicate"}'
        goal = "Créer hello.py qui affiche exactement bonjour suivi de LF."
        corrected = json.loads(PLAN)
        corrected["objective_contract"]["goal"] = corrected["mandate_sketch"]["goal"] = goal
        inventory = json.dumps({"schema":"nimfactory.brief-inventory/0.1","requirements":[
            {"quote":"Créer hello.py","statement":"Créer le fichier hello.py","kind":"artifact"},
            {"quote":"affiche exactement bonjour suivi de LF","statement":"Sortie bonjour LF","kind":"behavior"}]})
        mapping = json.dumps({"schema":"nimfactory.brief-mapping-wire/0.1","mappings":{
            "r1":{"status":"covered","check_ids":["c1"],
                  "rationale":"Le chemin est contrôlé.","counterexample":"Fichier absent."},
            "r2":{"status":"covered","check_ids":["c2","c3"],
                  "rationale":"Exécution et comparaison.","counterexample":"Mauvaise sortie."}}})
        for mode, replies in (
                ("disabled", [rejected]),
                ("success", [rejected, json.dumps(corrected), inventory, mapping, STEP, PLAN, STEP]),
                ("invalid_again", [rejected, rejected]),
                ("bad_wire", [rejected, '{"schema":"nimfactory.plan-wire/0.1"}'])):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base = Path(home)
                root, catalog, manifest = base/"out", base/"catalog.json", base/"input.json"
                wire.responses = replies
                write_json(catalog, priced_catalog("ollama-cloud", wire.base_url))
                cases = [{"id":phase, "phase":phase, "objective":goal,
                          "coder_mode":"json_patch", "max_steps":4,
                          "oracle":{"schema":"nimfactory.check-spec/0.2", "check_id":"hello",
                                    "kind":"oracle", "oracle_ref":str(ORACLE), "mandatory":True,
                                    "expect":{"exit_code":0, "stdout_contains":["PASS campaign hello oracle"]},
                                    "timeout_ms":10000}} for phase in ("prequal","main")]
                write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"initial-refusal",
                    "candidate_sha":self.candidate_sha, "mode":"strict", "catalog_path":str(catalog),
                    "budget":{"ceiling_microusd":"1000000","max_sends":8},
                    "targets":[{"id":"ollama","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":mode != "disabled",
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":cases})
                env = hermetic_environment(home)
                env[wire.key_env] = "synthetic-campaign-key"
                self.cli(env, "prepare", "--input", manifest, "--out", root)
                command = [str(self.binary),"campaign","run","--input",str(manifest),
                           "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                for _ in range(2):
                    proc = subprocess.run(command, cwd=REPO, env=env, capture_output=True, text=True, timeout=90)
                    report = json.loads(proc.stdout)
                    gate, main = report["cases"]
                    self.assertEqual(len(wire.records), len(replies))
                    self.assertEqual(wire.errors, [])
                    self.assertEqual(gate["metrics"]["plan_format_repairs"], int(mode != "disabled"))
                    self.assertEqual(gate["invocations"][0]["code"], "structured_output_invalid")
                    self.assertEqual(gate["qualified"], mode == "success")
                    self.assertEqual(main["status"], "qualified" if mode == "success" else "blocked")
                    self.assertEqual(gate["oracle_status"], "executed" if mode == "success" else "not_executed")
                    if mode != "disabled":
                        self.assertEqual(gate["commands"][0]["plan_rejections"], ["outer_json"])
                        diag = gate["commands"][0]["interventions"][0]["diagnostic"]
                        self.assertEqual(diag["initial_provider_code"], "structured_output_invalid")
                        if mode == "success":
                            self.assertEqual(diag["code"], "published")
                            self.assertEqual(gate["metrics"]["physical_exchanges"], 5)
                        prompt = json.dumps(wire.records[1]["body"], ensure_ascii=False)
                        self.assertNotIn("private-invalid-answer", prompt)
                        self.assertIn("structured_output_invalid", prompt)
                        self.assertIn("hello.py", prompt)
                    ledger = next(s for s in report["budget"]["scopes"] if s["scope"]=="default")
                    self.assertEqual(ledger["sends_spent"], len(replies))
                    self.assertEqual(ledger["sends_reserved"], 0)

    def test_pre_delivery_oracle_contains_weak_plan_without_repair_or_replay(self):
        objective = ("Créer hello.py qui affiche exactement bonjour suivi de LF sans argument "
                     "et bonjour suivi du nom fourni avec un argument.")
        plan = json.loads(PLAN)
        plan["objective_contract"]["goal"] = plan["mandate_sketch"]["goal"] = objective
        good = "import sys\nprint('bonjour' if len(sys.argv)==1 else 'bonjour '+sys.argv[1])\n"
        bad = "print('bonjour')\n"
        for mode in ("legacy_wrong","wrong","correct","mutating","destination_refusal"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root, manifest = base/"out",base/"manifest.json"
                seed = base/"seed"
                seed.mkdir()
                owner = b"owner material, unchanged\n"
                (seed/"notes.txt").write_bytes(owner)
                oracle = base/"private_oracle.py"
                # A fixture-only independent oracle checks behavior omitted
                # by the model's admitted one-output plan, not a modified
                # expectation in any historical oracle.
                oracle.write_text(
                    "import os, subprocess, sys\n"
                    "from pathlib import Path\n"
                    "root=Path(os.environ['NF_CANDIDATE_TREE'])\n"
                    "for args, expected in (([], b'bonjour\\n'), (['Alice'], b'bonjour Alice\\n')):\n"
                    "    p=subprocess.run([sys.executable,'-I','-B',str(root/'hello.py'),*args],"
                    "cwd=root,capture_output=True,timeout=5)\n"
                    "    if p.returncode or p.stdout!=expected or p.stderr: sys.exit(1)\n"
                    + ("(root/'oracle-mutation.txt').write_text('mutation')\n" if mode=="mutating" else "")
                    + ("if root.name=='cwd': sys.exit(1)\n" if mode=="destination_refusal" else "")
                    + "print('PASS private-oracle-sentinel')\n",
                    encoding="utf-8")
                code = good if mode in ("correct","mutating","destination_refusal") else bad
                patch = json.loads(STEP)
                patch["patched_content"] = code
                wire.responses = [json.dumps(plan),json.dumps(patch)]
                write_json(base/"catalog.json",priced_catalog("ollama-cloud",wire.base_url))
                scenario={"id":"gate","phase":"prequal","objective":objective,"coder_mode":"json_patch",
                    "verify_delivery":True,"seed_dir":"seed","max_steps":4,
                    "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"independent",
                        "kind":"oracle","oracle_ref":str(oracle),"mandatory":True,"timeout_ms":10000,
                        "expect":{"exit_code":0,"stdout_contains":["PASS private-oracle-sentinel"]}}}
                enabled = mode!="legacy_wrong"
                if enabled: scenario["pre_delivery_oracle"] = True
                write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"pre-delivery-oracle",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":2},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                        "base_url":wire.base_url,"generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[scenario]})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                prepared=self.cli(env,"prepare","--input",manifest,"--out",root)
                self.assertEqual(prepared["cases"][0].get("pre_delivery_oracle_required",False),enabled)
                self.assertEqual(wire.records,[])
                cmd=[self.binary,"campaign","run","--input",manifest,"--out",root,
                     "--authorize-candidate",self.candidate_sha,"--allow-paid"]
                previous=None
                for _ in range(2):
                    proc=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                    data=json.loads(proc.stdout)
                    row=data["cases"][0]
                    self.assertEqual(proc.returncode==0,mode=="correct",data)
                    self.assertEqual(row["status"],"qualified" if mode=="correct" else "failed",row)
                    self.assertEqual(row["qualified"],mode=="correct")
                    self.assertEqual(len(wire.records),2)
                    self.assertEqual(wire.errors,[])
                    self.assertTrue(row["trace"]["complete"])
                    self.assertEqual(row["budget_after"]["sends_spent"],2)
                    self.assertEqual(row["budget_after"]["sends_reserved"],0)
                    self.assertNotIn("private-oracle-sentinel",json.dumps(wire.records))
                    destination=Path(row["case_root"])/"cwd"
                    source=Path(row["accepted_tree"])
                    self.assertEqual((source/"hello.py").read_text(),code)
                    self.assertEqual((destination/"notes.txt").read_bytes(),owner)
                    self.assertIs(row["owner_work_preserved"],True)
                    self.assertFalse((source/"oracle-mutation.txt").exists())
                    self.assertFalse((destination/"oracle-mutation.txt").exists())
                    if not enabled:
                        self.assertNotIn("pre_delivery_oracle",row)
                        self.assertEqual(row["reason"],"independent_oracle_failed")
                        self.assertIs(row["destination_delivered"],True)
                        self.assertEqual(row["oracle"]["outcome"],"fail")
                    else:
                        gate=row["pre_delivery_oracle"]
                        self.assertEqual(gate["tree_hash"],row["tree_hash"])
                        self.assertEqual(gate["source_files"],row["tree_files"])
                        self.assertEqual(gate["check_result"]["tree_ref"],"tree-sha256-"+row["tree_hash"])
                        self.assertTrue(gate["check_result"]["observation"])
                        self.assertEqual(gate["status"],{"wrong":"refused","correct":"passed",
                            "mutating":"integrity_refused","destination_refusal":"passed"}[mode])
                        self.assertEqual(gate["ok"],mode in ("correct","destination_refusal"))
                        if mode in ("correct","destination_refusal"):
                            self.assertIs(row["destination_delivered"],True)
                            self.assertEqual(row["oracle"]["outcome"],"pass" if mode=="correct" else "fail")
                            self.assertEqual((destination/"hello.py").read_text(),good)
                            if mode=="destination_refusal":
                                self.assertEqual(row["reason"],"independent_oracle_failed")
                        else:
                            self.assertEqual(row["reason"],"pre_delivery_oracle_failed" if mode=="wrong"
                                             else "pre_delivery_oracle_integrity")
                            self.assertEqual(row["engine_verdict"],"delivery_pending")
                            self.assertEqual(row["oracle_status"],"not_executed")
                            self.assertIs(row["destination_delivered"],False)
                            self.assertEqual(row["observed_git"],row["initial_git"])
                            self.assertFalse((destination/"hello.py").exists())
                    if previous is not None:
                        self.assertEqual(data["budget"],previous)
                    previous=data["budget"]
                if mode=="correct":
                    # The gate's observation is part of the frozen inventory;
                    # alteration must invalidate the completed case, not rerun it.
                    aid=row["pre_delivery_oracle"]["check_result"]["observation"]
                    digest=aid.removeprefix("art-sha256-")
                    blob=Path(row["case_root"])/"oracle-observations"/"objects"/"sha256"/digest[:2]/(digest+".bin")
                    self.assertTrue(blob.is_file())
                    blob.write_bytes(b"tampered-preflight-observation")
                    again=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                    invalid=json.loads(again.stdout)
                    self.assertNotEqual(again.returncode,0)
                    self.assertEqual(invalid["status"],"blocked")
                    self.assertEqual(invalid["cases"][0]["reason"],"completed_campaign_evidence_changed_no_replay")
                    self.assertEqual(len(wire.records),2)

    def test_transactional_oracle_compensates_refusal_and_holds_ambiguous_effect(self):
        objective = ("Créer hello.py qui affiche exactement bonjour suivi de LF sans argument "
                     "et bonjour suivi du nom fourni avec un argument.")
        plan = json.loads(PLAN)
        plan["objective_contract"]["goal"] = plan["mandate_sketch"]["goal"] = objective
        good = "import sys\nprint('bonjour' if len(sys.argv)==1 else 'bonjour '+sys.argv[1])\n"
        bad = "print('bonjour')\n"
        for mode in ("correct","refused","preflight_refused","owner_mode_changed",
                     "managed_changed","postcommit_refused"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root, manifest = base/"out",base/"manifest.json"
                seed = base/"seed"
                seed.mkdir()
                owner = b"owner material, unchanged\n"
                (seed/"notes.txt").write_bytes(owner)
                oracle = base/"private_oracle.py"
                # Candidate copy and destination run the same frozen oracle.
                # Only the latter has the actual Git/destination context.
                destination_action = {
                    "correct":"",
                    "refused":"if root.name=='cwd': sys.exit(1)\n",
                    "preflight_refused":"",
                    "owner_mode_changed":"if root.name=='cwd': (root/'notes.txt').chmod(0o700)\n",
                    "managed_changed":"if root.name=='cwd': (root/'hello.py').write_text('external change\\n')\n",
                    "postcommit_refused":(
                        "if root.name=='cwd':\n"
                        "    p=subprocess.run(['git','-C',str(root),'log','-1','--format=%s'],"
                        "capture_output=True,timeout=5,check=True)\n"
                        "    if p.stdout.startswith(b'nf-local-delivery'): sys.exit(1)\n"),
                }[mode]
                oracle.write_text(
                    "import os, subprocess, sys\n"
                    "from pathlib import Path\n"
                    "root=Path(os.environ['NF_CANDIDATE_TREE'])\n"
                    "for args, expected in (([], b'bonjour\\n'), (['Alice'], b'bonjour Alice\\n')):\n"
                    "    p=subprocess.run([sys.executable,'-I','-B',str(root/'hello.py'),*args],"
                    "cwd=root,capture_output=True,timeout=5)\n"
                    "    if p.returncode or p.stdout!=expected or p.stderr: sys.exit(1)\n"
                    + destination_action + "print('PASS private-transaction-oracle')\n", encoding="utf-8")
                code = bad if mode=="preflight_refused" else good
                patch = json.loads(STEP)
                patch["patched_content"] = code
                wire.responses = [json.dumps(plan),json.dumps(patch)]
                write_json(base/"catalog.json",priced_catalog("ollama-cloud",wire.base_url))
                scenario={"id":"gate","phase":"prequal","objective":objective,"coder_mode":"json_patch",
                    "verify_delivery":True,"seed_dir":"seed","max_steps":4,
                    "pre_delivery_oracle":True,"transactional_delivery_oracle":True,
                    "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"independent",
                        "kind":"oracle","oracle_ref":str(oracle),"mandatory":True,"timeout_ms":10000,
                        "expect":{"exit_code":0,"stdout_contains":["PASS private-transaction-oracle"]}}}
                write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"transactional-oracle",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":2},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                        "base_url":wire.base_url,"generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[scenario,dict(scenario,id="later",phase="main")]
                        if mode in ("owner_mode_changed","managed_changed") else [scenario]})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                prepared=self.cli(env,"prepare","--input",manifest,"--out",root)
                self.assertIs(prepared["cases"][0]["transactional_delivery_oracle_required"],True)
                self.assertEqual(wire.records,[])
                cmd=[self.binary,"campaign","run","--input",manifest,"--out",root,
                     "--authorize-candidate",self.candidate_sha,"--allow-paid"]
                proc=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                data=json.loads(proc.stdout)
                row=data["cases"][0]
                uncertain=mode in ("owner_mode_changed","managed_changed")
                self.assertEqual(proc.returncode==0,mode=="correct",data)
                self.assertEqual(row["status"],"unknown" if uncertain else
                                 ("qualified" if mode=="correct" else "failed"),row)
                self.assertEqual(row["qualified"],mode=="correct")
                self.assertEqual(len(wire.records),2)
                self.assertEqual(wire.errors,[])
                self.assertTrue(row["trace"]["complete"])
                self.assertEqual(row["budget_after"]["sends_spent"],2)
                self.assertEqual(row["budget_after"]["sends_reserved"],0)
                self.assertNotIn("private-transaction-oracle",json.dumps(wire.records))
                dest=Path(row["case_root"])/"cwd"
                source=Path(row["accepted_tree"])
                self.assertEqual((source/"hello.py").read_text(),code)
                self.assertEqual((dest/"notes.txt").read_bytes(),owner)
                # Read the durable effect independently of the campaign projection.
                with closing(sqlite3.connect((root/"state.sqlite").resolve().as_uri()+"?mode=ro", uri=True)) as db:
                    persisted=db.execute("SELECT state_json FROM nf_runs WHERE run_id=?",
                                         ("project:"+row["project_id"],)).fetchone()
                self.assertIsNotNone(persisted)
                state=json.loads(persisted[0])
                effect=state.get("delivery_effect") or {}
                if mode!="preflight_refused":
                    self.assertIs(effect["transactional_oracle_required"],True)
                    self.assertEqual(effect["transactional_oracle"],row["transactional_delivery_oracle"])
                    self.assertEqual(effect["phase"],row["transactional_delivery_phase"])
                else:
                    self.assertFalse(effect.get("transactional_oracle_required",False))
                if uncertain:
                    self.assertEqual(data["status"],"unknown")
                    self.assertEqual(data["cases"][1]["status"],"not_run")
                preflight=row["pre_delivery_oracle"]
                if mode=="preflight_refused":
                    self.assertEqual(preflight["status"],"refused")
                    self.assertNotIn("transactional_delivery_oracle",row)
                    self.assertNotIn("transactional_delivery_phase",row)
                    self.assertEqual(row["reason"],"pre_delivery_oracle_failed")
                else:
                    self.assertEqual(preflight["status"],"passed")
                    receipt=row["transactional_delivery_oracle"]
                    self.assertEqual(receipt["candidate_tree_hash"],row["tree_hash"])
                    self.assertEqual(receipt["check_result"]["tree_ref"],"tree-sha256-"+receipt["tree_hash"])
                    self.assertNotEqual(receipt["check_result"]["observation"],preflight["check_result"]["observation"])
                    if mode in ("correct","postcommit_refused"):
                        self.assertEqual(row["transactional_delivery_phase"],"completed")
                        self.assertEqual(receipt["status"],"passed")
                        self.assertIs(row["destination_delivered"],True)
                        self.assertEqual((dest/"hello.py").read_text(),code)
                        self.assertEqual(row["oracle"]["outcome"],"pass" if mode=="correct" else "fail")
                        self.assertNotEqual(row["oracle"]["observation"],receipt["check_result"]["observation"])
                        if mode=="postcommit_refused":
                            self.assertEqual(row["reason"],"independent_oracle_failed")
                    elif mode=="refused":
                        self.assertEqual(receipt["status"],"refused")
                        self.assertEqual(row["transactional_delivery_phase"],"compensated")
                        self.assertEqual(row["reason"],"transactional_oracle_failed")
                        self.assertEqual(row["engine_verdict"],"delivery_pending")
                        self.assertIs(row["owner_work_preserved"],True)
                        self.assertEqual(row["observed_git"],row["initial_git"])
                    else:
                        self.assertEqual(receipt["status"],"integrity_refused")
                        self.assertEqual(row["reason"],"transactional_delivery_uncertain")
                        self.assertIs(row["transactional_delivery_uncertain"],True)
                        self.assertNotIn(row["transactional_delivery_phase"],("completed","compensated"))
                        self.assertEqual(row["engine_verdict"],"delivery_reconciliation_required")
                        self.assertIs(row["owner_work_preserved"],False)
                        if mode=="managed_changed":
                            self.assertEqual((dest/"hello.py").read_text(),"external change\n")
                        else:
                            self.assertTrue((dest/"notes.txt").stat().st_mode & 0o100)
                if mode not in ("correct","postcommit_refused"):
                    self.assertIs(row["destination_delivered"],False)
                    self.assertEqual(row["oracle_status"],"not_executed")
                    head=subprocess.check_output(["git","-C",str(dest),"rev-parse","HEAD"],env=env,text=True).strip()
                    self.assertEqual(head,row["initial_git"]["head"])
                    if mode!="managed_changed": self.assertFalse((dest/"hello.py").exists())
                # The receipt and journal are durable; replay may observe a
                # hold but cannot invoke either model or independent oracle.
                before=data["budget"]
                proof_inventory=row.get("oracle_files")
                replay=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                again=json.loads(replay.stdout)
                self.assertEqual(again["budget"],before)
                self.assertEqual(again["cases"][0].get("oracle_files"),proof_inventory)
                self.assertEqual(again["cases"][0].get("transactional_delivery_oracle"),
                                 row.get("transactional_delivery_oracle"))
                self.assertEqual(len(wire.records),2)
                if uncertain:
                    self.assertEqual(again["cases"][1]["status"],"not_run")
                    self.assertEqual(again["status"],"unknown")
                if mode=="correct":
                    aid=row["transactional_delivery_oracle"]["check_result"]["observation"]
                    digest=aid.removeprefix("art-sha256-")
                    blob=Path(row["case_root"])/"oracle-observations"/"objects"/"sha256"/digest[:2]/(digest+".bin")
                    self.assertTrue(blob.is_file())
                    blob.write_bytes(b"tampered-transactional-observation")
                    invalid=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                    self.assertNotEqual(invalid.returncode,0)
                    self.assertEqual(json.loads(invalid.stdout)["cases"][0]["reason"],
                                     "completed_campaign_evidence_changed_no_replay")
                    self.assertEqual(len(wire.records),2)

    def test_brief_codec_repair_is_accounted_bounded_and_preserves_review(self):
        objective="Créer hello.py qui affiche exactement bonjour suivi de LF."
        corrected=json.loads(PLAN)
        corrected["objective_contract"]["goal"]=corrected["mandate_sketch"]["goal"]=objective
        inventory=json.dumps({"schema":"nimfactory.brief-inventory/0.1","requirements":[
            {"quote":"Créer hello.py","statement":"Créer le fichier hello.py","kind":"artifact"},
            {"quote":"affiche exactement bonjour suivi de LF","statement":"Sortie bonjour LF","kind":"behavior"}]})
        mapping=json.dumps({"schema":"nimfactory.brief-mapping-wire/0.1","mappings":{
            "r1":{"status":"covered","check_ids":["c1"],
                  "rationale":"Le chemin est contrôlé.","counterexample":"Fichier absent."},
            "r2":{"status":"covered","check_ids":["c2","c3"],
                  "rationale":"Exécution et comparaison.","counterexample":"Mauvaise sortie."}}})
        refused='{"private-rejected-brief-body":1,"private-rejected-brief-body":2}'
        ungrounded=json.dumps({"schema":"nimfactory.brief-inventory/0.1","requirements":[
            {"quote":"private-invented-requirement","statement":"Unknown","kind":"behavior"}]})
        uncovered=json.dumps({"schema":"nimfactory.brief-mapping-wire/0.1","mappings":{
            "r1":{"status":"covered","check_ids":["c1"],
                  "rationale":"Le fichier est contrôlé.","counterexample":"Fichier absent."},
            "r2":{"status":"uncovered","check_ids":[],"rationale":"Lacune réelle.","counterexample":""}}})
        # The original plan codec retry is already authorized. The additional
        # review codec retry is shared by extraction/mapping, never a loop.
        for mode, tail, stage, status in (
            ("inventory_fixed",[refused,inventory,mapping,STEP],"inventory","validated"),
            ("mapping_fixed",[inventory,refused,mapping,STEP],"mapping","validated"),
            ("inventory_twice",[refused,refused],"inventory","provider_refused"),
            ("mapping_twice",[inventory,refused,refused],"mapping","provider_refused"),
            ("both_refused",[refused,inventory,refused],"inventory","validated"),
            ("inventory_ungrounded",[refused,ungrounded],"inventory","inventory_refused"),
            ("mapping_shape",[inventory,refused,"{}"],"mapping","shape_refused"),
            ("inventory_unpriced",[refused],None,None),
            ("mapping_unpriced",[inventory,refused],None,None),
            ("inventory_semantic",[ungrounded],None,None),
            ("mapping_gap",[inventory,refused,uncovered,json.dumps(corrected),uncovered],"mapping","coverage_gap")):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root, manifest=base/"out",base/"input.json"
                wire.responses=["bad json",json.dumps(corrected),*tail]
                if mode.endswith("_unpriced"):
                    wire.omit_output_counter_at=len(wire.responses)-1
                write_json(base/"catalog.json",priced_catalog("ollama-cloud",wire.base_url))
                # Exercise the actual delivery contract: owner_work_preserved is
                # only attested for verify_delivery scenarios. Keep a real
                # baseline file, independent of the model's hello.py proposal.
                seed = base/"seed"
                seed.mkdir()
                owner_content = b"owner material, unchanged\n"
                (seed/"notes.txt").write_bytes(owner_content)
                scenario={"id":"gate","phase":"prequal","objective":objective,"coder_mode":"json_patch",
                    "verify_delivery":True,"seed_dir":"seed",
                    "max_steps":4,"oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello",
                    "kind":"oracle","oracle_ref":str(ORACLE),"mandatory":True,
                    "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                    "timeout_ms":10000}}
                write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"brief-codec-repair",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":10},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":True,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[scenario]})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                self.cli(env,"prepare","--input",manifest,"--out",root)
                cmd=[self.binary,"campaign","run","--input",manifest,"--out",root,
                     "--authorize-candidate",self.candidate_sha,"--allow-paid"]
                expected_ok=mode in ("inventory_fixed","mapping_fixed")
                unknown=mode.endswith("_unpriced")
                previous=None
                previous_ledger=None
                for _ in range(2):
                    proc=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                    data=json.loads(proc.stdout)
                    row=data["cases"][0]
                    self.assertEqual(proc.returncode==0,expected_ok,data)
                    self.assertEqual(row["status"],"unknown" if unknown else ("qualified" if expected_ok else "failed"),row)
                    self.assertEqual(row["qualified"],expected_ok)
                    self.assertEqual(row["oracle_status"],"executed" if expected_ok else "not_executed")
                    self.assertEqual(len(wire.records),len(wire.responses),row.get("commands"))
                    self.assertEqual(wire.errors,[])
                    self.assertEqual(row["budget_after"]["sends_spent"],len(wire.responses)-int(unknown))
                    self.assertEqual(row["budget_after"]["sends_reserved"],int(unknown))
                    self.assertEqual(row["trace"]["complete"],not unknown)
                    diag=row["commands"][0]["interventions"][0]["diagnostic"]
                    if stage is None:
                        self.assertNotIn("brief_transport_stage",diag)
                    else:
                        self.assertEqual(diag["brief_transport_stage"],stage)
                        self.assertEqual(diag["brief_transport_status"],status)
                        first=2 if stage=="inventory" else 3
                        self.assertEqual(row["invocations"][first]["code"],"structured_output_invalid")
                        prompt=json.dumps(wire.records[first+1]["body"],ensure_ascii=False)
                        self.assertIn("structured_output_invalid",prompt)
                        self.assertIn("hello.py",prompt)
                        self.assertNotIn("private-rejected-brief-body",prompt)
                    if mode=="mapping_gap":
                        self.assertIs(diag["brief_gap_repair_attempted"],True)
                        self.assertEqual(diag["brief_failure"],"coverage_gap")
                    destination = Path(row["case_root"])/"cwd"
                    self.assertIs(row["verify_delivery"],True)
                    self.assertIs(row["owner_work_preserved"],True)
                    self.assertEqual((destination/"notes.txt").read_bytes(),owner_content)
                    if expected_ok:
                        self.assertEqual(row["oracle"]["outcome"],"pass")
                        self.assertEqual(row["engine_verdict"],"delivered_local")
                        self.assertIs(row["destination_delivered"],True)
                        self.assertEqual(row["verification_scope"],"delivered_destination")
                        self.assertEqual((destination/"hello.py").read_bytes(),json.loads(STEP)["patched_content"].encode("utf-8"))
                    else:
                        self.assertFalse(row["destination_delivered"])
                        self.assertEqual(row["observed_git"],row["initial_git"])
                        self.assertFalse((destination/"hello.py").exists())
                    ledger_files = tuple((root/"budget.ledger"/name).read_bytes()
                                         for name in ("state.json","journal.ndjson"))
                    if previous is not None:
                        self.assertEqual(previous,data["budget"])
                        self.assertEqual(previous_ledger,ledger_files)
                    previous=data["budget"]
                    previous_ledger=ledger_files

    def test_catalogue_relink_after_json_refusal_still_requires_review(self):
        goal = "Créer hello.py qui affiche exactement bonjour suivi de LF."
        inventory = json.dumps({"schema":"nimfactory.brief-inventory/0.1","requirements":[
            {"quote":"Créer hello.py","statement":"Créer le fichier hello.py","kind":"artifact"},
            {"quote":"affiche exactement bonjour suivi de LF","statement":"Sortie bonjour LF","kind":"behavior"}]})
        mapping = json.dumps({"schema":"nimfactory.brief-mapping-wire/0.1","mappings":{
            "r1":{"status":"covered","check_ids":["c1"],
                  "rationale":"Le chemin est contrôlé.","counterexample":"Fichier absent."},
            "r2":{"status":"covered","check_ids":["c2","c3"],
                  "rationale":"Exécution et comparaison.","counterexample":"Sortie différente."}}})
        for mode in ("relinked","unreferenced","review_refuses"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root, manifest = base/"out",base/"input.json"
                candidate = json.loads(PLAN)
                candidate["schema"]="nimfactory.plan-wire/0.1"
                candidate.pop("mandate_sketch")
                candidate["objective_contract"]["goal"] = goal
                candidate["check_catalog"] = {"f":"file_exists:hello.py","r":"program_runs",
                                               "s":"stdout_exact:bonjour"}
                if mode=="unreferenced":
                    candidate["check_catalog"]["secret_alias"] = "file_exists:extra.py"
                replies=["bad json",json.dumps(candidate)]
                if mode=="relinked":
                    replies.extend([inventory,mapping,STEP])
                if mode=="review_refuses":
                    replies.append("{}")
                wire.responses=replies
                write_json(base/"catalog.json", priced_catalog("ollama-cloud",wire.base_url))
                scenario = {"id":"gate","phase":"prequal","objective":goal,"coder_mode":"json_patch",
                    "max_steps":4,"oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello",
                    "kind":"oracle","oracle_ref":str(ORACLE),"mandatory":True,
                    "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                    "timeout_ms":10000}}
                write_json(manifest, {"schema":"nimfactory.campaign/0.1","id":"relink",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                    "budget":{"ceiling_microusd":"1000000","max_sends":8},
                    "targets":[{"id":"fixture","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":True,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":[scenario]})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                self.cli(env,"prepare","--input",manifest,"--out",root)
                cmd=[self.binary,"campaign","run","--input",manifest,"--out",root,
                     "--authorize-candidate",self.candidate_sha,"--allow-paid"]
                for _ in range(2):
                    proc=subprocess.run(cmd,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                    row=json.loads(proc.stdout)["cases"][0]
                    self.assertEqual(len(wire.records),len(replies),row.get("commands"))
                    self.assertEqual(wire.errors,[])
                    self.assertEqual(row["qualified"],mode=="relinked",row.get("commands"))
                    self.assertEqual(row["metrics"]["plan_format_repairs"],1)
                    self.assertEqual(row["budget_after"]["sends_reserved"],0)
                    self.assertEqual(row["oracle_status"],"executed" if mode=="relinked" else "not_executed")
                    diag=row["commands"][0]["interventions"][0]["diagnostic"]
                    self.assertEqual(diag["catalogue_issue"],"unused_definition")
                    self.assertNotIn("secret_alias",json.dumps(diag))
                    self.assertEqual(diag.get("linked_literals",0),0 if mode=="unreferenced" else 9)
                    if mode=="review_refuses":
                        self.assertEqual(diag["stage"],"brief_review")

    def test_plan_repair_policy_is_frozen_bounded_and_billed(self):
        # A JSON object accepted by the transport but rejected by the compact
        # wire compiler. Both replies fail before any candidate is editable.
        malformed = {"schema":"nimfactory.plan-wire/0.1","summary":"hello",
            "check_catalog":{"c1":{"argv":["python3","hello.py"],"exit_code":0,
                                   "stdout_contains":"bonjour"}},
            "objective_contract":{"checks":["@check:c1"],"expected_files":["hello.py"],"excluded_paths":[]},
            "steps":[{"id":"s1","title":"hello","depends_on":[],"postconditions":["@check:c1"]}]}
        bad = json.dumps(malformed)
        malformed["check_catalog"]["c1"].pop("stdout_contains")
        malformed["check_catalog"]["c1"]["stdin_text"]={"not":"a string"}
        malformed["check_catalog"]["c1"]["stdout_exact"]="bonjour\n"
        bad_repair=json.dumps(malformed)
        for enable in (False, True):
            with self.subTest(enable=enable), tempfile.TemporaryDirectory(prefix="nf-plan-repair-") as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root=base/"out"
                catalog=base/"catalog.json"
                manifest=base/"manifest.json"
                wire.responses=(bad,bad_repair)
                write_json(catalog,priced_catalog("ollama-cloud",wire.base_url))
                cases=[{"id":phase,"phase":phase,"objective":"Créer hello.py qui affiche exactement bonjour suivi de LF.",
                        "coder_mode":"json_patch","max_steps":4,
                        "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello","kind":"oracle",
                                  "oracle_ref":str(ORACLE),"mandatory":True,
                                  "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                                  "timeout_ms":10000}} for phase in ("prequal","main")]
                write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"plan-repair",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":str(catalog),
                    "budget":{"ceiling_microusd":"1000000","max_sends":8},
                    "targets":[{"id":"ollama","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":enable,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":cases})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                # Inherited flags cannot change the approved manifest's policy.
                env["NIMFACTORY_PLAN_FORMAT_REPAIR"]="0" if enable else "1"
                self.cli(env,"prepare","--input",manifest,"--out",root)
                self.assertEqual(wire.records,[])
                command=[str(self.binary),"campaign","run","--input",str(manifest),
                         "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                proc=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                self.assertNotEqual(proc.returncode,0,proc.stdout)
                report=json.loads(proc.stdout)
                expected=2 if enable else 1
                gate,main=report["cases"]
                self.assertEqual(gate["engine_verdict"],"parse_failed",gate)
                self.assertEqual(gate["metrics"]["plan_format_repairs"],int(enable),gate)
                self.assertEqual(gate["commands"][0]["plan_rejections"],["command_case"],gate)
                self.assertEqual(gate["commands"][0]["command_case_diagnostics"],
                    [{"initial":"contains_type","last_observed":"stdin_text" if enable else "contains_type"}],gate)
                self.assertEqual(gate["metrics"]["physical_exchanges"],expected,gate)
                self.assertFalse(gate["destination_delivered"])
                self.assertEqual(main["status"],"blocked")
                self.assertEqual(len(wire.records),expected)
                self.assertEqual(wire.errors,[])
                self.assertEqual(len(gate["invocations"]),expected)
                ledger=next(s for s in report["budget"]["scopes"] if s["scope"]=="default")
                self.assertEqual(ledger["sends_spent"],expected)
                self.assertEqual(ledger["sends_reserved"],0)
                self.assertEqual(ledger["spent_microusd"],
                                 str(sum(int(i["cost_microusd"]) for i in gate["invocations"])))
                if enable:
                    repair_prompt=json.dumps(wire.records[1]["body"],ensure_ascii=False)
                    self.assertIn("Corrige uniquement le format",repair_prompt)
                    self.assertIn("contains_type",repair_prompt)
                    self.assertIn("stdout_contains",repair_prompt)
                replay=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                self.assertNotEqual(replay.returncode,0)
                self.assertEqual(json.loads(replay.stdout)["cases"],report["cases"])
                self.assertEqual(len(wire.records),expected)

    def test_corrected_plan_still_requires_independent_review(self):
        # The public hello fixture has three admitted controls: file existence,
        # execution, exact output. A repaired plan must pass the same objective
        # admission and a separate review before the coder may run.
        objective="Créer hello.py qui affiche exactement bonjour suivi de LF."
        bad=json.dumps({"schema":"nimfactory.plan-wire/0.1","steps":[]})
        inventory=json.dumps({"schema":"nimfactory.brief-inventory/0.1","requirements":[
            {"quote":"Créer hello.py","statement":"Créer le fichier hello.py","kind":"artifact"},
            {"quote":"affiche exactement bonjour suivi de LF","statement":"Sortie exacte bonjour suivie de LF","kind":"behavior"}]})
        for covered in (True,False):
            with self.subTest(covered=covered), tempfile.TemporaryDirectory(prefix="nf-plan-review-") as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root=base/"out"
                catalog=base/"catalog.json"
                manifest=base/"manifest.json"
                corrected=json.loads(PLAN)
                corrected["objective_contract"]["goal"]=objective
                corrected["mandate_sketch"]["goal"]=objective
                # A well-formed compact mapping may still identify a real gap.
                mapping=json.dumps({"schema":"nimfactory.brief-mapping-wire/0.1","mappings":{
                    "r1":{"status":"covered","check_ids":["c1"],
                          "rationale":"Le chemin du fichier est contrôlé.","counterexample":"hello.py absent."},
                    "r2":({"status":"covered","check_ids":["c2","c3"],
                           "rationale":"Exécution et comparaison de la sortie.",
                           "counterexample":"Le programme imprime au revoir."} if covered else
                          {"status":"uncovered","check_ids":[],
                           "rationale":"La sortie exacte reste non démontrée.","counterexample":""})}})
                wire.responses=(PLAN,STEP,bad,json.dumps(corrected),inventory,mapping)+(
                    (STEP,) if covered else (json.dumps(corrected),mapping))
                write_json(catalog,priced_catalog("ollama-cloud",wire.base_url))
                cases=[{"id":phase,"phase":phase,"objective":objective,
                        "coder_mode":"json_patch","max_steps":4,
                        "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello","kind":"oracle",
                                  "oracle_ref":str(ORACLE),"mandatory":True,
                                  "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                                  "timeout_ms":10000}} for phase in ("prequal","main")]
                write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"plan-review",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":str(catalog),
                    "budget":{"ceiling_microusd":"1000000","max_sends":12},
                    "targets":[{"id":"ollama","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":True,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":cases})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                self.cli(env,"prepare","--input",manifest,"--out",root)
                self.assertEqual(wire.records,[])
                command=[str(self.binary),"campaign","run","--input",str(manifest),
                         "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                proc=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                report=json.loads(proc.stdout)
                gate,main=report["cases"]
                self.assertTrue(gate["qualified"],gate)
                self.assertEqual(gate["metrics"]["plan_format_repairs"],0)
                self.assertEqual(main["commands"][0]["plan_rejections"],["check_catalog"],main)
                self.assertEqual(main["metrics"]["plan_format_repairs"],1,main)
                self.assertEqual(main["qualified"],covered,main)
                diag = main["commands"][0]["interventions"][0]["diagnostic"]
                self.assertEqual(diag["initial_plan_rejection"],"check_catalog")
                self.assertIs(diag["plan_format_repair_attempted"], True)
                self.assertEqual(main["metrics"]["brief_gap_repairs"], int(not covered))
                if not covered:
                    self.assertEqual(diag["stage"],"brief_review")
                    self.assertEqual(diag["code"],"brief_rejected")
                    self.assertIs(diag["brief_gap_repair_attempted"], True)
                    self.assertIn("revue indépendante",json.dumps(wire.records[6]["body"],ensure_ascii=False))
                expected=7 if covered else 8
                self.assertEqual(proc.returncode==0,covered,report)
                self.assertEqual(len(wire.records),expected,wire.errors)
                self.assertEqual(wire.errors,[])
                self.assertEqual(main["metrics"]["physical_exchanges"],expected-2)
                if covered:
                    self.assertEqual(main["oracle"]["outcome"],"pass")
                    self.assertTrue((Path(main["accepted_tree"])/"hello.py").is_file())
                else:
                    self.assertEqual(main["engine_verdict"],"plan_failed")
                    self.assertEqual(main["oracle_status"],"not_executed")
                    self.assertFalse(main["destination_delivered"])
                ledger=next(s for s in report["budget"]["scopes"] if s["scope"]=="default")
                self.assertEqual(ledger["sends_spent"],expected)
                self.assertEqual(ledger["sends_reserved"],0)

    def test_unknown_case_field_repairs_only_catalogue_entry(self):
        objective="Créer hello.py qui affiche exactement bonjour suivi de LF."
        original=json.loads(PLAN)
        original["objective_contract"]["goal"]=objective
        original["mandate_sketch"]["goal"]=objective
        valid={"argv":["python3","hello.py"],"exit_code":0,"stdout_exact":"bonjour\n"}
        original["check_catalog"]={"extra_case":dict(valid,kind="command_case")}
        for arr in (original["final_criteria"],original["objective_contract"]["checks"],
                    original["steps"][0]["postconditions"]):
            arr.append("@check:extra_case")
        inventory=json.dumps({"schema":"nimfactory.brief-inventory/0.1","requirements":[
            {"quote":"Créer hello.py","statement":"Créer le fichier hello.py","kind":"artifact"},
            {"quote":"affiche exactement bonjour suivi de LF","statement":"Sortie exacte bonjour suivie de LF","kind":"behavior"}]})
        mapping=json.dumps({"schema":"nimfactory.brief-mapping-wire/0.1","mappings":{
            "r1":{"status":"covered","check_ids":["c1"],
                  "rationale":"Le chemin du fichier est contrôlé.","counterexample":"hello.py absent."},
            "r2":{"status":"covered","check_ids":["c2","c3","c4"],
                  "rationale":"Exécution et comparaison de la sortie.",
                  "counterexample":"Le programme imprime au revoir."}}})
        for mode in ("valid","extra_field","changed_expectation","wrong_alias"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory(prefix="nf-local-case-") as home, WireFixture("ollama-cloud") as wire:
                base=Path(home)
                root=base/"out"
                catalog=base/"catalog.json"
                manifest=base/"manifest.json"
                replacement=dict(valid)
                if mode=="extra_field": replacement["type"]="command_case"
                if mode=="changed_expectation": replacement["stdout_exact"]="wrong\n"
                patch={"replacements":{"other" if mode=="wrong_alias" else "extra_case":replacement}}
                wire.responses=(PLAN,STEP,json.dumps(original),json.dumps(patch))+(
                    (inventory,mapping,STEP) if mode=="valid" else ())
                write_json(catalog,priced_catalog("ollama-cloud",wire.base_url))
                cases=[{"id":phase,"phase":phase,"objective":objective,
                        "coder_mode":"json_patch","max_steps":4,
                        "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello","kind":"oracle",
                                  "oracle_ref":str(ORACLE),"mandatory":True,
                                  "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                                  "timeout_ms":10000}} for phase in ("prequal","main")]
                write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"localized-repair",
                    "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":str(catalog),
                    "budget":{"ceiling_microusd":"1000000","max_sends":12},
                    "targets":[{"id":"ollama","provider":"ollama-cloud","model":MODEL,
                                "base_url":wire.base_url,"plan_format_repair":True,
                                "generation":{"temperature":0,"max_retries":0}}],
                    "scenarios":cases})
                env=hermetic_environment(home)
                env[wire.key_env]="synthetic-campaign-key"
                self.cli(env,"prepare","--input",manifest,"--out",root)
                command=[str(self.binary),"campaign","run","--input",str(manifest),
                         "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
                proc=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                report=json.loads(proc.stdout)
                gate,main=report["cases"]
                self.assertTrue(gate["qualified"],gate)
                self.assertEqual(main["qualified"],mode=="valid",main)
                self.assertEqual(main["metrics"]["plan_format_repairs"],1,main)
                diag=main["commands"][0]["command_case_diagnostics"][0]
                self.assertEqual(diag["initial"],"unknown_field",main)
                self.assertEqual(diag["initial_field"],"kind",main)
                local=diag["localized_repair"]
                self.assertEqual(local["target_count"],1)
                if mode=="valid":
                    self.assertEqual(local["status"],"reconstructed")
                    self.assertTrue(local["replacement_response_sha256"])
                    self.assertTrue(local["reconstructed_wire_sha256"])
                else:
                    self.assertEqual(local["status"],"refused")
                    self.assertTrue(local["replacement_response_sha256"])
                    self.assertNotIn("reconstructed_wire_sha256",local)
                    self.assertEqual(local["reason"],{"wrong_alias":"patch_aliases",
                        "changed_expectation":"patch_changed_known_field",
                        "extra_field":"patch_invalid_case"}[mode])
                if mode=="extra_field":
                    self.assertEqual(diag["last_observed_field"],"type")
                if mode=="valid":
                    self.assertEqual(main["oracle"]["outcome"],"pass")
                    self.assertEqual(diag["last_observed"],"")
                else:
                    self.assertEqual(main["engine_verdict"],"parse_failed")
                    self.assertEqual(main["oracle_status"],"not_executed")
                expected=7 if mode=="valid" else 4
                self.assertEqual(len(wire.records),expected,wire.errors)
                self.assertEqual(wire.errors,[])
                self.assertEqual(proc.returncode==0,mode=="valid",main)
                repair_prompt=json.dumps(wire.records[3]["body"],ensure_ascii=False)
                self.assertIn("cases_to_repair",repair_prompt)
                self.assertIn("replacements",repair_prompt)
                self.assertNotIn("rejected_response",repair_prompt)
                ledger=next(s for s in report["budget"]["scopes"] if s["scope"]=="default")
                self.assertEqual(ledger["sends_spent"],expected)
                self.assertEqual(ledger["sends_reserved"],0)
                replay=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
                self.assertEqual(json.loads(replay.stdout)["cases"],report["cases"])
                self.assertEqual(len(wire.records),expected)

    def test_budget_limit_mid_campaign_keeps_typed_failure_and_no_replay(self):
        # The gate succeeds in two sends. Main planning spends the last send.
        # Its next admission must fail in the real ledger before HTTP.
        with tempfile.TemporaryDirectory(prefix="nf-cap-") as home, WireFixture("ollama-cloud") as wire:
            base=Path(home)
            root=base/"out"
            catalog=base/"catalog.json"
            manifest=base/"manifest.json"
            wire.responses=(PLAN,STEP,PLAN)
            write_json(catalog,priced_catalog("ollama-cloud",wire.base_url))
            scenarios=[{"id":phase,"phase":phase,"objective":"Créer hello.py qui affiche exactement bonjour suivi de LF.",
                        "coder_mode":"json_patch","max_steps":4,
                        "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello","kind":"oracle",
                                  "oracle_ref":str(ORACLE),"mandatory":True,
                                  "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                                  "timeout_ms":10000}} for phase in ("prequal","main")]
            write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"cap",
                "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":str(catalog),
                "budget":{"ceiling_microusd":"1000000","max_sends":3},
                "targets":[{"id":"ollama","provider":"ollama-cloud","model":MODEL,
                            "base_url":wire.base_url,"generation":{"temperature":0,"max_retries":0}}],
                "scenarios":scenarios})
            env=hermetic_environment(home)
            env[wire.key_env]="synthetic-campaign-key"
            self.cli(env,"prepare","--input",manifest,"--out",root)
            command=[str(self.binary),"campaign","run","--input",str(manifest),
                     "--out",str(root),"--authorize-candidate",self.candidate_sha,"--allow-paid"]
            result=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
            self.assertNotEqual(result.returncode,0,result.stdout)
            report=json.loads(result.stdout)
            gate,main=report["cases"]
            self.assertTrue(gate["qualified"],gate)
            self.assertFalse(main["qualified"],main)
            self.assertEqual(main["case_exception"],{"stage":"engine","code":"budget_exhausted","phase":"budget"},main)
            self.assertEqual(main["status"],"unknown",main)
            self.assertTrue(main["trace"]["complete"],main)
            self.assertIs(main["budget_has_unresolved_reservations"],False)
            self.assertEqual(main["budget_before"]["sends_spent"],2)
            self.assertEqual(main["budget_after"]["sends_spent"],3)
            self.assertEqual(main["budget_after"]["sends_reserved"],0)
            self.assertEqual(main["metrics"]["physical_exchanges"],1)
            self.assertGreaterEqual(main["persisted_progress"]["plan_version"],1)
            self.assertEqual(len(wire.records),3)
            self.assertEqual(wire.errors,[])
            replay=subprocess.run(command,cwd=REPO,env=env,capture_output=True,text=True,timeout=90)
            self.assertNotEqual(replay.returncode,0)
            replayed=json.loads(replay.stdout)
            self.assertEqual(replayed["cases"][1]["case_exception"],main["case_exception"])
            self.assertEqual(replayed["budget"],report["budget"])
            self.assertEqual(len(wire.records),3)

    def test_openai_compatible_campaign_and_replay(self):
        self.run_protocol("openai-compatible")

    def test_anthropic_campaign_and_replay(self):
        self.run_protocol("anthropic")

    def test_gemini_campaign_and_replay(self):
        self.run_protocol("gemini")

    def test_ollama_cloud_campaign_and_replay(self):
        self.run_protocol("ollama-cloud")

    def test_reported_zero_usage_is_known_and_preserved(self):
        self.run_protocol("openai-compatible", usage=(0, 0))


if __name__ == "__main__":
    if len(sys.argv) > 1 and not sys.argv[1].startswith("-"):
        os.environ["NIMFACTORY_CAMPAIGN_BINARY"] = sys.argv.pop(1)
    unittest.main(verbosity=2)
