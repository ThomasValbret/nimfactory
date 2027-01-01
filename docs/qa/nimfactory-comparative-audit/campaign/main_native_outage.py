"""Observe the 503 branch of the failing native assertion without changing the engine."""
from main_native import *
import hashlib
src=S/'tests/mission/test_noop_recovery.nim'
x=src.read_text()
fragment=x.split('block noopTriggersRecovery',1)[0].split('proc runMockMission',1)[0] + 'block recoveryProviderFailureReportsModelFailed:' + x.split('block recoveryProviderFailureReportsModelFailed:',1)[1].split('    doAssert r.verdict',1)[0]
probe=S/'build/outage.nim'
probe.write_text(fragment.replace('import ../helpers/', 'import ../tests/helpers/') + '    echo $(%*{"calls": r.providerCalls,"verdict":r.verdict,"available":r.provider.available,"provider_code":r.provider.code,"ok":r.ok})\n')
if run('outage-build',nim+' -o:build/probe-outage build/outage.nim',True):
 raise SystemExit(1)
run('outage-observe','sha256sum tests/mission/test_noop_recovery.nim build/outage.nim build/probe-outage; for i in 1 2 3; do build/probe-outage; done')
