#!/usr/bin/env python3
"""M12 R6: local, serial, private, explicitly opted-in campaign runner."""
import argparse
import contextlib
import hashlib
import http.server
import threading
import time
import urllib.error
import json
import os
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import tempfile
import urllib.request
import urllib.parse
from collections import Counter
from pathlib import Path
from decimal import Decimal

from m12_budget_proxy import MODEL, RESERVE, Budget, limits, relay, validate_request, NoRedirect
from m12_campaign_oracles import oracle, sandbox_prefix, SEED_CALC
from audit_private_trace import audit

ROOT = Path(__file__).resolve().parents[1]
MATRIX = ROOT / "docs/qa/m12_r6/scenarios.json"
PROTOCOL = ROOT / "docs/qa/m12_r6/PROTOCOL.md"


def dump(path, obj):
    tmp=path.with_suffix(path.suffix+".tmp")
    tmp.write_text(json.dumps(obj,ensure_ascii=False,indent=2)+"\n",encoding="utf-8")
    tmp.chmod(0o600)
    tmp.replace(path)


def git(*args):
    return subprocess.check_output(["git",*args],cwd=ROOT,text=True).strip()


def clean_env():
    # Allowlist OS/toolchain settings; no real API keys, no .keys, no inherited
    # provider role overrides or proxy. Offline tests set their own mocks.
    names=("PATH","HOME","USER","LOGNAME","LANG","LC_ALL","TMPDIR","NIMBLE_DIR","NF_TOOLCHAIN_ROOT",
           "SSL_CERT_FILE","SSL_CERT_DIR","SYSTEMROOT","PLAYWRIGHT_BROWSERS_PATH",
           "NIMFACTORY_CHROMIUM_PYTHON")
    env={k:os.environ[k] for k in names if k in os.environ}
    env.update(NIMFACTORY_ALLOW_NETWORK="0",NIMFACTORY_DISABLE_KEYS_FILE="1",
               PYTHONDONTWRITEBYTECODE="1",NO_PROXY="127.0.0.1,localhost",
               GOPROXY="off",GOTOOLCHAIN="local",GIT_CONFIG_NOSYSTEM="1",
               GIT_CONFIG_GLOBAL="/dev/null")
    return env


def run_logged(argv, env, out, timeout=1800):
    with out.open("wb") as stream, out.with_suffix(out.suffix+".stderr").open("wb") as err:
        proc=subprocess.Popen([str(x) for x in argv],cwd=ROOT,env=env,stdout=stream,
                              stderr=err,start_new_session=True)
        try: return proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(proc.pid,signal.SIGKILL)
            proc.wait()
            return 124


def state_at(db, pid):
    with sqlite3.connect(db.resolve().as_uri()+"?mode=ro",uri=True) as conn:
        row=conn.execute("SELECT state_json FROM nf_runs WHERE run_id=?",("project:"+pid,)).fetchone()
    return json.loads(row[0]) if row else {}


def audit_case(case_dir, pid, trace=None):
    return audit(trace or case_dir/"trace",case_dir/"state.sqlite",pid,
                 artifacts=case_dir/"artifacts/check_artifacts")


def assert_negative(case_dir,pid,kind):
    # Alter only disposable copies, never the originals.
    with tempfile.TemporaryDirectory(prefix="nf-negative-",dir=case_dir) as tmp:
        copy=Path(tmp)/"trace"; shutil.copytree(case_dir/"trace",copy)
        if kind=="broker":
            shutil.rmtree(next(copy.glob("broker-*")))
            expected="planned_broker_missing"
        elif kind=="native":
            p=next(copy.glob("agent-*/journal.jsonl"))
            with p.open("ab") as f: f.write(b"{")
            expected="truncated_jsonl"
        else:
            p=next(copy.glob("project-*/completion.json"))
            obj=json.loads(p.read_text()); obj["lease_outcome"]="impossible"
            dump(p,obj); expected="lease_outcome_mismatch"
        report=audit_case(case_dir,pid,copy)
        return not report.get("complete") and expected in {x["code"] for x in report.get("issues",[])}


def check_gateway(case_dir, pid, journal):
    rows=[json.loads(line) for line in journal.read_text().splitlines()]
    reserves=[x for x in rows if x.get("kind")=="reserve_before_send" and x.get("case")==pid]
    done={x["id"]:x for x in rows if x.get("kind")=="upstream_result"}
    observed=[]
    for f in (case_dir/"trace").glob("broker-*/exchanges.jsonl"):
        for line in f.read_text().splitlines():
            item=json.loads(line)
            observed.append((hashlib.sha256(item["requestBody"].encode()).hexdigest(),
                             hashlib.sha256(item["responseBody"].encode()).hexdigest()))
    expected=[(x["incoming_sha256"],done.get(x["id"],{}).get("response_sha256")) for x in reserves]
    return (len(reserves)>0 and
            all(not done.get(x["id"],{}).get("unknown",True) for x in reserves)
            and sorted(observed)==sorted(expected))


