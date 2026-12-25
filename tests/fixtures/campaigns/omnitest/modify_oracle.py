import os
from pathlib import Path
import subprocess
import sys

root=Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)
def run(*args):
    return subprocess.run([sys.executable,"-B",str(root/"main.py"),*args],cwd=root,
                          text=True,capture_output=True,timeout=10)
for args, expected in [(("2","-4","10"),8),(("0",),0),
                        (("--median","8","-1","3"),3),
                        (("--median","2","9"),5.5),
                        (("--median","-8","-3"),-5.5)]:
    p=run(*args)
    assert p.returncode==0 and float(p.stdout.strip())==expected
for args in [(),("x",),("--median",),("--median","x")]:
    assert run(*args).returncode!=0
p=subprocess.run([sys.executable,"-B","-c","from stats import total; assert total([4,-2,7])==9"],
                 cwd=root,capture_output=True,timeout=10)
assert p.returncode==0
print("PASS modify")
