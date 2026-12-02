#!/usr/bin/env python3
"""Independent oracle for M9 Lot 4 Qual A/B/C (lives OUTSIDE the builder tree)."""
from __future__ import annotations

import ast
import pathlib
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: oracle_greeter.py <candidate_root>", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1])
    greeter = root / "src" / "greeter.py"
    testf = root / "tests" / "test_greeter.py"
    missing = [str(p) for p in (greeter, testf) if not p.is_file()]
    if missing:
        print("FAIL missing:" + ",".join(missing))
        return 1
    src = greeter.read_text(encoding="utf-8")
    try:
        tree = ast.parse(src)
    except SyntaxError as e:
        print(f"FAIL syntax:{e}")
        return 1
    funcs = [n.name for n in tree.body if isinstance(n, ast.FunctionDef)]
    if "greet" not in funcs:
        print("FAIL missing_func:greet")
        return 1
    ns: dict = {}
    exec(compile(tree, str(greeter), "exec"), ns, ns)
    out = ns["greet"]("Ada")
    if out != "Hello, Ada!":
        print(f"FAIL stdout:{out!r}")
        return 1
    tsrc = testf.read_text(encoding="utf-8")
    if "greet" not in tsrc or "Ada" not in tsrc:
        print("FAIL weak_test")
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
