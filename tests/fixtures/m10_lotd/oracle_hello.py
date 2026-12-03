#!/usr/bin/env python3
"""External oracle for M10 Lot D — lives outside the candidate tree."""
import sys
from pathlib import Path

def main() -> int:
    if len(sys.argv) < 2:
        print("FAIL missing candidate root")
        return 2
    root = Path(sys.argv[1])
    hello = root / "hello.txt"
    if not hello.is_file():
        print("FAIL missing hello.txt")
        return 1
    body = hello.read_text(encoding="utf-8")
    if "Hello" not in body:
        print("FAIL hello.txt content")
        return 1
    print("PASS")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
