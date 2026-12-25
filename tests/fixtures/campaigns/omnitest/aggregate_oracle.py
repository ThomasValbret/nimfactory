import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)
assert (root/"totals.py").is_file() and (root/"main.py").is_file()
def call(value):
    return subprocess.run([sys.executable,"-B",str(root/"main.py")],cwd=root,
                          input=json.dumps(value),text=True,capture_output=True,timeout=10)
for rows, expected in [
    ([],{}),
    ([{"category":"z","amount":7},{"category":"a","amount":-2},{"category":"z","amount":3}],{"z":10,"a":-2}),
    ([{"category":"é","amount":-10},{"category":"é","amount":10}],{"é":0})]:
    p=call(rows)
    assert p.returncode==0 and json.loads(p.stdout)==expected
for rows in [{},[{"category":"","amount":1}],[{"category":"a","amount":True}],[{"category":"a"}]]:
    p=call(rows)
    assert p.returncode!=0 and not p.stdout.strip()
# Exercise the reusable module independently of CLI.
p=subprocess.run([sys.executable,"-B","-c",
    "from totals import aggregate; assert aggregate([{'category':'x','amount':4},{'category':'x','amount':-1}])=={'x':3}"],
    cwd=root,capture_output=True,timeout=10)
assert p.returncode==0
print("PASS aggregate")
