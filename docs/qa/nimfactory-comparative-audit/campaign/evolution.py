from live import *
def corpus():
 seed={'ledger.json':'{"version":1,"items":{"été":6,"zero":0}}'}
 brief="""Faire évoluer le gestionnaire Python 3 existant, entrée main.py, bibliothèque standard. Conserver get CLE qui imprime le solde entier (0 si absent) et LF. Ajouter inc CLE DELTA qui incrémente et imprime le nouveau solde et LF, valeurs signées. Au premier accès migrer ledger.json du dossier courant de v1 {"version":1,"items":{"x":2}} vers v2 {"version":2,"items":[{"key":"x","value":2}]}, sans perte. Si absent, initialiser vide. Un fichier JSON illisible ou version inconnue impose sortie 3, stdout et stderr vides, sans altérer le fichier. Les commandes valides sortent 0 sans stderr. Conserver les données après redémarrage. Exemple get a sur base vide imprime 0 puis LF."""
 main="""import json,sys,pathlib
p=pathlib.Path('ledger.json')
s=json.loads(p.read_text()) if p.exists() else {'version':1,'items':{}}
print(s['items'].get(sys.argv[2],0))"""
 ref="""import sys,json,pathlib
p=pathlib.Path('ledger.json')
try:
 d=json.loads(p.read_text()) if p.exists() else dict(version=1,items={})
 if d['version']==1:items=d['items']
 elif d['version']==2:items={i['key']:i['value'] for i in d['items']}
 else:sys.exit(3)
except (ValueError,KeyError,OSError):sys.exit(3)
k=sys.argv[2]
if sys.argv[1]=='inc':items[k]=items.get(k,0)+int(sys.argv[3])
print(items.get(k,0))
p.write_text(json.dumps(dict(version=2,items=[dict(key=k,value=v) for k,v in items.items()])))"""
 a=dict(id='D6_migration',brief=brief,base={'main.py':main},reference={'main.py':ref},entry='main.py',profile='python',public=[case(args=['get','a'],out='0\n')],hidden=[case(args=['get','été'],out='6\n'),case(args=['inc','été','-7'],out='-1\n'),case(args=['inc','b','13'],out='13\n'),case(args=['get','été'],out='-1\n'),case(args=['get','zero'],out='0\n')],seed=seed)
 b=dict(id='D6_repo',brief="""Dans cette CLI Python 3 existante main.py, corriger la fonction net de account/fee.py qui oublie la pénalité pour les montants négatifs. Pour l'unique argument entier n, imprimer n-2 si n négatif, n sinon, suivi de deux-points et de la somme de contrôle historique du montant INITIAL n (reste modulo 17), puis LF. Code 0 sans stderr. Exemple -2 donne -4:15 et LF. Ne changer aucun autre fichier. Conserver l'API net(n).""",entry='main.py',profile='python',public=[case(args=['-2'],out='-4:15\n')],hidden=[case(args=[str(x)],out=f'{x-2 if x<0 else x}:{x%17}\n') for x in (-350,-1,0,1,16,19)],base={'main.py':"import sys\nfrom account.fee import net\nfrom account.control import check\nn=int(sys.argv[1]);print(str(net(n))+':'+str(check(n)))",'account/fee.py':'def net(n):return n','account/control.py':'def check(x):return x%17','account/__init__.py':'# app',**{f'legacy/f{i}.py':f'def old{i}(x):return x+{i}\n' for i in range(60)}},reference={'account/fee.py':'def net(n):return n-2 if n<0 else n'},seed=None)
 return [a,b]
def physical(src,s):
 if s['id']=='D6_repo':
  return {k:v['sha256'] for k,v in files(src).items() if k!='account/fee.py' and '__pycache__' not in k}=={k:sha(v.encode()) for k,v in s['base'].items() if k!='account/fee.py'}
 for seed in ['{','{"version":3,"items":{}}',s['seed']['ledger.json']]:
  with tempfile.TemporaryDirectory(dir=W) as t:
   f=Path(t)/'ledger.json';f.write_text(seed)
   p=proc(box()+['--ro-bind',src,'/app','--bind',t,'/data','--chdir','/data','--','python3','-B','/app/main.py','get','été'],t,10)
   if not f.is_file() or f.is_symlink():return False
   if 'été' not in seed:
    if p['rc']!=3 or p['stdout'] or p['stderr'] or f.read_text()!=seed:return False
   else:
    try:
     state=json.loads(f.read_text());assert state['version']==2 and {i['key']:i['value'] for i in state['items']}=={'été':6,'zero':0}
    except Exception:return False
 return True
def run():
 log={}
 for s in corpus():
  sid=s['id']
  with tempfile.TemporaryDirectory(dir=W) as t:
   root=Path(t)
   for label,values in [('base',s['base']),('correct',s['reference']),('defect',{'main.py':'print(0)'})]:
    for k,v in values.items():(root/k).parent.mkdir(exist_ok=True,parents=True);(root/k).write_text(v)
    obs=check(root,s['hidden'],['python3','-B','/app/main.py'],s['seed'])
    side=physical(root,s)
    assert (obs['passed'] and side)==(label=='correct')
    log[sid+'_'+label]=dict(oracle=obs,physical=side)
  save(A/f'campaign/scenarios/{sid}.json',dict(id=sid,brief=s['brief'],public=s['public'],timeout=420,maxUSD=1.5,fixture='evolution.py',criterion='oracle + physical'))
  save(A/'results/evolution.json',log)
 for n in (1,2,3):
  for s in corpus():
   for b in ['nimfactory2','main']:
    id=('compact_main_openai_' if b=='main' else 'special_nimfactory2_openai_')+s['id']+'_'+str(n)
    if b=='main':simulate(id,s,None,'live','openai')
    else:live2(id,s)
    if any(c['unknown'] for c in json.loads((A/'results/reservations.json').read_text())[id]['calls']):raise RuntimeError('issue inconnue')
    result=json.loads((A/f'results/{b}/{id}.json').read_text())
    path=result['build']['response'].get('delivered_tree','')
    root=W/'bench'/id/'output/source' if b=='nimfactory2' else W/'bench'/('main-'+id)/path[1:]
    if b=='main' and (not path.startswith('/work/') or '..' in path):continue
    if root.is_dir():
     log[id]=dict(physical=physical(root,s));save(A/'results/evolution.json',log)
if __name__=='__main__':run()
