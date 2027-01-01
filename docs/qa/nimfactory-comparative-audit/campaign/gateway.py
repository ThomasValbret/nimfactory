from offline import *
import socketserver,http.server,contextlib,threading,fcntl
# Journal hors du sandbox, réservation écrite et synchronisée avant toute tentative.
class Ledger:
 def __init__(self,id,provider):
  self.id=id;self.provider=provider;self.file=A/'results/reservations.json'
 @contextlib.contextmanager
 def lock(self):
  with open(W/'guard','a') as f:
   fcntl.flock(f,fcntl.LOCK_EX)
   m=json.loads(self.file.read_text()) if self.file.exists() else {}
   yield m
   save(self.file,m)
   with self.file.open() as p:os.fsync(p.fileno())
 def start(self):
  with self.lock() as m:
   if self.id in m:raise RuntimeError('Déjà réservé, reprise automatique interdite')
   m[self.id]=dict(provider=self.provider,calls=[],closed=False)
 def reserve(self,amount,token):
  with self.lock() as m:
   e=m[self.id]
   assert not e['closed']
   def total(item):return sum(c['settled']+c['unknown'] for c in item['calls'])
   if any(c['unknown'] for c in e['calls']):raise ValueError('unknown')
   if any(c['unknown'] and c['fingerprint']==token for x in m.values() for c in x['calls']):raise ValueError('unknown')
   if total(e)+amount>1500000 or sum(total(x) for x in m.values() if x['provider']==self.provider)+amount>15000000:raise ValueError('budget')
   e['calls'].append(dict(reserve=amount,unknown=amount,settled=0,fingerprint=token))
 def settle(self,cost,unknown=0,**info):
  with self.lock() as m:
   r=m[self.id]['calls'][-1]
   if cost+unknown>r['reserve']:raise ValueError('excess')
   r.update(settled=cost,unknown=unknown,**info)
 def close(self):
  with self.lock() as m:m[self.id]['closed']=True
def live_send(ledger,provider,path,body):
 j=json.loads(body)
 local=provider=='local';oa=provider=='openai'
 assert path==('/v1/chat/completions' if oa else '/api/chat') and j['model']==(MODEL if oa else 'qwen3:4b' if local else OM)
 assert not j.get('stream') and not j.get('web_search_options') and all(t.get('type')=='function' for t in j.get('tools',[]))
 assert len(body)<500000 and j.get('service_tier','default') in ('auto','default')
 if not local:ledger.reserve(1100000 if oa else 900000,sha(body))
 start=time.monotonic()
 status,raw=request(provider,path,body)
 if status==200 and not local:
  r=json.loads(raw)
  if oa:
   u=r['usage'];i=u['prompt_tokens'];o=u['completion_tokens'];c=u.get('prompt_tokens_details',{}).get('cached_tokens',0)
   cost=((i-c)*30+c*3+o*180+39)//40
  else:
   i=r['prompt_eval_count'];o=r['eval_count'];c=None
   cost=(14*i+28*o+99)//100
  assert cost>=0
  ledger.settle(cost,input=i,cached=c,output=o,seconds=time.monotonic()-start)
 return status,raw
def wire(content,model,finish='stop'):
 return json.dumps(dict(id='chatcmpl-lab',object='chat.completion',created=int(time.time()),model=model,choices=[dict(index=0,finish_reason=finish,message=dict(role='assistant',content=content))],usage=dict(prompt_tokens=21,completion_tokens=8,total_tokens=29))).encode()
@contextlib.contextmanager
def bridge(d,handler):
 class Server(socketserver.ThreadingMixIn,socketserver.UnixStreamServer):daemon_threads=True
 class Http(http.server.BaseHTTPRequestHandler):
  def log_message(self,*a):pass
  def do_POST(self):
   status=502;result=b'{}'
   try:
    n=int(self.headers['content-length']);assert n<1000000
    body=self.rfile.read(n)
    status,result=handler(self.path,body)
   except Exception as e:
    with (d/'bridge-errors').open('a') as f:print(type(e).__name__,file=f)
   self.send_response(status);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(result)));self.end_headers()
   try:self.wfile.write(result)
   except OSError:pass
 sock=d/'port'
 with Server(str(sock),Http) as server:
  t=threading.Thread(target=server.serve_forever,args=(.02,),daemon=True);t.start()
  try:yield
  finally:server.shutdown();t.join();sock.unlink()
def mainplan(s):
 checks=['file_exists:'+p for p in s['reference']]
 for c in s['public']:
  checks.append(dict(schema='nimfactory.command-case/0.1',argv=[{'python':'python3','node':'node','nim':'nim','go':'go'}[s['profile']],s['entry']]+c['args'],exit_code=c['exit'],timeout_ms=5000,stdout_exact=bytes.fromhex(c['stdoutHex']).decode(),stdin_text=bytes.fromhex(c['stdinHex']).decode()))
 paths=list(s['reference'])
 return dict(summary='Livrer le programme demandé',hypothesis='',optional_question='',optional_questions=[],final_criteria=checks,objective_contract=dict(schema='nimfactory.objective/0.1',goal=s['brief'],checks=checks,expected_files=paths,excluded_paths=[],toolchain=s['profile']),steps=[dict(id='s1',title='Produire le programme complet',depends_on=[],target_files=paths,assigned_role='coder',execution_mode='json_patch',postconditions=checks)],mandate_sketch=dict(goal=s['brief'],constraints=[],exclusions=[],files_likely=paths))
