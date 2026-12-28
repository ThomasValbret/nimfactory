"""Independent oracle, outside the writable candidate tree."""
import json
import os
from pathlib import Path
import random
import re
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)
for path in ("graph_input.py", "scheduler.py", "main.py", "test_scheduler.py"):
    assert (root / path).is_file() and not (root / path).is_symlink(), path

def run(args, raw=""):
    return subprocess.run([sys.executable, "-B", "-S", *args], cwd=root,
                          input=raw, text=True, capture_output=True, timeout=5)

def reference(graph):
    pending = set(graph)
    result = []
    while pending:
        available = sorted(x for x in pending if not pending.intersection(graph[x]))
        assert available
        task = available[0]
        result.append(task)
        pending.remove(task)
    return result

valid = [{}, {"a": []}, {"z": [], "b": ["z"], "a": []},
         {"d": ["c", "b"], "c": ["a"], "b": ["a"], "a": []},
         {"é": [], "a": [], "0": []}, {"A": [], "a": [], "B": ["a"]}]
rng = random.Random(261228)
for _ in range(8):
    names = [f"task-{n}" for n in range(rng.randint(3, 10))]
    rng.shuffle(names)
    graph = {name: [dep for dep in names[:i] if rng.randrange(3) == 0]
             for i, name in enumerate(names)}
    pairs = list(graph.items())
    rng.shuffle(pairs)
    valid.append(dict(pairs))
invalid = [None, [], {"": []}, {"a": "b"}, {"a": [1]}, {"a": [True]},
           {"a": [""]}, {"a": ["missing"]}, {"a": ["a"]},
           {"a": ["b", "b"], "b": []}]
cycles = [{"a": ["b"], "b": ["a"]},
          {"a": ["b"], "b": ["c"], "c": ["a"], "d": []}]
for graph in valid:
    p = run(["main.py"], json.dumps(graph))
    assert p.returncode == 0 and not p.stderr and json.loads(p.stdout) == reference(graph), graph
for raw in [json.dumps(g) for g in invalid + cycles] + ["{"]:
    p = run(["main.py"], raw)
    assert p.returncode != 0 and p.stdout == "", raw

probe = """
import copy, json, sys
from graph_input import validate_graph
from scheduler import schedule
valid, expected, invalid, cycles = json.load(sys.stdin)
for graph, want in zip(valid, expected):
    before = copy.deepcopy(graph)
    validate_graph(graph)
    assert graph == before
    assert schedule(graph) == want
    assert graph == before
for graph in invalid:
    for fn in (validate_graph, schedule):
        before = copy.deepcopy(graph)
        try:
            fn(graph)
        except ValueError:
            pass
        else:
            raise AssertionError("invalid graph accepted")
        assert graph == before
for graph in cycles:
    before = copy.deepcopy(graph)
    try:
        schedule(graph)
    except ValueError:
        pass
    else:
        raise AssertionError("cycle accepted")
    assert graph == before
"""
p = run(["-c", probe], json.dumps([valid, [reference(g) for g in valid], invalid, cycles]))
assert p.returncode == 0 and p.stdout == "" and p.stderr == "", "module API"
# Enforce the architectural dependency without executing candidate code here.
import ast
tree = ast.parse((root / "scheduler.py").read_text(encoding="utf-8"))
assert any((isinstance(n, ast.ImportFrom) and n.module == "graph_input" and
            any(a.name == "validate_graph" for a in n.names)) or
           (isinstance(n, ast.Import) and any(a.name == "graph_input" for a in n.names))
           for n in ast.walk(tree)), "scheduler must import graph validation"
p = run(["-m", "unittest", "test_scheduler.py"])
count = re.search(r"Ran (\d+) tests?", p.stderr + p.stdout)
assert p.returncode == 0 and count and int(count.group(1)) >= 4, "regression tests"
print("PASS schedule oracle")
