"""Contrôles structurels en plus du comportement. Aucune entrée cachée dans les prompts."""
from corpus import *

def details(id,src,cmd):
 def val(name):
  p=src/name
  return p.read_text(errors='replace') if p.is_file() and not p.is_symlink() else ''
 if id=='D2_go':return {'plus.go définit plus':bool(re.search(r'(?m)^\s*func\s+plus\s*\(',val('plus.go'))),'main.go appelle plus':'plus(' in val('main.go').replace(' ','')}
 if id=='D2_node':return {'appel du second module':bool(val('plus.js') and './plus' in val('main.js'))}
 if id=='D2_nim':return {'bibliothèque exportée':'plus*' in val('plus.nim').replace(' ',''),'test':bool(val('tests/t.nim')),'nimble':bool(val('projet.nimble')),'appel':'plus(11)' in val('main.nim').replace(' ','')}
 if id=='D2_python':
  r=check(src,[case(out='23\n')],['python3','-B','-c','import sys;sys.path.insert(0,"/app");from calc.ops import plus;print(plus(21))'])
  return {'calc/ops.py':r['passed']}
 if id=='D6_patch':
  # Vérifier que les résultats dépendent vraiment de ops.py.
  def trials(work):
   return check(work,[case(args=[op,'5'],out=value+'\n') for op,value in [('double','10'),('half','2'),('triple','15')]],['python3','-B','/app/main.py'])['observations']
  with tempfile.TemporaryDirectory(dir=W) as t:
   work=Path(t)
   for f in ['ops.py','main.py']:(work/f).write_text(val(f))
   before=trials(work)
   (work/'ops.py').write_text('raise RuntimeError("controlled unavailability")')
   after=trials(work)
   return {'ops.py conditionne la CLI':all(i['ok'] for i in before) and all(not i['ok'] for i in after)}
 if id=='D3_stock':
  with tempfile.TemporaryDirectory(dir=W) as t:
   root=src.parent if cmd[0]=='/app/bin/app' else src
   p=Path(t)/'stock.db'
   result=proc(box()+['--ro-bind',root,'/app','--bind',t,'/data','--chdir','/data','--setenv','NF_DATA_DIR','/data','--']+cmd+['add','zz','5'],t,10)
   return {'stock.db SQLite':result['rc']==0 and p.is_file() and not p.is_symlink() and p.read_bytes()[:16]==b'SQLite format 3\x00'}
 if id=='D3_tasks':
  root=src.parent if cmd[0]=='/app/bin/app' else src
  cases=[case(args=['list']),case('["a","b"]',args=['import']),case(args=['export'],out='["a","b"]\n'),case(args=['list'],out='a\nb\n')]
  return {'import/export':check(root,cases,cmd)['passed']}
 return {}
def qual():
 out={}
 for id,s in dataset().items():
  if s['category']=='D1':continue
  with tempfile.TemporaryDirectory(dir=W) as t:
   src=Path(t)
   for f,c in s['reference'].items():(src/f).parent.mkdir(exist_ok=True,parents=True);(src/f).write_text(c)
   good=details(id,src,['python3','/app/main.py'])
   for f in s['reference']:(src/f).write_text('pass')
   bad=details(id,src,['python3','/app/main.py'])
   assert good and all(good.values()) and not all(bad.values()),id
   out[id]=dict(good=good,bad=bad)
 save(A/'results/structure_qualification.json',out)
def analyse():
 out={}
 for b in SHA:
  for path in sorted((A/'results'/b).glob('*.json')):
   j=json.loads(path.read_text())
   if not isinstance(j,dict) or not j.get('oracle',{}).get('passed') or j.get('scenario') not in dataset():continue
   name=path.stem
   if b=='main':
    src=W/'bench'/('main-'+name)/j['build']['response']['delivered_tree'][1:];cmd=['python3','-B','/app/main.py']
   else:
    src=W/'bench'/(name if j['mode']=='live' else 'nf2-'+name)/'output/source';cmd=['/app/bin/app']
   if not src.is_dir():raise FileNotFoundError(src)
   q=details(j['scenario'],src,cmd)
   if q:out[b+'/'+name]=q
 save(A/'results/structure.json',out)
 print([k for k,v in out.items() if not all(v.values())])
if __name__=='__main__':qual();analyse()
