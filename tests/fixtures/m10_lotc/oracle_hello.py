#!/usr/bin/env python3
"""External oracle for M10 Lot C — lives outside the candidate write tree."""
from __future__ import annotations

import pathlib
import sys


def main() -> int:
    if len(sys.argv) < 2:
        print("usage: oracle_hello.py CANDIDATE_ROOT", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1])
    target = root / "hello.txt"
    if not target.is_file():
        print("FAIL missing hello.txt")
        return 1
    body = target.read_text(encoding="utf-8")
    if "Hello" not in body:
        print("FAIL hello.txt must contain Hello")
        return 1
    print("PASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
