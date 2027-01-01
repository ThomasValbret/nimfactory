"""Start long shards ahead. Do not start another dispatcher while they run."""
from main_native import *
with cf.ThreadPoolExecutor(2) as p:
 p.submit(run,'providers','bash scripts/test_providers.sh')
 p.submit(run,'tier2','build/run_e2e --tier 2 --verify-coverage --strict-binaries --json --json-out build/e2e_offline_summary2.json')
