#!/usr/bin/env python3
"""Banc NFC27. Par défaut, vérifications sans dépense, sans réseau et sans réexécution."""
import argparse, csv, sys, json, subprocess, shutil, os
from core import A,W,SHA,MAIN,NF,save,sha,Path,ENV
C=A/'campaign';R=A/'results'
def verify():
 for p in A.rglob('*.json'):json.loads(p.read_bytes())
 for p in A.rglob('*.csv'):
  rows=list(csv.reader(p.open()))
  assert rows and all(len(r)==len(rows[0]) for r in rows),p
 for p in C.rglob('*.py'):compile(p.read_text(),str(p),'exec')
 assert all(r['qualified'] for r in json.loads((R/'oracles.json').read_text()).values())
 ledger=json.loads((R/'reservations.json').read_text())
 rows=list(csv.DictReader((R/'comparison.csv').open()))
 assert len(rows)==len(set((r['branch'],r['id']) for r in rows))
 for r in rows:
  assert r['sha']==SHA[r['branch']] and (A/r['evidence']).is_file()
 for p in ['openai','ollama']:
  items=[v for v in ledger.values() if v['provider']==p]
  cost=sum(c['settled'] for v in items for c in v['calls'])
  unknown=sum(c['unknown'] for v in items for c in v['calls'])
  assert cost+unknown<=15000000 and all(v['closed'] for v in items)
  assert cost==sum(int(r['microUSD']) for r in rows if r['provider']==p)
  print(p,len(items),'microUSD',cost,'unknown',unknown)
 assert set(ledger)==set(r['id'] for r in rows if r['mode']=='live' and r['config']!='local')
 if (A/'SHA256SUMS').exists():
  manifest=json.loads((A/'manifest.json').read_text())
  assert all(manifest['candidates'][b]['commit']==rev for b,rev in SHA.items())
  assert {(r['branch'],r['id']) for r in rows}=={(r['branch'],r['id']) for r in json.loads((C/'scenarios/index.json').read_text())}
  recheck=json.loads((R/'delivery_recheck.json').read_text())
  assert all(recheck['qualification'].values())
  assert {(r['branch'],r['id']) for r in rows if r['done']=='1'}=={(r['branch'],r['id']) for r in recheck['observations'] if r['ok']}
  assert all(r['match'] for r in json.loads((R/'reproduction.json').read_text()))
  for line in (A/'SHA256SUMS').read_text().splitlines():
   digest,rel=line.split('  ',1)
   assert sha((A/rel).read_bytes())==digest,rel
 print('OK',len(rows),'observations')
def call(*args,environment=None):
 subprocess.run(args,cwd=C,env=environment or {**ENV,'NFC_WORK':str(W),'HOME':str(W),'PYTHONDONTWRITEBYTECODE':'1'},check=True)
def init(repo):
 if W.exists() and any(W.iterdir()):raise SystemExit('Utiliser une racine de travail vierge.')
 W.mkdir(mode=0o700,parents=True,exist_ok=True)
 for b,rev in SHA.items():
  root=W/b
  call('git','clone','-q','--no-local','--no-checkout',str(Path(repo).resolve()),str(root))
  call('git','-C',str(root),'checkout','-q','--detach',rev)
  assert subprocess.check_output(['git','-C',root,'rev-parse','HEAD'],env=ENV).decode().strip()==rev
def run():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('stage',nargs='?',default='verify',choices=['verify','init','build','offline','faults','web','live','stats'])
 p.add_argument('--repo');p.add_argument('--branch',choices=SHA);p.add_argument('--provider',choices=['openai','local','ollama']);p.add_argument('--case');p.add_argument('--repeat',type=int,default=1);p.add_argument('--compact',action='store_true')
 a=p.parse_args()
 if not __debug__:raise SystemExit('Exécuter sans optimisation Python.')
 if a.stage=='verify':return verify()
 if (A/'SHA256SUMS').exists():raise SystemExit('Dossier scellé. Pour stats, utiliser une copie complète sans SHA256SUMS. Pour les essais, copier uniquement campaign/.')
 if a.stage=='stats':
  for script in ('summarize','pairs','features'):call(sys.executable,script+'.py')
  return
 for name in ['results/main','results/nimfactory2','evidence/builds','evidence/tests','evidence/receipts','evidence/sanitized-traces','evidence/screenshots']:(A/name).mkdir(parents=True,exist_ok=True)
 if a.stage=='init':
  assert a.repo;return init(a.repo)
 if a.stage=='build':
  call(sys.executable,'nf2_native.py',str(W/'nimfactory2'))
  if os.environ.get('NF_CORES'):ENV['NF_CORES']=os.environ['NF_CORES']
  sources={name:str(Path(os.environ[name]).resolve()) for name in ('NIMAGENT_SOURCE','NIMGRAPH_SOURCE') if os.environ.get(name)}
  call('bash','main_native_setup.sh',str(W/'main'),environment={**ENV,'HOME':str(W),'NFC_WORK':str(W),**sources})
  return call(sys.executable,'main_native.py',str(W/'main'),'build')
 assert MAIN.exists() and NF.exists()
 if a.stage=='offline':
  for f in ('corpus','offline','mainsim','redo','supplement','fanout'):
   mark=W/('checkpoint-'+f)
   if not mark.exists():call(sys.executable,f+'.py');mark.touch()
 if a.stage=='faults':
  for f in ('faults','sentinels','cuts','publish','counter'):
   mark=W/('checkpoint-'+f)
   if not mark.exists():call(sys.executable,f+'.py');mark.touch()
 if a.stage=='web':call('/bin/bash','web.sh')
 if a.stage=='live':
  from live import dataset
  assert a.case in dataset() and a.provider and a.branch and a.repeat>=1
  assert not (a.branch=='nimfactory2' and (a.compact or a.provider!='openai'))
  assert (W/'checkpoint-supplement').exists()
  live_env={**ENV,'NFC_WORK':str(W),'HOME':str(W),'PYTHONDONTWRITEBYTECODE':'1'}
  if a.provider!='local':
   if not os.environ.get('NFC_CREDENTIALS_FILE'):raise SystemExit('Chemin du fichier fournisseur requis pour cet essai.')
   live_env['NFC_CREDENTIALS_FILE']=str(Path(os.environ['NFC_CREDENTIALS_FILE']).resolve())
  call(sys.executable,'providers.py',environment=live_env)
  if a.compact:call(sys.executable,'compact.py',a.provider,a.case,str(a.repeat),environment=live_env)
  else:call(sys.executable,'live.py',a.branch,a.provider,a.case,str(a.repeat),environment=live_env)
if __name__=='__main__':run()
