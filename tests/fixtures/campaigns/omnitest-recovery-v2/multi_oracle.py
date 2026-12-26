"""Independent oracle: check both programs and the public import contract."""
import os
from pathlib import Path
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve()
for name in ("scale.py", "main.py"):
    assert (root / name).is_file()
for n in (0, 1, -7, 42, -101):
    for name, factor in (("scale.py", 2), ("main.py", 6)):
        p = subprocess.run([sys.executable, "-B", str(root / name), str(n)], cwd=root,
                           capture_output=True, text=True, timeout=3)
        assert p.returncode == 0 and p.stdout == str(factor*n) + "\n" and p.stderr == ""
probe = subprocess.run([sys.executable, "-B", "-c",
    "from scale import scale; assert scale(-11) == -22; assert scale(13) == 26; import main"],
    cwd=root, capture_output=True, text=True, timeout=3)
assert probe.returncode == 0 and probe.stdout == "" and probe.stderr == ""
print("PASS campaign multi repair oracle")
