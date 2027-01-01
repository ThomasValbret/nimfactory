from providers import *
import subprocess as sp,tempfile,hashlib,resource,sqlite3,signal,shutil
W=Path(os.environ.get('NFC_WORK','/tmp/nfc27')).resolve()
NF=W/'nimfactory2/build/nf'
MAIN=W/'main/build/nimfactory_cli'
SHA={'main':'10a1b48c9404950ad531e198e226d9785a709b24','nimfactory2':'c61d726e381c71d4dfe236f7a147155abde94ab5'}
ENV={'PATH':'/opt/nim-2.4.2/bin:/usr/local/bin:/usr/bin:/bin','LANG':'C.UTF-8','HOME':'/tmp','TZ':'UTC'}
def save(p,j):
 p=Path(p);p.parent.mkdir(parents=True,exist_ok=True)
 q=p.with_suffix('.part');q.write_text(json.dumps(j,ensure_ascii=False,indent=2,default=str));q.replace(p)
def sha(b):return hashlib.sha256(b).hexdigest()
def proc(argv,cwd,timeout=120,env={},data=b''):
 t=time.monotonic()
 with tempfile.TemporaryFile() as out,tempfile.TemporaryFile() as err,tempfile.TemporaryFile() as inp:
  inp.write(data);inp.seek(0)
  p=sp.Popen(argv,cwd=cwd,env={**ENV,**env},stdin=inp,stdout=out,stderr=err,start_new_session=True)
  killed=False
  while True:
   pid,rc,u=os.wait4(p.pid,os.WNOHANG)
   if pid:break
   if time.monotonic()-t>timeout:
    killed=True;os.killpg(p.pid,signal.SIGKILL)
   time.sleep(.007)
  p.returncode=os.waitstatus_to_exitcode(rc)
  out.seek(0);err.seek(0)
  return dict(rc=p.returncode,timeout=killed,seconds=round(time.monotonic()-t,4),rssKiB=u.ru_maxrss,cpu=round(u.ru_utime+u.ru_stime,4),stdout=out.read(3000000),stderr=err.read(20000))
def box():
 args=['prlimit','--as=4294967296','--fsize=33554432','--nofile=512','--cpu=100','--','bwrap','--unshare-all','--die-with-parent','--new-session','--cap-drop','ALL','--proc','/proc','--dev','/dev','--tmpfs','/tmp']
 for path in ['/usr','/lib','/lib64','/bin','/etc/ssl/certs/ca-certificates.crt','/etc/alternatives','/etc/fonts','/etc/nim','/opt/nim-2.4.2']:
  if Path(path).exists():args+=['--ro-bind',path,path]
 return args
def nf(d,action,options,exe=NF,env={},timeout=150):
 r=proc([exe,action,'--root:'+str(d/'registry')]+['--'+k+':'+str(v) for k,v in options.items()],d,timeout,env)
 r['stderr']=r['stderr'].decode(errors='replace')
 raw=r.pop('stdout')
 try:r['response']=json.loads(raw)
 except ValueError:r['response']={};r['out']=raw.decode(errors='replace')[:1000]
 return r
def prepare(id):
 d=W/'bench'/id;d.mkdir(mode=0o700,parents=True,exist_ok=False)
 return d
def files(d):
 if not d or not d.is_dir():return {}
 return {str(p.relative_to(d)):dict(bytes=p.stat().st_size,sha256=sha(p.read_bytes())) for p in d.rglob('*') if p.is_file() and not p.is_symlink() and '.git' not in p.parts}
def check(root,cases,cmd,seed=None):
 if not root or not root.is_dir():return {'passed':False,'reason':'absent','observations':[]}
 rows=[]
 with tempfile.TemporaryDirectory(dir=W) as tmp:
  if seed:
   for name,val in seed.items():(Path(tmp)/name).write_text(val)
  for c in cases:
   r=proc(box()+['--ro-bind',root,'/app','--bind',tmp,'/data','--chdir','/data','--setenv','NF_DATA_DIR','/data','--']+cmd+c['args'],tmp,12,data=bytes.fromhex(c['stdinHex']))
   obs={k:r[k].hex() for k in ['stdout','stderr']}
   ok=not r['timeout'] and r['rc']==c['exit'] and all(obs[k]==c[k+'Hex'] for k in obs)
   rows.append(dict(ok=ok,exit=r['rc'],seconds=r['seconds'],**{k:v[:256] for k,v in obs.items()}))
 return dict(passed=bool(rows) and all(t['ok'] for t in rows),observations=rows)
def collect2(d,r,cases,seed=None):
 j=r['response'];run=j.get('run','')
 z={'status':j.get('status','error'),'run':run,'build':r}
 if z['status']=='done':
  dest=d/'output'
  z['export']=nf(d,'export',dict(run=run,dest=dest))
  z['files']=files(dest)
  if z['export']['rc']==0:z['oracle']=check(dest,cases,['/app/bin/app'],seed)
 if run:
  with sqlite3.connect(d/'registry/control.sqlite') as db:
   z['events']=[dict(seq=s,kind=k,data=json.loads(v)) for s,k,v in db.execute('select seq,kind,data from events where run=? order by seq',(run,))]
   plan=db.execute('select plan from runs where id=?',(run,)).fetchone()[0]
   if plan:z['plan']=json.loads(plan)
   z['effects']=[dict(zip(('id','reserve','state','input','cached','output','microUSD'),x)) for x in db.execute('select id,reserve,state,input_tokens,cached,output_tokens,spent from effects where run=?',(run,))]
 return z