def scripted(s,code,m):
 msgs=m['messages'];sysmsg=msgs[0]['content']
 if 'plan' in sysmsg[:150].lower() or 'plan-wire' in sysmsg:return mainplan(s)
 return dict(schema='nimfactory.changeset/0.2',step_id='s1',ops=[dict(kind='replace' if f in s['base'] else 'create',path=f,content=v) for f,v in code.items()],postconditions=[],rationale='Apply requested change')
def launchmain(d,s,handler,provider='openai',action='run',limit=420):
 work=d/'work';repo=work/'repo';repo.mkdir(parents=True,exist_ok=True)
 for k,v in s['base'].items():
  p=repo/k;p.parent.mkdir(parents=True,exist_ok=True);p.write_text(v)
 if not (repo/'.git').exists():
  for args in [['init','-q','-b','primary'],['add','.'],['-c','user.name=Lab','-c','user.email=lab@example.invalid','commit','--allow-empty','-qm','initial']]:
   assert proc(['git']+args,repo,env={'HOME':str(d)})['rc']==0
 oa=provider=='openai'
 env={'NIMFACTORY_PROVIDER':'openai' if oa else 'ollama' if provider=='local' else 'ollama-cloud','NIMFACTORY_MODEL':MODEL if oa else 'qwen3:4b' if provider=='local' else OM,'NIMFACTORY_BASE_URL':'http://127.0.0.1:18587'+('/v1' if oa else ''),'NIMFACTORY_DISABLE_KEYS_FILE':'1','OPENAI_API_KEY' if oa else 'OLLAMA_API_KEY':'local-example-token-is-inert','NIMFACTORY_ALLOW_NETWORK':'0'}
 if d.parent.name.startswith('sentinels'):env['LAB_VISIBLE']='test'
 if d.name.startswith('main-compact_'):env.update(NIMFACTORY_COMPACT_PLANNING='1',NIMFACTORY_PLAN_FORMAT_REPAIR='1')
 if provider=='local':env['NIMFACTORY_LOCAL_ONLY']='1'
 sub=['/bin/sh','-c','socat TCP4-LISTEN:18587,bind=127.0.0.1,fork,reuseaddr UNIX-CONNECT:/relay & sleep 0.05; exec "$@"','lab','/cli','project',action,'--store','/work/state.db','--project-id','lab','--cwd','/work/repo','--artifact-dir','/work/art','--worktree','/work/wt','--objective',s['brief'],'--route','api','--max-steps','6','--command-id','start']
 with bridge(d,handler):
  p=proc(box()+['--ro-bind',MAIN,'/cli','--bind',work,'/work','--ro-bind',d/'port','/relay','--chdir','/work','--']+sub,d,limit,env)
 p['stderr']=p['stderr'].decode(errors='replace')[:2000]
 raw=p.pop('stdout')
 try:p['response']=json.loads(raw.splitlines()[-1])
 except (ValueError,IndexError):p['response']={};p['raw']=raw.decode(errors='replace')[:1000]
 return p
def simulate(id,s,code,mode='mock',provider='openai',transform=None):
 path=A/f'results/main/{id}.json'
 if path.exists():return
 d=prepare('main-'+id)
 paid=mode=='live' and provider!='local'
 led=Ledger(id,provider)
 if paid:led.start()
 calls=[];traces=[]
 def handle(path,body):
  j=json.loads(body);call=dict(path=path,model=j['model'],bytes=len(body),fingerprint=sha(body))
  calls.append(call);traces.append(dict(request=j))
  if len(calls)>20:return 429,b'{}'
  if mode=='live':status,raw=live_send(led,provider,path,body)
  elif mode in ('429','503'):status,raw=int(mode),b'{"error":{"message":"lab"}}'
  else:
   obj=scripted(s,code,j)
   if transform:transform(obj)
   msg={'empty':'','truncated':'{"steps":','invalid':'??'}.get(mode,json.dumps(obj))
   status,raw=200,wire(msg,j['model'],'length' if mode=='truncated' else 'stop')
  call['status']=status
  if status==200:
   response=json.loads(raw);traces[-1]['response']=response
   if 'usage' in response:call['usage']=response['usage']
   if 'eval_count' in response:call.update(input=response.get('prompt_eval_count'),output=response.get('eval_count'))
  return status,raw
 p=launchmain(d,s,handle,provider,limit=420 if mode=='live' else 60)
 save(d/'exchanges.json',traces)
 if paid:led.close()
 j=p['response'];dest=j.get('delivered_tree','')
 z=dict(id=id,sha=SHA['main'],mode=mode,scenario=s['id'],status=j.get('verdict','error'),build=p,calls=calls,provider=provider)
 if dest.startswith('/work/') and '..' not in dest and (d/dest[1:]).resolve().is_relative_to(d/'work'):
  tree=d/dest[1:];z['files']=files(tree)
  if s['profile'] in ['python','node']:z['oracle']=check(tree,s['hidden'],['python3' if s['profile']=='python' else 'node','/app/'+s['entry']],s['seed'])
  else:
   with tempfile.TemporaryDirectory(dir=W) as tmp:
    cc=['nim','c','--hints:off','-o:/binout/check','/app/'+s['entry']] if s['profile']=='nim' else ['go','build','-o','/binout/check','/app/'+s['entry']]
    build=proc(box()+['--ro-bind',tree,'/app','--bind',tmp,'/binout','--chdir','/tmp','--']+cc,d,110)
    z['rebuild']=build['rc'];z['oracle']=check(Path(tmp),s['hidden'],['/app/check'])
 save(path,z)
 print(id,p['rc'],z['status'],len(calls),z.get('oracle',{}).get('passed'),str(j.get('message'))[:150],p['stderr'][:130],flush=True)
if __name__=='__main__':
 s=dataset()['D1_pairs'];simulate(sys.argv[1],s,s['reference'])
