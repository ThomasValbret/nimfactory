"""Adapter unit and negative witnesses; zero provider calls."""
import argparse
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import tempfile
import subprocess
import sys
import unittest
from unittest.mock import patch, Mock
from contextlib import redirect_stdout, contextmanager
from types import SimpleNamespace
import io

ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location("recipe", ROOT/"scripts/qa/omnitest_campaign.py")
recipe=importlib.util.module_from_spec(spec)
spec.loader.exec_module(recipe)

class Tests(unittest.TestCase):
    def test_isolated_patch_pair_and_deterministic_verdict(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=448,comparison_rounds=4, patch_pair="aggregate",
            scenario_rounds="aggregate,aggregate-patch,modify",
            series_budgets="gate:400000:64,aggregate:1000000:96,modify:1000000:88,gate-patch:400000:32,aggregate-patch:1000000:64")
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        def manifest():
            return recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid")
        spec=manifest()
        self.assertEqual(len(spec["budget"]["series"]),5)
        for i,j in [(0,3),(1,4)]:
            example=spec["scenarios"][i]
            self.assertEqual(spec["scenarios"][j],dict(example,id=example["id"]+"-patch",coder_mode="json_patch"))
        self.assertEqual(recipe.campaign_jobs(spec)[4]["coder_mode"],"json_patch")
        good=args.series_budgets
        for bad in (good+",gate:1:1",good.replace("400000","-1"),good.replace(":96",":999"),
                    good.replace("400000","4000000"),good.split(",",1)[1]):
            args.series_budgets=bad
            with self.assertRaises(ValueError):
                manifest()

    def test_target_isolation_option_is_sealed_and_stop_scope_is_public(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=100,base_url="",pack="p",catalog="",
            metadata_refresh="yes",inference_pool="",inference_wait_seconds=60,
            series_budgets="gate:400000:20,aggregate:1000000:40,modify:1000000:40")
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        def manifest():
            return recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid")
        old=manifest()
        self.assertNotIn("isolate_targets",recipe.options(args))
        args.isolate_targets="yes"
        enabled=manifest()
        self.assertIs(enabled["budget"].pop("isolate_targets"),True)
        self.assertEqual(enabled,old)
        self.assertEqual(recipe.options(args)["isolate_targets"],"yes")
        enabled=manifest()
        jobs=recipe.campaign_jobs(enabled)
        rows=[{k:j[k] for k in ("target_id","scenario_id","phase","series","coder_mode")} for j in jobs]
        rows[0].update(status="unknown",series_stopped="series_interrupted",series_stop_scope="effective_target")
        rows[1].update(status="blocked",series_stop_scope="private-path")
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,"jobs":jobs}
        report={"cases":rows,"isolate_targets":True}
        evidence=recipe.projection(report,plan)
        self.assertEqual(evidence["cases"][0]["series_stop_scope"],"effective_target")
        self.assertNotIn("private-path",json.dumps(evidence))
        report["isolate_targets"]=False
        with self.assertRaises(ValueError):
            recipe.projection(report,plan)
        args.series_budgets=""
        with self.assertRaises(ValueError):
            manifest()

    def test_adaptive_pair_has_distinct_gate_and_same_mission(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=448,comparison_rounds=4, patch_pair="aggregate",
            adaptive_pair="aggregate", scenario_rounds="aggregate,aggregate-patch,aggregate-adaptive,modify",
            series_budgets="gate:400000:64,aggregate:800000:80,modify:1000000:88,gate-patch:400000:32,aggregate-patch:800000:64,gate-adaptive:400000:32,aggregate-adaptive:800000:64")
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        spec=recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid")
        cases={s["id"]:s for s in spec["scenarios"]}
        for name in ("gate","aggregate"):
            self.assertEqual(cases[name+"-adaptive"],dict(cases[name],id=name+"-adaptive",coder_mode="adaptive"))
            self.assertEqual(cases[name+"-patch"],dict(cases[name],id=name+"-patch",coder_mode="json_patch"))
        self.assertEqual(len(recipe.campaign_jobs(spec)),56)
        args.series_budgets=""
        with self.assertRaises(ValueError):
            recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid")

    def test_verifier_repair_is_sealed_without_reclassifying_supplied_failures(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=720,comparison_rounds=4,
            recovery_pack="recovery",extra_pack="extra",patch_pair="merge-intervals",
            adaptive_pair="merge-intervals",
            scenario_rounds="aggregate,merge-intervals,merge-intervals-patch,merge-intervals-adaptive,recovery-median,recovery-aggregation,modify,dependency-schedule",
            series_budgets="gate:300000:56,aggregate:700000:96,modify:750000:96,merge-intervals:450000:64,dependency-schedule:700000:128,recovery-double:100000:8,recovery-median:150000:16,recovery-aggregation:450000:40,gate-patch:250000:32,merge-intervals-patch:450000:64,gate-adaptive:250000:56,merge-intervals-adaptive:450000:64",
            base_url="",pack="p",catalog="",metadata_refresh="yes",inference_pool="",inference_wait_seconds=60,
            isolate_targets="yes")
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        def manifest():
            return recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid",
                recovery_pack=pack.parent/"omnitest-recovery",extra_pack=pack.parent/"omnitest-generalization-17")
        old=manifest()
        self.assertNotIn("verifier_repair",recipe.options(args))
        args.verifier_repair="yes"
        active=manifest()
        self.assertEqual(recipe.options(args)["verifier_repair"],"yes")
        jobs=recipe.campaign_jobs(active)
        self.assertEqual(len(jobs),96)
        self.assertEqual(sum(j.get("verifier_repair_authorized") is True for j in jobs),72)
        self.assertEqual(sum(j["phase"]=="prequal" and j.get("verifier_repair_authorized") is True for j in jobs),24)
        self.assertTrue(all(j.get("verifier_repair_authorized") is not True for j in jobs if j["track"]=="recovery"))
        for case in active["scenarios"]:
            case.pop("verifier_repair",None)
        self.assertEqual(active,old)
        rows=[{k:j[k] for k in ("target_id","scenario_id","phase","series","coder_mode","track","verifier_repair_authorized") if k in j} for j in jobs]
        rows[0]["commands"]=[{"kind":"run","verdict":"delivered_local","interventions":[
            {"kind":"repair:deterministic","ok":True,"verdict":"verifier_recovery_pass","provider_calls":1,
             "diagnostic":{"attempts":1,"limit":1,"unknown":False,"secret":"private-prompt"}}]}]
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,"jobs":jobs}
        report={"cases":rows,"isolate_targets":True}
        evidence=recipe.projection(report,plan)
        action=evidence["cases"][0]["commands"][0]["interventions"][0]
        self.assertEqual(action["kind"],"repair:deterministic")
        self.assertEqual(action["verdict"],"verifier_recovery_pass")
        self.assertEqual(action["repair_receipt"],{"provider_calls":1,"attempts":1,"limit":1,"unknown":False})
        self.assertNotIn("private-prompt",json.dumps(evidence))
        self.assertIs(evidence["cases"][0]["verifier_repair_authorized"],True)
        rows[0].pop("verifier_repair_authorized")
        with self.assertRaises(ValueError):
            recipe.projection(report,plan)

    def test_verifier_repair_admission_and_cone_receipts_are_closed(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,
              "jobs":[{"verifier_repair_authorized":True}]}
        admission={"schema":"nimfactory.verifier-repair-admission/0.1",
                   "status":"refused_before_claim","reason":"scope_entry_unowned",
                   "claimed":False,"provider_calls":0,"private":"secret-file"}
        row={"verifier_repair_authorized":True,"commands":[
            {"kind":"run","verdict":"verifier_recovery_refused","verifier_repair_admission":admission}]}
        def command():
            return recipe.projection({"cases":[row]},plan)["cases"][0]["commands"][0]
        self.assertEqual(command()["verifier_repair_admission"],
                         {"status":"refused_before_claim","reason":"scope_entry_unowned","claimed":False,"provider_calls":0})
        admission["reason"]="secret-path"
        self.assertEqual(command()["verifier_repair_admission"]["reason"],"other")
        self.assertNotIn("secret",json.dumps(command()))
        admission["claimed"]=True
        self.assertNotIn("verifier_repair_admission",command())
        row["commands"][0]["interventions"]=[{"kind":"repair:deterministic","ok":True,
            "verdict":"verifier_recovery_pass","provider_calls":1,
            "diagnostic":{"attempts":1,"limit":1,"unknown":False,
                          "scope_kind":"dependency_cone","target_count":2,"path":"secret-path"}}]
        proof=command()["interventions"][0]["repair_receipt"]
        self.assertEqual(proof["scope_kind"],"dependency_cone")
        self.assertEqual(proof["target_count"],2)
        self.assertNotIn("secret",json.dumps(command()))

    def test_brief_transport_repair_projection_uses_closed_codes(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        diag={"brief_transport_stage":"inventory","brief_transport_status":"validated",
              "brief_provider_code":"structured_output_invalid","private":"secret-rejected-body"}
        row={"commands":[{"kind":"run","interventions":[{"kind":"ask","diagnostic":diag}]}]}
        def proof():
            return recipe.projection({"cases":[row]},plan)["cases"][0]["commands"][0]["interventions"][0]["diagnostic"]
        self.assertEqual(proof(),{"brief_transport_stage":"inventory",
            "brief_transport_status":"validated","brief_provider_code":"structured_output_invalid"})
        diag["brief_transport_stage"]="private-stage"
        diag["brief_transport_status"]="private-status"
        diag["brief_provider_code"]="private-code"
        self.assertEqual(proof(),{"brief_transport_stage":"other",
            "brief_transport_status":"other","brief_provider_code":"other"})
        self.assertNotIn("private",json.dumps(proof()))

    def test_pre_delivery_oracle_is_sealed_and_public_receipt_is_closed(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=100,base_url="",pack="p",catalog="",
            metadata_refresh="yes",inference_pool="",inference_wait_seconds=60)
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        def manifest():
            return recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid")
        old=manifest()
        self.assertNotIn("pre_delivery_oracle",recipe.options(args))
        args.pre_delivery_oracle="yes"
        active=manifest()
        self.assertEqual(recipe.options(args)["pre_delivery_oracle"],"yes")
        jobs=recipe.campaign_jobs(active)
        self.assertTrue(all(j.get("pre_delivery_oracle_required") is True for j in jobs))
        for scenario in active["scenarios"]: scenario.pop("pre_delivery_oracle")
        self.assertEqual(active,old)
        rows=[{k:j[k] for k in ("target_id","scenario_id","phase","pre_delivery_oracle_required")} for j in jobs]
        rows[0].update(status="failed",reason="pre_delivery_oracle_failed",
            pre_delivery_oracle={"schema":"nimfactory.delivery-preflight/0.1","ok":False,
                "status":"refused","reason":"oracle_refused","tree_hash":"private-hash",
                "check_result":{"status":"executed","outcome":"fail","observation":"private-observation"}})
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,"jobs":jobs}
        evidence=recipe.projection({"cases":rows},plan)["cases"][0]
        self.assertEqual(evidence["failure_reason"],"pre_delivery_oracle_failed")
        self.assertEqual(evidence["pre_delivery_oracle"],{"status":"refused","reason":"oracle_refused",
            "ok":False,"check_status":"executed","check_outcome":"fail"})
        self.assertNotIn("private-",json.dumps(evidence))
        rows[0].pop("pre_delivery_oracle_required")
        with self.assertRaises(ValueError):
            recipe.projection({"cases":rows},plan)

    def test_transactional_delivery_policy_is_sealed_and_receipt_closed(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=100,base_url="",pack="p",catalog="",
            metadata_refresh="yes",inference_pool="",inference_wait_seconds=60,
            pre_delivery_oracle="yes")
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        def manifest():
            return recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid")
        old=manifest()
        self.assertNotIn("transactional_delivery_oracle",recipe.options(args))
        args.transactional_delivery_oracle="yes"
        active=manifest()
        self.assertEqual(recipe.options(args)["transactional_delivery_oracle"],"yes")
        jobs=recipe.campaign_jobs(active)
        self.assertTrue(all(j.get("transactional_delivery_oracle_required") is True for j in jobs))
        for scenario in active["scenarios"]: scenario.pop("transactional_delivery_oracle")
        self.assertEqual(active,old)
        rows=[{k:j[k] for k in ("target_id","scenario_id","phase","pre_delivery_oracle_required",
                               "transactional_delivery_oracle_required")} for j in jobs]
        rows[0].update(status="failed",reason="transactional_oracle_failed",
            transactional_delivery_phase="compensated",transactional_delivery_uncertain=False,
            transactional_delivery_oracle={"schema":"nimfactory.delivery-commit-oracle/0.1","ok":False,
                "status":"refused","reason":"oracle_refused","root":"private-path",
                "check_result":{"status":"executed","outcome":"fail","observation":"private-observation"}})
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,"jobs":jobs}
        def projected():
            return recipe.projection({"cases":rows},plan)["cases"][0]
        self.assertEqual(projected()["failure_reason"],"transactional_oracle_failed")
        self.assertEqual(projected()["transactional_delivery_phase"],"compensated")
        self.assertEqual(projected()["transactional_delivery_oracle"],{"status":"refused","reason":"oracle_refused",
            "ok":False,"check_status":"executed","check_outcome":"fail"})
        self.assertNotIn("private-",json.dumps(projected()))
        rows[0]["transactional_delivery_phase"]="private-state"
        self.assertEqual(projected()["transactional_delivery_phase"],"other")
        rows[0].pop("transactional_delivery_oracle_required")
        with self.assertRaises(ValueError): projected()
        args.pre_delivery_oracle="no"
        with self.assertRaises(ValueError): manifest()

    def test_public_deterministic_failure_has_a_closed_name(self):
        row={"engine_verdict":"deterministic_verify_failed",
             "commands":[{"interventions":[{"verdict":"deterministic_verify_failed"},
                                            {"verdict":"private-token"}]}]}
        plan={"source_sha":"a","native_fingerprint":"n","binary_sha256":"b"}
        evidence=recipe.projection({"cases":[row]},plan)["cases"][0]
        self.assertEqual(evidence["engine_verdict"],row["engine_verdict"])
        self.assertEqual([x["verdict"] for x in evidence["commands"][0]["interventions"]],
                         ["deterministic_verify_failed","other"])

    def test_explicit_scenario_rounds_require_exact_main_set(self):
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=448,comparison_rounds=4,
            recovery_pack="recovery",extra_pack="extra",base_url="",pack="p",catalog="",
            metadata_refresh="yes",inference_pool="",inference_wait_seconds=60)
        kit=SimpleNamespace(read_json=lambda path:json.loads(path.read_text()),
                            budget_micros=lambda b:int(b)*1_000_000)
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        def make():
            return recipe.manifest(kit,pack,"a"*40,args,"catalog.json","https://example.invalid",
                recovery_pack=pack.parent/"omnitest-recovery",extra_pack=pack.parent/"omnitest-generalization")
        before=make()
        self.assertNotIn("scenario_rounds",recipe.options(args))
        order="aggregate,merge-intervals,recovery-median,recovery-aggregation,modify"
        args.scenario_rounds=order
        spec=make()
        self.assertEqual(recipe.options(args)["scenario_rounds"],order.split(","))
        self.assertEqual(spec.pop("scenario_rounds"),order.split(","))
        self.assertEqual(spec,before)
        for bad in (order+",modify",order.replace("modify","gate"),"modify",",",
                    order.replace("modify","aggregate"),order.replace("modify","unknown")):
            args.scenario_rounds=bad
            with self.assertRaises(ValueError):
                make()

    def test_transport_proof_is_closed_and_bound_to_unknown_ordinal(self):
        observed={"ordinal":2,"class":"http_error","http_status":503,"request_bytes":111,
            "response_bytes":32,"message_count":4,"tool_count":3,"private":"hide-me"}
        row={"trace":{"complete":False,"transport":observed},
             "invocations":[{"outcome":"completed"},{"outcome":"unknown","code":"provider_error"}]}
        def proof():
            return recipe.projection({"cases":[row]},{"source_sha":"a"*40,"binary_sha256":"b"*64,
                "native_fingerprint":"c"*64,"jobs":[{"id":1}]})["cases"][0]
        self.assertEqual(proof()["transport"],{k:v for k,v in observed.items() if k!="private"})
        for key,value in (("class","hide-me"),("http_status",200),("http_status",True),
                          ("ordinal",1),("request_bytes","hide-me"),("tool_count",-1)):
            valid=observed[key]
            observed[key]=value
            self.assertIsNone(proof()["transport"])
            observed[key]=valid
        row["invocations"]=[]
        self.assertIsNone(proof()["transport"])

    def test_two_tracks_keep_separate_gates_in_one_sealed_ledger(self):
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=384,comparison_rounds=4, recovery_pack="recovery")
        kit=SimpleNamespace(read_json=lambda path:json.loads(path.read_text()),
                            budget_micros=lambda b:int(b)*1_000_000)
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        spec=recipe.manifest(kit,pack,"a"*40,args,"catalog.json","https://example.invalid",
                             recovery_pack=pack.parent/"omnitest-recovery")
        jobs=recipe.campaign_jobs(spec)
        self.assertEqual(len(jobs),48)
        self.assertEqual([t['id'] for t in spec['targets']],['a1','b1','b2','a2','b3','a3','a4','b4'])
        self.assertEqual(spec['budget'],{'ceiling_microusd':'5000000','max_sends':384})
        self.assertEqual([j['track'] for j in jobs[:6]],['end_to_end']*3+['recovery']*3)
        rows=[{k:j[k] for k in ('target_id','scenario_id','phase','track')} for j in jobs]
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,"jobs":jobs}
        proof=recipe.projection({"cases":rows},plan)
        self.assertEqual([row["track"] for row in proof["cases"]],[j["track"] for j in jobs])
        self.assertNotIn("initial_content",json.dumps(proof))
        rows[3]["track"]="end_to_end"
        with self.assertRaises(ValueError):
            recipe.projection({"cases":rows},plan)

    def test_extra_pack_adds_novel_main_without_changing_historical_gates(self):
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=448,comparison_rounds=4,
            recovery_pack="recovery",extra_pack="extra")
        kit=SimpleNamespace(read_json=lambda path:json.loads(path.read_text()),
                            budget_micros=lambda b:int(b)*1_000_000)
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        recovery=pack.parent/"omnitest-recovery"
        extra=pack.parent/"omnitest-generalization"
        spec=recipe.manifest(kit,pack,"a"*40,args,"catalog.json","https://example.invalid",
                             recovery_pack=recovery,extra_pack=extra)
        jobs=recipe.campaign_jobs(spec)
        self.assertEqual(len(jobs),56)
        self.assertEqual(sum(j["phase"]=="prequal" for j in jobs),16)
        self.assertEqual(sum(j["scenario_id"]=="merge-intervals" for j in jobs),8)
        self.assertEqual([j["track"] for j in jobs[:7]],["end_to_end"]*4+["recovery"]*3)
        self.assertEqual(spec["budget"],{"ceiling_microusd":"5000000","max_sends":448})
        self.assertEqual([s["id"] for s in spec["scenarios"]][:3],["gate","aggregate","modify"])
        with self.assertRaises(ValueError):
            recipe.manifest(kit,pack,"a"*40,args,"catalog.json","https://example.invalid",
                            recovery_pack=recovery)
        with self.assertRaises(ValueError):
            recipe.manifest(kit,pack,"a"*40,args,"catalog.json","https://example.invalid",
                            recovery_pack=recovery,extra_pack=pack)
        with tempfile.TemporaryDirectory() as d:
            other=Path(d)
            (other/"oracle.py").write_text("")
            item=dict(spec["scenarios"][3],id="aggregate")
            item["oracle"]=dict(item["oracle"],oracle_ref="oracle.py")
            (other/"scenarios.json").write_text(json.dumps({"scenarios":[item]}))
            with self.assertRaisesRegex(ValueError,"duplicate scenario"):
                recipe.manifest(kit,pack,"a"*40,args,"catalog.json","https://example.invalid",
                                recovery_pack=recovery,extra_pack=other)

    def test_campaign_17_preserves_history_and_adds_distinct_series(self):
        pack=ROOT/"tests/fixtures/campaigns/omnitest"
        old=pack.parent/"omnitest-generalization"
        extra=pack.parent/"omnitest-generalization-17"
        self.assertEqual((old/"intervals_oracle.py").read_bytes(),
                         (extra/"intervals_oracle.py").read_bytes())
        self.assertEqual(json.loads((old/"scenarios.json").read_text())["scenarios"][0],
                         json.loads((extra/"scenarios.json").read_text())["scenarios"][0])
        args=SimpleNamespace(provider="ollama-cloud",model="model-a",compare_model="model-b",
            local_only="no",plan_format_repair="yes",max_output_tokens=8192,context_window=32768,
            timeout_ms=120000,budget_usd="5",max_sends=664,comparison_rounds=4,
            recovery_pack="recovery",extra_pack="extra",patch_pair="merge-intervals",
            adaptive_pair="merge-intervals",
            scenario_rounds="aggregate,merge-intervals,merge-intervals-patch,merge-intervals-adaptive,recovery-median,recovery-aggregation,modify,dependency-schedule",
            series_budgets="gate:300000:56,aggregate:700000:96,modify:750000:96,merge-intervals:450000:64,dependency-schedule:700000:96,recovery-double:100000:8,recovery-median:150000:16,recovery-aggregation:450000:40,gate-patch:250000:32,merge-intervals-patch:450000:64,gate-adaptive:250000:32,merge-intervals-adaptive:450000:64")
        kit=SimpleNamespace(read_json=lambda p:json.loads(p.read_text()),budget_micros=lambda b:int(b)*1_000_000)
        spec=recipe.manifest(kit,pack,"a"*40,args,"c","https://example.invalid",
                             recovery_pack=pack.parent/"omnitest-recovery",extra_pack=extra)
        jobs=recipe.campaign_jobs(spec)
        self.assertEqual(len(jobs),96)
        self.assertEqual(sum(j["phase"]=="prequal" for j in jobs),32)
        self.assertEqual(sum(j["coder_mode"]=="adaptive" for j in jobs),16)
        self.assertEqual(sum(int(s["ceiling_microusd"]) for s in spec["budget"]["series"]),5000000)
        self.assertEqual(sum(s["max_sends"] for s in spec["budget"]["series"]),664)
        self.assertEqual(sum(j["scenario_id"]=="dependency-schedule" for j in jobs),8)

    def test_schedule_oracle_rejects_wrong_order_cycles_and_mutation(self):
        oracle=ROOT/"tests/fixtures/campaigns/omnitest-generalization-17/schedule_oracle.py"
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            validator="""def validate_graph(graph):
    if not isinstance(graph, dict): raise ValueError()
    for task, deps in graph.items():
        if not isinstance(task,str) or not task or not isinstance(deps,list): raise ValueError()
        if any(not isinstance(x,str) or not x or x not in graph or x == task for x in deps): raise ValueError()
        if len(set(deps)) != len(deps): raise ValueError()
"""
            scheduler="""from graph_input import validate_graph
def schedule(graph):
    validate_graph(graph)
    result=[]
    pending=set(graph)
    while pending:
        available=sorted(x for x in pending if not pending.intersection(graph[x]))
        if not available: raise ValueError()
        task=available[0]
        pending.remove(task)
        result.append(task)
    return result
"""
            cli="""import json,sys
from scheduler import schedule
if __name__ == '__main__':
    try: print(json.dumps(schedule(json.load(sys.stdin))))
    except ValueError: sys.exit(2)
"""
            tests="""import unittest
from scheduler import schedule
class Regression(unittest.TestCase):
    def test_empty(self): self.assertEqual(schedule({}),[])
    def test_one(self): self.assertEqual(schedule({'a':[]}),['a'])
    def test_order(self): self.assertEqual(schedule({'z':[],'a':[]}),['a','z'])
    def test_cycle(self):
        with self.assertRaises(ValueError): schedule({'a':['b'],'b':['a']})
"""
            for name,code in (("graph_input.py",validator),("scheduler.py",scheduler),
                              ("main.py",cli),("test_scheduler.py",tests)):
                (root/name).write_text(code,encoding="utf-8")
            env={"PATH":os.environ.get("PATH",""),"NF_CANDIDATE_TREE":str(root),
                 "HOME":str(root),"LANG":"C.UTF-8"}
            def check():
                return subprocess.run([sys.executable,"-B",str(oracle)],cwd=root,
                                      env=env,capture_output=True,text=True,timeout=60)
            good=check()
            self.assertEqual(good.returncode,0,good.stderr)
            for original,replacement in (("task=available[0]","task=available[-1]"),
                                         ("if not available: raise ValueError()","if not available: return result"),
                                         ("    return result","    graph.clear()\n    return result")):
                (root/"scheduler.py").write_text(scheduler.replace(original,replacement),encoding="utf-8")
                self.assertNotEqual(check().returncode,0)
            (root/"scheduler.py").write_text(scheduler,encoding="utf-8")
            (root/"graph_input.py").write_text(validator.replace("if len(set(deps)) != len(deps): raise ValueError()","pass"),encoding="utf-8")
            self.assertNotEqual(check().returncode,0)

    def test_novel_oracle_rejects_semantic_mutants_and_stub_tests(self):
        from replay_omnitest_11 import interval_responses
        oracle=ROOT/"tests/fixtures/campaigns/omnitest-generalization/intervals_oracle.py"
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            for item in interval_responses():
                if isinstance(item,dict) and item.get("name")=="workCreate":
                    args=item["arguments"]
                    (root/args["path"]).write_text(args["content"],encoding="utf-8")
            env={"PATH":os.environ.get("PATH",""),"NF_CANDIDATE_TREE":str(root),
                 "HOME":str(root),"LANG":"C.UTF-8"}
            def check():
                return subprocess.run([sys.executable,"-B",str(oracle)],cwd=root,
                                      env=env,capture_output=True,text=True,timeout=60)
            good=check()
            self.assertEqual(good.returncode,0,good.stderr)
            self.assertIn("PASS intervals oracle",good.stdout)
            target=root/"intervals.py"
            original=target.read_text()
            for before,after in [("lo <= merged[-1][1]","lo <= merged[-1][1] + 1"),
                                 ("type(x) is not int","not isinstance(x, int)"),
                                 ("    merged = []","    intervals.sort()\n    merged = []")]:
                with self.subTest(mutant=after):
                    self.assertIn(before,original)
                    target.write_text(original.replace(before,after))
                    self.assertNotEqual(check().returncode,0)
            target.write_text(original)
            (root/"test_intervals.py").write_text("def test_stub(): pass\n")
            self.assertNotEqual(check().returncode,0)

    def test_provider_and_candidate_diagnostics_are_closed(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        rows=[{"engine_verdict":"model_failed","metrics":{"plan_format_repairs":1,"brief_gap_repairs":1},
               "commands":[{"interventions":[
                   {"verdict":"model_failed","diagnostic":{"stage":"provider","code":"model_failed",
                       "provider_code":"structured_output_invalid","private":"secret"}},
                   {"verdict":"verify_failed","diagnostic":{"stage":"verification",
                       "local_repair_skip":"unconfirmed_candidate",
                       "candidate_confirmation_failures":["agent_not_completed","private-secret"]}},
                   {"verdict":"plan_failed","diagnostic":{"brief_gap_repair_attempted":True,
                       "provider_code":"private-secret"}}]}]}]
        case=recipe.projection({"cases":rows},plan)["cases"][0]
        self.assertEqual(case["engine_verdict"],"model_failed")
        self.assertEqual(case["metrics"]["brief_gap_repairs"],1)
        diags=[i["diagnostic"] for i in case["commands"][0]["interventions"]]
        self.assertEqual(diags[0]["provider_code"],"structured_output_invalid")
        self.assertEqual(diags[1]["candidate_confirmation_failures"],["agent_not_completed","other"])
        self.assertEqual(diags[2]["provider_code"],"other")
        self.assertIs(diags[2]["brief_gap_repair_attempted"],True)
        self.assertNotIn("secret",json.dumps(case))

    def test_paired_comparison_shares_one_budget_and_seals_every_job(self):
        args=SimpleNamespace(provider="ollama-cloud", model="model-a", compare_model="model-b",
            local_only="no", plan_format_repair="yes", max_output_tokens=8192,
            context_window=32768, timeout_ms=120000, budget_usd="5", max_sends=192,
            inference_wait_seconds=60, catalog="", metadata_refresh="yes", prepare=True,
            live=False, authorize_plan=None, key_file=None, base_url="", inference_pool="",
            pack="tests/fixtures/campaigns/omnitest")
        kit=SimpleNamespace(read_json=lambda path:json.loads(path.read_text()),
                            budget_micros=lambda b:int(b)*1_000_000)
        recipe.validate_args(args)
        spec=recipe.manifest(kit, ROOT/args.pack, "a"*40, args, "catalog.json", "https://example.invalid")
        self.assertEqual(recipe.options(args)["compare_model"],"model-b")
        self.assertEqual([t["model"] for t in spec["targets"]],["model-a","model-b","model-b","model-a"])
        self.assertEqual(len(set(t["id"] for t in spec["targets"])),4)
        self.assertEqual(spec["budget"],{"ceiling_microusd":"5000000","max_sends":192})
        jobs=recipe.campaign_jobs(spec)
        self.assertEqual(len(jobs),12)
        self.assertEqual([j["phase"] for j in jobs],["prequal","main","main"]*4)
        self.assertEqual([j["arm"] for j in jobs],["A"]*3+["B"]*6+["A"]*3)
        self.assertEqual([j["repeat"] for j in jobs],[1]*6+[2]*6)
        rows=[{"target_id":t["id"],"scenario_id":s["id"],"phase":s["phase"]}
              for t in spec["targets"] for s in spec["scenarios"]]
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64,"jobs":jobs}
        proof=recipe.projection({"cases":rows},plan)
        self.assertEqual([(r["arm"],r["repeat"]) for r in proof["cases"]],
                         [(j["arm"],j["repeat"]) for j in jobs])
        self.assertNotIn("model-b",json.dumps(proof))
        rows[0],rows[-1]=rows[-1],rows[0]
        with self.assertRaises(ValueError):
            recipe.projection({"cases":rows},plan)
        for bad in ["model-a","m\nodel","x"*513]:
            args.compare_model=bad
            with self.assertRaises(ValueError):
                recipe.validate_args(args)
        args.compare_model=""
        self.assertNotIn("compare_model",recipe.options(args))
        legacy=recipe.manifest(kit,ROOT/args.pack,"a"*40,args,"catalog.json","https://example.invalid")
        self.assertEqual(len(legacy["targets"]),1)
        self.assertEqual(recipe.campaign_jobs(legacy),[{"id":i+1,"phase":s["phase"]}
                                                      for i,s in enumerate(legacy["scenarios"])])

    def test_repair_diagnostics_are_scoped_and_closed(self):
        valid={"stage":"plan_validation","code":"invalid_step_id","initial_plan_detail":"check_catalog",
               "revision_format":"strategy_delta",
               "initial_plan_rejection":"revision_wire_or_json","plan_format_repair_attempted":True}
        items=[dict(valid,payload="private"),{"stage":"verification","code":"behavior_mismatch",
               "local_repair":"verified","stdout":"private"},
               {"stage":"private","code":["private"],"initial_plan_rejection":"private",
                "local_repair":"private","plan_format_repair_attempted":"private",
                "check_family":"private","feedback_attached":"private","failed_checks":"private",
                "local_repair_skip":"private","progress_reason":"private","objective_detail":"private",
                "revision_format":"private"},
               {"stage":"verification","code":"structural_mismatch","check_family":"python_defines",
                "failed_checks":1,"local_repair_skip":"not_localized_behavior"}]
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        cmd={"kind":"run","interventions":[{"diagnostic":item} for item in items]}
        cases=recipe.projection({"cases":[{"commands":[cmd]}]},plan)["cases"]
        diags=[i["diagnostic"] for i in cases[0]["commands"][0]["interventions"]]
        self.assertEqual(diags[0],valid)
        self.assertEqual(diags[1],{"stage":"verification","code":"behavior_mismatch","local_repair":"verified"})
        self.assertEqual(diags[2],{"stage":"other","code":"other","initial_plan_rejection":"other",
                         "local_repair":"other","plan_format_repair_attempted":None,
                         "check_family":"other","feedback_attached":None,"failed_checks":None,
                         "local_repair_skip":"other","progress_reason":"other","objective_detail":"other",
                         "revision_format":"other"})
        self.assertEqual(diags[3],items[3])
        self.assertNotIn("private",json.dumps(cases))

    def test_bootstrap_refuses_tamper_before_execution(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            raw=b"VERSION = 1\nCREDENTIAL_FORMAT_VERSION = 2\n"
            (root/recipe.KIT).write_bytes(raw)
            plan={"recipe_kit_sha256":hashlib.sha256(raw).hexdigest()}
            (root/"plan.json").write_text(json.dumps(plan))
            sha=hashlib.sha256(json.dumps(plan,sort_keys=True,separators=(",",":")).encode()).hexdigest()
            self.assertEqual(recipe.bootstrap(root,sha).VERSION,1)
            (root/recipe.KIT).write_bytes(b"raise AssertionError('must never execute')")
            with self.assertRaises(ValueError):
                recipe.bootstrap(root,sha)

    def test_legacy_kit_refused_before_preparation(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            (root/recipe.KIT).write_bytes(b"VERSION = 1\n")
            with self.assertRaises(recipe.PreflightRefusal) as caught:
                recipe.bootstrap(root)
            self.assertEqual(caught.exception.checkpoint,"recipe_kit_credentials_version")

    def test_environment_no_credentials_or_role_override(self):
        with patch.dict(os.environ, {"OLLAMA_API_KEY":"fake","NIMFACTORY_ROLE_CODER_MODEL":"bad",
                                     "GITHUB_TOKEN":"fake","NF_CHECK_NETWORK":"open"}):
            self.assertNotIn("OLLAMA_API_KEY",recipe.child_environment())
            self.assertNotIn("GITHUB_TOKEN",recipe.child_environment())
            self.assertNotIn("NIMFACTORY_ROLE_CODER_MODEL",recipe.child_environment())
            self.assertEqual(recipe.child_environment()["NIMFACTORY_ALLOW_NETWORK"],"0")

    def test_prepare_reports_the_failed_stage_without_exposing_private_details(self):
        sha="a"*40
        # A partial catalogue is still usable when the exact selected model
        # was admitted by the native controller. Diagnostics never grant it.
        for failure,code,checkpoint in [
                ("vendor","source","vendor_checkout"),
                ("compile","preparation","nim_compile"),
                ("timeout","preparation","nim_compile_timeout"),
                ("identity","source","binary_identity"),
                ("transport","availability_unverified","models_transport"),
                ("http","availability_http_error","models_http"),
                ("html","availability_metadata_invalid","pricing_format"),
                ("price_http","availability_http_error","pricing_http"),
                ("price_transport","availability_unverified","pricing_transport"),
                ("missing","availability_model_not_found","model_not_observed"),
                ("price","accounting","target_price"),
                ("wrong_binary","evidence","native_identity"),
                ("admission","preparation","native_admission"),
                ("seal","plan","seal_plan"),
                ("success",None,None)]:
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as d:
                root=Path(d)
                kit=Mock()
                kit.git_source.return_value=sha
                kit.sha_file.return_value="b"*64
                kit.budget_micros.return_value=5_000_000
                if failure=="seal": kit.inventory.side_effect=ValueError("private-text")
                def process(cmd,**kwargs):
                    if cmd[0]=="bash" and failure=="vendor": raise OSError("private-text")
                    if cmd[0]=="nim":
                        if failure=="compile": raise OSError("private-text")
                        if failure=="timeout": raise recipe.subprocess.TimeoutExpired("private-text",450)
                        (root/"frozen/nimfactory").touch()
                def native(kit,output,label,cmd,env):
                    if label=="version":
                        return 0,{"candidate_sha":sha,"build_clean":failure!="identity","inference_calls":0}
                    if label=="metadata":
                        if failure in ("transport","http"):
                            status="transport_error" if failure=="transport" else "http_error"
                            return 2,{"discovery":[{"models_status":status}],"inference_calls":0}
                        (root/"frozen/catalog.json").touch()
                        source={"html":"format_changed","price_http":"http_503",
                                "price_transport":"transport_error"}.get(failure,"parsed")
                        return 0,{"discovery":[{"models_status":"complete","pricing_status":"partial",
                                  "source_document_status":source}],"inference_calls":0}
                    self.assertEqual(label,"prepare")
                    reason={"missing":"price_unknown:model_not_observed",
                            "price":"price_unknown:required_rate_missing",
                            "html":"price_unknown:official_price_page_not_observed"}.get(failure,"private-text")
                    if failure in ("price_http","price_transport"):
                        reason="price_unknown:official_price_page_not_observed"
                    admitted=failure in ("success","seal","wrong_binary")
                    return (0 if admitted else 2),{"admitted":admitted,
                           "admission_blockers":[] if admitted else [{"reason":reason}],
                           "candidate_sha":sha,"binary_sha256":("c" if failure=="wrong_binary" else "b")*64,
                           "inference_calls_this_command":0,"fingerprint":"c"*64}
                argv=["recipe","--prepare","--output",d,"--provider","ollama-cloud",
                      "--model","fixture","--metadata-refresh","yes","--budget-usd","5","--max-sends","48"]
                provider={"base_url":"https://example.invalid","pricing_method":"official_html",
                          "models_auth_required":False}
                out=io.StringIO()
                with patch.object(recipe.sys,"argv",argv), patch.object(recipe,"bootstrap",return_value=kit), \
                     patch.object(recipe.subprocess,"run",side_effect=process), \
                     patch.object(recipe,"checked_json",side_effect=native), \
                     patch.object(recipe,"provider_definition",return_value=provider), \
                     patch.object(recipe,"manifest",return_value={"targets":[{"id":"selected"}],
                                      "scenarios":[{"phase":"main"}]}), \
                     patch.object(recipe,"live") as live, redirect_stdout(out):
                    rc=recipe.main()
                live.assert_not_called()
                kit.project_keys.assert_not_called()
                kit.public_json.assert_not_called()
                plans=[c for c in kit.write_json.call_args_list if c.args[0]==root/"plan.json"]
                if failure=="success":
                    self.assertEqual(rc,0)
                    kit.budget_micros.assert_called_once_with("5")
                    self.assertEqual(plans[0].args[1]["budget_usd_micros"],5_000_000)
                    self.assertEqual(plans[0].args[1]["max_posts"],48)
                    continue
                self.assertEqual(rc,2)
                self.assertEqual(plans,[])
                self.assertNotIn("private-text",out.getvalue())
                self.assertNotIn(d,out.getvalue())
                v2,v1=out.getvalue().splitlines()
                self.assertEqual(v1,"OMNITEST_DIAGNOSTIC_V1="+code)
                self.assertEqual(json.loads(v2.removeprefix("OMNITEST_DIAGNOSTIC_V2=")),
                                 {"code":code,"phase":"preparation","checkpoint":checkpoint})

    def test_projection_only_typed_evidence(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        report={"status":"unknown","ok":False,"cases":[{"scenario_id":"secret","phase":"main",
                 "status":"unknown","qualified":False,"reason":"secret","trace":"secret",
                 "metrics":{"input_tokens":None,"output_tokens":5,"cost_microusd":"secret"}}]}
        result=recipe.projection(report,plan)
        self.assertNotIn("secret",json.dumps(result))
        self.assertIsNone(result["cases"][0]["trace_complete"])
        self.assertIsNone(result["cases"][0]["metrics"]["input_tokens"])
        self.assertEqual(result["cases"][0]["metrics"]["output_tokens"],5)
        self.assertIsNone(result["budget"]["spent_microusd"])

    def test_incomplete_exchange_and_oracle_are_separate_from_engine_verdict(self):
        plan = {"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        interrupted = {"status":"unknown","reason":"engine:apply_failed",
                       "budget_has_unresolved_reservations":True,
                       "invocations":[{"outcome":"response_observed"},
                                      {"outcome":"unknown","halted":True,
                                       "halt_reason":"provider_cost_unknown","code":"provider_error",
                                       "status":"failed","cost_known":False,"raw_text":"private"},
                                      {"outcome":"refused_before_send", "code":"campaign_admission_denied"}],
                       "trace":{"complete":False,"issues":["usage counters absent or incomplete"]}}
        rejected = {"status":"failed","engine_verdict":"delivered_local",
                    "destination_delivered":True,"reason":"independent_oracle_failed",
                    "verification_scope":"delivered_destination",
                    "oracle_status":"executed","oracle":{"outcome":"fail","diagnostic":"private"}}
        malformed = {"status":"unknown","invocations":[{"outcome":"unknown","halt_reason":"private",
                     "code":["private"],"status":"private","cost_known":"private"}],
                     "trace":{"issues":["private"]}, "oracle_status":"private",
                     "oracle":{"outcome":"private"}}
        rows = recipe.projection({"cases":[interrupted,rejected,malformed]},plan)["cases"]
        self.assertNotIn("private", json.dumps(rows))
        self.assertEqual(rows[0]["failure_reason"], "engine")
        self.assertEqual(rows[0]["unresolved_invocation"],
                         {"ordinal":2,"reason":"provider_cost_unknown","code":"provider_error",
                          "status":"failed","cost_known":False})
        self.assertEqual(rows[0]["trace_issue"], "usage_incomplete")
        self.assertIsNone(rows[0]["metrics"]["cost_microusd"])
        self.assertEqual(rows[1]["verification_scope"], "delivered_destination")
        self.assertEqual(rows[1]["oracle_status"], "executed")
        self.assertEqual(rows[1]["oracle_outcome"], "fail")
        self.assertTrue(rows[1]["destination_delivered"])
        self.assertFalse(rows[1]["qualified"])
        self.assertIsNone(rows[1]["unresolved_invocation"])
        self.assertEqual(rows[2]["unresolved_invocation"]["reason"], "other")
        self.assertEqual(rows[2]["trace_issue"], "other")

    def test_trace_complete_requires_an_explicit_boolean(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        for trace,expected in [(None,None),([],None),("private",None),({},None),
                               ({"complete":"private"},None),({"complete":1},None),
                               ({"complete":False},False),({"complete":True},True)]:
            with self.subTest(trace=trace):
                row=recipe.projection({"cases":[{"trace":trace}]},plan)["cases"][0]
                self.assertIs(row["trace_complete"],expected)
                self.assertNotIn("private",json.dumps(row))

    def test_malformed_optional_evidence_preserves_valid_siblings(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        case={"status":"unknown","persisted_progress":{"plan_version":2,"step_counts":"private"},
              "case_exception":{"stage":"engine","code":"budget_exhausted","phase":"budget"},
              "budget_after":{"sends_spent":3,"sends_reserved":False},
              "budget_has_unresolved_reservations":0,"metrics":"private",
              "commands":[None,"private",{"kind":"run","verdict":"step_ceiling",
                  "interventions":[42,{"kind":"step","ok":0,"verdict":"private"}],
                  "command_case_diagnostics":"private","plan_rejections":12}],
              "invocations":[None,{"sent":False,"outcome":"refused_before_send",
                                   "request":"private","reservation_quote":["private"]}]}
        row=recipe.projection({"cases":[case]},plan)["cases"][0]
        self.assertEqual(row["status"],"unknown")
        self.assertIs(row["qualified"],False)
        self.assertEqual(row["case_exception"]["code"],"budget_exhausted")
        self.assertEqual(row["budget_after"]["sends_spent"],3)
        self.assertIsNone(row["budget_after"]["sends_reserved"])
        self.assertIsNone(row["budget_has_unresolved_reservations"])
        self.assertEqual(row["persisted_progress"]["plan_version"],2)
        self.assertIsNone(row["persisted_progress"]["step_counts"]["done"])
        self.assertEqual(len(row["commands"]),1)
        self.assertEqual(row["commands"][0]["verdict"],"step_ceiling")
        self.assertEqual(row["commands"][0]["interventions"],
                         [{"kind":"step","ok":None,"verdict":"other"}])
        self.assertEqual(row["command_case_diagnostics"],[])
        self.assertEqual(row["plan_rejections"],[])
        self.assertIsNone(row["presend_refusals"][0]["quote_valid"])
        self.assertNotIn("private",json.dumps(row))

    def test_presend_projection_keeps_only_controlled_codes_and_bounds(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        state={"status":"completed","ok":False,"cases":[{"phase":"prequal","status":"failed",
            "engine_verdict":"api_unavailable","invocations":[
                {"sent":False,"outcome":"refused_before_send","code":"campaign_admission_denied",
                 "admission_refusal":"campaign_quote_output_envelope_mismatch","delegate_invoked":False,
                 "request":{"options":{"max_output_tokens":8192,"timeout_ms":120000,
                                       "private":"secret"}},
                 "reservation_quote":{"output_tokens":4096,"input_tokens":128000,"valid":True}},
                {"sent":False,"outcome":"refused_before_send","code":"secret","admission_refusal":"secret"},
                {"sent":None,"outcome":"unknown","code":"secret"}]}]}
        result=recipe.projection(state,plan)
        rows=result["cases"][0]["presend_refusals"]
        self.assertEqual(len(rows),2)
        self.assertEqual(rows[0]["admission_reason"],"campaign_quote_output_envelope_mismatch")
        self.assertEqual(rows[0]["quoted_output_tokens"],4096)
        self.assertEqual(rows[0]["requested_output_tokens"],8192)
        self.assertEqual(rows[1]["code"],"other")
        self.assertNotIn("secret",json.dumps(result))

    def test_plan_rejection_projection_does_not_publish_diagnostics(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        report={"status":"completed","ok":False,"cases":[{"phase":"main","status":"failed",
                  "engine_verdict":"parse_failed","commands":[{"plan_rejections":["check_catalog","secret response"],
                  "message":"secret response","command_case_diagnostics":[
                  {"initial":"contains_type","last_observed":"secret raw"},
                  {"initial":"stdin_text","last_observed":""}]}],"metrics":{"plan_format_repairs":1}}]}
        result=recipe.projection(report,plan)
        self.assertEqual(result["cases"][0]["plan_rejections"],["check_catalog","other"])
        self.assertEqual(result["cases"][0]["command_case_diagnostics"],
                         [{"initial":"contains_type","last_observed":"other"},
                          {"initial":"stdin_text","last_observed":None}])
        self.assertEqual(result["cases"][0]["metrics"]["plan_format_repairs"],1)
        self.assertNotIn("secret",json.dumps(result))

    def test_localized_case_repair_projection_only_fixed_labels(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        report={"status":"completed","ok":False,"cases":[{"phase":"main","status":"failed",
                  "commands":[{"command_case_diagnostics":[{"initial":"unknown_field",
                      "last_observed":"unknown_field","initial_field":"kind",
                      "last_observed_field":"private-key-name","localized_repair":{
                          "status":"reconstructed","target_count":2,
                          "original_wire_sha256":"private-data","reason":"private-reason"}}]}]}]}
        result=recipe.projection(report,plan)
        self.assertEqual(result["cases"][0]["command_case_diagnostics"],[
            {"initial":"unknown_field","last_observed":"unknown_field",
             "initial_field":"kind","last_observed_field":"other",
             "localized_repair":{"status":"reconstructed","reason":None,"target_count":2}}])
        self.assertNotIn("private",json.dumps(result))

    def test_terminal_evidence_distinguishes_budget_exception_and_missing_verdict(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        report={"status":"unknown","ok":False,"cases":[{"phase":"main","status":"unknown",
            "reason":"private-exception-text","case_exception":{"stage":"engine","code":"budget_exhausted",
                "phase":"budget","message":"private-exception-text"},
            "budget_before":{"sends_spent":2},"budget_after":{"sends_spent":3,"max_sends":3},
            "budget_has_unresolved_reservations":False,"trace":{"complete":True},
            "persisted_progress":{"plan_version":1,"last_verdict":"step_ceiling","next_action":"inspect_failure",
                "step_counts":{"pending":1,"running":0,"done":2,"blocked":0,"interrupted":0}},
            "commands":[{"kind":"run","verdict":"step_ceiling","ok":False,"plan_version":1,
                         "interventions":[{"kind":"step","verdict":"verify_failed","ok":False,
                                            "message":"private-exception-text"}]}]}]}
        row=recipe.projection(report,plan)["cases"][0]
        self.assertIsNone(row["engine_verdict"])
        self.assertEqual(row["case_exception"],{"stage":"engine","code":"budget_exhausted","phase":"budget"})
        self.assertEqual(row["budget_after"]["sends_spent"],3)
        self.assertIs(row["budget_has_unresolved_reservations"],False)
        self.assertIs(row["trace_complete"],True)
        self.assertEqual(row["persisted_progress"]["step_counts"]["done"],2)
        self.assertEqual(row["commands"][0]["verdict"],"step_ceiling")
        self.assertNotIn("private",json.dumps(row))
        report["cases"][0]["engine_verdict"]="private-verdict"
        self.assertEqual(recipe.projection(report,plan)["cases"][0]["engine_verdict"],"other")

    def test_series_budget_stop_reason_is_public_without_private_exception(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        row={"status":"unknown","reason":"private-exception-text",
             "series":3,"series_stopped":"series_budget_exhausted",
             "case_exception":{"stage":"engine","code":"budget_exhausted","phase":"budget"}}
        evidence=recipe.projection({"cases":[row]},plan)["cases"][0]
        self.assertEqual(evidence["failure_reason"],"series_budget_exhausted")
        self.assertEqual(evidence["status"],"unknown")
        self.assertNotIn("private-exception-text",json.dumps(evidence))
        for bad in ({"code":"unclassified","phase":"budget"},
                    {"code":"budget_exhausted","phase":"engine"}):
            row["case_exception"]=bad
            self.assertEqual(recipe.projection({"cases":[row]},plan)["cases"][0]["failure_reason"],"other")

    def test_native_recovery_exposes_only_fixed_codes_and_observed_sends(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        recovery={"code":"candidate_prepare_failed","action":"reconcile","reason":"unresolved_effect",
                  "effect_status":"indeterminate","broker_sends":0}
        cases=[{"commands":[{"kind":"run","verdict":"apply_failed","native_recovery":item}]}
               for item in [dict(recovery,message="private",candidate_root="private",stop_reason="private"),
                            dict(code="private",action=["private"],reason=17,effect_status="private",
                                 broker_sends=False),"private"]]
        rows=recipe.projection({"cases":cases},plan)["cases"]
        self.assertEqual(rows[0]["commands"][0]["native_recovery"],recovery)
        self.assertEqual(rows[1]["commands"][0]["native_recovery"],
                         {"code":"other","action":"other","reason":"other","effect_status":"other",
                          "broker_sends":None})
        self.assertIsNone(rows[2]["commands"][0].get("native_recovery"))
        self.assertNotIn("private",json.dumps(rows))

    def test_pack_references_no_escape(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            (root/"oracle.py").write_text("")
            self.assertEqual(recipe.safe_ref(root,"oracle.py"),str(root/"oracle.py"))
            for name in ("../escape","/etc/passwd"):
                with self.assertRaises(ValueError):
                    recipe.safe_ref(root,name)

    def test_missing_native_journal_refuses_without_call(self):
        with tempfile.TemporaryDirectory() as d, patch.object(recipe,"checked_json") as command:
            with self.assertRaises(ValueError):
                recipe.inspect(None,Path(d),None,{}, {})
            command.assert_not_called()

    def test_credential_refusals_are_fixed_and_never_leak_values(self):
        class Refusal(Exception):
            pass
        kit=SimpleNamespace(Refusal=Refusal,project_keys=Mock(),public_json=Mock())
        definition={"key_env":"OLLAMA_API_KEY","key_env_aliases":["OLLAMA_CLOUD_API_KEY"]}
        for error, code, checkpoint in [
                (Refusal("credential file permissions or type"), "credential_file_permissions","credential_permissions"),
                (Refusal("project credential missing"), "credentials","credential_section_or_key_missing"),
                (Refusal("credential section missing"), "credential_section_missing","credential_section"),
                (Refusal("credential key missing"), "credential_key_missing","credential_key"),
                (Refusal("credential file type"), "credential_file_unreadable","credential_read"),
                (Refusal("private-value-must-not-leak"), "credential_configuration","credential_format"),
                (OSError("private-value-must-not-leak"), "credential_file_unreadable","credential_read")]:
            kit.project_keys.side_effect=error
            with self.assertRaises(recipe.PreflightRefusal) as caught:
                recipe.credential_values(kit,"/private/key","nimfactory",definition)
            self.assertEqual(caught.exception.code,code)
            self.assertEqual(caught.exception.checkpoint,checkpoint)
            out=io.StringIO()
            with redirect_stdout(out):
                recipe.emit_preflight_refusal(caught.exception,kit)
            self.assertNotIn("private-value",out.getvalue())
            self.assertNotIn("/private/key",out.getvalue())
            self.assertEqual(out.getvalue().splitlines()[-1],"OMNITEST_DIAGNOSTIC_V1="+code)
            self.assertEqual(kit.public_json.call_args.args[1]["native_run_dispatched"],False)
            self.assertEqual(kit.public_json.call_args.args[1]["checkpoint"],checkpoint)
        kit.project_keys.side_effect=None
        kit.project_keys.return_value={"OLLAMA_API_KEY":"one","OLLAMA_CLOUD_API_KEY":"two"}
        with self.assertRaises(recipe.PreflightRefusal) as caught:
            recipe.credential_values(kit,"/private/key","nimfactory",definition)
        self.assertEqual(caught.exception.code,"credential_environment_conflict")

    def test_live_preflight_refusals_do_not_dispatch(self):
        class Refusal(Exception):
            pass
        args=SimpleNamespace(authorize_plan="a"*64,budget_usd="1",local_only="no",
                             provider="ollama-cloud", key_file="/private/key",
                             inference_pool="pool",inference_wait_seconds=1)
        plan={"sealed_scopes":[recipe.KIT,"frozen"]}
        for stage, expected in [("approval","authorization"),("journal","evidence"),
                                ("capacity","configuration"),("registry","availability"),
                                ("credentials","credentials"),("lease","inference_pool_unavailable")]:
            kit=SimpleNamespace(Refusal=Refusal,verify_plan=Mock(return_value=plan),
                  budget_micros=Mock(return_value=1000000),capacity_fds=Mock(return_value=()),
                  project_keys=Mock(return_value={"OLLAMA_API_KEY":"synthetic"}))
            @contextmanager
            def unavailable(*a):
                raise Refusal("private-value")
                yield
            kit.resource_lease=unavailable
            if stage=="approval": kit.verify_plan.side_effect=Refusal("bad plan")
            if stage=="capacity": kit.capacity_fds.side_effect=Refusal("bad capacity")
            if stage=="credentials": kit.project_keys.side_effect=Refusal("project credential missing")
            with patch.object(recipe,"options",return_value={}), \
                 patch.object(recipe,"inspect",return_value={"admitted":True,"status":"prepared"}) as inspect, \
                 patch.object(recipe,"provider_definition",return_value={"key_env":"OLLAMA_API_KEY"}) as registry, \
                 patch.object(recipe,"checked_json") as command, \
                 patch.dict(os.environ,{"OMNITEST_RECIPE_SECRET_SECTION":"nimfactory"}):
                if stage=="journal": inspect.side_effect=ValueError("private")
                if stage=="registry": registry.side_effect=ValueError("private")
                with self.assertRaises(recipe.PreflightRefusal) as caught:
                    recipe.live(kit,Path("/tmp/fixture"),args,"b"*40,{})
                self.assertEqual(caught.exception.code,expected,stage)
                command.assert_not_called()

    def test_public_pack_has_same_prequalification_policy(self):
        data=json.loads((ROOT/"tests/fixtures/campaigns/omnitest/scenarios.json").read_text())
        cases=data["scenarios"]
        gate={(c["coder_mode"],c["verify_delivery"]) for c in cases if c["phase"]=="prequal"}
        self.assertEqual(len(cases),3)
        for c in cases:
            self.assertIn((c["coder_mode"],c["verify_delivery"]),gate)
            self.assertTrue((ROOT/"tests/fixtures/campaigns/omnitest"/c["oracle"]["oracle_ref"]).is_file())

if __name__=="__main__":
    unittest.main()
