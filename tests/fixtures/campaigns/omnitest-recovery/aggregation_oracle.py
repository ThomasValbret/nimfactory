"""Both the public module API and the CLI must work independently."""
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)
program = root / "totals.py"
probe = """
import json, runpy, sys
symbols = runpy.run_path(sys.argv[1])
print(json.dumps(symbols['aggregate'](json.load(sys.stdin))))
"""
for command in ([str(program)], ["-c", probe, str(program)]):
    for rows, expected in (([], {}), ([("é", 4), ("z", -7), ("é", -4)], {"é": 0, "z": -7}),
                           ([("k", -1), ("k", 17)], {"k": 16})):
        data = json.dumps([dict(category=k, amount=v) for k, v in rows])
        p = subprocess.run([sys.executable, "-IB", *command], cwd=root,
                           input=data, text=True, capture_output=True, timeout=6)
        if p.returncode or p.stderr or json.loads(p.stdout) != expected:
            raise SystemExit(1)
print("PASS aggregation")
