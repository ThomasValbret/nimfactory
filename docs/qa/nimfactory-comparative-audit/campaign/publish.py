from offline import *
def run():
 branch=W/'instrumented-publish'
 shutil.copytree(W/'nimfactory2/src',branch)
 file=branch/'nf2/engine.nim';before=file.read_bytes()
 added=b'    sleep(2000) # audit hook, widen pre-seal interval only\n'
 after=before.replace(b'    s.seal(run,epoch,parent,receipt)',added+b'    s.seal(run,epoch,parent,receipt)')
 assert after.count(added)==1;file.write_bytes(after)
 b=proc(['nim','c','-d:release','-d:ssl','--hints:off','-o:nf-cut','nf.nim'],branch,env={'HOME':str(branch)})
 assert b['rc']==0
 exe=branch/'nf-cut'
 log=dict(source=SHA['nimfactory2'],file='src/nf2/engine.nim',inserted_before='s.seal(run,epoch,parent,receipt)',line=added.decode(),old_sha256=sha(before),new_sha256=sha(after),binary_sha256=sha(exe.read_bytes()))
 for event in ('kill','cancel','control'):
  d=prepare('publish-'+event);s=dataset()['D1_pairs'];args=inputs(d,s,replay(s))
  nf(d,'init',{'limit':0})
  p=sp.Popen([exe,'build','--root:'+str(d/'registry')]+['--'+k+':'+str(v) for k,v in args.items()],env=ENV,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
  while p.poll() is None:
   a=next((d/'registry').glob('runs/*/published/app.tar.gz'),None)
   if a:break
   time.sleep(.007)
  assert a
  rid=a.parents[1].name;run={'run':rid};old=sha(a.read_bytes())
  z=dict(before=nf(d,'inspect',run)['response']['status'],archive_before=old)
  if event=='kill':p.kill()
  if event=='cancel':z['stop']=nf(d,'cancel',run)
  z['rc']=p.wait(timeout=10)
  z['resumed']=collect2(d,nf(d,'resume',run),s['hidden'])
  z['archive_after']=sha(a.read_bytes()) if a.exists() else None
  z['export']=nf(d,'export',dict(run=rid,dest=d/'out2'))
  print(event,z['rc'],z['resumed']['status'],z['export']['rc'],old==z['archive_after'],flush=True)
  log[event]=z
 d=prepare('missing-nim');s=dataset()['D1_nim'];args=inputs(d,s,replay(s))
 log['missing_nim']=nf(d,'build',args,env={'PATH':'/absent'})
 save(A/'results/publish_variant.json',log)
if __name__=='__main__':run()