def local_url(value):
    parsed=urllib.parse.urlsplit(value)
    if (parsed.scheme!="http" or parsed.hostname!="127.0.0.1" or parsed.username is not None
            or parsed.password is not None or not parsed.port or parsed.path not in ("","/")
            or parsed.query or parsed.fragment):
        raise ValueError("Ollama URL must be an explicit IPv4 loopback HTTP port")
    return "http://127.0.0.1:"+str(parsed.port)


def usage_rollup_evidence(trace_dir, state, report):
    # Fresh campaign scope: reconcile committed project rollups and CLI report
    # against the broker's completed exchanges, not the number of logical calls.
    keys=("calls","prompt_tokens","completion_tokens")
    observed=dict.fromkeys(keys,0)
    try:
        for path in sorted(trace_dir.glob("broker-*/completion.json")):
            item=json.loads(path.read_text())
            if item.get("usage_reported") is not True or item.get("captured_exchanges")!=1:
                return {"status":"NOT_RUN","reason":"usage unavailable for a physical exchange"}
            observed["calls"]+=1
            for key in keys[1:]:
                value=item[key]
                if type(value) is not int or value<0: raise ValueError("invalid usage")
                observed[key]+=value
        if not observed["calls"]:
            return {"status":"NOT_RUN","reason":"no completed exchange"}
        durable={key:sum(row[key] for role,row in state["usage_by_role"].items()
                         if role!="_total") for key in keys}
        reported={key:report["usage_by_role"]["_total"][key] for key in keys}
        return {"status":"PASS" if observed==durable==reported else "FAIL",
                "broker":observed,"durable":durable,"reported":reported}
    except (OSError,ValueError,TypeError,KeyError,AttributeError):
        return {"status":"FAIL","reason":"usage receipt missing or invalid"}


def ollama_reasoning_env(mode):
    if mode=="none":
        return {"NIMFACTORY_REASONING_EFFORT":"none"}
    if mode=="default":
        return {}
    raise ValueError("unknown Ollama reasoning mode")


def qualification_status(row):
    return (row["engine_done"] and row["oracle_status"]=="PASS" and row["trace_ok"]
            and row["route_status"]=="PASS" and row["usage_status"]=="PASS"
            and row["negative_status"] in ("PASS","NOT_APPLICABLE")
            and row["gateway_status"] in ("PASS","NOT_APPLICABLE"))


def route_evidence(trace_dir, provider, model, mode, native, done):
    intents=[]
    for p in trace_dir.glob("broker-*/intent.json"):
        info=json.loads(p.read_text())
        if info.get("provider")!=provider or info.get("model")!=model:
            return "FAIL"
        exchanges=p.parent/"exchanges.jsonl"
        if exchanges.is_file() and exchanges.stat().st_size>0:
            intents.append(info)
    if mode=="json_patch" and native>0:
        return "FAIL"
    if mode=="tooled":
        exercised=native>0 and any(x.get("trace_agent_id") for x in intents)
    else:
        exercised=any(not x.get("trace_agent_id") and
            x.get("correlation",{}).get("operation")=="step" and
            x.get("correlation",{}).get("step_id","").strip() not in ("","__ask__","__revise__")
            for x in intents)
    return "PASS" if exercised else ("FAIL" if done else "NOT_RUN")


def select_cases(cases, scope):
    selected=[c for c in cases if scope=="both" or c["provider"]==scope]
    if not selected or len({c["id"] for c in selected})!=len(selected):
        raise ValueError("invalid or empty campaign scope")
    return selected


