"""Rebuild each pinned release in a second clean directory, with no C or Nim cache."""
from main_native import *
import shutil,hashlib
work=Path(sys.argv[2]).resolve()
wsrc=work/'main'
work.mkdir(mode=0o700,parents=True,exist_ok=True)
if not wsrc.exists():
 sp.run(['git','clone','--quiet','--no-local','--no-checkout',str(S),str(wsrc)],check=True)
 sp.run(['git','checkout','--detach','--quiet',sha],cwd=wsrc,check=True)
 shutil.copytree(S/'vendor',wsrc/'vendor')
 (wsrc/'build').mkdir()
 shutil.copytree(S.parent/'cache-main/.nimble',work/'cache-main/.nimble')
assert sp.check_output(['git','rev-parse','HEAD'],cwd=wsrc,text=True).strip()==sha
assert not sp.check_output(['git','status','--porcelain','--untracked-files=no'],cwd=wsrc)
for key in ['e2e','cli','studio']:
 cmd=json.loads((D/(key+'.json')).read_text())['command']
 run('rebuild-'+key,cmd,True,src=wsrc)
out={}
for f in ['nimfactory_cli','nimfactory-studio','run_e2e','studio/client.js']:
 row={}
 for step,root in [('initial',S),('rebuild',wsrc)]:
  file=root/'build'/f
  row[step]=dict(bytes=file.stat().st_size,sha256=hashlib.sha256(file.read_bytes()).hexdigest()) if file.exists() else None
 row['same']=bool(row['initial'] and row['initial']==row['rebuild'])
 out[f]=row
(R/'results/main/native-rebuild.json').write_text(json.dumps(dict(sha=sha,artifacts=out),indent=2)+'\n')
