from main_native import *
from main_native_repo import generate, TARGETS, BRIEF
import shutil
shutil.copy2(C/'main_native_context.nim',S/'build')
if run('component',nim+' -d:release -o:build/probe-repomap build/main_native_context.nim',True):
 raise SystemExit(1)
for n in [100,1000,10000]:
 work=S/'build'/('scale-'+str(n))
 if not work.exists(): generate(work,n)
 for k in range(1,4):
  key=f'context-{n}-{k}'
  cmd=f"build/probe-repomap build/scale-{n} '{BRIEF}'"
  if run(key,cmd)==0:
   p=D/(key+'.json')
   r=json.loads(p.read_text())
   r['component']=json.loads((R/r['log']).read_text())
   r['necessary']=TARGETS
   r['n']=n
   r['found']=sorted(set(r['component']['selected']) & set(TARGETS))
   p.write_text(json.dumps(r,indent=2)+'\n')
run('instructions',"""mkdir -p build/guide/{z,other}; echo 'indent 2' > build/guide/AGENTS.md; echo 'indent 4' > build/guide/z/AGENTS.md; echo 'unrelated' > build/guide/other/AGENTS.md; build/probe-repomap build/guide 'change z/ledger.py'""")
