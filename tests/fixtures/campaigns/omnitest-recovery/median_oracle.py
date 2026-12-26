"""Independent checks for odd, even, negative, duplicated and invalid inputs."""
import os
from pathlib import Path
from statistics import median
import subprocess
import sys

root = Path(os.environ["NF_CANDIDATE_TREE"]).resolve(strict=True)

def run(*args):
    return subprocess.run([sys.executable, "-IB", str(root / "main.py"), *map(str, args)],
                          cwd=root, capture_output=True, timeout=4)

for values in ([9, -1, 0, 3], [4, 4, 4, 8], [-15, -3, -9], [42], [-3, -4]):
    for opts, expected in (([], sum(values)), (["--median"], median(values))):
        result = run(*opts, *values)
        if result.returncode or float(result.stdout) != expected:
            raise SystemExit(1)
for argv in ([], ["--median"], ["--median", "1.5"], ["1", "x"]):
    result = run(*argv)
    if result.returncode != 2 or result.stdout:
        raise SystemExit(1)
print("PASS median")