def execute_case(case, base, binary, ollama_model, gateway, budget,
                 ollama_url="http://127.0.0.1:11434", ollama_timeout_ms=240000,
                 ollama_reasoning="none", planning_wire="compact"):
    pid=case["id"]
    d=base/pid; d.mkdir(mode=0o700)
    for name in ("cwd","trace","artifacts","worktrees"): (d/name).mkdir(mode=0o700)
    if case["kind"]=="modify": (d/"cwd/calc.py").write_text(SEED_CALC)
    env=clean_env()
    delivery=case.get("delivery",False)
    initial_commit=""
    if delivery:
        def localgit(*args):
            return subprocess.check_output(["git","-C",str(d/"cwd"),*args],
                                           env=env,text=True,stderr=subprocess.STDOUT).strip()
        localgit("init","-b","main")
        localgit("config","user.name","NimFactory qualification")
        localgit("config","user.email","qualification@local.invalid")
        localgit("config","core.hooksPath","/dev/null")
        localgit("add","calc.py")
        localgit("commit","-m","fixture baseline")
        initial_commit=localgit("rev-parse","HEAD")
    provider=case["provider"]
    if provider=="openai":
        url, token=gateway
        budget.begin_case(case["phase"],pid,case["max_calls"])
        env.update(NIMFACTORY_PROVIDER="openai",NIMFACTORY_MODEL=MODEL,
                   NIMFACTORY_BASE_URL=url,OPENAI_BASE_URL=url,OPENAI_API_KEY=token)
    else:
        env.update(NIMFACTORY_PROVIDER="ollama",NIMFACTORY_MODEL=ollama_model,
                   NIMFACTORY_BASE_URL=ollama_url,OLLAMA_HOST=ollama_url,
                   NIMFACTORY_LOCAL_ONLY="1")
        env.update(ollama_reasoning_env(ollama_reasoning))
    # The runner has a 1200-second hard wall per case. Long leases are
    # confined to its fresh, disposable project store.
    env.update(NIMFACTORY_PLAN_FORMAT_REPAIR="1",NF_STEP_LEASE_TTL_MS="1260000",
               NF_RUN_LEASE_TTL_MS="1260000",
               NIMFACTORY_COMPACT_PLANNING="1" if planning_wire=="compact" else "0")
    if provider=="ollama":
        env["NIMFACTORY_LOCAL_DIRECT_TIMEOUT_MS"]=str(ollama_timeout_ms)
    env["NIMFACTORY_PRIVATE_TRACE_DIR"]=str(d/"trace")
    env["NIMFACTORY_REQUIRE_BRIEF_COVERAGE"]="1" if case["strict"] else "0"
    dump(d/"scenario.json",case)
    # Envelope is the real CLI contract: coder_mode is not a standalone flag.
    envelope={"schema":"nimfactory.command-envelope/0.2","kind":"run",
              "command_id":pid+"-run","project_id":pid,
              "payload":{"objective":case["objective"],"cwd":str(d/"cwd"),
                         "artifact_dir":str(d/"artifacts"),"worktree":str(d/"worktrees"),
                         "route":"api","coder_mode":case["mode"],"max_steps":6,
                         "max_agent_iterations":8,"delivery_policy":"build_and_verify"}}
    if delivery:
        envelope["payload"].update(delivery_policy="deliver_local_on_success",
            delivery_branch="nf/r6-delivery",oracle_path=str(ROOT/"scripts/m12_delivery_oracle.py"))
    dump(d/"command.json",envelope)
    rc=run_logged([binary,"project","run","--store",d/"state.sqlite","--project-id",pid,
                   "--cwd",d/"cwd","--artifact-dir",d/"artifacts","--worktree",d/"worktrees",
                   "--route","api","--objective",case["objective"],"--envelope",d/"command.json"],
                  env,d/"run.json",timeout=1200)
    try: st=state_at(d/"state.sqlite",pid)
    except (OSError,ValueError,sqlite3.Error): st={}
    try: trace=audit_case(d,pid)
    except Exception: trace={"complete":False,"issues":[{"code":"audit_input_invalid"}]}
    dump(d/"audit.json",trace)
    native=trace.get("counts",{}).get("agent_records",0)
    accepted=st.get("accepted_tree_ref","")
    declared_done=st.get("last_verdict") in ("done","delivered_local")
    done=rc==0 and st.get("last_verdict")==("delivered_local" if delivery else "done") and bool(accepted)
    proof={"ok":False,"checks":[]}
    if accepted:
        try: proof=oracle(case["kind"],accepted)
        except Exception as e: proof={"ok":False,"checks":[{"code":type(e).__name__}]}
    if delivery and accepted:
        try:
            dest=oracle(case["kind"],d/"cwd")
            head=localgit("rev-parse","HEAD")
            branch=localgit("branch","--show-current")
            changed=localgit("diff","--name-only",initial_commit,head).splitlines()
            same=(d/"cwd/calc.py").read_bytes()==(Path(accepted)/"calc.py").read_bytes()
            git_ok=(head!=initial_commit and branch=="nf/r6-delivery" and changed==["calc.py"]
                    and localgit("status","--porcelain")=="" and same)
            proof["delivery"]={"ok":dest["ok"] and git_ok,"destination_oracle":dest,
                               "initial_commit":initial_commit,"head":head,
                               "branch":branch,"changed":changed,"same_candidate_bytes":same}
            proof["ok"]=proof["ok"] and proof["delivery"]["ok"]
        except Exception as e:
            proof["delivery"]={"ok":False,"code":type(e).__name__}; proof["ok"]=False
    dump(d/"oracle.json",proof)
    # No test performed is NOT_RUN, never PASS. Run all negatives independently.
    negative_status="NOT_APPLICABLE" if case["phase"]!="prequal" else "NOT_RUN"
    negative_details={}
    if case["phase"]=="prequal" and done and trace.get("complete"):
        neg_kind="native" if case["mode"]=="tooled" else "broker"
        for kind in (neg_kind,"lease"):
            try: negative_details[kind]=assert_negative(d,pid,kind)
            except Exception: negative_details[kind]=False
        try:
            with tempfile.TemporaryDirectory(prefix="nf-constant-",dir=d) as tmp:
                (Path(tmp)/"greet.py").write_text("print('Bonjour, Alice!')\n")
                negative_details["constant"]=not oracle("greet",tmp)["ok"]
        except Exception: negative_details["constant"]=False
        negative_status="PASS" if all(negative_details.values()) else "FAIL"
    try:
        route_status=route_evidence(d/"trace",provider,
            MODEL if provider=="openai" else ollama_model,case["mode"],native,done)
    except Exception: route_status="FAIL"
    try:
        gateway_status=("PASS" if check_gateway(d,pid,budget.path) else "FAIL") if provider=="openai" else "NOT_APPLICABLE"
    except Exception: gateway_status="FAIL"
    oracle_status=("PASS" if proof["ok"] else "FAIL") if accepted else "NOT_RUN"
    usage={"status":"NOT_RUN","reason":"trace incomplete"}
    if trace.get("complete"):
        try: report=json.loads((d/"run.json").read_text())
        except (OSError,ValueError): report={}
        usage=usage_rollup_evidence(d/"trace",st,report)
    dump(d/"usage_audit.json",usage)
    row={"id":pid,"phase":case["phase"],"provider":provider,"mode":case["mode"],
         "exit":rc,"engine_done":done,"oracle_ok":proof["ok"],"oracle_status":oracle_status,
         "trace_ok":trace.get("complete",False),"route_status":route_status,
         "usage_status":usage["status"],"usage_evidence":usage,
         "route_ok":route_status=="PASS","negative_status":negative_status,
         "negative_ok":negative_status=="PASS","negative_details":negative_details,
         "gateway_status":gateway_status,"gateway_ok":gateway_status=="PASS",
         "false_done":declared_done and not proof["ok"],
         "plan_version":st.get("current_plan_version"),"trace_counts":trace.get("counts",{})}
    row["qualified"]=qualification_status(row)
    dump(d/"summary.json",row)
    return row


