from gateway import *
def live2(id,s):
 path=A/f'results/nimfactory2/{id}.json'
 if path.exists():return
 assert sha(NF.read_bytes())==json.loads((A/'results/nimfactory2/native.json').read_text())['nf1']['sha256']
 d=prepare(id)
 led=Ledger(id,'openai');led.start()
 args=inputs(d,s);args['budget']=1200000
 assert nf(d,'init',{'limit':1200000})['rc']==0
 led.reserve(1400000,sha(json.dumps(s['brief'],ensure_ascii=False).encode()))
 r=nf(d,'build',args,env={'OPENAI_API_KEY':key('openai')},timeout=420)
 z=collect2(d,r,s['hidden'],s['seed'])
 save(path,dict(id=id,sha=SHA['nimfactory2'],mode='live',scenario=s['id'],provider='openai',**z))
 if z['run'] and not r['timeout']:
  b=nf(d,'budget',{})['response']
  led.settle(int(b['spentMicroUsd']),int(b['reservedMicroUsd']),input=b['input'],cached=b['cached'],output=b['output'],sends=b['sends'])
 led.close()
 print(id,z['status'],len(z.get('effects',[])),z.get('oracle',{}).get('passed'),z.get('events',[{}])[-1].get('data',{}).get('message','')[:100],flush=True)
def go(branch,provider,cases,reps):
 for sid in cases:
  s=dataset()[sid]
  for rep in reps:
   id='live_'+branch+'_'+provider+'_'+sid+'_'+str(rep)
   if (A/f'results/{branch}/{id}.json').exists():continue
   if branch=='nimfactory2':
    assert provider=='openai'
    live2(id,s)
   else:simulate(id,s,None,'live',provider)
   m=json.loads((A/'results/reservations.json').read_text())
   if id in m and any(c['unknown'] for c in m[id]['calls']):raise RuntimeError('Issue financière inconnue. Arrêt de la série.')
if __name__=='__main__':go(sys.argv[1],sys.argv[2],sys.argv[3].split(','),list(map(int,sys.argv[4:])))
