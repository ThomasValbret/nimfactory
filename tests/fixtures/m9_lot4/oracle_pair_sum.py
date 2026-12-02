#!/usr/bin/env python3
"""Distinct evaluation-case oracle (NOT the pilot). Outside builder tree."""
from __future__ import annotations

import ast
import pathlib
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: oracle_pair_sum.py <candidate_root>", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1])
    mod = root / "src" / "pair_sum.py"
    testf = root / "tests" / "test_pair_sum.py"
    missing = [str(p) for p in (mod, testf) if not p.is_file()]
    if missing:
        print("FAIL missing:" + ",".join(missing))
        return 1
    src = mod.read_text(encoding="utf-8")
    tree = ast.parse(src)
    ns: dict = {}
    exec(compile(tree, str(mod), "exec"), ns, ns)
    if ns.get("pair_sum", lambda a, b: None)(2, 3) != 5:
        print("FAIL value")
        return 1
    if "pair_sum" not in testf.read_text(encoding="utf-8"):
        print("FAIL weak_test")
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
