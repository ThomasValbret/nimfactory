"""Qualification payante d'un amendement sur la mission nim-bytes déjà livrée."""
import argparse
import json
from pathlib import Path
import subprocess
import time

parser = argparse.ArgumentParser()
parser.add_argument("--binary", required=True, type=Path)
parser.add_argument("--root", required=True, type=Path)
args = parser.parse_args()
root = args.root.resolve()
first = json.loads((root / "nim-bytes-result.json").read_text())
assert first["status"] == "done"
oracle = root / "amend-oracle.json"
oracle.write_text(json.dumps([{"name":"uppercase_and_no_lf",
    "steps":[{"args":[],"stdinHex":"80ff0a","stdoutHex":b"80FF0A".hex(),"stderrHex":"","exit":0},
             {"args":[],"stdinHex":"","stdoutHex":"","stderrHex":"","exit":0}]}]))
def command(*words):
    finished = subprocess.run([str(args.binary.resolve()), *words, f"--root:{root}"],
                              capture_output=True,text=True,timeout=900)
    return finished.returncode, json.loads(finished.stdout) if finished.stdout else {"error":finished.stderr[:500]}

started = time.monotonic()
code, final = command("amend",f"--run:{first['run']}","--command:amend-uppercase-1",
    "--budget:1800000",f"--oracle:{oracle}",
    "--prompt:Amende le projet existant. L'hexadécimal doit désormais être en majuscules. Conserve la lecture binaire de stdin, le statut réussi pour un flux vide et l'absence de LF en sortie.")
final["qualification"]={"seconds":round(time.monotonic()-started,3),"rc":code}
if final.get("status") == "done":
    rc, _ = command("export",f"--run:{final['run']}",f"--dest:{root/'export-amend-uppercase'}")
    assert rc == 0
    assert subprocess.check_output([(root/"export-amend-uppercase"/"bin/app")],input=b"\xff") == b"FF"
    assert subprocess.check_output([(root/"export-nim-bytes"/"bin/app")],input=b"\xff") == b"ff"
(root / "amend-uppercase-result.json").write_text(json.dumps(final,ensure_ascii=False,indent=2))
print("Amendement",final.get("status"),final["qualification"])
