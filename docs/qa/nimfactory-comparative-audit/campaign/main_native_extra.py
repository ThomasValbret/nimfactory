from main_native import *
import shutil
def ci_sources():
 inputs=['.github/workflows/ci.yml','nimfactory.nimble','scripts/test_wave_a.sh','scripts/test_wave_b_m1.sh','scripts/test_campaigns.sh','scripts/test_providers.sh','scripts/qualify_agent_profiles.py']
 inputs += [str(x.relative_to(S)) for x in S.glob('tests/e2e/suites/**/*.nim')]
 out={}
 for f in sorted(S.glob('tests/*/test_*.nim')):
  src=str(f.relative_to(S))
  out[src]=[name for name in inputs if src in (S/name).read_text()]
 (R/'results/main/native-ci.json').write_text(json.dumps({'sha':sha,'sources':out},indent=2)+'\n')
 return out
def extra():
 run('loan-oracle','python3 tests/project/test_loan_oracle.py')
 alone=[src for src,refs in ci_sources().items() if not refs]
 for src in alone:
  unit(src,opts='--parallelBuild:2 --nimcache:build/nimcache-extra')
def recent():
 for src,refs in ci_sources().items():
  if '.github/workflows/ci.yml' in refs and not any(k in src for k in ['profile_lock_v1','test_provider_execution','test_campaign.nim']):
   unit(src,opts='--parallelBuild:2 --nimcache:build/nimcache-recent')
def rerun_profiles():
 while not (D/'profiles.json').exists(): time.sleep(2)
 if json.loads((D/'profiles.json').read_text())['rc'] and not (D/'profiles-ca.json').exists():
  prof=S.with_name('profiles-main')
  if not prof.exists():
   shutil.copytree(S,prof,ignore=lambda src,names:['build'] if Path(src)==S else [])
   (prof/'build').mkdir()
  if not run('profiles-ca','python3 scripts/qualify_agent_profiles.py',src=prof):
   run('profilelock-ca','python3 scripts/verify_profile_lock.py --self-test && (cd src/nimfactory/agents && python3 ../../../scripts/verify_profile_lock.py --stdout --evidence build/agent-profile-qualification) > build/profile-lock-from-module.json && cmp build/agent-profile-qualification/compatibility-lock.json build/profile-lock-from-module.json',src=prof)
   run('test_profile_lock_v1-ca',nim+' -r -d:nimfactoryProfileEvidence=build/agent-profile-qualification -o:build/test_profile_lock_v1 tests/qualification/test_profile_lock_v1.nim',src=prof)
def other():
 while not all((D/(k+'.json')).exists() for k in ('cli','studio','e2e')):time.sleep(3)
 run('browser-lot3','NF_CHROMIUM_BIN=/usr/lib/chromium/chromium python3 tests/studio/lot3_browser.py')
 run('nobuild','mkdir /tmp/naked; cp build/nimfactory_cli build/nimfactory-studio /tmp/naked/; cd /tmp/naked; ./nimfactory_cli --help; ./nimfactory-studio --help',True)
 run('pure','nim c --hints:off --warnings:off --path:src -o:build/contracts_check src/nimfactory/contracts.nim')
 for f in ['test_provider_execution','test_campaign']:
  unit('tests/f0/'+f+'.nim','pure-'+f,'--noNimblePath -d:nimagentSrc=/nonexistent -d:nimgraphSrc=/nonexistent')
def later_tiers():
 while not all((D/(k+'.json')).exists() for k in ('cli','studio','e2e')):time.sleep(3)
 for tier in '43':
  run('tier'+tier,'build/run_e2e --tier '+tier+' --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary'+tier+'.json')
if __name__=='__main__':
 with cf.ThreadPoolExecutor(4) as p:
  jobs=[]
  for t in (other,rerun_profiles,later_tiers,recent,extra):
   jobs.append(p.submit(t))
  for t in jobs: t.result()
