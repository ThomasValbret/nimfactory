#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
nim c -d:ssl -d:release --hints:off -o:build/nf src/nf.nim
python3 tests/test_builder.py "$PWD/build/nf"

nim c -r -d:release --hints:off -o:build/test_store tests/test_store.nim
nim c -d:release --hints:off -o:build/nfstudio src/nfstudio.nim
if command -v xvfb-run >/dev/null && command -v xauth >/dev/null; then
  python3 - <<'PYCODE'
import os
import subprocess
from tempfile import TemporaryDirectory
with TemporaryDirectory() as root:
    subprocess.run(["xvfb-run","-a","-s","-screen 0 1280x800x24 -extension GLX",
                    "build/nfstudio","--smoke"],env=dict(os.environ,NF2_ROOT=root,GSK_RENDERER="cairo"),
                   check=True,timeout=30)
PYCODE
else
  printf '%s\n' 'Studio SKIP : Xvfb et xauth requis'
fi
