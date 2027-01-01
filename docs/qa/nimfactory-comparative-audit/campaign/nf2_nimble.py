from core import *
root=W/'nimble2'
if not root.exists():shutil.copytree(W/'nimfactory2',root,ignore=shutil.ignore_patterns('build','.git'))
log=[]
with tempfile.TemporaryDirectory(dir=W) as t:
 for action in ['build','test']:
  r=proc(['nimble','--offline','--useSystemNim','-n',action],root,180,{'HOME':t})
  (A/f'evidence/builds/nf2-nimble-{action}.log').write_bytes(r.pop('stdout')+r.pop('stderr'))
  log.append(dict(sha=SHA['nimfactory2'],action=action,**r))
save(A/'results/nimfactory2/nimble.json',log)
