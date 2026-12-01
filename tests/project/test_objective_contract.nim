## M8 Lot A: ObjectiveContract schema, synthesis fallback, exclusion merge.

import std/[os, json, strutils, times]
import nimfactory/contracts/[planning, errors]
import nimfactory/project/plan_context
import nimfactory/mission/apply

template expectFactoryErr(expectedCode: FactoryErrorCode; body: untyped) =
  var raised = false
  try:
    body
  except FactoryError as e:
    raised = true
    doAssert e.code == expectedCode, "expected " & $expectedCode & " got " & $e.code & ": " & e.msg
  doAssert raised, "expected FactoryError(" & $expectedCode & ")"

proc fixtureDir(): string =
  if dirExists("tests/fixtures/contracts"):
    return "tests/fixtures/contracts"
  "tests/fixtures/contracts"

block roundtripOk:
  let raw = readFile(fixtureDir() / "objective_contract_ok.json")
  let oc = objectiveContractFromJsonStrict(raw)
  doAssert hasObjectiveContract(oc)
  doAssert objectiveContractFromJsonStrict($objectiveContractToJson(oc)) == oc
  echo "objective_contract_roundtrip: ok"

block rejectUnknownAndEmpty:
  expectFactoryErr(fecValidationFailed):
    discard objectiveContractFromJsonStrict(
      readFile(fixtureDir() / "objective_contract_bad_unknown.json"))
  expectFactoryErr(fecValidationFailed):
    discard objectiveContractFromJsonStrict(
      readFile(fixtureDir() / "objective_contract_bad_empty_checks.json"))
  echo "objective_contract_negatives: ok"

block synthesizeFallbackStructured:
  let plan = %*{
    "summary": "Créer hello.py",
    "final_criteria": ["Le programme affiche bonjour", "fichier créé"],
    "mandate_sketch": {
      "goal": "hello CLI",
      "files_likely": ["hello.py"],
      "exclusions": ["vendor/"]
    }
  }
  let oc = synthesizeObjectiveContract(
    "Créer hello.py qui affiche bonjour", plan, cwd = "")
  doAssert oc.schema == ObjectiveContractSchema
  doAssert oc.goal == "hello CLI"
  doAssert "file_exists:hello.py" in oc.checks or "file_exists" in oc.checks
  doAssert "program_runs" in oc.checks
  doAssert "stdout_contains:bonjour" in oc.checks
  doAssert "hello.py" in oc.expectedFiles
  doAssert "vendor" in oc.excludedPaths
  doAssert oc.toolchain in ["python", "generic"]
  # No free-form prose left in checks.
  for c in oc.checks:
    doAssert "affiche" notin c.toLowerAscii
  echo "objective_contract_synthesize: ok"

block resolvePrefersPlannerContract:
  let plan = parseJson("""{
    "summary": "x",
    "objective_contract": {
      "schema": "nimfactory.objective/0.1",
      "goal": "Exact contract from planner",
      "checks": ["file_exists:app.py", "program_runs", "stdout_exact:ok"],
      "expected_files": ["app.py"],
      "excluded_paths": ["secrets"],
      "toolchain": "python"
    },
    "mandate_sketch": {"goal": "ignored"}
  }""")
  let r = resolveObjectiveContract(plan, "ignored objective", "")
  doAssert not r.usedFallback
  doAssert r.contract.goal == "Exact contract from planner"
  doAssert r.contract.checks == @[
    "file_exists:app.py", "program_runs", "stdout_exact:ok"]
  echo "objective_contract_resolve_nominal: ok"

block resolveInvalidFallsBack:
  let plan = %*{
    "summary": "x",
    "objective_contract": {
      "schema": "nimfactory.objective/0.1",
      "goal": "bad",
      "checks": [],
      "expected_files": [],
      "excluded_paths": [],
      "toolchain": "python"
    },
    "final_criteria": ["program_runs"],
    "mandate_sketch": {"goal": "fallback goal", "files_likely": ["main.py"]}
  }
  let r = resolveObjectiveContract(plan, "main.py run", "")
  doAssert r.usedFallback
  doAssert r.contract.goal == "fallback goal"
  doAssert "program_runs" in r.contract.checks
  echo "objective_contract_resolve_fallback: ok"

block attachMergesExclusions:
  let oc = ObjectiveContract(
    schema: ObjectiveContractSchema,
    goal: "g",
    checks: @["program_runs"],
    expectedFiles: @["a.py"],
    excludedPaths: @["vendor", "tmp/cache"],
    toolchain: "python"
  )
  validateObjectiveContract(oc)
  let mandate = attachObjectiveContractToMandate(%*{
    "goal": "",
    "exclusions": ["docs/secret.md"]
  }, oc)
  doAssert mandate{"objective_contract"}{"schema"}.getStr == ObjectiveContractSchema
  let excl = extractExclusions(mandate)
  doAssert "docs/secret.md" in excl
  doAssert "vendor" in excl
  doAssert "tmp/cache" in excl
  doAssert pathMatchesExclusion("vendor/pkg/x.nim", excl)
  doAssert pathMatchesExclusion("tmp/cache/a", excl)
  doAssert not pathMatchesExclusion("src/a.py", excl)
  echo "objective_contract_attach_exclusions: ok"

echo "test_objective_contract: ok"
