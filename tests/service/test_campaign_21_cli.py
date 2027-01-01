"""Integrated offline witnesses for the exact campaign 21 policy combination.

Uses the existing real CLI and loopback transport. No paid inference, real
credentials, external catalogue discovery or mutation of historical packs.
"""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest

import test_campaign_cli as campaign
from test_compact_verifier_cli import compact_plan

ROOT = campaign.REPO
PARAMETERS = ROOT / "tests/fixtures/campaigns/omnitest-21/parameters.json"
module = importlib.util.spec_from_file_location("recipe21", ROOT / "scripts/qa/omnitest_campaign.py")
recipe = importlib.util.module_from_spec(module)
module.loader.exec_module(recipe)


def campaign_args():
    data = json.loads(PARAMETERS.read_text(encoding="utf-8"))
    return SimpleNamespace(
        **{key.replace("-", "_"): value for key, value in data["parameters"].items()},
        budget_usd=str(data["budget_usd"]), local_only="no", catalog="", base_url="",
        prepare=True, live=False, authorize_plan=None, key_file=None,
    )


class Campaign21CLI(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        campaign.CampaignCLI.setUpClass.__func__(cls)

    def cli(self, env, *arguments):
        return campaign.CampaignCLI.cli(self, env, *arguments)

    def test_exact_card_parameters_prepare_all_96_cases_without_inference(self):
        args = campaign_args()
        recipe.validate_args(args)
        with tempfile.TemporaryDirectory() as home, campaign.WireFixture("ollama-cloud") as wire:
            base = Path(home)
            env = campaign.hermetic_environment(base)
            # Synthetic catalogue for the exact two model IDs, no discovery.
            catalog = campaign.priced_catalog(args.provider, wire.base_url)
            prototype = catalog["models"][0]
            catalog["models"] = [dict(prototype, id=model) for model in (args.model, args.compare_model)]
            catalog_path = base / "catalog.json"
            campaign.write_json(catalog_path, catalog)
            kit = SimpleNamespace(read_json=lambda path: json.loads(path.read_text(encoding="utf-8")),
                                  budget_micros=lambda dollars: int(dollars)*1_000_000)
            spec = recipe.manifest(kit, ROOT/args.pack, self.candidate_sha, args, catalog_path,
                                   wire.base_url, recovery_pack=ROOT/args.recovery_pack,
                                   extra_pack=ROOT/args.extra_pack)
            jobs = recipe.campaign_jobs(spec)
            self.assertEqual(len(jobs),96)
            self.assertEqual(len(spec["scenarios"]),12)
            self.assertEqual([t["id"] for t in spec["targets"]],["a1","b1","b2","a2","b3","a3","a4","b4"])
            budget = spec["budget"]
            self.assertEqual(budget["ceiling_microusd"],"5000000")
            self.assertEqual(budget["max_sends"],720)
            self.assertEqual(sum(int(s["ceiling_microusd"]) for s in budget["series"]),5_000_000)
            self.assertEqual(sum(s["max_sends"] for s in budget["series"]),720)
            self.assertIs(budget["isolate_targets"],True)
            self.assertTrue(all(t["plan_format_repair"] for t in spec["targets"]))
            self.assertEqual(sum(j["phase"]=="prequal" for j in jobs),32)
            self.assertEqual(sum(j["phase"]=="main" for j in jobs),64)
            self.assertEqual(sum(j["track"]=="recovery" for j in jobs),24)
            self.assertEqual(sum(j.get("verifier_repair_authorized") is True for j in jobs),72)
            self.assertTrue(all(j.get("verifier_repair_authorized") is not True
                                for j in jobs if j["track"]=="recovery"))
            for key in ("pre_delivery_oracle_required","transactional_delivery_oracle_required","isolate_targets"):
                self.assertTrue(all(j.get(key) is True for j in jobs))
            for key in ("plan_format_repair","verifier_repair","isolate_targets",
                        "pre_delivery_oracle","transactional_delivery_oracle"):
                self.assertEqual(recipe.options(args)[key],"yes")
            manifest, root = base/"manifest.json", base/"native"
            campaign.write_json(manifest,spec)
            state = self.cli(env,"prepare","--input",manifest,"--out",root)
            self.assertIs(state["admitted"],True)
            self.assertEqual(state["inference_calls_this_command"],0)
            self.assertEqual(state["status"],"prepared")
            self.assertEqual(len(state["cases"]),96)
            self.assertEqual(wire.records,[])
            self.assertEqual(wire.errors,[])
            # Match recipe's target-major job identity and native schedule.
            oracle_hashes = {s["id"]:hashlib.sha256(Path(s["oracle"]["oracle_ref"]).read_bytes()).hexdigest()
                             for s in spec["scenarios"]}
            oracle_ids = {s["id"]:s["oracle"]["check_id"] for s in spec["scenarios"]}
            for job,row in zip(jobs,state["cases"]):
                self.assertEqual(row["pre_delivery_oracle_binding"],{
                    "oracle_sha256":oracle_hashes[job["scenario_id"]],
                    "check_id":oracle_ids[job["scenario_id"]]})
                for key in ("target_id","scenario_id","phase","track","series","coder_mode"):
                    self.assertEqual(row[key],job[key],(job["id"],key))
                for key in ("verifier_repair_authorized","pre_delivery_oracle_required",
                            "transactional_delivery_oracle_required"):
                    self.assertEqual(row.get(key,False),job.get(key,False),(job["id"],key))
                self.assertEqual(row["status"],"not_run")
                self.assertIs(row["qualified"],False)
            ordered = sorted(state["cases"],key=lambda row:row["schedule_position"])
            self.assertEqual([r["schedule_position"] for r in ordered],list(range(1,97)))
            self.assertTrue(all(r["phase"]=="prequal" for r in ordered[:32]))
            self.assertTrue(all(r["phase"]=="main" for r in ordered[32:]))
            for i,scenario_id in enumerate(spec["scenario_rounds"]):
                group=ordered[32+i*8:40+i*8]
                self.assertEqual([r["scenario_id"] for r in group],[scenario_id]*8)
                self.assertEqual([r["target_id"] for r in group],[t["id"] for t in spec["targets"]])
            # Distinct model groups, but repeat IDs never evade quarantine.
            groups={}
            for row in state["cases"]:
                groups.setdefault(row["target_id"][0],set()).add(row["transport_target_fingerprint"])
            self.assertEqual({key:len(value) for key,value in groups.items()},{"a":1,"b":1})
            self.assertFalse(groups["a"] & groups["b"])
            # Actual public projection of the native prepared state, not a
            # hand-built row. No receipt is invented for any not-run case.
            plan={"source_sha":self.candidate_sha,"binary_sha256":state["binary_sha256"],
                  "native_fingerprint":state["fingerprint"],"jobs":jobs}
            public=recipe.projection(state,plan)
            self.assertEqual(len(public["cases"]),96)
            for row in public["cases"]:
                self.assertEqual(row["status"],"not_run")
                self.assertIsNone(row["pre_delivery_oracle"])
                self.assertIsNone(row["transactional_delivery_oracle"])
                self.assertIsNone(row["transactional_delivery_phase"])
            self.assertNotIn(str(base),json.dumps(public))
            self.assertFalse((root/"budget.ledger").exists())
            self.assertFalse((root/"cases").exists())

    def test_imported_module_recovery_then_independent_transaction(self):
        brief=("Create helper.py exposing the function message() that returns bonjour, "
               "and hello.py importing message() and printing bonjour followed by a newline. "
               "Verify the exact output.")
        entry="from helper import message\nprint(message())\n"
        bad="def message():\n    return 'incorrect'\n"
        good="def message():\n    return 'bonjour'\n"
        for policy in ("json_patch","tooled"):
            for mode in ("qualified","destination_refused"):
                with self.subTest(policy=policy,mode=mode), tempfile.TemporaryDirectory() as home, campaign.WireFixture("ollama-cloud") as wire:
                    base=Path(home)
                    root,manifest=base/"native",base/"manifest.json"
                    env=campaign.hermetic_environment(base)
                    env[wire.key_env]="synthetic-campaign-key"
                    campaign.write_json(base/"catalog.json",campaign.priced_catalog("ollama-cloud",wire.base_url))
                    seed=base/"seed"
                    seed.mkdir()
                    owner=b"owner material, unchanged\n"
                    (seed/"notes.txt").write_bytes(owner)
                    # Use the same behavior as the historical hello oracle,
                    # plus a fixture-only refusal in the destination context.
                    oracle=base/"private_oracle.py"
                    oracle.write_text(
                        "import os, subprocess, sys\n"
                        "from pathlib import Path\n"
                        "root=Path(os.environ['NF_CANDIDATE_TREE'])\n"
                        "p=subprocess.run([sys.executable,'-I','-B','-c',"
                        "'import runpy,sys; sys.path.insert(0,sys.argv[1]); runpy.run_path(sys.argv[1]+\"/hello.py\",run_name=\"__main__\")',str(root)],"
                        "cwd=root,capture_output=True,timeout=5)\n"
                        "if p.returncode or p.stdout!=b'bonjour\\n' or p.stderr: sys.exit(1)\n"
                        + ("if root.name=='cwd': sys.exit(1)\n" if mode=="destination_refused" else "")
                        + "print('PASS private-combined-oracle')\n",encoding="utf-8")
                    plan=compact_plan(None)
                    plan["summary"]=brief
                    plan["check_catalog"].update(helper="file_exists:helper.py",
                                                 defines="python_defines:helper.py::message")
                    plan["objective_contract"]["checks"][:0]=["@check:helper","@check:defines"]
                    plan["objective_contract"]["expected_files"].insert(0,"helper.py")
                    plan["steps"].insert(0,{"id":"helper","title":"Write helper.py with message",
                        "assigned_role":"coder","target_files":["helper.py"],"depends_on":[],
                        "postconditions":["@check:helper","@check:defines"]})
                    plan["steps"][1]["depends_on"]=["helper"]
                    writes=[]
                    for target,content in (("helper.py",bad),("hello.py",entry)):
                        if policy=="json_patch":
                            proposal=json.loads(campaign.STEP)
                            proposal.update(target_file=target,patched_content=content)
                            writes.append(json.dumps(proposal))
                        else:
                            writes.extend([{"name":"workCreate","arguments":{"path":target,"content":content}},
                                           "File written. The host must check its behavior."])
                    wire.responses=[json.dumps(plan),*writes,json.dumps({"target_file":"helper.py",
                        "decision":"Correct implementation only","patched_content":good})]
                    sends=len(wire.responses)
                    scenario={"id":"gate","phase":"prequal","objective":brief,"seed_dir":"seed",
                        "coder_mode":policy,"max_steps":8,"max_agent_iterations":6,"verify_delivery":True,
                        "verifier_repair":True,"pre_delivery_oracle":True,"transactional_delivery_oracle":True,
                        "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"independent",
                                  "kind":"oracle","oracle_ref":str(oracle),"mandatory":True,"timeout_ms":10000,
                                  "expect":{"exit_code":0,"stdout_contains":["PASS private-combined-oracle"]}}}
                    campaign.write_json(manifest,{"schema":"nimfactory.campaign/0.1","id":"combined-21",
                        "candidate_sha":self.candidate_sha,"mode":"strict","catalog_path":"catalog.json",
                        "budget":{"ceiling_microusd":"1000000","max_sends":sends,"isolate_targets":True,
                                  "series":[{"scenario_id":"gate","ceiling_microusd":"1000000","max_sends":sends}]},
                        "targets":[{"id":"fixture","provider":"ollama-cloud","model":campaign.MODEL,
                                    "base_url":wire.base_url,"plan_format_repair":True,
                                    "generation":{"temperature":0,"max_retries":0}}],"scenarios":[scenario]})
                    prepared=self.cli(env,"prepare","--input",manifest,"--out",root)
                    self.assertIs(prepared["admitted"],True)
                    self.assertEqual(wire.records,[])
                    command=[str(self.binary),"campaign","run","--input",str(manifest),"--out",str(root),
                             "--authorize-candidate",self.candidate_sha,"--allow-paid"]
                    previous=None
                    expected=mode=="qualified"
                    for _ in range(2):
                        proc=subprocess.run(command,cwd=ROOT,env=env,capture_output=True,text=True,timeout=120)
                        self.assertEqual(proc.returncode==0,expected,proc.stdout+proc.stderr)
                        data=json.loads(proc.stdout)
                        row=data["cases"][0]
                        self.assertEqual(row["status"],"qualified" if expected else "failed",row)
                        self.assertIs(row["qualified"],expected)
                        self.assertIs(row["destination_delivered"],expected)
                        self.assertIs(row["owner_work_preserved"],True)
                        self.assertIs(row["trace"]["complete"],True)
                        actions=row["commands"][0]["interventions"]
                        self.assertIn("deterministic_verify_failed",[a["verdict"] for a in actions])
                        repairs=[a for a in actions if a["kind"]=="repair:deterministic"]
                        self.assertEqual(len(repairs),1)
                        self.assertEqual(repairs[0]["verdict"],"verifier_recovery_pass")
                        self.assertEqual(repairs[0]["provider_calls"],1)
                        self.assertEqual(repairs[0]["diagnostic"]["scope_kind"],"dependency_cone")
                        self.assertEqual(repairs[0]["diagnostic"]["target_count"],2)
                        self.assertEqual(row["persisted_progress"]["plan_version"],1)
                        self.assertEqual(row["persisted_progress"]["step_counts"]["done"],3)
                        source=Path(row["accepted_tree"])
                        self.assertEqual((source/"helper.py").read_text(),good)
                        self.assertEqual((source/"hello.py").read_text(),entry)
                        preflight=row["pre_delivery_oracle"]
                        transaction=row["transactional_delivery_oracle"]
                        self.assertEqual(preflight["status"],"passed")
                        self.assertEqual(preflight["tree_hash"],row["tree_hash"])
                        self.assertEqual(transaction["candidate_tree_hash"],row["tree_hash"])
                        self.assertEqual(preflight["oracle_sha256"],transaction["oracle_sha256"])
                        self.assertNotEqual(preflight["check_result"]["observation"],transaction["check_result"]["observation"])
                        dest=Path(row["case_root"])/"cwd"
                        self.assertEqual((dest/"notes.txt").read_bytes(),owner)
                        if expected:
                            self.assertEqual(transaction["status"],"passed")
                            self.assertEqual(row["transactional_delivery_phase"],"completed")
                            self.assertEqual(row["oracle"]["outcome"],"pass")
                            self.assertNotEqual(row["oracle"]["observation"],transaction["check_result"]["observation"])
                            self.assertEqual((dest/"helper.py").read_text(),good)
                            self.assertEqual((dest/"hello.py").read_text(),entry)
                        else:
                            self.assertEqual(transaction["status"],"refused")
                            self.assertEqual(row["transactional_delivery_phase"],"compensated")
                            self.assertEqual(row["reason"],"transactional_oracle_failed")
                            self.assertEqual(row["oracle_status"],"not_executed")
                            self.assertEqual(row["observed_git"],row["initial_git"])
                            self.assertFalse((dest/"helper.py").exists())
                            self.assertFalse((dest/"hello.py").exists())
                        self.assertEqual(len(wire.records),sends)
                        self.assertEqual(wire.errors,[])
                        self.assertNotIn("private-combined-oracle",json.dumps(wire.records))
                        scope=next(s for s in data["budget"]["scopes"] if s["scope"]=="default")
                        self.assertEqual(scope["sends_spent"],sends)
                        self.assertEqual(scope["sends_reserved"],0)
                        ledger=tuple((root/"budget.ledger"/name).read_bytes() for name in ("state.json","journal.ndjson"))
                        if previous is not None:
                            self.assertEqual((data["budget"],row,ledger),previous)
                        previous=(data["budget"],row,ledger)


if __name__=="__main__":
    if len(sys.argv)>1 and not sys.argv[1].startswith("-"):
        os.environ["NIMFACTORY_CAMPAIGN_BINARY"]=str(Path(sys.argv.pop(1)).resolve(strict=True))
    unittest.main(verbosity=2)