def crash_probe(out,binary):
    """Kill a real CLI after mock server receives request, before response.
    No actual provider/key. A missing completion must NOT be audited as clean.
    """
    d=out/"P00-crash"; d.mkdir(mode=0o700)
    for name in ("cwd","trace","artifacts","worktrees"): (d/name).mkdir(mode=0o700)
    seen=threading.Event()
    release=threading.Event()
    requests=[]
    class Held(http.server.BaseHTTPRequestHandler):
        def log_message(self,*_): pass
        def do_POST(self):
            raw=self.rfile.read(int(self.headers.get("Content-Length","0")))
            requests.append({"path":self.path,"request_sha256":hashlib.sha256(raw).hexdigest()})
            seen.set()
            release.wait(90)
    server=http.server.HTTPServer(("127.0.0.1",0),Held)
    thread=threading.Thread(target=server.serve_forever,daemon=True); thread.start()
    env=clean_env()
    url="http://127.0.0.1:"+str(server.server_port)+"/v1"
    env.update(NIMFACTORY_PROVIDER="openai",NIMFACTORY_MODEL=MODEL,
               NIMFACTORY_BASE_URL=url,OPENAI_BASE_URL=url,OPENAI_API_KEY="synthetic-crash-only",
               NIMFACTORY_PRIVATE_TRACE_DIR=str(d/"trace"))
    pid="P00-crash"
    argv=[str(binary),"project","run","--store",str(d/"state.sqlite"),
          "--project-id",pid,"--cwd",str(d/"cwd"),"--artifact-dir",str(d/"artifacts"),
          "--worktree",str(d/"worktrees"),"--route","api","--objective",
          "Créer hello.py qui affiche exactement bonjour suivi de LF."]
    arrived=False
    rc=None
    with (d/"run.json").open("wb") as stream, (d/"run.stderr").open("wb") as err:
        proc=subprocess.Popen(argv,cwd=ROOT,env=env,stdout=stream,stderr=err,start_new_session=True)
        try:
            arrived=seen.wait(60)
        finally:
            if proc.poll() is None: os.killpg(proc.pid,signal.SIGKILL)
            rc=proc.wait(timeout=10)
            release.set(); server.shutdown(); server.server_close(); thread.join(timeout=10)
    intent=list((d/"trace").glob("broker-*/intent.json"))
    completion=list((d/"trace").glob("broker-*/completion.json"))
    ledger=d/"budgets"/(pid+".ledger")/"state.json"
    try:
        # Store convention is budgets/<id>.ledger; refuse if not observed.
        state=json.loads(ledger.read_text())
        unresolved=sum(x.get("state") in ("reserved","unknown") for x in state.get("reservations",{}).values())
    except (OSError,ValueError): unresolved=0
    try: trace=audit_case(d,pid)
    except Exception: trace={"complete":False,"issues":[{"code":"audit_input_invalid"}]}
    dump(d/"audit.json",trace)
    result={"ok":arrived and len(requests)==1 and rc==-signal.SIGKILL and
            len(intent)==1 and not completion and unresolved>0 and not trace.get("complete"),
            "mock_posts":requests,"exit":rc,"broker_intents":len(intent),
            "broker_completions":len(completion),"unresolved_reservations":unresolved,
            "audit_refused":not trace.get("complete"),"paid_posts":0}
    dump(d/"summary.json",result)
    return result


