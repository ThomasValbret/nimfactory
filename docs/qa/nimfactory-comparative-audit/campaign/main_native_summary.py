"""Consolidate native evidence. Results from simulations are kept apart from live accounting."""
from main_native import *
from main_native_extra import ci_sources
from collections import Counter
import hashlib,shutil
meta={x.stem:json.loads(x.read_text()) for x in sorted(D.glob('*.json'))}
sources=ci_sources()
def receipt(*keys):
 for name in keys:
  if name in meta:return name
 return None
def success(name):
 return name in meta and meta[name]['rc']==0
outcomes={}
for i in '1234':
 summary=S/'build'/('e2e_offline_summary'+i+'.json')
 if summary.exists() and 'tier'+i in meta:
  data=json.loads(summary.read_text())
  assert not data['real_api_enabled']
  for x in data['outcomes']:
   name=x['case_id']
   assert name not in outcomes
   retest=S/'build'/(name+'.json')
   second=None
   if 'retest-'+name in meta and retest.exists():
    again=json.loads(retest.read_text())
    assert not again['real_api_enabled']
    second=next(entry for entry in again['outcomes'] if entry['case_id']==name)
   outcomes[name]={'initial':x,'retest':second,'latest':(second or x)['status']}
def dump(file,data):
 (D.parent/file).write_text(json.dumps(data,indent=2,ensure_ascii=False)+'\n')
dump('native-e2e.json',dict(sha=sha,offline=True,outcomes=outcomes))
profiles=receipt('profiles-ca','profiles')
if success(profiles):
 prof=S if profiles=='profiles' else S.with_name('profiles-main')
 for source,target in [('report.json','native-profiles.json'),('compatibility-lock.json','native-compatibility.json')]:
  f=prof/'build/agent-profile-qualification'/source
  if f.exists():shutil.copy2(f,D.parent/target)
partitions={}
for key in ('wave-a','wave-b-engine','wave-b-core','wave-b-studio'):
 k=receipt(key+'-ca',key+'-alternatives',key)
 if k:
  log=(R/meta[k]['log']).read_text(errors='replace')
  for source in re.findall(r'=== RUN (tests/[^ ]+\.nim) ===',log):partitions[source]=k
rows=[]
for source,refs in sources.items():
 test=Path(source).stem
 k=receipt('catchup-'+test,'contract-'+test,test+'-ca',test) or partitions.get(source)
 case=None
 passed=False
 if not k:
  if 'scripts/test_providers.sh' in refs:k='providers'
  elif 'scripts/qualify_agent_profiles.py' in refs:k=profiles
  elif source=='tests/studio/test_project_command.nim':
   case='E2E-T2-FA4-006'
   k='tier2'
 if case:passed=outcomes.get(case,{}).get('latest')=='PASS'
 else:passed=success(k)
 rows.append(dict(source=source,explicit_reference=bool(refs),receipt=k,case=case,pass_in_suite=passed,rc=meta.get(k,{}).get('rc')))
probes={}
for path in sorted(S.glob('build/probe-*')):
 if path.is_file():probes[path.name]=hashlib.sha256(path.read_bytes()).hexdigest()
summary=dict(sha=sha,offline_only=True,
 primary_binaries_log='evidence/builds/main-ldd.log',
 summary_of_test_sources={'glob':'tests/*/test_*.nim','total':len(rows),'unreferenced':sum(not x['explicit_reference'] for x in rows),'pass_in_suite':sum(x['pass_in_suite'] for x in rows),'missing_receipts':sum(x['rc'] is None for x in rows)},
 test_sources=rows,initial_e2e=Counter(x['initial']['status'] for x in outcomes.values()),latest_e2e=Counter(x['latest'] for x in outcomes.values()),
 retested_e2e=[k for k,x in outcomes.items() if x['retest']],
 probe_sha256=probes,commands={k:{field:v[field] for field in ('rc','log','seconds')} for k,v in meta.items()})
dump('native-summary.json',summary)
print(summary['summary_of_test_sources'],summary['initial_e2e'],summary['latest_e2e'])
for x in rows:
 if not x['pass_in_suite'] and x['rc'] is not None:print(x['source'],x['receipt'])
if success('recipe-probe-v2'):
 paths=(R/meta['recipe-probe-v2']['log']).read_text().splitlines()
 observations=[json.loads(line) for line in paths]
 counts=Counter()
 for x in observations:
  expected=x['external']
  observed=x['verifier']['result']
  if x['verifier']['typed_accept'] != expected:counts['typed_comparator_mismatches']+=1
  counts[('true_' if expected==observed else 'false_')+('positive' if observed else 'negative')]+=1
 dump('native-recipe.json',dict(sha=sha,level='standalone Project verifier + legacy recipe custom rule, paired first and second runs',counts=counts,observations=observations))
