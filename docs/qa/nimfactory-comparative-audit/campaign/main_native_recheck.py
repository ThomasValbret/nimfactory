"""One controlled retest of native offline E2E failures. Never pass --real-api."""
from main_native import *
for tier in sys.argv[2:]:
 if tier=='self':
  run('self_test-light','build/run_e2e --self-test --json')
  continue
 assert tier in ['1','2','3','4']
 f=S/'build'/('e2e_offline_summary'+tier+'.json')
 if not f.exists(): continue
 data=json.loads(f.read_text())
 for outcome in data['outcomes']:
  if outcome['status'] in ['PASS','SKIP_REAL_API_DISABLED']:continue
  name=outcome['case_id']
  assert re.fullmatch('E2E-T[1-4]-FA[1-7](-FA[1-7])?-[0-9]{3}',name)
  cmd='build/run_e2e --id '+name+' --strict-binaries --json --json-out build/'+name+'.json'
  run('retest-'+name,cmd)
