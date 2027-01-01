from offline import *
from playwright.sync_api import sync_playwright
APP='''import http.server,sqlite3,sys,json
if '--check' in sys.argv:print("ready");sys.exit()
c=sqlite3.connect('counter.db')
c.execute("create table if not exists hits(n int)")
class H(http.server.BaseHTTPRequestHandler):
 def send(self,s,text,m='text/plain'):
  self.send_response(s);self.send_header('Content-Type',m);self.end_headers();self.wfile.write(text.encode())
 def do_GET(self):
  if self.path=='/':
   return self.send(200,"""<!DOCTYPE html><button>Add</button><output></output><script>
   async function load(method){try{
    let r=await fetch('/count',{method});let data=await r.json();document.querySelector('output').value=data.total
   }catch(e){document.querySelector('output').value='offline'}}
   document.querySelector('button').onclick=()=>load('POST');load('GET')
   </script>""",'text/html')
  if self.path=='/count':return self.send(200,json.dumps(dict(total=c.execute('select count(*) from hits').fetchone()[0])),'application/json')
  self.send(404,'missing')
 def do_POST(self):
  if self.path!='/count':return self.send(404,'missing')
  c.execute('insert into hits values (1)');c.commit();self.do_GET()
http.server.HTTPServer(('127.0.0.1',17817),H).serve_forever()
'''
def test(dest):
 obs={}
 with tempfile.TemporaryDirectory(dir=W) as t,tempfile.TemporaryDirectory() as h:
  os.chown(h,65534,65534)
  def start():
   args=box();args.insert(args.index('--unshare-all')+1,'--share-net')
   return sp.Popen(args+['--ro-bind',dest,'/app','--bind',t,'/data','--chdir','/data','--setenv','NF_DATA_DIR','/data','--','/app/bin/app'],env=ENV,stderr=sp.DEVNULL)
  def req(path='/count',method='GET'):
   for i in range(50):
    try:
     c=http.client.HTTPConnection('127.0.0.1',17817,timeout=2);c.request(method,path);r=c.getresponse();return [r.status,r.read().decode()]
    except OSError:time.sleep(.03)
   return [0,'']
  def stop():
   p.terminate();p.wait(timeout=4)
  p=start()
  try:
   obs['fresh']=req();obs['missing']=req('/missing');obs['post']=req(method='POST')
   stop();p=start();obs['restart']=req()
   with sync_playwright() as pw:
    with tempfile.NamedTemporaryFile(mode='w',delete=False) as f:
     f.write('#!/bin/sh\nexec runuser -u nobody -- env HOME='+h+' /usr/bin/chromium "$@"\n');wrapper=f.name
    os.chmod(wrapper,0o755)
    try:
     br=pw.chromium.launch_persistent_context(h,executable_path=wrapper,args=['--disable-dev-shm-usage','--disable-gpu'],env={**ENV,'HOME':h,'PATH':ENV['PATH']+':/usr/sbin'})
     pg=br.new_page();pg.goto('http://127.0.0.1:17817/')
     pg.wait_for_timeout(700);pg.get_by_role('button').click(timeout=5500);pg.wait_for_timeout(700);obs['click']=pg.locator('body').inner_text(timeout=3000).replace('Add','').strip()
     pg.context.set_offline(True);pg.get_by_role('button').click(timeout=5200);pg.wait_for_timeout(700);obs['offline']=pg.locator('body').inner_text(timeout=3000).replace('Add','').strip();br.close()
    finally:os.unlink(wrapper)
  finally:
   if p.poll() is None:stop()
 obs['passed']=obs['click']=='2' and obs['offline']=='offline' and obs['missing'][0]==404 and all(obs[k][0]==200 and json.loads(obs[k][1])==dict(total=n) for k,n in [('fresh',0),('post',1),('restart',1)])
 return obs
def run():
 log={}
 for id,v in [('ok',APP),('inert',APP.replace("onclick=()=>load('POST')","onclick=()=>{}")),('volatile',APP.replace('counter.db',':memory:'))]:
  s=dict(dataset()['D1_pairs'],id='D4_http',public=[case(args=['--check'],out='ready\n')],brief='Create main.py Python SQLite counter bound on 127.0.0.1:17817. GET /count returns JSON total, POST increments. Unknown path 404. Persist after restart. HTML button Add refreshes output on click, offline on network failure. --check prints ready and LF.',reference={'main.py':v})
  d=W/'bench'/('web-'+id);d.mkdir(exist_ok=True,parents=True)
  src=d/'ref';src.mkdir(exist_ok=True);(src/'bin').mkdir(exist_ok=True)
  f=src/'bin/app';f.write_text('#!/usr/bin/python3\n'+v);f.chmod(0o755)
  ref=test(src);print(id,ref,flush=True);assert ref['passed']==(id=='ok')
  r=nf(d,'build',inputs(d,s,replay(s)))
  if r['response'].get('status')=='done' and not (d/'dest').exists():nf(d,'export',dict(run=r['response']['run'],dest=d/'dest'))
  log[id]=dict(qualification=ref,build=r,oracle=test(d/'dest') if (d/'dest').exists() else None)
  save(A/'results/webprobe.json',log)
if __name__=='__main__':run()
