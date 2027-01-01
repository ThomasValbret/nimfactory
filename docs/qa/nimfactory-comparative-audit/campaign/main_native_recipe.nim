## External consumer of the pinned Project verifier. None of the audit's runtime files enter the test root.
import std/[json, os]
import nimfactory/contracts/[checks,command_cases]
import nimfactory/project/[recipe,verify]

if paramStr(1) == "--compare":
  let token=CommandCasePrefix & $(%*{"schema":CommandCaseSchema,"argv":["python3","main.py"],"exit_code":0,"timeout_ms":1000,"stdout_exact":"solar"})
  let parsed = parseCommandCase(token)
  doAssert parsed.ok
  echo $(%*{"typed_accept":commandCaseOutputFailures(parsed,paramStr(2),"").len==0})
  quit(0)
let work = paramStr(1)
let target = paramStr(2)
let buildCmd = @["gcc", "-O2", "main.c", "-o", target]
let runCmd = @["./" & target]
let effective = %*{
  "schema":RecipeSchema,"recipe_id":"solar","detect":{"files":["main.c"],"language":"c"},
  "build":buildCmd,"run":runCmd,
  "checks":[
    {"schema":CheckSpecSchema,"check_id":"compile","kind":"command","cmd":buildCmd,
     "oracle_ref":"","structural_rule":"","mandatory":true,"timeout_ms":15000,
     "expect":{"has_exit_code":true,"exit_code":0,"expected_artifacts":[target]}},
    {"schema":CheckSpecSchema,"check_id":"run_ok","kind":"command","cmd":runCmd,
     "oracle_ref":"","structural_rule":"","mandatory":true,"timeout_ms":10000,
     "expect":{"has_exit_code":true,"exit_code":0,"custom_rule":"stdout_exact:solar"}}
  ],"env":newJObject()}
writeFile(work / "recipe.json", $effective)
let r=verifyStepCriteria(loadProjectRecipe(work),work,work,@["compile","run_ok"],finalStep=true)
echo $(%*{"result":r.ok,"message":r.message,"tree":r.details["tree_identity"],
  "prior_ok":r.details{"observed_verify_ok"}.getBool(r.ok),"proofs":r.checkResults.len})
