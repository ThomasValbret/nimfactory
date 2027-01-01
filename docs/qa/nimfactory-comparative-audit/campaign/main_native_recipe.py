"""Known-good output and single-byte changes. Exact oracle run from Python, outside the verifier."""
from main_native import *
import shutil
shutil.copy2(C/'main_native_recipe.nim',S/'build')
if run('recipe-probe-build-v2',nim+' -o:build/probe-recipe build/main_native_recipe.nim',True):
 raise SystemExit(1)
run('recipe-probe-v2',r"""python3 - <<'INNER'
import json,tempfile,hashlib,subprocess
from pathlib import Path
for target in ['solar','build/solar']:
 for actual in ['solar','solar\n','solar ',' solar','solaR']:
  with tempfile.TemporaryDirectory() as folder:
   work=Path(folder)
   (work/'build').mkdir()
   (work/'main.c').write_text('#include <stdio.h>\nint main(void){return fputs('+json.dumps(actual)+',stdout)<0;}\n')
   for k in (1,2):
    outcome=json.loads(subprocess.check_output(['build/probe-recipe',work,target],timeout=30))
    executable=work/target
    result=subprocess.run([executable],capture_output=True,timeout=3)
    assert result.stdout==actual.encode() and result.returncode==0
    external=result.stdout==b'solar' and not result.stderr
    typed=json.loads(subprocess.check_output(['build/probe-recipe','--compare',result.stdout.decode()],timeout=3))
    outcome.update(typed)
    print(json.dumps(dict(output=result.stdout.hex(),external=external,attempt=k,target=target,sha256=hashlib.sha256(executable.read_bytes()).hexdigest(),verifier=outcome)))
INNER""")
