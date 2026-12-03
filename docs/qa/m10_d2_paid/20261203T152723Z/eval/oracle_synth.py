#!/usr/bin/env python3
"""Oracle externe M10 D2 — hors arbre candidat. Entrée de référence dans eval/."""
from __future__ import annotations
import json, pathlib, subprocess, sys, tempfile

EXPECTED = {"words": 4, "chars": 23}  # "alpha beta gamma delta\n"

def main() -> int:
    if len(sys.argv) < 2:
        print("usage: oracle_synth.py CANDIDATE_ROOT", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1])
    synth = root / "synth.py"
    if not synth.is_file():
        print("FAIL missing synth.py")
        return 1
    sample = pathlib.Path(__file__).resolve().parent / "sample.txt"
    if not sample.is_file():
        print("FAIL missing eval/sample.txt")
        return 1
    try:
        proc = subprocess.run(
            [sys.executable, str(synth), str(sample)],
            capture_output=True, text=True, timeout=20, cwd=str(root),
        )
    except Exception as e:
        print(f"FAIL exec: {e}")
        return 1
    if proc.returncode != 0:
        print(f"FAIL exit={proc.returncode} stderr={proc.stderr[:200]!r}")
        return 1
    lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    if len(lines) != 1:
        print(f"FAIL expected exactly 1 JSON line, got {len(lines)}: {proc.stdout!r}")
        return 1
    try:
        obj = json.loads(lines[0])
    except Exception as e:
        print(f"FAIL json: {e}")
        return 1
    if obj.get("words") != EXPECTED["words"] or obj.get("chars") != EXPECTED["chars"]:
        print(f"FAIL expected {EXPECTED} got {obj}")
        return 1
    print("PASS")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
