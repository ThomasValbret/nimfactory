"""Run blocks hidden by two early assertion failures. These are new diagnostic consumers."""
from main_native import *
test=S/'tests/project/test_step_contract.nim'
original=test.read_text()
prefix=original.split('block countProposals:',1)[0].replace('import ../helpers/', 'import ../tests/helpers/')
blocks=['multiRefuseNoWrite','oneRecoveryCeiling','recoveryMayRevisePlan','ambiguousThenHelpers']
for i,b in enumerate(blocks):
 code=original.split('block '+b+':',1)[1].split('\nblock ',1)[0].split('echo "ALL project',1)[0]
 if b=='multiRefuseNoWrite':
  replacement='echo $(%*{"verdict":r.verdict,"reason":r.report{"refuse_code"}.getStr,"wrote":r.report{"apply"}{"wrote"}.getBool})'
  code=code.replace('doAssert r.verdict == "multi_proposal_refused", r.verdict',replacement)
 prefix+='\nif paramStr(1) == "'+b+'":'+code
target=S/'build/diagnostic_steps.nim'
target.write_text(prefix)
if not run('diag-steps-build',nim+' -o:build/probe-steps build/diagnostic_steps.nim',True):
 for block in blocks:
  run('diag-steps-'+block,'build/probe-steps '+block)
other=S/'tests/project/test_recipe_v02.nim'
target=S/'build/diagnostic_recipe.nim'
target.write_text(other.read_text().split('\ntestMigratedFixturesAndRecipes()',1)[0]+'\ntestChallengerRegressions()\n')
run('diag-recipe-tail',nim+' -r -o:build/probe-recipe-tail build/diagnostic_recipe.nim')
run('diag-identities','sha256sum tests/project/test_recipe_v02.nim tests/project/test_step_contract.nim build/{diagnostic_steps.nim,diagnostic_recipe.nim,main_native_recipe.nim,probe-steps,probe-recipe-tail,probe-recipe}',True)
