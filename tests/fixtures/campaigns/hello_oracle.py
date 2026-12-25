#!/usr/bin/env python3
"""Independent campaign fixture: execute hello.py from NF_CANDIDATE_TREE.

This file lives outside the builder's mutable tree. The campaign runner freezes
its contents before execution. A successful provider response is not evidence.
"""
import os
from pathlib import Path
import subprocess
import sys


def main():
    candidate = os.environ.get("NF_CANDIDATE_TREE")
    if not candidate:
        print("FAIL missing NF_CANDIDATE_TREE", file=sys.stderr)
        return 2
    root = Path(candidate).resolve(strict=True)
    program = root / "hello.py"
    if not program.is_file() or program.is_symlink():
        print("FAIL missing regular hello.py", file=sys.stderr)
        return 1
    try:
        result = subprocess.run([sys.executable, "-I", "-B", str(program)], cwd=root,
                                capture_output=True, timeout=5, check=False)
    except (OSError, subprocess.TimeoutExpired) as error:
        print("FAIL candidate execution: " + str(error), file=sys.stderr)
        return 1
    if result.returncode != 0 or result.stdout != b"bonjour\n" or result.stderr:
        print("FAIL expected exit 0, exact bonjour LF and empty stderr", file=sys.stderr)
        return 1
    print("PASS campaign hello oracle")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
