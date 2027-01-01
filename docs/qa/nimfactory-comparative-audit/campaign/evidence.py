from core import *
import csv,platform
def filtered(x):
 if isinstance(x,list):return [filtered(v) for v in x]
 if isinstance(x,dict):return {k:filtered(v) for k,v in x.items() if k not in ('id_request','system_fingerprint','authorization','user','user_id','organization','api_key','headers','service_account','request_id','created')}
 if isinstance(x,str):return re.sub(r'(chatcmpl-|call_)[A-Za-z0-9._-]{10,}',lambda m:m.group(1)+sha(m[0].encode())[:8],x)
 return x
def collect():
 rows=list(csv.DictReader((A/'results/comparison.csv').open()))
 for r in rows:
  if r['mode']!='live':continue
  name=r['id'];b=r['branch'];j=json.loads((A/r['evidence']).read_text())
  z=dict(branch=b,sha=SHA[b],id=name,scenario=r['scenario'],model=r['model'])
  if b=='main':
   d=W/'bench'/('main-'+name);z['relay']=filtered(json.loads((d/'exchanges.json').read_text()))
   z['artifacts']={p.name:filtered(json.loads(p.read_text())) for p in (d/'work/art').glob('plan_v*.json')}
  else:
   d=W/'bench'/('special_nimfactory2_openai_E_wait_1' if name.startswith('amend') else name)
   with sqlite3.connect('file:'+str(d/'registry/control.sqlite')+'?mode=ro',uri=True) as db:
    run=j['run']
    z['request']=json.loads(db.execute('select request from runs where id=?',(run,)).fetchone()[0])
    z['settled_content']=[dict(effect=k,request_sha256=f,payload=json.loads(answer) if answer else None) for k,f,answer in db.execute('select id,fingerprint,response from effects where run=? order by rowid',(run,))]
   if j['status']=='done':save(A/f'evidence/receipts/{name}.json',j['build']['response']['receipt'])
  save(A/f'evidence/sanitized-traces/{name}.json',z)
def environ():
 d=dict(timestamp_utc=time.strftime('%FT%TZ',time.gmtime()),kernel=platform.release(),arch=platform.machine(),cpus=os.cpu_count(),memory_kib=int(Path('/proc/meminfo').read_text().split()[1]),platform=platform.freedesktop_os_release().get('PRETTY_NAME'),binaries={})
 for key in ['nim','nimble','gcc','go','g++','python3','node','tsc','cargo','rustc','chromium','bwrap','git','sqlite3','tar','prlimit','ollama']:
  p=shutil.which(key)
  if p:
   opts={'go':'version','ollama':'--version'}.get(key,'--version')
   try:d['binaries'][key]=dict(path=p,version=sp.run([p,opts],env=ENV,capture_output=True,timeout=10).stdout.decode(errors='replace').splitlines()[0])
   except Exception:d['binaries'][key]=dict(path=p)
 d['packages']=sp.run(['dpkg-query','-W','libgtk-4-1','libgtksourceview-5-0','libsqlite3-0','xvfb','python3-playwright','libatspi2.0-0t64','libssl3t64','xauth','x11-utils'],capture_output=True,env=ENV).stdout.decode().splitlines()
 save(A/'results/environment.json',d)
if __name__=='__main__':collect();environ()
