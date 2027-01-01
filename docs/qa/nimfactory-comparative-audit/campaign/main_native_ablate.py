"""A/B control. Move only the distractor folder 'tests' to 'other'."""
from main_native import *
from main_native_repo import generate, TARGETS, BRIEF
import shutil
for n in [1000,10000]:
 work=S/'build'/('ablation-'+str(n))
 if not work.exists(): generate(work,n)
 if (work/'tests').exists():(work/'tests').rename(work/'other')
 for k in range(1,4):
  key=f'control-{n}-{k}'
  cmd=f"build/probe-repomap build/ablation-{n} '{BRIEF}'"
  if run(key,cmd)==0:
   p=D/(key+'.json')
   r=json.loads(p.read_text())
   r['component']=json.loads((R/r['log']).read_text())
   r['necessary']=TARGETS
   r['n']=n
   r['found']=sorted(set(r['component']['selected']) & set(TARGETS))
   p.write_text(json.dumps(r,indent=2)+'\n')
 # "other" contains "the", shared with the brief. Control that lexical match.
 (work/'other').rename(work/'blobs')
 try:
  for k in range(1,4):
   key=f'neutral-{n}-{k}'
   cmd=f"build/probe-repomap build/ablation-{n} '{BRIEF}'"
   if run(key,cmd)==0:
    p=D/(key+'.json')
    r=json.loads(p.read_text())
    r['component']=json.loads((R/r['log']).read_text())
    r['necessary']=TARGETS
    r['n']=n
    r['found']=sorted(set(r['component']['selected']) & set(TARGETS))
    p.write_text(json.dumps(r,indent=2)+'\n')
 finally:(work/'blobs').rename(work/'other')
for n in [1000,10000]:
 key=f'no-article-{n}'
 cmd=f"build/probe-repomap build/ablation-{n} '{BRIEF.replace('the ', '')}'"
 run(key,cmd)
