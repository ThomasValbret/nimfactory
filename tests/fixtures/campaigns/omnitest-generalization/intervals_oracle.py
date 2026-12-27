"""Independent behavioral oracle. Never copied into the writable candidate."""
import json
import os
from pathlib import Path
import random
import re
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)
for path in ("intervals.py", "main.py", "test_intervals.py"):
    assert (root / path).is_file() and not (root / path).is_symlink(), path

def run(args, raw=""):
    return subprocess.run([sys.executable, "-B", "-S", *args], cwd=root,
                          input=raw, text=True, capture_output=True, timeout=6)

def reference(items):
    result = []
    for lo, hi in sorted(items):
        if result and lo <= result[-1][1]:
            result[-1][1] = max(result[-1][1], hi)
        else:
            result.append([lo, hi])
    return result

vectors = [[], [[9, 12], [-2, 1], [1, 4], [3, 10]],
           [[1, 2], [3, 4]], [[-8, -8], [-8, -3], [-5, -4]],
           [[3, 4], [1, 2], [2, 3]], [[5, 5], [5, 5]]]
rng = random.Random(27313)
for _ in range(5):
    vectors.append([sorted([rng.randint(-30, 30), rng.randint(-30, 30)])
                    for _ in range(rng.randint(1, 9))])
invalid = [None, {}, [1, 2], [[1]], [[2, 1]], [[True, 4]],
           [[1, False]], [["1", 4]], [[1, 2, 3]], [[1.5, 4]]]

for rows in vectors:
    p = run([str(root/"main.py")], json.dumps(rows))
    assert p.returncode == 0 and not p.stderr and json.loads(p.stdout) == reference(rows), rows
for raw in [json.dumps(rows) for rows in invalid] + ["{"]:
    p = run([str(root/"main.py")], raw)
    assert p.returncode != 0 and p.stdout == "", raw

# Import the reusable API separately and check purity, validation, and no
# mutation. Run one bounded subprocess, not candidate code in the oracle.
probe = """
import copy, json, sys
from intervals import merge_intervals
vectors, expected, invalid = json.load(sys.stdin)
for rows, want in zip(vectors, expected):
    before = copy.deepcopy(rows)
    assert merge_intervals(rows) == want
    assert rows == before
for rows in invalid:
    try:
        merge_intervals(rows)
    except ValueError:
        pass
    else:
        raise AssertionError("invalid input accepted")
"""
p = run(["-c", probe], json.dumps([vectors, [reference(v) for v in vectors], invalid]))
assert p.returncode == 0 and p.stdout == "" and p.stderr == "", "module API"
p = run(["-m", "unittest", "test_intervals.py"])
count = re.search(r"Ran (\d+) tests?", p.stderr + p.stdout)
assert p.returncode == 0 and count and int(count.group(1)) >= 3, "regression tests"
print("PASS intervals oracle")
