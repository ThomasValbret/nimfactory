from pathlib import Path
import subprocess as s,sys,time,json,tempfile,hashlib,resource
a=Path(__file__).resolve().parents[1]
b=Path(sys.argv[1]).resolve()
out=a/'evidence/builds'
def run(command,tag):
 start=time.monotonic()
 with (out/('nf2-'+tag+'.txt')).open('wb') as f:
  p=s.run(['bash','-ec',command],stdout=f,stderr=s.STDOUT,cwd=b,env={'PATH':'/usr/local/bin:/usr/bin:/bin','HOME':h,'LANG':'C.UTF-8'})
 return dict(command=command,exit=p.returncode,seconds=time.monotonic()-start,maxRSS_cumulative_KiB=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss)
d={}
for i in [1,2]:
 with tempfile.TemporaryDirectory() as h:
  for name in ['nfstudio','nf']:
   key=name+str(i)
   d[key]=run('mkdir -p build && nim c -d:release '+('-d:ssl ' if name=='nf' else '')+f'--hints:off -o:build/{name} src/{name}.nim',key)
   p=b/'build'/name
   if p.exists():
    d[key].update(bytes=p.stat().st_size,sha256=hashlib.sha256(p.read_bytes()).hexdigest())
    run(f'ldd build/{name}',name+'-ldd')
   print(key,d[key],flush=True)
  if i==1:
   d['native']=run('bash tests/test.sh','suite')
   print(d['native'],flush=True)
  (a/'results/nimfactory2/native.json').write_text(json.dumps(d,indent=2))
