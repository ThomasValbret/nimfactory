from gateway import *
import main_native_repo as repos
def variant():
 d=W/'sim'
 if not d.exists():shutil.copytree(W/'nimfactory2/src',d)
 p=d/'nf2/broker.nim'
 old=(W/'nimfactory2/src/nf2/broker.nim').read_bytes()
 new=old.replace(b'https://api.openai.com/v1/chat/completions',b'http://127.0.0.1:18589/v1/chat/completions')
 assert old!=new
 p.write_bytes(new)
 r=proc(['nim','c','-d:release','-d:ssl','--hints:off','-o:nf-sim','nf.nim'],d,env={'HOME':str(d)})
 assert not r['rc'],r['stderr']
 save(A/'results/variant.json',dict(sha=SHA['nimfactory2'],original=sha(old),modified=sha(new),binary=sha((d/'nf-sim').read_bytes()),change='src/nf2/broker.nim endpoint only, loopback:18589'))
def scale():
 rows=[]
 for n in (96,100,1000,10000):
  d=prepare('scale-'+str(n));repos.generate(d/'repo',n)
  for rep in range(3):
   r=nf(d,'build',{'project':'scale','command':'r'+str(rep),'prompt':repos.BRIEF,'import':d/'repo'})
   rows.append(dict(n=n,rep=rep,**r))
 save(A/'results/scale_nf2.json',rows)
def network():
 d=W/'sim';exe=d/'nf-sim'
 file=A/'results/nimfactory2_network.json'
 results={};s=dataset()['D1_pairs'];env={'OPENAI_API_KEY':'simulation-only-not-a-real-credential'}
 class Handler(http.server.BaseHTTPRequestHandler):
  def log_message(self,*a):pass
  def do_POST(self):
   q=json.loads(self.rfile.read(int(self.headers['content-length'])))
   no=len(calls)
   calls.append(dict(start=time.monotonic()-start,request=q))
   if mode in ['kill_plan','kill_code','kill_repair'] and no=={'kill_plan':0,'kill_code':2,'kill_repair':3}[mode]:
    os.kill(p.pid,signal.SIGKILL);return
   if mode=='disconnect':return
   if mode=='timeout':time.sleep(123);return
   code=int(mode) if mode in ['503','429'] else 200
   sysmsg=q['messages'][0]['content']
   if 'You plan' in sysmsg:
    obj=plan(s)
    if mode.startswith('parallel'):
     obj['work']+=[dict(name='w'+str(i),paths=['w'+str(i)+'.py'],dependencies=[],objective='aux') for i in range(1,int(mode[-1]))]
    if mode=='review':obj['probes']=[dict(name='bad',steps=[case(out='z')])]
   elif 'Review a proposed' in sysmsg:obj={'issues':['invalid case'] if mode=='review' else []}
   else:
    files=q['response_format']['json_schema']['schema']['properties']['files']['items']['properties']['path']['enum']
    if mode.startswith('parallel'):time.sleep(.35)
    obj=fileturn({f:s['reference'].get(f,'pass') for f in files})
    if mode=='kill_repair':obj=fileturn({'main.py':'print(0)'})
   result=wire({'invalid':'{?','empty':'','truncated':'{"intent":'}.get(mode,json.dumps(obj)),MODEL,'length' if mode=='truncated' else 'stop')
   calls[no].update(end=time.monotonic()-start,http=code,reply=json.loads(result))
   self.send_response(code);self.send_header('Content-Length',str(len(result)));self.send_header('Content-Type','application/json');self.end_headers();self.wfile.write(result)
 class S(http.server.ThreadingHTTPServer):allow_reuse_address=True
 with S(('127.0.0.1',18589),Handler) as server:
  threading.Thread(target=server.serve_forever,daemon=True).start()
  for mode in ('budget','429','503','disconnect','invalid','empty','truncated','review','kill_plan','kill_code','kill_repair','parallel2','parallel4','timeout'):
   root=prepare('n2net-'+mode);calls=[]
   nf(root,'init',{'limit':3500000})
   args=inputs(root,s);args['budget']=1 if mode=='budget' else 3500000
   start=time.monotonic()
   p=sp.Popen([exe,'build','--root:'+str(root/'registry')]+['--'+k+':'+str(v) for k,v in args.items()],env={**ENV,**env},stdout=sp.PIPE,stderr=sp.PIPE,cwd=root)
   out,err=p.communicate(timeout=155)
   first=nf(root,'list',{})['response']['runs'][0];run=first['run'];count=len(calls)
   before=nf(root,'budget',{})['response']
   z=dict(initial=first,rc=p.returncode,error=err.decode()[:150],count=count,budget=before,elapsed=time.monotonic()-start)
   if mode not in ('parallel2','parallel4','budget','review'):
    z['resume']=nf(root,'resume',dict(run=run),exe,env)
    z['extraCalls']=len(calls)-count
   z['after']=nf(root,'inspect',dict(run=run))['response']
   z['calls']=calls
   results[mode]=z;save(file,results)
   print(mode,first['status'],count,z.get('extraCalls'),z['after']['status'],flush=True)
  server.shutdown()
if __name__=='__main__':
 scale();variant();network()