def self_test():
    assert RESERVE==40192
    assert ollama_reasoning_env("none")=={"NIMFACTORY_REASONING_EFFORT":"none"}
    assert ollama_reasoning_env("default")=={}
    with tempfile.TemporaryDirectory() as t:
        trace_dir=Path(t)
        d=trace_dir/"broker-test"; d.mkdir()
        dump(d/"completion.json",{"usage_reported":True,"captured_exchanges":1,
                                  "prompt_tokens":2460,"completion_tokens":4096})
        row={"calls":1,"prompt_tokens":2460,"completion_tokens":4096}
        state={"usage_by_role":{"planner":row}}
        report={"usage_by_role":{"_total":row}}
        assert usage_rollup_evidence(trace_dir,state,report)["status"]=="PASS"
        report={"usage_by_role":{"_total":{**row,"calls":2,"prompt_tokens":4920}}}
        assert usage_rollup_evidence(trace_dir,state,report)["status"]=="FAIL"
    matrix=json.loads(MATRIX.read_text())
    assert len(select_cases(matrix,"both"))==len(matrix)
    assert {c["provider"] for c in select_cases(matrix,"ollama")}=={"ollama"}
    assert {c["provider"] for c in select_cases(matrix,"openai")}=={"openai"}
    assert len(select_cases(matrix,"ollama"))+len(select_cases(matrix,"openai"))==len(matrix)
    assert local_url("http://127.0.0.1:11435/")=="http://127.0.0.1:11435"
    for invalid_url in ("https://127.0.0.1:11435","http://example.org:11435",
                        "http://127.0.0.1:11435/path","http://user@127.0.0.1:11435"):
        try: local_url(invalid_url)
        except ValueError: pass
        else: raise AssertionError("non-local Ollama URL admitted")
    witness={"engine_done":True,"oracle_status":"PASS","trace_ok":True,
             "route_status":"PASS","usage_status":"PASS","negative_status":"PASS","gateway_status":"NOT_APPLICABLE"}
    assert qualification_status(witness)
    assert not qualification_status({**witness,"negative_status":"NOT_RUN"})
    assert not qualification_status({**witness,"route_status":"NOT_RUN"})
    assert not qualification_status({**witness,"usage_status":"FAIL"})
    with tempfile.TemporaryDirectory() as t:
        trace_dir=Path(t)
        assert route_evidence(trace_dir,"ollama","qwen3:4b","json_patch",0,False)=="NOT_RUN"
        d=trace_dir/"broker-test"; d.mkdir()
        (d/"exchanges.jsonl").write_text("{}\n")
        intent={"provider":"ollama","model":"qwen3:4b","correlation":{"operation":"ask","step_id":"__ask__"}}
        dump(d/"intent.json",intent)
        assert route_evidence(trace_dir,"ollama","qwen3:4b","json_patch",0,False)=="NOT_RUN"
        assert route_evidence(trace_dir,"ollama","qwen3:4b","json_patch",0,True)=="FAIL"
        intent["correlation"]={"operation":"step","step_id":"implement"}
        dump(d/"intent.json",intent)
        assert route_evidence(trace_dir,"ollama","qwen3:4b","json_patch",0,True)=="PASS"
        assert route_evidence(trace_dir,"openai",MODEL,"json_patch",0,True)=="FAIL"
    assert limits("5","1.25")["total"]==4_000_000
    base={"model":MODEL,"messages":[{"role":"user","content":"test"}],"max_tokens":4096}
    assert validate_request(dict(base))["service_tier"]=="default"
    for bad in ({"model":"other"},{"n":2},{"stream":True},{"max_tokens":9000},
                {"tools":[{"type":"web_search"}]},{"service_tier":"priority"}):
        try: validate_request({**base,**bad})
        except ValueError: pass
        else: raise AssertionError("budget validation failed")
    with tempfile.TemporaryDirectory() as t:
        b=Budget(Path(t)/"ledger.jsonl",{"total":RESERVE*2,"prequal":RESERVE,
                 "main":RESERVE,"unallocated":0})
        try: b.begin_case("main","forbidden",1)
        except RuntimeError: pass
        else: raise AssertionError("main must not precede gate")
        b.begin_case("prequal","p",2)
        assert b.reserve(b"x",b"x")==1
        assert b.reserve(b"x",b"x") is None
        assert b.halted and b.spent["prequal"]==RESERVE
        # Exercise the actual relay HTTP admission, with a halted budget.
        # Neither an unsupported model nor a refused budget can reach upstream.
        with relay(b,"synthetic-unused-key") as (url,token):
            for body,expected in (({**base,"model":"other"},400),(base,429)):
                req=urllib.request.Request(url+"/chat/completions",
                    data=json.dumps(body).encode(),headers={"Authorization":"Bearer "+token,
                    "Content-Type":"application/json"})
                try: urllib.request.build_opener(urllib.request.ProxyHandler({})).open(req,timeout=5)
                except urllib.error.HTTPError as e: assert e.code==expected
                else: raise AssertionError("relay should refuse")
        assert b.seq==1
    print("NF_R6_CAMPAIGN_GUARD_OK")


