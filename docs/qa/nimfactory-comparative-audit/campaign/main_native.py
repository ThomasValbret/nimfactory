#!/usr/bin/env python3
from pathlib import Path
import fcntl
import subprocess as sp, json, os, sys,time,concurrent.futures as cf, re
C=Path(__file__).resolve().parent
R=Path(os.environ.get("MAIN_AUDIT_OUTPUT",str(C.parent))).resolve()
S=Path(sys.argv[1]).resolve()
sha='10a1b48c9404950ad531e198e226d9785a709b24'
assert sp.check_output(['git','rev-parse','HEAD'],cwd=S,text=True).strip()==sha
D=R/'results/main/native'
D.mkdir(parents=True,exist_ok=True)
for category in ['tests','builds']:
 (R/'evidence'/category).mkdir(parents=True,exist_ok=True)
def run(key,cmd,build=False,src=S):
 assert 'omnitest' not in cmd.lower()
 (S/'build').mkdir(exist_ok=True)
 with (S/'build'/('audit-'+key+'.lock')).open('a') as lock:
  fcntl.flock(lock,fcntl.LOCK_EX)
  return locked(key,cmd,build,src)
def locked(key,cmd,build,src):
 f=D/(key+'.json')
 if f.exists():return json.loads(f.read_text())['rc']
 log=R/'evidence'/('builds' if build else 'tests')/('main-'+key+'.log')
 st=time.monotonic()
 with log.open('wb') as out:
  rc=sp.call(['timeout',os.environ.get('MAIN_AUDIT_TIMEOUT','3600'),'bash',C/'main_native_box.sh',src,'bash','-ec',cmd],stdout=out,stderr=sp.STDOUT)
 t=round(time.monotonic()-st,3)
 tmp=f.with_suffix('.tmp')
 tmp.write_text(json.dumps(dict(sha=sha,id=key,command=cmd,rc=rc,seconds=t,log=str(log.relative_to(R))),indent=2)+'\n')
 os.replace(tmp,f)
 print(key,rc,t,flush=True)
 return rc
nim='nim c --hints:off --warnings:off --path:src --path:vendor/NimAgentLibrary/src --path:vendor/nimgraph/src '
if __name__=='__main__' and 'build' in sys.argv:
 with cf.ThreadPoolExecutor(3) as p:
  builds=[]
  for key,cmd in dict(cli=nim+'-d:release -d:ssl -o:build/nimfactory_cli src/nimfactory_cli.nim',studio='nim e scripts/build_studio.nims',e2e=nim+'-d:release --path:tests/e2e --nimcache:build/nimcache_e2e -o:build/run_e2e tests/e2e/run_e2e.nim').items():
   builds.append(p.submit(run,key,cmd,True))
  if any(t.result() for t in builds): raise SystemExit('Build failure, see evidence/builds.')
 run('ldd','for f in build/nimfactory_cli build/nimfactory-studio build/run_e2e; do stat -c "%n %s" "$f"; sha256sum "$f"; ldd "$f"; done; sha256sum build/studio/client.js',True)
def unit(source,key=None,opts=''):
 return run(key or Path(source).stem,nim+'-r '+opts+' -o:build/direct-'+Path(source).stem+' '+source)
def waveb():
 import shutil
 B=S.with_name('waveb-main')
 if not B.exists():
  shutil.copytree(S,B,ignore=lambda src,names:['build'] if Path(src)==S else [])
  (B/'build').mkdir()
 for name in ['core','engine','studio']:
  if name=='studio':
   while not (D/'studio.json').exists():time.sleep(3)
   shutil.copy2(S/'build/nimfactory-studio',B/'build/nimfactory-studio')
  run('wave-b-'+name,'bash scripts/test_wave_b_m1.sh '+name,src=B)
def profiles():
 if not run('profiles','python3 scripts/qualify_agent_profiles.py'):
  run('profilelock','python3 scripts/verify_profile_lock.py --self-test && (cd src/nimfactory/agents && python3 ../../../scripts/verify_profile_lock.py --stdout --evidence build/agent-profile-qualification) > build/profile-lock-from-module.json && cmp build/agent-profile-qualification/compatibility-lock.json build/profile-lock-from-module.json')
  unit('tests/qualification/test_profile_lock_v1.nim',opts='-d:nimfactoryProfileEvidence=build/agent-profile-qualification')
def wavea():
 run('testf0','nimble --offline --useSystemNim -n testf0')
 run('wave-a','bash scripts/test_wave_a.sh')
 run('providers','bash scripts/test_providers.sh')
def cmd_suite():
 for f in ['test_campaign_build_identity','test_lot4_protocol','test_campaign_case_bundle']:
  run(f,'python3 -B tests/service/'+f+'.py')
 for f in re.findall(r'  (tests/[\w/]+\.nim)',(S/'scripts/test_campaigns.sh').read_text()):
  unit(f,'contract-'+Path(f).stem,'--nimcache:build/nimcache-campaigns')
 for f in ['test_compact_verifier_cli','test_verifier_recovery_cli','test_campaign_case_bundle_cli']:
  run(f,'python3 -B tests/service/'+f+'.py /src/build/nimfactory_cli')
def e2e():
 while not all((D/(k+'.json')).exists() for k in ('cli','studio','e2e')):time.sleep(3)
 run('self_test','build/run_e2e --self-test --json')
 run('crash','python3 scripts/m12_campaign.py --crash-self-test build/nimfactory_cli')
 for tier in '1234':
  run('tier'+tier,'build/run_e2e --tier '+tier+' --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary'+tier+'.json')
if __name__=='__main__' and 'suites' in sys.argv:
 with cf.ThreadPoolExecutor(4) as p:
  suites=[p.submit(t) for t in (wavea,profiles,waveb,e2e,cmd_suite)]
  for t in suites: t.result()
if __name__=='__main__' and 'repeat' in sys.argv:
 for name in ['core','engine']:
  run('wave-b-'+name+'-alternatives','bash scripts/test_wave_b_m1.sh '+name,src=S.with_name('waveb-main'))
