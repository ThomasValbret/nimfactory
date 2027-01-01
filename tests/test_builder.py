import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

nf = sys.argv[1]
env = {k:v for k,v in os.environ.items() if k != "OPENAI_API_KEY"}

def probe(name, args, stdin, stdout, rc=0):
    return {"name": name, "steps": [{"args":args,"stdinHex":stdin.hex(),
                    "stdoutHex":stdout.hex(),"stderrHex":"","exit":rc}]}

def cli(*args, expected=0):
    proc = subprocess.run([nf,*args],text=True,capture_output=True,env=env,timeout=140)
    assert proc.returncode == expected, (args,proc.returncode,proc.stdout[-3500:],proc.stderr[-1500:])
    return json.loads(proc.stdout) if proc.stdout else None

GOOD = '''import std/[strutils,json]
let ignored = %@[1]
discard ignored
while not stdin.endOfFile:
  stdout.write toHex(ord(stdin.readChar()),2).toLowerAscii()
'''
with tempfile.TemporaryDirectory() as t:
    temp = Path(t)
    default = [f"--root:{temp/'state'}"]
    cli("init",*default,"--limit:0")
    checks = [probe("empty",[],b"",b""),probe("binary",[],b"\xff\x01",b"ff01")]
    plan = {"title":"Flux","intent":"Hexadécimal exact","question":"","profile":"nim","entry":"src/main.nim",
            "obligations":["Convertir stdin sans LF"],"work":[{"name":"core","paths":["src/main.nim"],
            "dependencies":[],"objective":"Convertir les octets"}],"probes":checks}
    def files(code, path="src/main.nim"):
        return {"files":[{"path":path,"content":code}]}
    replay = {"plan-0":plan,"code-core":files(GOOD+'stdout.write "\\n"\n'),"repair-1":files(GOOD)}
    (temp/"replay.json").write_text(json.dumps(replay))
    (temp/"oracle.json").write_text(json.dumps([probe("bytes",[],b"\x80\x00A\n",b"8000410a")]))
    args = ["build",*default,"--project:hex","--command:abc","--prompt:Hexadécimal sans LF",
            f"--replay:{temp/'replay.json'}",f"--oracle:{temp/'oracle.json'}"]
    run = cli(*args)
    assert run["status"]=="done"
    assert "repairing" in [e["kind"] for e in run["events"]]
    assert "syntax_normalized" in [e["kind"] for e in run["events"]]
    assert all(c["ok"] and c["phase"]=="release" for c in run["receipt"]["proof"]["independent"])
    assert "model_dispatched" not in [e["kind"] for e in run["events"]]
    assert cli(*args) == run
    cli(*args,"--prompt:autre",expected=2)
    release = temp/"local"
    cli("export",*default,f"--run:{run['run']}",f"--dest:{release}")
    assert subprocess.check_output([release/"bin/app"],input=b"\x80\x00A\n",cwd=temp)==b"8000410a"
    cli("export",*default,f"--run:{run['run']}",f"--dest:{release}",expected=2)

    bad = replay | {"code-core": files(GOOD,"../main.nim")}
    (temp/"bad.json").write_text(json.dumps(bad))
    fail = cli("build",*default,"--project:refus","--command:bad","--prompt:Test",
               f"--replay:{temp/'bad.json'}",expected=3)
    assert fail["status"]=="blocked" and "receipt" not in fail

    wrong = replay | {"repair-1":replay["code-core"]}
    (temp/"wrong.json").write_text(json.dumps(wrong))
    fail = cli("build",*default,"--project:nope","--command:wrong","--prompt:Test",
               f"--replay:{temp/'wrong.json'}",expected=3)
    assert fail["status"]=="failed" and "receipt" not in fail

    contradiction = json.loads(json.dumps(replay))
    contradiction["plan-0"]["probes"][1]["steps"][0]["exit"] = 2
    (temp/"contradiction.json").write_text(json.dumps(contradiction))
    (temp/"authority.json").write_text(json.dumps(checks))
    fail = cli("build",*default,"--project:contradiction","--command:proof","--prompt:Test",
               f"--replay:{temp/'contradiction.json'}",f"--oracle:{temp/'authority.json'}")
    assert fail["status"]=="done"
    assert any(e["kind"]=="oracle_expectations_applied" for e in fail["events"])
    assert all(c["ok"] for c in fail["receipt"]["proof"]["independent"])

    plan["profile"],plan["entry"] = "python","main.py"
    plan["work"][0]["paths"]=["main.py"]
    (temp/"python.json").write_text(json.dumps({"plan-0":plan,"code-core":files(
        "import sys\nsys.stdout.write(sys.stdin.buffer.read().hex())\n","main.py")}))
    def build_project(project):
        return cli("build",*default,f"--project:{project}","--command:p","--prompt:Conversion",
                   f"--replay:{temp/'python.json'}")
    with ThreadPoolExecutor(2) as pool:
        a,b = list(pool.map(build_project,["alpha","beta"]))
    assert all(p["status"]=="done" for p in (a,b)) and a["run"]!=b["run"]
    assert cli("budget",*default)["sends"]==0
    print("BUILDER_OK repair, exact bytes, independent oracle, export, replay, rejection, multiproject")