def budget_report(budget, fx):
    rows=[json.loads(line) for line in budget.path.read_text().splitlines()]
    result={}
    for phase in ("prequal","main"):
        ids={r["id"] for r in rows if r.get("kind")=="reserve_before_send" and r["phase"]==phase}
        settled=[r for r in rows if r.get("kind")=="upstream_result" and r["id"] in ids
                 and not r["unknown"] and r.get("usage")]
        pt=sum(r["usage"]["prompt_tokens"] for r in settled)
        ct=sum(r["usage"]["completion_tokens"] for r in settled)
        # SDK's listed tariff, no cache discount. Not an invoice.
        upper=Decimal(pt)*Decimal("0.25")+Decimal(ct)
        estimate=Decimal(pt)*Decimal("0.15")+Decimal(ct)*Decimal("0.60")
        unknown=len(ids)-len(settled)
        result[phase]={"requests_reserved":len(ids),"requests_observed":len(settled),
            "unresolved":unknown,"input_tokens":pt,"output_tokens":ct,
            "estimated_sdk_no_cache_microusd":str(estimate),
            "conservative_observed_plus_unknown_microusd":str(upper+unknown*RESERVE),
            "reserved_microusd":budget.spent[phase],
            "reserved_eur_at_confirmed_ceiling":str(Decimal(budget.spent[phase])*Decimal(fx)/1_000_000)}
    return result


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--self-test",action="store_true")
    ap.add_argument("--crash-self-test",type=Path,help="offline crash witness against an already-built CLI")
    ap.add_argument("--execute",action="store_true",help="actually run offline and local tests")
    ap.add_argument("--allow-paid",action="store_true",help="explicitly allow OpenAI after applicable prequalification")
    ap.add_argument("--provider-scope",choices=("both","ollama","openai"),default="both")
    ap.add_argument("--ollama-timeout-ms",type=int,default=240000,help="host-only direct inference timeout, 120000..300000")
    ap.add_argument("--ollama-reasoning",choices=("none","default"),default="none",help="disable thinking or retain provider default; local-only")
    ap.add_argument("--planning-wire",choices=("compact","legacy"),default="compact",
                    help="explicit plan/review transport profile; compact is a candidate")
    ap.add_argument("--prequal-only",action="store_true",help="stop after prequalification, never run main")
    ap.add_argument("--out",type=Path)
    ap.add_argument("--ollama-model",help="installed local-only model with native tool support")
    ap.add_argument("--ollama-url",default="http://127.0.0.1:11434",help="dedicated IPv4 loopback Ollama instance")
    ap.add_argument("--budget-eur",default="5")
    ap.add_argument("--eur-per-usd-all-in",help="verified ceiling including tax and exchange fees")
    ap.add_argument("--confirm-tariff",action="store_true",help="operator verified pinned model/rates and standard tier")
    ap.add_argument("--confirm-local-only",action="store_true",help="Ollama no-cloud, isolated disposable environment")
    args=ap.parse_args()
    if args.self_test: self_test(); return 0
    if args.crash_self_test:
        os.umask(0o077)
        with tempfile.TemporaryDirectory(prefix="nf-r6-crash-") as t:
            proof=crash_probe(Path(t),args.crash_self_test.resolve())
            print(json.dumps(proof,indent=2))
            if proof["ok"]: print("NF_R6_CRASH_TRACE_OK")
            return 0 if proof["ok"] else 2
    matrix=json.loads(MATRIX.read_text())
    cases=select_cases(matrix,args.provider_scope)
    selected_providers=sorted({c["provider"] for c in cases})
    effective_matrix={"provider_scope":args.provider_scope,"planning_wire":args.planning_wire,
                      "scenarios":cases}
    effective_matrix_sha256=hashlib.sha256(json.dumps(effective_matrix,sort_keys=True,
        separators=(",",":"),ensure_ascii=False).encode()).hexdigest()
    needs_local="ollama" in selected_providers
    if not 120000<=args.ollama_timeout_ms<=300000:
        ap.error("--ollama-timeout-ms outside 120000..300000")
    if not args.execute:
        print(json.dumps({"dry_run":True,"paid_model":MODEL,"reserve_microusd_per_send":RESERVE,
                          "budget_eur":args.budget_eur,"provider_scope":args.provider_scope,
                          "effective_matrix_sha256":effective_matrix_sha256,"scenarios":cases},ensure_ascii=False,indent=2))
        return 0
    if not args.out:
        ap.error("--out required")
    if needs_local and (not args.ollama_model or not args.confirm_local_only):
        ap.error("Ollama scope requires --ollama-model and --confirm-local-only")
    if args.provider_scope=="openai" and not args.allow_paid:
        ap.error("OpenAI scope requires --allow-paid")
    if args.provider_scope=="ollama" and args.allow_paid:
        ap.error("Ollama-only scope cannot authorize paid requests")
    try: ollama_url=local_url(args.ollama_url)
    except ValueError as exc: ap.error(str(exc))
    if args.allow_paid and (not args.confirm_tariff or not args.eur_per_usd_all_in or not os.environ.get("OPENAI_API_KEY")):
        ap.error("paid requires tariff confirmation, all-in FX and OPENAI_API_KEY")
    caps=limits(args.budget_eur,args.eur_per_usd_all_in) if args.allow_paid else None
    if git("status","--porcelain","--untracked-files=no"):
        ap.error("tracked worktree must be clean")
    out=args.out.resolve()
    if out==ROOT or ROOT in out.parents: ap.error("output must be outside repository")
    os.umask(0o077)
    out.mkdir(mode=0o700,parents=True,exist_ok=False)
    env=clean_env()
    dump(out/"effective_matrix.json",effective_matrix)
    summary={"schema":"nimfactory.m12-campaign/0.1","code_sha":git("rev-parse","HEAD"),
             "matrix_sha256":hashlib.sha256(MATRIX.read_bytes()).hexdigest(),
             "effective_matrix_sha256":effective_matrix_sha256,
             "ollama_reasoning":args.ollama_reasoning if needs_local else None,
             "planning_wire":args.planning_wire,
             "protocol_sha256":hashlib.sha256(PROTOCOL.read_bytes()).hexdigest(),
             "budget_eur":args.budget_eur,"eur_per_usd_all_in":args.eur_per_usd_all_in,
             "caps_microusd":caps,"cases":[],"gate":"blocked",
             "provider_scope":args.provider_scope,"selected_providers":selected_providers,
             "excluded_scenarios":[c["id"] for c in matrix if c not in cases],
             "qualified_prequal_providers":[],"full_matrix_qualified":False,
             "local_direct_timeout_ms":args.ollama_timeout_ms if needs_local else None}
    def save(): dump(out/"summary.json",summary)
    save()
    # Do not silently downgrade sandbox or toolchains.
    for name in ("nim","go","python3","bwrap","git"):
        if not shutil.which(name): summary["blocker"]="missing "+name; save(); return 2
    probe=out/"probe"; probe.mkdir()
    with tempfile.TemporaryDirectory(dir=out) as tmp:
        if subprocess.run(sandbox_prefix(probe,Path(tmp))+["/usr/bin/python3","-c","print(42)"],
                          env=env,capture_output=True,timeout=30).returncode:
            summary["blocker"]="external oracle sandbox unavailable"; save(); return 2
    self_test()
    # Dependencies must be present at their pins before the offline tests.
    if not (ROOT/"vendor/NimAgentLibrary/src").is_dir():
        summary["blocker"]="fetch pinned SDK first: bash scripts/fetch_sdk.sh"; save(); return 2
    env["NIMFACTORY_REQUIRE_CHROMIUM"]="1"
    # Preserve the invoking Python environment instead of resolving its symlink.
    env.setdefault("NIMFACTORY_CHROMIUM_PYTHON",sys.executable)
    offline=[["bash","scripts/test_vendor_pins.sh"],["python3","scripts/qualify_agent_profiles.py"],
             ["python3","scripts/verify_profile_lock.py","--self-test"],
             ["bash","scripts/test_wave_a.sh"],["bash","scripts/test_wave_b_m1.sh"]]
    for i,cmd in enumerate(offline):
        rc=run_logged(cmd,env,out/("offline-"+str(i)+".log"),timeout=7200)
        if rc: summary["blocker"]="offline step "+str(i); save(); return 2
    wave=(out/"offline-4.log").read_text(errors="replace")
    if not all(marker in wave for marker in ("NF_R0B_TRACE_RECONCILIATION_OK","NF_R0B_NATIVE_TRACE_OK",
            "NF_R6_STUDIO_CHROMIUM_RUN_OK","WAVE_B_M1_OK")):
        summary["blocker"]="mandatory R0b/Studio witnesses absent"; save(); return 2
    summary["offline_ok"]=True; save()
    if needs_local:
        # Confirm actual Ollama model already installed; no pull/cloud fallback.
        if "cloud" in args.ollama_model.lower():
            summary["blocker"]="cloud model forbidden"; save(); return 2
        try:
            with urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect()).open(ollama_url+"/api/tags",timeout=10) as response:
                tags=json.load(response)
            model=next(m for m in tags["models"] if m.get("name")==args.ollama_model or m.get("model")==args.ollama_model)
            if not model.get("digest"): raise ValueError("missing model digest")
            summary["ollama_model"]={"name":args.ollama_model,"digest":model["digest"],"url":ollama_url}
        except Exception:
            summary["blocker"]="local Ollama model not available"; save(); return 2
    binary=out/"nimfactory"
    if run_logged(["nim","c","-d:release","-d:ssl","--hints:off","--path:src",
                   "--path:vendor/NimAgentLibrary/src","-o:"+str(binary),"src/nimfactory_cli.nim"],
                  env,out/"build.log",timeout=1800):
        summary["blocker"]="CLI build failed"; save(); return 2
    summary["binary_sha256"]=hashlib.sha256(binary.read_bytes()).hexdigest()
    summary["crash_probe"]=crash_probe(out,binary); save()
    if not summary["crash_probe"]["ok"]:
        summary["blocker"]="interruption witness not demonstrated"; save(); return 2
    def run_case(c, gw=None, budget=None):
        row=execute_case(c,out,binary,args.ollama_model,gw,budget,ollama_url,
                         args.ollama_timeout_ms,args.ollama_reasoning,args.planning_wire)
        summary["cases"].append(row)
        if budget is not None:
            summary["reserved_microusd"]=dict(budget.spent)
            summary["budget_observed"]=budget_report(budget,args.eur_per_usd_all_in)
        save()
        return row

    def prequal(provider, gw=None, budget=None):
        expected=[c for c in cases if c["phase"]=="prequal" and c["provider"]==provider]
        if not expected:
            summary["blocker"]="no prequalification cases for "+provider; save(); return False
        for c in expected:
            row=run_case(c,gw,budget)
            if not row["qualified"] or (budget is not None and budget.halted):
                summary["blocker"]=provider+" prequalification "+c["id"]; save(); return False
        summary["qualified_prequal_providers"].append(provider); save()
        return True

    def main_campaign(gw=None,budget=None):
        if sorted(summary["qualified_prequal_providers"])!=selected_providers:
            summary["blocker"]="selected provider gates incomplete"; save(); return 2
        summary["gate"]="prequalification_pass"; save()
        shutil.copyfile(out/"summary.json",out/"prequalification.json")
        if args.prequal_only: return 0
        if budget is not None:
            budget.unlock_main(hashlib.sha256((out/"prequalification.json").read_bytes()).hexdigest())
        main_cases=[c for c in cases if c["phase"]=="main"]
        for c in main_cases:
            row=run_case(c,gw,budget)
            if (row["false_done"] or not row["trace_ok"] or row["gateway_status"]=="FAIL"
                    or row["route_status"]=="FAIL" or row["usage_status"]=="FAIL"
                    or (row["engine_done"] and row["usage_status"]!="PASS")
                    or (budget is not None and budget.halted)):
                summary["blocker"]="main safety/trace gate "+c["id"]; save(); return 2
        main_rows=[r for r in summary["cases"] if r["phase"]=="main"]
        summary["gate"]="campaign_finished"
        summary["qualified_main"]=sum(r["qualified"] for r in main_rows)
        summary["main_total"]=len(main_cases)
        summary["all_main_qualified"]=bool(main_cases) and summary["qualified_main"]==len(main_cases)
        summary["full_matrix_qualified"]=args.provider_scope=="both" and summary["all_main_qualified"]
        save()
        return 0 if summary["all_main_qualified"] else 3

    if needs_local and not prequal("ollama"):
        return 2
    # Preserve the previous default: both without paid authorisation only
    # performs local prequalification, never claims the combined gate.
    if args.provider_scope=="both" and not args.allow_paid:
        summary["gate"]="local_pass_paid_not_authorized"; save(); return 0
    if args.provider_scope=="ollama":
        return main_campaign()
    # Availability check only, no inference, no redirection or ambient proxy.
    try:
        req=urllib.request.Request("https://api.openai.com/v1/models/"+MODEL,
            headers={"Authorization":"Bearer "+os.environ["OPENAI_API_KEY"]})
        opener=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
        with opener.open(req,timeout=15) as response:
            if json.load(response).get("id")!=MODEL: raise ValueError()
    except Exception:
        summary["blocker"]="pinned OpenAI model unavailable"; save(); return 2
    budget=Budget(out/"gateway.jsonl",caps)
    with relay(budget,os.environ["OPENAI_API_KEY"]) as gw:
        if not prequal("openai",gw,budget): return 2
        return main_campaign(gw,budget)


if __name__=="__main__":
    raise SystemExit(main())
