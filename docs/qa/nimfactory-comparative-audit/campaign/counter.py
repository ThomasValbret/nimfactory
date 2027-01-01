from gateway import *
def one(n,case):
 d=prepare('counter-'+str(n)+'-'+case);s=dataset()['D1_pairs']
 doc=json.loads((A/f'campaign/fixtures/plan-live-{n}.json').read_text())
 for step in doc['steps']:
  if case!='original' and step['assigned_role']=='verifier':step.pop('agent_profile',None)
  if case=='iterations' and step['assigned_role']=='coder':step['agent_profile']['max_iterations']=4
  if case=='both' and step['assigned_role']=='coder':step['agent_profile'].update(max_iterations=4,max_tool_calls=4)
 calls=[]
 def handle(path,body):
  j=json.loads(body);t=len(calls)
  if t==0:
   calls.append('plan');return 200,wire(json.dumps(doc),MODEL)
  msg='Completed.'
  if t in (1,2) and j.get('tools'):
   name='workSearch' if t==1 else 'workCreate'
   params=dict(query='main.py') if t==1 else dict(path='main.py',content=s['reference']['main.py'])
   r=json.loads(wire('',MODEL,'tool_calls'))
   r['choices'][0]['message']=dict(role='assistant',content=None,tool_calls=[dict(id='effect-'+str(t),type='function',function=dict(name=name,arguments=json.dumps(params)))])
   calls.append(name);return 200,json.dumps(r).encode()
  calls.append('stop');return 200,wire(msg,MODEL)
 p=launchmain(d,s,handle,limit=20);j=p['response']
 dest=j.get('delivered_tree','')
 z=dict(plan=doc,calls=calls,build=p)
 if dest:z['oracle']=check(d/dest[1:],s['hidden'],['python3','/app/main.py'])
 print(n,case,calls,j.get('verdict'),j.get('message','')[:100],z.get('oracle',{}).get('passed'))
 return z
def run():
 log={}
 for n in (1,2):
  p=A/f'campaign/fixtures/plan-live-{n}.json'
  if not p.exists():
   msg=json.loads((W/f'bench/main-live_main_openai_D1_pairs_{n}/exchanges.json').read_text())[0]['response']['choices'][0]['message']['content']
   save(p,json.loads(msg))
  for case in ['original','drop_profile','iterations','both']:
   if case=='drop_profile' and n==1:continue
   log[f'{n}-{case}']=one(n,case)
 save(A/'results/counter.json',log)
if __name__=='__main__':run()
