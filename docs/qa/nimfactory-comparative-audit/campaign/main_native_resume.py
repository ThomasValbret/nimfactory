"""After an interrupted launcher, preserve any orphan's log and re-run with measured exit."""
from main_native import *
for test in ('test_recipe_v02','test_repomap','test_step_contract'):
 unit('tests/project/'+test+'.nim',opts='--parallelBuild:2 --nimcache:build/nimcache-resume')
if not (D/'test_project_run_regressions.json').exists():
 old=R/'evidence/tests/main-test_project_run_regressions.log'
 if old.exists():old.rename(old.with_name('main-project-run-interrupted.log'))
 unit('tests/project/test_project_run_regressions.nim',opts='--parallelBuild:2 --nimcache:build/nimcache-resume')
