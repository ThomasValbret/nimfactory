"""Exact post-assembly corrections; excluded from the delivered candidate."""
from pathlib import Path
import subprocess
import sys
root = Path(sys.argv[1])
changed = []

def edit(path, old, new):
    p = root/path
    text = p.read_text()
    assert text.count(old) == 1, (path, old[:100], text.count(old))
    p.write_text(text.replace(old,new))
    if path not in changed: changed.append(path)

# The native fixture must represent a versioned admitted mandate, as the engine
# does. The original test comparisons remain strict; no assertion is removed.
edit("tests/project/test_verifier_repair.nim",
     '  for s in steps: doc.mandates[s.mandateKey] = raw["mandate_sketch"].copy()\n',
     '  for s in steps:\n    doc.mandates[s.mandateKey] = raw["mandate_sketch"].copy()\n    doc.mandates[s.mandateKey]["plan_version"] = %1\n')
subprocess.run(["git","diff","--check"],cwd=root,check=True)
subprocess.run(["git","add","--",*changed],cwd=root,check=True)
