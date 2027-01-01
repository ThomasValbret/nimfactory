"""Relecture physique finale sur la copie privée. Ne lance ni programme ni extraction tar."""
import csv, json, tarfile, io, copy
from pathlib import PurePosixPath
from collections import Counter
from core import A,W,SHA,files,sha,Path,save
def digest(data):
 return dict(bytes=len(data),sha256=sha(data))
def read_package(raw):
 contents={};modes={};total=0
 if len(raw)>33554432:raise ValueError('archive trop grande')
 with tarfile.open(fileobj=io.BytesIO(raw),mode='r:gz') as package:
  for i,member in enumerate(package):
   name=PurePosixPath(member.name)
   if i>1024 or name.is_absolute() or '..' in name.parts:raise ValueError('chemin ou volume')
   if member.isdir():continue
   key=str(name)
   total+=member.size
   if not member.isfile() or key in contents or total>67108864:raise ValueError('entrée tar')
   contents[key]=digest(package.extractfile(member).read())
   modes[key]=bool(member.mode&0o111)
 return contents,modes
def compact(value):
 return json.dumps(value,ensure_ascii=False,separators=(',',':')).encode()
def manifest(tree,modes):
 return sha(compact([dict(path=k,sha256=v['sha256'],size=v['bytes'],executable=modes[k]) for k,v in sorted(tree.items())]))
def compare(raw,rec,tree,modes):
 package,execs=read_package(raw)
 expect={x['path']:dict(bytes=x['size'],sha256=x['sha256']) for x in rec['content']}
 wanted={x['path']:x['executable'] for x in rec['content']}
 other={k:v for k,v in package.items() if k!='contents.json'}
 return dict(archive_sha256=sha(raw),archive_bytes=len(raw),archive_matches=sha(raw)==rec['archiveSha256'],
             manifest_matches=manifest(package,execs)==rec['manifestSha256'],
             contents_matches=package.get('contents.json')==digest(compact(rec['content'])),
             receipt_matches=expect==other and len(expect)==len(rec['content']),
             receipt_exec_matches=wanted=={k:execs[k] for k in other},
             export_matches=package==tree,export_exec_matches=modes==execs)
def qualify():
 raw=io.BytesIO();item=dict(path='bin/app',sha256=sha(b'demonstration'),size=len(b'demonstration'),executable=True)
 data={'bin/app':b'demonstration','contents.json':compact([item])}
 with tarfile.open(fileobj=raw,mode='w:gz') as z:
  for k,v in data.items():
   t=tarfile.TarInfo(k);t.mode=0o755 if k=='bin/app' else 0o644;t.size=len(v);z.addfile(t,io.BytesIO(v))
 raw=raw.getvalue()
 tree={k:digest(x) for k,x in data.items()};modes={'bin/app':True,'contents.json':False}
 rec=dict(content=[dict(path='bin/app',sha256=sha(data['bin/app']),size=len(data['bin/app']),executable=True)],archiveSha256=sha(raw),manifestSha256=manifest(tree,modes))
 checks={'reference':all(compare(raw,rec,tree,modes).values())}
 for field in ['archiveSha256','manifestSha256']:
  checks[field]=not all(compare(raw,dict(rec,**{field:'0'*64}),tree,modes).values())
 bad=copy.deepcopy(rec);bad['content'][0]['size']-=1
 checks['receipt']=not compare(raw,bad,tree,modes)['receipt_matches']
 checks['executable']=not compare(raw,rec,tree,dict.fromkeys(modes,False))['export_exec_matches']
 checks['wrong_destination']=not compare(raw,rec,{**tree,'bin/app':digest(b'wrong')},modes)['export_matches']
 try:read_package(raw[:16]);checks['truncated']=False
 except (EOFError,tarfile.TarError):checks['truncated']=True
 if not all(checks.values()):raise ValueError(checks)
 return checks
def run():
 log={'qualification':qualify(),'observations':[]}
 root=(W/'bench').resolve()
 for r in csv.DictReader((A/'results/comparison.csv').open()):
  if r['done']!='1':continue
  j=json.loads((A/r['evidence']).read_text());resp=j['build']['response']
  main=r['branch']=='main'
  if main:
   path=Path(resp['delivered_tree']).relative_to('/work')
   dest=root/('main-'+r['id'])/'work'/path
  else:
   rec=resp['receipt'];arc=Path(rec['archive'])
   if not arc.resolve().is_relative_to(root):raise ValueError('archive hors banc')
   dest=arc.parents[4]/'output'
  if not dest.resolve().is_relative_to(root):raise ValueError('destination hors banc')
  if any(p.is_symlink() for p in dest.rglob('*')):raise ValueError('lien')
  tree=files(dest)
  result={k:r[k] for k in ['branch','id','sha','mode','population']}
  result.update(file_count=len(tree),unchanged=bool(tree) and tree==j['files'])
  if not main:result.update(compare(arc.read_bytes(),rec,tree,{k:bool((dest/k).stat().st_mode&0o111) for k in tree}))
  result['ok']=all(v for v in result.values() if type(v) is bool)
  log['observations'].append(result)
 save(A/'results/delivery_recheck.json',log)
 print(Counter((z['branch'],z['ok']) for z in log['observations']))
 print([(z['id'],[k for k,v in z.items() if v is False]) for z in log['observations'] if not z['ok']][:5])
if __name__=='__main__':run()
