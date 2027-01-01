from main_native import *
import shutil
shutil.copy2(C/'main_native_ledger.nim',S/'build')
if run('ledger-build',nim+' -o:build/probe-ledger build/main_native_ledger.nim',True):
 raise SystemExit(1)
run('ledger-processes-v2',r"""python3 - <<'INNER'
import subprocess as sp,json
bin='build/probe-ledger'
def start(root,who):
 p=sp.Popen([bin,root,who],text=True,stdin=sp.PIPE,stdout=sp.PIPE)
 assert p.stdout.readline().strip()=='READY'
 return p
def finish(p):
 data=json.loads(p.communicate('reserve\n',timeout=5)[0])
 assert p.returncode==0
 return data
for concurrent in [False,True]:
 for k in range(3):
  root=f'/tmp/accounts-{concurrent}-{k}'
  sp.check_call([bin,root,'init'])
  a=start(root,'first')
  if concurrent:b=start(root,'second')
  ra=finish(a)
  if not concurrent:b=start(root,'second')
  rb=finish(b)
  report=sp.run([bin,root,'read'],text=True,capture_output=True)
  print(json.dumps(dict(preopened=concurrent,iteration=k,first=ra,second=rb,cap=100,accepted=70*sum('reservation_id' in x for x in [ra,rb]),snapshot_rc=report.returncode,snapshot=report.stdout,error=report.stderr)))
INNER""")
