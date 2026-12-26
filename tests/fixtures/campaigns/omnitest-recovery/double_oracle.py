"""Probe values absent from the model's checks on the delivered tree."""
import os
from pathlib import Path
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)
for value in (0, 7, -13, 123456789):
    p = subprocess.run([sys.executable, "-IB", str(root / "double.py"), str(value)],
                       cwd=root, capture_output=True, timeout=5)
    if p.returncode or p.stdout != f"{2 * value}\n".encode() or p.stderr:
        raise SystemExit(1)
print("PASS double")
