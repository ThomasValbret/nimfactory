#!/usr/bin/env python3
from __future__ import annotations
import json, pathlib, subprocess, sys
EXPECTED = {"words": 3, "chars": 14}  # "one two three\n"

def main() -> int:
    if len(sys.argv) < 2:
        print("usage: oracle_synth_holdout.py CANDIDATE_ROOT", file=sys.stderr)
        return 2
    root = pathlib.Path(sys.argv[1])
    synth = root / "synth.py"
    if not synth.is_file():
        print("FAIL missing synth.py")
        return 1
    sample = pathlib.Path(__file__).resolve().parent / "sample_holdout.txt"
    proc = subprocess.run(
        [sys.executable, str(synth), str(sample)],
        capture_output=True, text=True, timeout=20, cwd=str(root),
    )
    if proc.returncode != 0:
        print(f"FAIL exit={proc.returncode}")
        return 1
    lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
    if len(lines) != 1:
        print(f"FAIL lines={len(lines)}")
        return 1
    obj = json.loads(lines[0])
    if obj.get("words") != EXPECTED["words"] or obj.get("chars") != EXPECTED["chars"]:
        print(f"FAIL expected {EXPECTED} got {obj}")
        return 1
    print("PASS")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
