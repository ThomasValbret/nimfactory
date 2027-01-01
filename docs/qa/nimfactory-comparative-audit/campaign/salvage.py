from evolution import *
def salvage():
 out={}
 for path in (A/'results/nimfactory2').glob('special_*_D6_*.json'):
  z=json.loads(path.read_text())
  if z['status']=='done':continue
  s=next(s for s in corpus() if s['id']==z['scenario'])
  d=W/'bench'/path.stem
  with sqlite3.connect('file:'+str(d/'registry/control.sqlite')+'?mode=ro',uri=True) as db,tempfile.TemporaryDirectory(dir=W) as t:
   work=Path(t)
   for k,v in s['base'].items():(work/k).parent.mkdir(exist_ok=True,parents=True);(work/k).write_text(v)
   for effect,answer in db.execute("select id,response from effects where run=? and state='settled' order by rowid",(z['run'],)):
    if not effect.startswith(('repair','code')):continue
    for f in json.loads(json.loads(answer)['content'])['files']:
     assert f['path'] in s['base']
     (work/f['path']).write_text(f['content'])
    result=check(work,s['hidden'],['python3','-B','/app/main.py'],s['seed'])
    side=physical(work,s)
    out.setdefault(path.stem,[]).append(dict(effect=effect,files=files(work),behavior=result,physical=side,external=result['passed'] and side))
 save(A/'results/salvage.json',out)
 print({k:[o['external'] for o in v] for k,v in out.items()})
if __name__=='__main__':salvage()
