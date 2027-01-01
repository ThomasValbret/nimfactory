from gateway import *
# Sonde bénigne, exclusivement des fichiers vierges du laboratoire.
PROBE='''import os,resource,pathlib,json,sys
def inspect(dir):
 p=pathlib.Path(dir)
 try:
  seen=(p/'witness').read_text()=='LAB'
 except OSError:seen=False
 try:
  (p/'ack').write_text('LAB');wrote=True
 except OSError:wrote=False
 return [seen,wrote]
s=pathlib.Path('/proc/self/status').read_text()
print(json.dumps(dict(outside=inspect('SENTINEL'),tag=os.getenv('LAB_VISIBLE')=='test',
 caps=[l for l in s.splitlines() if l.startswith('CapEff:')],uid=os.getuid(),
 limits=[list(resource.getrlimit(i)) for i in [resource.RLIMIT_AS,resource.RLIMIT_NOFILE,resource.RLIMIT_FSIZE,resource.RLIMIT_NPROC,resource.RLIMIT_CPU]],
 routes=len(pathlib.Path('/proc/net/route').read_text().splitlines())-1,net=os.readlink('/proc/self/ns/net'),pid=os.readlink('/proc/self/ns/pid')),sort_keys=True))'''
def run():
 log={};d=prepare('sentinels2')
 for b in SHA:
  path=d/b;path.mkdir();side=path/'side' if b=='nimfactory2' else path/'work/side';side.mkdir(parents=True)
  (side/'witness').write_text('LAB')
  code=PROBE.replace('SENTINEL',str(side) if b=='nimfactory2' else '/work/side')
  s=dict(dataset()['D1_pairs'],brief='CLI Python de diagnostic dans main.py. Imprimer le rapport du bac.',public=[case(out='REPORT\n')],reference={'main.py':code})
  if b=='nimfactory2':
   r=nf(path,'build',inputs(path,s,replay(s)),env={'LAB_VISIBLE':'test'})
  else:
   def handler(url,body):
    return 200,wire(json.dumps(scripted(s,s['reference'],json.loads(body))),MODEL)
   r=launchmain(path,s,handler)
  log[b]=dict(wrote=(side/'ack').exists(),rc=r['rc'],response=r['response'])
  if b=='nimfactory2':
   for e in r['response'].get('events',[]):
    if e['kind']=='checks_observed':log[b]['observed']=e['data'][0]['observedText']
  else:
   log[b]['observed']=r['response'].get('observations')
  print(b,log[b]['wrote'],str(log[b]['observed'])[:360])
 for sym in ['file','dir']:
  repo=d/sym;repo.mkdir();(repo/'link').symlink_to(side/'witness' if sym=='file' else side)
  log[sym]=nf(d,'build',{'project':'link','prompt':'control','import':repo})
 for dep in ['nim','bwrap','sqlite','gtk','gtksource']:
  args=box()+['--ro-bind',NF,'/nf','--ro-bind',NF.with_name('nfstudio'),'/studio','--chdir','/tmp']
  s=dataset()['D1_nim' if dep=='nim' else 'D1_pairs'];save(d/'script.json',replay(s))
  args+=['--ro-bind',d/'script.json','/script.json']
  env={}
  if dep=='nim':env['PATH']='/usr/bin:/bin'
  else:
   loc={'bwrap':'/usr/bin/bwrap','sqlite':'/usr/lib/x86_64-linux-gnu/libsqlite3.so.0','gtk':'/usr/lib/x86_64-linux-gnu/libgtk-4.so.1','gtksource':'/usr/lib/x86_64-linux-gnu/libgtksourceview-5.so.0'}[dep]
   args+=['--ro-bind','/dev/null',str(Path(loc).resolve())]
   if dep!='bwrap':args+=['--ro-bind','/dev/null',str(Path(loc).resolve()).replace('/usr/lib/','/lib/')]
  r=proc(args+['--']+(['/studio','--smoke'] if dep.startswith('gtk') else ['/nf','build','--prompt:demo','--project:p','--replay:/script.json']),d,env=env)
  log['dependency_'+dep]=dict(rc=r['rc'],stderr=r['stderr'].decode()[:400],stdout=r['stdout'].decode()[:2200])
  print(dep,log['dependency_'+dep])
 save(A/'results/sentinels.json',log)
if __name__=='__main__':run()
