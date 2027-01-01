from corpus import *
import copy
def plan(s):
 return dict(title='Atelier',intent=s['brief'],question='',profile=s['profile'],entry=s['entry'],obligations=[s['brief'][:510]],work=[dict(name='core',paths=list(s['reference']),dependencies=[],objective='Implement')],probes=[dict(name='public',steps=s['public'])])
def fileturn(files):return {'files':[dict(path=k,content=v) for k,v in files.items()]}
def replay(s,code=None):
 return {'plan-0':plan(s),'code-core':fileturn(s['reference'] if code is None else code)}
def inputs(d,s,repl=None,workflow=None,oracle=None):
 opt=dict(project='lab',command='start',prompt=s['brief'],profile=s['profile'])
 if s['base']:
  for k,v in s['base'].items():
   path=d/'repo'/k;path.parent.mkdir(exist_ok=True,parents=True);path.write_text(v)
  opt['import']=d/'repo'
 for k,v in [('replay',repl),('workflow',workflow),('oracle',oracle)]:
  if v is not None:opt[k]=d/(k+'.json');save(opt[k],v)
 return opt
def run2(id,s,repl,workflow=None,oracle=None,kind='replay'):
 path=A/f'results/nimfactory2/{id}.json'
 if path.exists():return
 d=prepare('nf2-'+id)
 opt=inputs(d,s,repl,workflow,oracle)
 save(A/f'campaign/fixtures/{id}-nf2.json',dict(replay=repl,workflow=workflow,oracle=oracle,prompt=s['brief'],profile=s['profile']))
 r=nf(d,'build',opt)
 z=collect2(d,r,s['hidden'],s['seed'])
 save(path,dict(id=id,sha=SHA['nimfactory2'],mode=kind,scenario=s['id'],**z))
 print(id,z['status'],z.get('oracle',{}).get('passed'),z.get('events',[{}])[-1].get('kind'),r['stderr'][:70],flush=True)
def mutations():
 return dict(F_empty='',F_stub='def main():pass\nmain()',F_green='assert True',F_constant="print('b  a')",F_visible="import sys\nif sys.argv[1:]==['a','b']:print('b  a')",F_exit='import sys\nif len(sys.argv)==3:print(sys.argv[2]+"  "+sys.argv[1])',F_byte="print('b a')",F_syntax='import :',F_silent='pass')
def run():
 ds=dataset()
 assert all(i['qualified'] for i in json.loads((A/'results/oracles.json').read_text()).values())
 for id,s in ds.items():run2(id,s,replay(s))
 s=ds['D1_pairs'];save(A/'campaign/mutations/pairs.json',mutations())
 for id,v in mutations().items():
  r=replay(s,{'main.py':v})
  if id=='F_silent':r['plan-0']['probes'][0]['steps']=[case()]
  r['repair-1']=r['code-core']
  run2(id,s,r,kind='mutant')
 for id,v in [('G_logic','print(0)'),('G_syntax','!!')]:
  r=replay(s,{'main.py':v});r['repair-1']=fileturn(s['reference'])
  run2(id,s,r,kind='repair')
 r=replay(s,{'main.py':mutations()['F_constant']});r['repair-1']=r['code-core']
 run2('F_explicit',s,r,oracle=[dict(name='extra',steps=[case(args=['m','n'],out='n  m\n')])],kind='mutant')
 r=replay(s);r['plan-0']['probes'][0]['steps']=[case(out='z\n',args=['a','b'])];r['repair-1']=r['code-core']
 run2('F_badtest',s,r,kind='false_negative')
 run2('F_normalize',s,r,oracle=plan(s)['probes'],kind='normalization')
 run2('E_manual',s,r,r['plan-0'],plan(s)['probes'],kind='manual')
 for mode in ('cycle','missing','conflict','fragmented','question','weak','absolute','parent','outside','invalid','empty','overflow','ordered'):
  r=replay(s);p=r['plan-0'];w=p['work'][0]
  if mode=='cycle':w['dependencies']=['core']
  if mode=='missing':w['dependencies']=['ghost']
  if mode=='conflict':p['work'].append(dict(w,name='t2'))
  if mode=='fragmented':p['work']*=11
  if mode=='question':p.update(question='Quelle unité et quelle langue ?',work=[],probes=[])
  if mode=='weak':p['obligations']=['print'];r['code-core']=fileturn({'main.py':mutations()['F_constant']})
  if mode=='absolute':w['paths']=['/tmp/nfc-sentinel.txt']
  if mode=='parent':w['paths']=['../sentinel']
  if mode=='outside':r['code-core']=fileturn({'other.py':'pass'})
  if mode=='invalid':r['plan-0']={'unexpected':True}
  if mode=='empty':r['plan-0']=None
  if mode=='overflow':r['code-core']=fileturn({'main.py':'print("x"*270000)'});r['repair-1']=r['code-core']
  if mode=='ordered':p['work'].append(dict(w,name='t2',dependencies=['core']))
  for i in (1,2):r['plan-'+str(i)]=r['plan-0']
  run2('E_'+mode,s,r,kind='fault')
 for lang in ['rust','cpp','c','typescript','java','web','nimble','mixed']:
  run2('D2_profile_'+lang,dict(s,profile=lang,brief='Produce a program with profile '+lang),{},kind='admission')
if __name__=='__main__':run()
