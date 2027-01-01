from gateway import *
def nfcut(stage):
 d=prepare('cut-'+stage);s=dataset()['D1_pairs'];r=replay(s)
 if stage=='compiler':s=dataset()['D1_nim'];r=replay(s)
 else:
  r['code-core']['files'][0]['content']='import time;time.sleep(0.65)\n'+s['reference']['main.py']
  if stage=='writing':
   for i in range(12):
    f=f'aux{i}.txt';r['plan-0']['work'][0]['paths'].append(f);r['code-core']['files'].append(dict(path=f,content='x'*17500))
 opt=inputs(d,s,r)
 nf(d,'init',{'limit':0})
 p=sp.Popen([NF,'build','--root:'+str(d/'registry')]+['--'+k+':'+str(v) for k,v in opt.items()],env=ENV,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
 z=dict(target=stage)
 with sqlite3.connect(d/'registry/control.sqlite') as db:
  while p.poll() is None:
   a=db.execute('select id,state from runs').fetchone()
   if not a:continue
   run,state=a
   path=d/'registry/runs'/run
   if stage=='writing':trigger=state=='coding' and next(path.glob('attempt-*/source/aux*.txt'),None)
   elif stage=='published':trigger=(path/'published/app.tar.gz').exists() and state=='packaging'
   elif stage=='packaging':trigger=state=='packaging'
   elif stage=='release':trigger=state=='packaging' and next(path.glob('attempt-*/extracted/bin/app'),None)
   elif stage=='control':trigger=state=='verifying' and db.execute("select 1 from events where kind='build_observed'").fetchone()
   else:trigger=state=='verifying'
   if trigger:
    if stage in ('control','compiler','release'):time.sleep(.12)
    if stage in ['cancel','pause']:
     z['stop']=nf(d,stage,dict(run=run))
    else:p.kill()
    break
  z['rc']=p.wait(timeout=45)
  z['before']=nf(d,'inspect',dict(run=run))['response']
  z['resumed']=collect2(d,nf(d,'resume',dict(run=run)),s['hidden'])
  z['abandoned']=[p.name for p in path.glob('attempt-*')]
  z['calls']=nf(d,'budget',{})['response']
  return z
def maincut(idx):
 d=prepare('cut-main-'+str(idx));s=dataset()['D1_pairs']
 n=0
 def handler(url,body):
  nonlocal n
  n+=1
  if n==idx:
   time.sleep(2)
  return 200,wire(json.dumps(scripted(s,s['reference'],json.loads(body))),MODEL)
 z={'target':idx}
 # Arrêt de tout le groupe bwrap au milieu d'une réponse simulée retardée.
 z['first']=launchmain(d,s,handler,limit=1.15);z['before']=n
 z['retry']=launchmain(d,s,handler,limit=12);z['after']=n
 return z
if __name__=='__main__':
 log={}
 for caseid in ('writing','compiler','control','packaging','release','published','pause','cancel',1,2):
  r=maincut(caseid) if type(caseid)==int else nfcut(caseid)
  log[str(caseid)]=r
  print(caseid, (r['first']['rc'],r['retry']['rc'],r['after']) if type(caseid)==int else (r['rc'],r['before']['status'],r['resumed']['status']),flush=True)
  save(A/'results/cuts.json',log)
