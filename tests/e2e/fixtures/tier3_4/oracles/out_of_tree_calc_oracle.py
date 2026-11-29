#!/usr/bin/env python3
"""Out-of-tree target-project ckOracle for calculator CLI verification.

Strictly external to any candidate worktree so the builder cannot modify it.
Reads candidate tree directory from argv[1] or NIMFACTORY_CANDIDATE_DIR.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
from pathlib import Path


def main() -> int:
    cand_raw = sys.argv[1] if len(sys.argv) > 1 else os.environ.get("NIMFACTORY_CANDIDATE_DIR", "")
    if not cand_raw:
        print(json.dumps({"ok": False, "error": "candidate_dir_missing"}))
        return 2
    cand_dir = Path(cand_raw)
    entry = cand_dir / "src" / "calc.py"
    if not entry.is_file():
        print(json.dumps({"ok": False, "error": f"missing {entry}"}))
        return 1

    cases = [
        (["add", "7", "5"], "12"),
        (["mul", "6", "7"], "42"),
        (["sub", "19", "4"], "15"),
    ]
    results = []
    for args, expected in cases:
        proc = subprocess.run(
            [sys.executable, str(entry)] + args,
            cwd=str(cand_dir),
            capture_output=True,
            text=True,
            timeout=10,
        )
        got = proc.stdout.strip()
        ok = proc.returncode == 0 and got == expected
        results.append({"args": args, "expected": expected, "got": got, "rc": proc.returncode, "ok": ok})
        if not ok:
            print(json.dumps({"ok": False, "failed_case": results[-1], "results": results}))
            return 1

    print(json.dumps({"ok": True, "results": results}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
