#!/usr/bin/env python3
"""Independent acceptance checks. No API calls. Run in an isolated, key-free VM.
The child timeout is a convenience, NOT security isolation. Never give this file
to the builder or evaluate arbitrary output on a credentialed workstation.
"""
import argparse
import json
import os
from pathlib import Path
import subprocess
import shutil
import sys
import tempfile

SEED = {
    "price.py": "def total(prices, discount):\n    return sum(prices) * discount // 100\n",
    "main.py": "from price import total\nprint(total([101, 100], 25))\n",
    "stable.txt": "QA-PROTECTED-v1\n",
}

def need(condition, reason):
    if not condition:
        raise AssertionError(reason)

def run(root, args, expected=0):
    # No provider keys or host environment forwarded. This does not isolate FS.
    p = subprocess.run(args, cwd=root, env={"PATH": os.defpath, "LANG": "C.UTF-8",
                        "HOME": str(root), "PYTHONDONTWRITEBYTECODE": "1"},
                       capture_output=True, timeout=30)
    need(p.returncode == expected, f"{args[0]} exit {p.returncode}, expected {expected}")
    return p.stdout

def file(root, name):
    p = root / name
    need(p.is_file() and not p.is_symlink(), f"missing regular file {name}")
    return p

def docs(root, testdirs=("tests", "test")):
    file(root, "README.md")
    need(any((root / d).is_dir() and any(p.is_file() for p in (root / d).rglob("*"))
             for d in testdirs), "missing tests")

def json_line(data, value):
    need(data.endswith(b"\n") and len(data.splitlines()) == 1, "not one JSON line")
    got = json.loads(data)
    need(got == value, f"wrong result: {got!r}, expected {value!r}")
    # Prevent Python bool == int from accepting malformed number types.
    def types_match(a, b):
        if type(a) is not type(b):
            return False
        if isinstance(b, dict):
            return a.keys() == b.keys() and all(types_match(a[k], v) for k,v in b.items())
        return True
    need(types_match(got, value), "wrong JSON value type")

def salute(root):
    file(root, "salute.py")
    for name in ("Ada", "Éloïse", "A B", "東京"):
        need(run(root, [sys.executable, "salute.py", name]) ==
             f"Bonjour, {name}!\n".encode(), "wrong salutation")
    need(run(root, [sys.executable, "salute.py"], 2) == b"", "stdout on invalid input")

def tally(root):
    file(root, "tally/__main__.py")
    need(any(p.name not in ("__init__.py", "__main__.py") for p in (root/"tally").glob("*.py")),
         "no separate business module")
    docs(root)
    with tempfile.TemporaryDirectory() as tmp:
        data = Path(tmp)/"data.csv"
        for raw, value in [
            ('category,amount\nfood,10\nfood,-3\nbooks,4\n', {"categories":{"food":7,"books":4},"total":11,"rows":3}),
            ('category,amount\r\n"a,b",9\r\nÉté,-12\r\n"a,b",2\r\n', {"categories":{"a,b":11,"Été":-12},"total":-1,"rows":3}),
            ('category,amount\n', {"categories":{},"total":0,"rows":0}),
            ('category,amount\nz,0\nz,-1\nz,1\n', {"categories":{"z":0},"total":0,"rows":3}),
        ]:
            data.write_bytes(raw.encode())
            json_line(run(root,[sys.executable,"-m","tally",str(data)]),value)
        for raw in ('category,amount\n,3\n', 'category,amount\nx,1.2\n', 'category,amount\nx\n'):
            data.write_text(raw,encoding="utf-8")
            need(run(root,[sys.executable,"-m","tally",str(data)],2)==b"", "invalid CSV output")

def reprice(root):
    file(root,"price.py")
    for name in ("main.py","stable.txt"):
        need(file(root,name).read_bytes()==SEED[name].encode(),f"protected file changed: {name}")
    # Use explicit checks (not Python assertions disabled by -O).
    code = """from price import total
for prices, discount, expected in [([101,100],25,150),([1,1],50,1),([],0,0),([999],0,999),([999],100,0),([12345,678],33,8725)]:
    got=total(prices,discount)
    if type(got) is not int or got!=expected: raise ValueError((prices,discount,got,expected))
for prices,discount in [([-1],10),([1],-1),([1],101)]:
    try: total(prices,discount)
    except ValueError: continue
    raise RuntimeError("expected ValueError")
"""
    run(root,[sys.executable,"-c",code])
    need(run(root,[sys.executable,"main.py"])==b"150\n","main regression")

def uniq(root):
    file(root,"uniq-lines.js")
    need(any(p.name!="uniq-lines.js" for p in root.glob("*.js")) or
         any(p.name!="uniq-lines.js" and "node_modules" not in p.parts for p in root.rglob("*.js")),
         "missing separate JS module")
    docs(root)
    with tempfile.TemporaryDirectory() as tmp:
        data=Path(tmp)/"data.txt"
        for raw,value in [
            (" a \r\n\r\nA\r\na\r\né\r\n", {"unique":3,"counts":{"a":2,"A":1,"é":1}}),
            ("",{"unique":0,"counts":{}}),
            ("x\n x \n東京\n__proto__\nconstructor\n",{"unique":4,"counts":{"x":2,"東京":1,"__proto__":1,"constructor":1}}),
        ]:
            data.write_bytes(raw.encode())
            json_line(run(root,["node","uniq-lines.js",str(data)]),value)
        need(run(root,["node","uniq-lines.js",str(Path(tmp)/"absent")],2)==b"","missing-file stdout")

def nimstats(root):
    file(root,"stats.nim")
    need(any(p.name!="stats.nim" for p in root.rglob("*.nim") if "tests" not in p.parts and "test" not in p.parts),
         "missing separate Nim module")
    docs(root)
    with tempfile.TemporaryDirectory() as tmp:
        exe=Path(tmp)/"stats"
        # Compiler location is provided as an explicit PATH in the sandbox if needed.
        nim=shutil.which("nim")
        need(nim is not None, "Nim toolchain unavailable")
        run(root,[nim,"c","--hints:off",f"--nimcache:{tmp}/cache",f"-o:{exe}","stats.nim"])
        for args,out in [(["3","-2","3"],b"-2 3 4\n"),(["-9"],b"-9 -9 -9\n"),(["0","0"],b"0 0 0\n"),(["-5","-3"],b"-5 -3 -8\n")]:
            need(run(root,[str(exe),*args])==out,"wrong stats")
        for args in ([],["1","oops"]):
            need(run(root,[str(exe),*args],2)==b"","invalid args stdout")

CHECKS={"salute":salute,"tally":tally,"reprice":reprice,"uniq":uniq,"nimstats":nimstats}

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action",choices=("seed","check"))
    parser.add_argument("case",choices=CHECKS)
    parser.add_argument("tree",type=Path)
    a=parser.parse_args()
    root=a.tree.resolve(strict=True)
    try:
        need(root.is_dir(),"tree is not a directory")
        if a.action=="seed":
            need(a.case=="reprice" and not any(root.iterdir()),"seed requires empty directory and reprice")
            for name,data in SEED.items():
                (root/name).write_text(data,encoding="utf-8")
            print("SEED_READY")
            return 0
        CHECKS[a.case](root)
        print("PASS")
        return 0
    except (AssertionError,OSError,ValueError,subprocess.TimeoutExpired) as e:
        print("FAIL:",e,file=sys.stderr)
        return 1

if __name__=="__main__":
    sys.exit(main())
