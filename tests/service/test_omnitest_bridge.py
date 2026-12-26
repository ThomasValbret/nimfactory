#!/usr/bin/env python3
"""Real Omnitest CLI -> sealed recipe -> real NimFactory -> loopback fixture.

All keys, tariffs and model responses are synthetic. A green report requires
executed native oracles and native budget receipts; no remote inference.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from test_campaign_cli import REPO, ORACLE, MODEL, WireFixture, priced_catalog

def main(binary):
    binary=Path(binary).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="nf-omnitest-contract-") as directory, WireFixture("ollama-cloud", expected_authorization="Bearer synthetic-fixture-key") as wire:
        base=Path(directory)
        env=dict(os.environ,OMNITEST_HOME=str(base/"state"),
                 NIMFACTORY_ALLOW_NETWORK="0",NIMFACTORY_DISABLE_KEYS_FILE="1",
                 PYTHONDONTWRITEBYTECODE="1")
        key=base/"fixture.yek"
        # Historical layout covered by the deployed NimAgent credential tests.
        # No mode/owner changes required by the reader; use only fake keys.
        key.write_text("NimAgent\nOLLAMA_API_KEY=wrong-section\n\n"
                       "## NimFactory :\nollama_key: synthetic-fixture-key\n\n"
                       "OtherProject=\nOLLAMA_API_KEY=wrong-after\n")
        key.chmod(0o640)
        before_key = key.stat()
        if os.geteuid() == 0:
            os.chown(key, 65534, 65534)
            before_key = key.stat()
        def call(*args,code=0,timeout=900):
            p=subprocess.run([str(binary),*map(str,args)],cwd=base,env=env,
                             stdin=subprocess.DEVNULL,text=True,capture_output=True,timeout=timeout)
            if p.returncode!=code:
                raise RuntimeError("Omnitest unexpected exit %s for %s\n%s\n%s" %
                                   (p.returncode,args[0],p.stdout[-8000:],p.stderr[-8000:]))
            assert "synthetic-fixture-key" not in p.stdout+p.stderr
            assert "wrong-section" not in p.stdout+p.stderr
            assert "wrong-after" not in p.stdout+p.stderr
            return p.stdout

        call("setup","--root",REPO.parent,"--secrets-file",key,"--installation",base/"installation")
        call("register",REPO,"--name","nimfactory")
        call("set","resource_limit","inference-fixture=1")
        call("config","nimfactory","model_parallelism","1")
        call("config","nimfactory","proof_depth","2")
        pack=base/"pack"
        pack.mkdir()
        shutil.copyfile(ORACLE,pack/"hello.py")
        cases=[]
        for phase in ("prequal","main"):
            cases.append({"id":phase,"phase":phase,"objective":"Créer hello.py qui affiche exactement bonjour suivi de LF.",
                          "coder_mode":"json_patch","max_steps":4,"max_agent_iterations":4,
                          "verify_delivery":True,
                          "oracle":{"schema":"nimfactory.check-spec/0.2","check_id":"hello",
                                    "kind":"oracle","oracle_ref":"hello.py","mandatory":True,
                                    "expect":{"exit_code":0,"stdout_contains":["PASS campaign hello oracle"]},
                                    "timeout_ms":10000}})
        (pack/"scenarios.json").write_text(json.dumps({"scenarios":cases}))
        catalog=base/"catalog.json"
        catalog.write_text(json.dumps(priced_catalog("ollama-cloud",wire.base_url)))
        config=base/"recipe.json"
        config.write_text(json.dumps({
            "runner":"scripts/qa/omnitest_campaign.py","recipe_kit":True,
            "budget_required":True,"key_file":True,"resumable":True,
            "providers":["ollama"],"required_model_parallelism":1,
            "parameters":{"provider":"ollama-cloud","model":MODEL,
                          "base-url":wire.base_url,"catalog":str(catalog),
                          "pack":str(pack),"max-sends":16,"inference-pool":"inference-fixture",
                          "max-output-tokens":8192,"context-window":32768}}))
        prepared=json.loads(call("prepare","nimfactory","--recipe",config,"--budget-usd","1","--json"))
        output=Path(prepared["output"])
        assert wire.records==[] and wire.errors==[]
        plan=json.loads((output/"plan.json").read_text())
        assert plan["budget_usd_micros"]==1000000
        assert plan["generation_limit_policy"]=="positive_host_ceilings"
        approve=("run","nimfactory","--approve-plan",prepared["plan_sha256"],"--wait","--no-publish","--json")
        # Alter the approved kit before launch. The controller must refuse.
        kit=output/"omnitest-recipe-kit.py"
        original=kit.read_bytes()
        kit.write_bytes(original+b"\n# modified\n")
        call(*approve,code=2)
        assert not wire.records
        kit.write_bytes(original)
        # Native proof, not successful HTTP responses, decides the result.
        call(*approve)
        receipt=json.loads((output/"result.json").read_text())
        assert receipt["status"]=="completed" and receipt["ok"] is True,receipt
        assert len(receipt["cases"])==2 and all(c["qualified"] and c["destination_delivered"] for c in receipt["cases"]),receipt
        assert receipt["budget"]["sends_spent"]==4,receipt
        assert len(wire.records)==4 and not wire.errors,wire.errors
        for exchange in wire.records:
            assert exchange["body"]["options"]["num_predict"]==8192
            assert exchange["body"]["options"]["num_ctx"]==32768
        assert all(not c["presend_refusals"] for c in receipt["cases"]),receipt
        after_key = key.stat()
        assert (after_key.st_uid,after_key.st_gid,after_key.st_mode) == (
            before_key.st_uid,before_key.st_gid,before_key.st_mode)
        assert "ollama_key: synthetic-fixture-key" in key.read_text()
        assert "synthetic-fixture-key" not in json.dumps(receipt)
        # The exact approval cannot spend twice.
        call(*approve,code=2)
        assert len(wire.records)==4
        print("OMNITEST_NIMFACTORY_BRIDGE_OK cases=2 synthetic_sends=4 tamper_refused=true duplicate_refused=true paid_sends=0")

        # Seal an actual two-model comparison. The native controller runs
        # prequal for every target first, then main, with one shared ledger.
        other=MODEL+"-second"
        paired=json.loads(config.read_text())
        paired["parameters"]["compare-model"]=other
        comparison=base/"comparison.json"
        comparison.write_text(json.dumps(paired))
        prices=priced_catalog("ollama-cloud",wire.base_url)
        prices["models"].append(dict(prices["models"][0],id=other))
        catalog.write_text(json.dumps(prices))
        wire.responses=wire.responses*5
        prepared=json.loads(call("prepare","nimfactory","--recipe",comparison,"--budget-usd","1","--json"))
        output=Path(prepared["output"])
        plan=json.loads((output/"plan.json").read_text())
        assert len(wire.records)==4 and len(plan["jobs"])==8
        assert plan["settings"]["models"]==[MODEL,other]
        assert plan["budget_usd_micros"]==1000000 and plan["max_posts"]==16
        call("run","nimfactory","--approve-plan",prepared["plan_sha256"],"--wait","--no-publish","--json")
        proof=json.loads((output/"result.json").read_text())
        assert proof["ok"] and all(c["qualified"] and c["destination_delivered"] for c in proof["cases"])
        assert [(c["arm"],c["repeat"]) for c in proof["cases"]]==[
            ("A",1),("A",1),("B",1),("B",1),("B",2),("B",2),("A",2),("A",2)]
        assert [x["body"]["model"] for x in wire.records[4:]]==[MODEL]*2+[other]*4+[MODEL]*4+[other]*4+[MODEL]*2
        assert not wire.errors and proof["budget"]["sends_spent"]==16
        assert proof["budget"]["sends_reserved"]==0 and proof["budget"]["ceiling_microusd"]=="1000000"
        assert other not in json.dumps(proof)
        print("OMNITEST_PAIRED_BRIDGE_OK cases=8 synthetic_sends=16 paid_sends=0")

if __name__=="__main__":
    main(sys.argv[1])
