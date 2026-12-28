## M8 Lot A: ask_plan emits ObjectiveContract; fallback event; verify/apply consume it.

import std/[os, osproc, json, strutils, times, sequtils]
import nimfactory/application/compose
import nimfactory/contracts/[planning, command_cases, checks, ids, plan_result]
import nimfactory/mission/apply
import nimfactory/project/[pipeline, types, store, plan_context, verify, objective_requirements, objective_admission, brief_review, deterministic_step, tree_id, recipe, supervisor, reflection]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let mockDir = root / "tests" / "fixtures" / "mock_llm"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_oc_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

template withPricedMockOpenAiEnv(server, directory, body: untyped) =
  ## Financial trace and paid-repair witnesses use an explicit synthetic rate
  ## for their exact mock endpoint. Other mocks retain unknown-cost behavior.
  withMockOpenAiEnv(server):
    let cataloguePath = directory / "mock-provider-catalog.json"
    let observed = getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    let expires = (getTime() + initDuration(hours = 1)).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    writeFile(cataloguePath, $(%*{"schema": "nimfactory.provider-catalog/0.1",
      "generated_at": observed, "models": [{"provider": "openai",
        "id": "gpt-4o-mini", "name": "offline trace fixture", "base_url": server.baseUrl(),
        "source_url": "https://fixtures.invalid/openai-pricing", "observed_at": observed,
        "expires_at": expires, "pricing": {"status": "known", "currency": "USD",
          "unit": "microusd_per_million_tokens", "input": "150000", "output": "600000",
          "cached_input": "75000", "source_url": "https://fixtures.invalid/openai-pricing",
          "observed_at": observed, "expires_at": expires, "method": "verified_snapshot",
          "verification_ref": "offline-trace-reconciliation-fixture"}}]}))
    let hadCatalogue = existsEnv("NIMFACTORY_PROVIDER_CATALOG")
    let previousCatalogue = getEnv("NIMFACTORY_PROVIDER_CATALOG")
    putEnv("NIMFACTORY_PROVIDER_CATALOG", cataloguePath)
    defer:
      if hadCatalogue: putEnv("NIMFACTORY_PROVIDER_CATALOG", previousCatalogue)
      else: delEnv("NIMFACTORY_PROVIDER_CATALOG")
    body

proc eventKinds(storePath, projectId: string): seq[string] =
  result = @[]
  let evs = listEvents(storePath, projectRunId(projectId), afterSeq = 0, limit = 200)
  if evs.kind != JArray:
    return
  for ev in evs:
    let k = ev{"kind"}.getStr("")
    if k.len > 0 and k notin result:
      result.add(k)
    let bodyKind = ev{"body"}{"kind"}.getStr(ev{"payload"}{"kind"}.getStr(""))
    if bodyKind.len > 0 and bodyKind notin result:
      result.add(bodyKind)
    # normalizeRunEvent may keep kind at top-level after wrap
    let nested = ev{"event"}{"kind"}.getStr("")
    if nested.len > 0 and nested notin result:
      result.add(nested)

proc hasEventKind(storePath, projectId, want: string): bool =
  ## Match the event kind field, not a payload boolean flag of the same name.
  let evs = listEvents(storePath, projectRunId(projectId), afterSeq = 0, limit = 500)
  if evs.kind != JArray:
    return false
  for ev in evs:
    if ev.kind != JObject:
      continue
    if ev{"kind"}.getStr("") == want:
      return true
    # Wrapped RunEvent body may nest the project kind.
    if ev{"body"}{"kind"}.getStr("") == want:
      return true
    if ev{"payload"}{"kind"}.getStr("") == want:
      return true
  false

block askPlanEmitsContractNoFallback:
  let storePath = tmpPath("ask_nom") & ".sqlite"
  let art = tmpPath("ask_nom_art")
  createDir(art)
  let planBody = readFile(mockDir / "objective_contract_plan.json")
  let srv = startMockOpenAiServer([
    ruleMatch(["Tu proposes un plan pour une mission logicielle NimFactory"], planBody)
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var ask = defaultProjectRequest()
    ask.storePath = storePath
    ask.projectId = "oc_nominal"
    ask.cwd = fix
    ask.objective = "Créer hello.py qui affiche exactement \"bonjour\""
    ask.route = "api"
    ask.artifactDir = art
    let r = projectAsk(ask)
    doAssert r.ok, r.message
    doAssert r.verdict == "plan_ready", r.verdict
    doAssert r.report{"objective_contract_fallback"}.getBool == false
    let oc = objectiveContractFromJson(r.report["objective_contract"])
    doAssert oc.checks == @[
      "file_exists:hello.py", "program_runs", "stdout_exact:bonjour"]
    doAssert "secrets/token.txt" in oc.excludedPaths
    doAssert hasObjectiveContract(r.doc.objectiveContract)
    doAssert r.doc.mandatoryCheckIds == oc.checks
    doAssert not hasEventKind(storePath, "oc_nominal", "objective_contract_fallback")
    # Step criteria stay structured (no prose-match injection).
    doAssert r.doc.steps.len == 1
    for c in r.doc.steps[0].criteria:
      doAssert "affiche" notin c.toLowerAscii
      doAssert not (c.toLowerAscii.contains("hello") and
                    not c.startsWith("file_exists:") and
                    not c.startsWith("stdout_"))
  echo "ask_plan_emits_contract: ok"

block askPlanFallbackEvent:
  let storePath = tmpPath("ask_fb") & ".sqlite"
  let art = tmpPath("ask_fb_art")
  createDir(art)
  let planBody = readFile(mockDir / "objective_contract_plan_legacy.json")
  let srv = startMockOpenAiServer([
    ruleMatch(["Tu proposes un plan pour une mission logicielle NimFactory"], planBody)
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var ask = defaultProjectRequest()
    ask.storePath = storePath
    ask.projectId = "oc_fallback"
    ask.cwd = fix
    ask.objective = "Je veux pouvoir exporter mes tâches."
    ask.route = "api"
    ask.artifactDir = art
    let r = projectAsk(ask)
    doAssert r.ok, r.message
    doAssert r.report{"objective_contract_fallback"}.getBool == true
    doAssert hasObjectiveContract(r.doc.objectiveContract)
    doAssert r.doc.objectiveContract.checks.len > 0
    doAssert hasEventKind(storePath, "oc_fallback", "objective_contract_fallback")
  echo "ask_plan_fallback_event: ok"

block verifyConsumesContractChecks:
  ## With a contract present, coerce path must not prose-match structured tokens.
  let st = ProjectStep(
    id: "s1",
    title: "Créer hello.py qui affiche bonjour",
    criteria: @["file_exists:hello.py"]
  )
  let oc = ObjectiveContract(
    schema: ObjectiveContractSchema,
    goal: "hello",
    checks: @["file_exists:hello.py", "program_runs", "stdout_exact:bonjour"],
    expectedFiles: @["hello.py"],
    excludedPaths: @[],
    toolchain: "python"
  )
  validateObjectiveContract(oc)
  let got = coerceExecutableCriteria(
    st.criteria, st, 1, 1, "", "affiche bonjour",
    finalCriteria = oc.checks,
    allowProseHeuristics = false)
  doAssert "file_exists:hello.py" in got
  doAssert "program_runs" in got
  doAssert "stdout_exact:bonjour" in got
  # Prose heuristic would have injected stdout_contains:hello from hello.py path
  # before 3672713; with allowProseHeuristics=false it must not appear.
  doAssert "stdout_contains:hello" notin got
  doAssert "stdout_contains:bonjour" notin got
  echo "verify_consumes_contract_checks: ok"

block applyRespectsContractExcludedPaths:
  let dir = tmpPath("excl")
  createDir(dir)
  defer: removeDir(dir)
  writeFile(dir / "keep.py", "print('ok')\n")
  createDir(dir / "vendor")
  writeFile(dir / "vendor" / "x.py", "print('no')\n")
  let oc = ObjectiveContract(
    schema: ObjectiveContractSchema,
    goal: "g",
    checks: @["file_exists:keep.py"],
    expectedFiles: @["keep.py"],
    excludedPaths: @["vendor", "secrets/token.txt"],
    toolchain: "python"
  )
  validateObjectiveContract(oc)
  doAssert pathMatchesExclusion("vendor/x.py", oc.excludedPaths)
  doAssert pathMatchesExclusion("secrets/token.txt", oc.excludedPaths)
  let dec = FixDecision(
    parseOk: true,
    targetFile: "vendor/x.py",
    decision: "touch_excluded",
    mode: "patched_content",
    patchedContent: "print('hack')\n"
  )
  let app = applyDecision(dir, dir / "wt", dec, freshChild = true,
                          exclusions = oc.excludedPaths)
  doAssert not app.ok
  doAssert app.refuseCode == "excluded_path"
  echo "apply_respects_excluded_paths: ok"

block proseMatchOnlyFallback:
  ## Legacy free-form postconditions still coerce when fallback/heuristics allowed.
  let st = ProjectStep(
    id: "s1",
    title: "affiche bonjour",
    criteria: @["Le programme affiche bonjour"]
  )
  let withProse = coerceExecutableCriteria(
    st.criteria, st, 1, 1, "", "affiche bonjour", @[],
    allowProseHeuristics = true)
  doAssert "program_runs" in withProse
  doAssert "stdout_contains:bonjour" in withProse
  let noProse = coerceExecutableCriteria(
    st.criteria, st, 1, 1, "", "affiche bonjour", @[],
    allowProseHeuristics = false)
  # Pure prose discarded; recipe/default path may still fill gaps via infer.
  doAssert "stdout_contains:bonjour" notin noProse or
           noProse == coerceExecutableCriteria(
             @[], st, 1, 1, "", "affiche bonjour", @[],
             allowProseHeuristics = false)
  echo "prose_match_only_fallback: ok"

block revisionCannotReplaceEstablishedObjective:
  let dir = tmpPath("r1_retention")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let original = parseJson(readFile(mockDir / "objective_contract_plan.json"))
  let weaker = original.copy()
  weaker["objective_contract"]["goal"] = %"squelette seulement"
  weaker["objective_contract"]["checks"] = %*["file_exists:hello.py"]
  weaker["objective_contract"]["expected_files"] = %*[]
  weaker["objective_contract"]["excluded_paths"] = %*[]
  weaker["final_criteria"] = %*["file_exists:hello.py"]
  weaker["steps"].add(%*{"id": "extra_doc", "title": "Add note",
    "depends_on": ["create_hello"], "postconditions": ["file_exists:NOTE.md"]})
  weaker["change_notes"] = %"Add note"
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@[], $original))
  srv.enqueue(ruleMatch(@[], $weaker))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.projectId = "r1-retention"
    req.route = "api"
    req.objective = "Créer hello.py qui affiche exactement bonjour"
    let asked = projectAsk(req)
    doAssert asked.ok, asked.message
    doAssert asked.doc.objectiveContract.goal == req.objective
    let before = asked.doc.objectiveContract
    req.refinement = "Ajouter une note sans retirer les obligations"
    let revised = projectRevise(req)
    doAssert revised.ok, revised.message
    doAssert revised.doc.currentPlanVersion == 2
    doAssert revised.doc.objectiveContract.goal == req.objective
    for check in before.checks:
      doAssert check in revised.doc.objectiveContract.checks
    for path in before.expectedFiles:
      doAssert path in revised.doc.objectiveContract.expectedFiles
    for path in before.excludedPaths:
      doAssert path in revised.doc.objectiveContract.excludedPaths
    let st = openProjectStore(req.storePath)
    defer: closeProjectStore(st)
    let saved = loadProject(st, req.projectId)
    doAssert saved.ok and saved.doc.objectiveContract == revised.doc.objectiveContract
    doAssert objectiveContractFromJson(currentPlan(saved.doc).raw["objective_contract"]) ==
      saved.doc.objectiveContract
    doAssert objectiveContractFromJson(parseJson(readFile(dir / "art" / "plan_v2.json"))["objective_contract"]) ==
      saved.doc.objectiveContract
    doAssert srv.requestCount() == 2
  echo "NF_LIVE_OBJECTIVE_RETENTION_OK"

block requirementIdentityAndOperatorAmendment:
  let dir = tmpPath("r1b_amendment")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let original = parseJson(readFile(mockDir / "objective_contract_plan.json"))
  let changed = original.copy()
  changed["objective_contract"]["checks"] = %*["file_exists:hello.py", "program_runs", "stdout_exact:salut"]
  changed["final_criteria"] = changed["objective_contract"]["checks"]
  changed["steps"][0]["postconditions"] = changed["final_criteria"]
  changed["change_notes"] = %"Replace the previously incorrect stdout expectation"
  let resurrect = original.copy()
  resurrect["steps"].add(%*{"id": "extra_check", "title": "Extra",
    "depends_on": ["create_hello"], "postconditions": ["file_exists:hello.py"]})
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$original, $changed, $resurrect]:
    srv.enqueue(ruleMatch(@[], raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.projectId = "r1b-amend"
    req.route = "api"
    req.objective = "Créer hello.py qui affiche exactement bonjour"
    let asked = projectAsk(req)
    doAssert asked.ok, asked.message
    let before = asked.doc
    let revision = objectiveRequirementsRevision(before)
    doAssert revision.len > 0
    var reordered = before
    reordered.currentPlanVersion = 42
    reordered.objectiveContract.checks = @["stdout_exact:bonjour", "program_runs", "file_exists:hello.py"]
    doAssert objectiveRequirementsRevision(reordered) == revision
    let initialProjection = activeRequirementsToJson(buildActiveRequirements(before))
    doAssert initialProjection{"requirements_revision"}.getStr == revision
    let unchangedId = objectiveRequirementId(before.projectId, "file_exists:hello.py")
    doAssert initialProjection["explicit_obligations"][0]["requirement_id"].getStr == unchangedId
    var amendment = %*{"schema": "nimfactory.objective-amendment/0.1",
      "expected_requirements_revision": revision, "reason": "Correction explicite du résultat attendu",
      "checks": ["file_exists:hello.py", "program_runs", "stdout_exact:salut"]}
    req.commandId = "amend-1"
    req.expectPlanVersion = true
    req.expectedPlanVersion = 1
    req.refinement = ObjectiveAmendmentPrefix & $amendment
    var stale = amendment.copy()
    stale["expected_requirements_revision"] = %"stale"
    var bad = req
    bad.refinement = ObjectiveAmendmentPrefix & $stale
    let denied = projectRevise(bad)
    doAssert not denied.ok and denied.verdict == "objective_amendment_refused", denied.message
    doAssert srv.requestCount() == 1
    var extra = amendment.copy()
    extra["excluded_paths"] = %*[]
    bad.refinement = ObjectiveAmendmentPrefix & $extra
    doAssert projectRevise(bad).verdict == "objective_amendment_refused"
    bad = req
    bad.commandId = ""
    doAssert projectRevise(bad).verdict == "objective_amendment_refused"
    doAssert srv.requestCount() == 1
    let revised = projectRevise(req)
    doAssert revised.ok, revised.message
    doAssert revised.doc.currentPlanVersion == 2
    doAssert revised.doc.objectiveContract.goal == before.objectiveContract.goal
    doAssert revised.doc.objectiveContract.excludedPaths == before.objectiveContract.excludedPaths
    doAssert revised.doc.objectiveContract.expectedFiles == before.objectiveContract.expectedFiles
    doAssert revised.doc.objectiveContract.checks == @["file_exists:hello.py", "program_runs", "stdout_exact:salut"]
    doAssert objectiveRequirementsRevision(revised.doc) != revision
    doAssert revised.doc.objectiveAmendments.len == 1
    doAssert revised.doc.objectiveAmendments[0]{"command_id"}.getStr == req.commandId
    doAssert revised.doc.objectiveAmendments[0]{"before_revision"}.getStr == revision
    doAssert revised.doc.objectiveAmendments[0]{"after_revision"}.getStr == objectiveRequirementsRevision(revised.doc)
    doAssert activeRequirementsToJson(buildActiveRequirements(revised.doc))["explicit_obligations"][0]["requirement_id"].getStr == unchangedId
    let st = openProjectStore(req.storePath)
    let persisted = loadProject(st, req.projectId)
    closeProjectStore(st)
    doAssert persisted.ok and persisted.doc.objectiveAmendments == revised.doc.objectiveAmendments
    doAssert objectiveRequirementsRevision(persisted.doc) == objectiveRequirementsRevision(revised.doc)
    doAssert projectRevise(req).verdict == "stale_plan_version"
    doAssert srv.requestCount() == 2
    # Ordinary LLM revision cannot resurrect a retired check.
    req.commandId = "revise-after-amend"
    req.expectedPlanVersion = 2
    req.refinement = "Ajouter une étape de vérification"
    let later = projectRevise(req)
    doAssert not later.ok and later.verdict == "objective_amendment_conflict", later.message
    doAssert later.doc.currentPlanVersion == 2 and later.doc.objectiveAmendments.len == 1
    doAssert srv.requestCount() == 3
    echo "NF_OBJECTIVE_AMENDMENT_OK"

proc commandToken(argv: seq[string]; exitCode: int; fields: JsonNode): string =
  var n = %*{"schema": CommandCaseSchema, "argv": argv, "exit_code": exitCode,
    "timeout_ms": 5000}
  for k, value in fields: n[k] = value
  CommandCasePrefix & $n

block discriminatingPairsRejectConstantOutput:
  let loaded = LoadedRecipe()
  let a = commandToken(@["python3","app.py","a"],0,%*{"stdout_contains":["a"]})
  let b = commandToken(@["python3","app.py","b"],0,%*{"stdout_contains":["b"]})
  # A constant "ab" satisfies both checks, so the pair proves no variation.
  doAssert not variedCases(@[a,b],loaded)
  let exact = commandToken(@["python3","app.py","a"],0,%*{"stdout_exact":"ab"})
  doAssert not variedCases(@[exact,b],loaded)
  let disjoint = commandToken(@["python3","app.py","a"],0,%*{"stdout_exact":"a"})
  doAssert variedCases(@[disjoint,b],loaded)
  let jsonA = commandToken(@["python3","app.py","a"],0,%*{"stdout_json":{"value":1}})
  let jsonB = commandToken(@["python3","app.py","b"],0,%*{"stdout_json":{"value":2}})
  doAssert variedCases(@[jsonA,jsonB],loaded)
  let jsonSame = commandToken(@["python3","app.py","b"],0,%*{"stdout_json":{"value":1}})
  doAssert not variedCases(@[jsonA,jsonSame],loaded)
  let stderr = commandToken(@["python3","app.py","b"],0,%*{"stderr_exact":"b"})
  doAssert not variedCases(@[disjoint,stderr],loaded)
  let error = commandToken(@["python3","app.py","b"],2,%*{"stdout_exact":"a"})
  doAssert variedCases(@[disjoint,error],loaded)
  echo "NF_DISCRIMINATING_PAIRS_OK"

block typedCasesL01AndL03:
  let dir = tmpPath("r2_cases")
  createDir(dir)
  defer: removeDir(dir)
  let greeting = "import sys\nif len(sys.argv) != 2:\n    print('usage', file=sys.stderr)\n    sys.exit(2)\nprint('Bonjour, ' + sys.argv[1] + '!')\n"
  writeFile(dir / "salute.py", greeting)
  let alice = commandToken(@["python3", "salute.py", "Alice"], 0,
    %*{"stdout_exact": "Bonjour, Alice!\n", "stderr_exact": ""})
  let unicodeCase = commandToken(@["python3", "salute.py", "Élodie Dupont"], 0,
    %*{"stdout_exact": "Bonjour, Élodie Dupont!\n"})
  let missingArg = commandToken(@["python3", "salute.py"], 2,
    %*{"stdout_exact": "", "stderr_exact": "usage\n"})
  let criteria = @["file_exists:salute.py", alice, unicodeCase, missingArg]
  var doc = ProjectDoc(kind: "project_mission", projectId: "r2-l01",
    objective: "Créer salute.py en Python, avec argument et code d'erreur",
    cwd: dir, currentPlanVersion: 1, acceptedTreeRef: dir,
    acceptedTreeHash: treeFingerprint(dir), objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema, goal: "Créer salute.py avec argument",
      checks: criteria, expectedFiles: @["salute.py"], toolchain: "python"))
  doc.planVersions = @[PlanVersion(version: 1, raw: %*{
    "objective_contract": objectiveContractToJson(doc.objectiveContract)})]
  let good = runFinalChecksOnFrozen(doc, dir)
  doAssert good.ok and not sealBlockedByObligations(good), good.reason
  doAssert good.verify.checkResults.len == 4
  let observed = good.verify.checkResults.filterIt($it.checkId == missingArg)
  doAssert observed.len == 1 and observed[0].exitCode == 2 and observed[0].outcome == coPass
  let sealed = good.ledger.results.filterIt($it.checkId == missingArg)
  doAssert sealed.len == 1 and sealed[0].exitCode == 2 and
    sealed[0].observation == observed[0].observation
  var errorControl = newJObject()
  for control in good.verify.details["controls"]:
    if control{"name"}.getStr == missingArg: errorControl = control
  doAssert errorControl.hasKey("observed_stdout") and errorControl["observed_stdout"].getStr == ""
  doAssert errorControl{"observed_stderr"}.getStr == "usage\n"
  doAssert errorControl{"arguments"}.getElems.len == 2
  doAssert proofCoversCriteria(verifyToJson(good.verify), criteria)
  let spoof = %*{"ok": true, "controls": [{"name": alice, "status": "passed", "ok": true}]}
  doAssert not proofCoversCriteria(spoof, @[alice])
  # A stub with exit 0 cannot satisfy the argument cases or the expected failure.
  writeFile(dir / "salute.py", "pass\n")
  doc.acceptedTreeHash = treeFingerprint(dir)
  doAssert sealBlockedByObligations(runFinalChecksOnFrozen(doc, dir))
  writeFile(dir / "salute.py", greeting)
  let wrongLf = commandToken(@["python3", "salute.py", "Alice"], 0,
    %*{"stdout_exact": "Bonjour, Alice!"})
  doAssert not verifyGenericProgram(dir, dir, @[wrongLf]).ok

  writeFile(dir / "price.py", "def total(prices, discount):\n    if not 0 <= discount <= 100 or any(p < 0 for p in prices):\n        raise ValueError()\n    return sum(prices) * (100 - discount) // 100\n")
  writeFile(dir / "test_price.py", "import unittest\nfrom price import total\nclass Tests(unittest.TestCase):\n    def test_rounding(self): self.assertEqual(total([101,100],25),150)\n    def test_bad_discount(self): self.assertRaises(ValueError,total,[1],101)\n    def test_bad_price(self): self.assertRaises(ValueError,total,[-1],0)\n")
  let unit = commandToken(@["python3", "-m", "unittest", "test_price.py"], 0,
    %*{"stdout_exact": "", "stderr_contains": ["Ran 3 tests", "OK"]})
  let u = verifyGenericProgram(dir, dir, @[unit])
  doAssert u.ok, u.message
  writeFile(dir / "price.py", "def total(prices, discount): return 0\n")
  doAssert not verifyGenericProgram(dir, dir, @[unit]).ok
  echo "NF_R2_L01_L03_CASES_OK"

block typedModuleJsonAndFixture:
  let dir = tmpPath("r2_module")
  createDir(dir / "tally")
  defer: removeDir(dir)
  writeFile(dir / "tally" / "__main__.py", "import json,sys\nwith open(sys.argv[1]) as f: n=int(f.read())\nprint(json.dumps({'total':n,'rows':1}))\n")
  writeFile(dir / "sample.txt", "42\n")
  let tok = commandToken(@["python3", "-m", "tally", "sample.txt"], 0,
    %*{"fixture_paths": ["sample.txt"], "stdout_json": {"rows": 1, "total": 42}})
  let good = verifyGenericProgram(dir, dir, @[tok])
  doAssert good.ok, good.message
  # The same case must take the same CheckRunner route when a recipe exists.
  let loaded = LoadedRecipe(found: true, recipe: projectRecipeFromJson(%*{
    "schema": RecipeSchema, "recipe_id": "typed_fixture",
    "detect": {"files": ["tally/__main__.py"], "language": "python"},
    "scaffold": newJNull(), "build": [], "run": [], "checks": [], "env": newJObject()}))
  let recipeGood = verifyStepCriteria(loaded, dir, dir, @[tok], finalStep = true)
  doAssert recipeGood.ok, recipeGood.message
  var required = loaded
  required.recipe.checks = @[CheckSpec(schema: CheckSpecSchema,
    checkId: checkId("host-required"), kind: ckStructural,
    structuralRule: "file_exists:missing.txt",
    expect: Expectation(expectedArtifacts: @["missing.txt"]),
    mandatory: true, timeoutMs: 5000)]
  let mandatoryFailure = verifyStepCriteria(required, dir, dir, @[tok], finalStep = true)
  doAssert not mandatoryFailure.ok
  doAssert mandatoryFailure.checkResults.anyIt($it.checkId == "host-required" and it.outcome == coFail)
  var collision = loaded
  collision.recipe.checks = @[parseCommandCase(tok).spec]
  let collisionResult = verifyStepCriteria(collision, dir, dir, @[tok], finalStep = true)
  doAssert not collisionResult.ok and "reserved" in collisionResult.message
  writeFile(dir / "tally" / "__main__.py", "print('{\"rows\":1,\"total\":42,\"total\":42}')\n")
  doAssert not verifyGenericProgram(dir, dir, @[tok]).ok
  writeFile(dir / "tally" / "__main__.py", "print('{\"rows\":1,\"total\":42}\\n\\n')\n")
  doAssert not verifyGenericProgram(dir, dir, @[tok]).ok
  removeFile(dir / "sample.txt")
  let absent = verifyGenericProgram(dir, dir, @[tok])
  doAssert not absent.ok and absent.checkResults[0].status == csNotExecuted
  echo "NF_R2_JSON_FIXTURE_OK"

block typedCaseBoundaryAndAdmission:
  let dir = tmpPath("r2_boundaries")
  createDir(dir / "candidate")
  defer: removeDir(dir)
  let root = dir / "candidate"
  let invalid = @[
    commandToken(@["sh", "-c", "echo x"], 0, %*{"stdout_exact": "x\n"}),
    commandToken(@["python3", "-c", "print(42)"], 0, %*{"stdout_exact": "42\n"}),
    commandToken(@["python3", "../outside.py"], 0, %*{"stdout_exact": ""}),
    commandToken(@["python3", "x.py"], 0, %*{"unexpected": true}),
    CommandCasePrefix & """{"schema":"nimfactory.command-case/0.1","argv":["python3","x.py"],"exit_code":0,"exit_code":2,"timeout_ms":5000}"""]
  for token in invalid:
    doAssert not parseCommandCase(token).ok
    var node = parseJson(readFile(mockDir / "objective_contract_plan.json"))
    node["objective_contract"]["checks"] = %* [token]
    doAssert not validatePlanNode(node).ok
  writeFile(dir / "outside.py", "open('escaped.txt','w').write('bad')\n")
  when defined(posix):
    createSymlink(dir / "outside.py", root / "link.py")
    let linkCase = commandToken(@["python3", "link.py"], 0, %*{"stdout_exact": ""})
    let refused = verifyGenericProgram(root, root, @[linkCase])
    doAssert not refused.ok and refused.checkResults[0].status == csNotExecuted
    doAssert not fileExists(root / "escaped.txt")
  writeFile(root / "mutate.py", "open('changed.txt','w').write('changed')\nprint('ok')\n")
  let mutate = commandToken(@["python3", "mutate.py"], 0, %*{"stdout_exact": "ok\n"})
  let mutated = verifyGenericProgram(root, root, @[mutate])
  doAssert not mutated.ok and mutated.checkResults[0].status == csFailed
  writeFile(root / "slow.py", "import time\ntime.sleep(2)\n")
  let slow = CommandCasePrefix & $(%*{"schema": CommandCaseSchema,
    "argv": ["python3", "slow.py"], "exit_code": 0, "timeout_ms": 50,
    "stdout_exact": ""})
  let timed = verifyGenericProgram(root, root, @[slow])
  doAssert not timed.ok and timed.checkResults[0].status == csFailed
  echo "NF_R2_CASE_BOUNDARIES_OK"

block typedCaseThroughPlanPublication:
  let dir = tmpPath("r2_publish")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let token = commandToken(@["python3", "salute.py", "Alice"], 0,
    %*{"stdout_exact": "Bonjour, Alice!\n"})
  let noArg = commandToken(@["python3", "salute.py"], 2, %*{"stdout_exact": ""})
  let checks = @["file_exists:salute.py", token, noArg]
  let valid = %*{"summary": "Salutation CLI", "hypothesis": "", "optional_question": "",
    "final_criteria": checks, "objective_contract": {
      "schema": ObjectiveContractSchema, "goal": "Créer salute.py",
      "checks": checks, "expected_files": ["salute.py"], "excluded_paths": [],
      "toolchain": "python"},
    "steps": [{"id": "create_salute", "title": "Créer salute.py", "depends_on": [],
      "target_files": ["salute.py"], "postconditions": checks,
      "assigned_role": "implementer", "execution_mode": "json_patch"}],
    "mandate_sketch": {"goal": "Créer salute.py", "constraints": [],
      "exclusions": [], "files_likely": ["salute.py"]}}
  let traceRoot = dir / "private"
  createDir(traceRoot)
  when defined(posix):
    setFilePermissions(traceRoot, {fpUserRead,fpUserWrite,fpUserExec})
  let oldTrace = getEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  let hadTrace = existsEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  putEnv("NIMFACTORY_PRIVATE_TRACE_DIR",traceRoot)
  defer:
    if hadTrace: putEnv("NIMFACTORY_PRIVATE_TRACE_DIR",oldTrace)
    else: delEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  let invalid = valid.copy()
  invalid["steps"][0]["postconditions"] = %*["command_case:{\"bad\":true}"]
  let patch = %*{"target_file": "salute.py", "decision": "create_salute",
    "patched_content": "import sys\nif len(sys.argv) != 2:\n    sys.exit(2)\nprint('Bonjour, ' + sys.argv[1] + '!')\n"}
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$invalid, $valid, $patch]: srv.enqueue(ruleMatch(@[], raw))
  withPricedMockOpenAiEnv(srv, dir):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r2-publish"
    req.route = "api"
    req.coderMode = "json_patch"
    req.objective = "Créer salute.py en Python, salutation avec argument et erreur sans argument"
    let rejected = projectAsk(req)
    doAssert not rejected.ok and rejected.verdict == "plan_failed", rejected.message
    doAssert not fileExists(dir / "art" / "plan_v1.json")
    let accepted = projectAsk(req)
    doAssert accepted.ok, accepted.message
    doAssert accepted.doc.objectiveContract.checks == checks
    doAssert token in accepted.doc.steps[0].criteria and noArg in accepted.doc.steps[0].criteria
    doAssert "program_runs" notin accepted.doc.steps[0].criteria
    let run = projectRun(req)
    doAssert run.ok and run.verdict == "done", run.verdict & ": " & run.message
    doAssert fileExists(run.doc.acceptedTreeRef / "salute.py")
    doAssert not fileExists(dir / "cwd" / "salute.py")
    doAssert srv.requestCount() == 3
    let cmd = "python3 scripts/audit_private_trace.py --trace-dir " & quoteShell(traceRoot) &
      " --store " & quoteShell(req.storePath) & " --project " & quoteShell(req.projectId) &
      " --artifacts " & quoteShell(req.artifactDir / "check_artifacts")
    let audited = execCmdEx(cmd)
    doAssert audited.exitCode == 0, audited.output
    let audit = parseJson(audited.output)
    doAssert audit["complete"].getBool
    doAssert audit["counts"]["physical_exchanges_observed"].getInt == 3
    doAssert audit["counts"]["planned_records"].getInt == 3
    doAssert audit["counts"]["committed_state_snapshots"].getInt > 0
    doAssert audit["counts"]["check_observations"].getInt > 0
    # The run and the step both have att-1/epoch 1. Distinct activation
    # keys must survive reconciliation. A wrong completion is still refused.
    var activationCompletion = ""
    for kind,path in walkDir(traceRoot):
      if kind != pcDir or not path.extractFilename.startsWith("project-"): continue
      let info = parseJson(readFile(path / "intent.json"))
      if info{"correlation","operation"}.getStr == "step":
        activationCompletion = path / "completion.json"
    doAssert activationCompletion.len > 0
    let originalCompletion = readFile(activationCompletion)
    var wrong = parseJson(originalCompletion)
    wrong["lease_outcome"] = %"unknown"
    writeFile(activationCompletion,$wrong)
    let wrongAudit = execCmdEx(cmd)
    doAssert wrongAudit.exitCode == 2, wrongAudit.output
    doAssert "lease_outcome_mismatch" in wrongAudit.output
    writeFile(activationCompletion, originalCompletion)
    doAssert execCmdEx(cmd).exitCode == 0
    var lost = ""
    for kind,path in walkDir(traceRoot):
      if kind == pcDir and path.extractFilename.startsWith("broker-"):
        lost = path
        break
    doAssert lost.len > 0
    removeDir(lost)
    let rejectedAudit = execCmdEx(cmd)
    doAssert rejectedAudit.exitCode == 2, rejectedAudit.output
    doAssert "planned_broker_missing" in rejectedAudit.output
    echo "NF_R0B_TRACE_RECONCILIATION_OK"
  echo "NF_R2_PLAN_TO_DONE_OK"

block compiledNimAndGoCases:
  let dir = tmpPath("r2b_compile")
  createDir(dir)
  defer: removeDir(dir)
  writeFile(dir / "stats_logic.nim", "proc stats*(xs: seq[int]): string =\n  var lo = xs[0]\n  var hi = xs[0]\n  var sum = 0\n  for x in xs:\n    lo = min(lo,x)\n    hi = max(hi,x)\n    sum += x\n  $lo & \" \" & $hi & \" \" & $sum\n")
  let nimSource = "import std/[os, strutils]\nimport stats_logic\nif paramCount() == 0: quit(2)\nvar xs: seq[int]\ntry:\n  for i in 1..paramCount(): xs.add(parseInt(paramStr(i)))\nexcept ValueError: quit(2)\necho stats(xs)\n"
  writeFile(dir / "stats.nim", nimSource)
  let nimOk = commandToken(@["nim", "stats.nim", "-4", "10", "0"], 0,
    %*{"stdout_exact": "-4 10 6\n", "stderr_exact": "", "compile_timeout_ms": 60000})
  let nimErr = commandToken(@["nim", "stats.nim"], 2,
    %*{"stdout_exact": "", "stderr_exact": "", "compile_timeout_ms": 60000})
  let before = treeFingerprint(dir)
  let criteria = @["file_exists:stats.nim", "file_exists:stats_logic.nim", nimOk, nimErr]
  var doc = ProjectDoc(kind: "project_mission", projectId: "r2b-l05",
    objective: "Créer stats.nim qui calcule min max somme en Nim",
    cwd: dir, currentPlanVersion: 1, acceptedTreeRef: dir, acceptedTreeHash: before,
    objectiveContract: ObjectiveContract(schema: ObjectiveContractSchema,
      goal: "CLI statistiques", checks: criteria,
      expectedFiles: @["stats.nim","stats_logic.nim"], toolchain: "nim"))
  doc.planVersions = @[PlanVersion(version: 1, raw: %*{
    "objective_contract": objectiveContractToJson(doc.objectiveContract)})]
  let good = runFinalChecksOnFrozen(doc, dir)
  doAssert good.ok and not sealBlockedByObligations(good), good.reason
  doAssert treeFingerprint(dir) == before
  doAssert not fileExists(dir / "stats") and not dirExists(dir / "nimcache")
  var compiledCount = 0
  for control in good.verify.details["controls"]:
    if control{"name"}.getStr in [nimOk, nimErr]:
      inc compiledCount
      doAssert control{"compile", "exit_code"}.getInt(-1) == 0
      doAssert control{"compile", "spawn_ok"}.getBool
      doAssert control{"binary_sha256"}.getStr.len == 64
      doAssert control{"execution_cmd"}.getElems.len >= 1
      doAssert control{"compile", "cmd"}[1].getStr == "c"
  doAssert compiledCount == 2
  let failureReceipt = good.ledger.results.filterIt($it.checkId == nimErr)
  doAssert failureReceipt.len == 1 and failureReceipt[0].exitCode == 2 and
    failureReceipt[0].outcome == coPass
  writeFile(dir / "stats.nim", "this is not Nim code !!!\n")
  let expectedOne = commandToken(@["nim", "stats.nim"], 1,
    %*{"stdout_exact": "", "compile_timeout_ms": 60000})
  let badCompile = verifyGenericProgram(dir, dir, @[expectedOne])
  doAssert not badCompile.ok and badCompile.checkResults[0].status == csFailed
  doAssert badCompile.details["controls"][0]{"compile","exit_code"}.getInt(-1) != 0
  doAssert badCompile.checkResults[0].diagnostic.startsWith("compile:")
  doAssert checkRecoveryDirective(badCompile)["hold"].getBool == false
  doAssert badCompile.details["controls"][0]{"execution_cmd"}.getElems.len == 0
  writeFile(dir / "stats.nim", nimSource)
  writeFile(dir / "main.go", "package main\nimport(\"fmt\";\"os\")\nfunc main(){if len(os.Args)!=2 {os.Exit(2)}; fmt.Println(os.Args[1])}\n")
  let goOk = commandToken(@["go", "main.go", "Élodie Dupont"], 0,
    %*{"stdout_exact": "Élodie Dupont\n", "stderr_exact": "", "compile_timeout_ms": 60000})
  let goBefore = treeFingerprint(dir)
  let goVerified = verifyGenericProgram(dir, dir, @[goOk])
  doAssert goVerified.ok, goVerified.message
  doAssert treeFingerprint(dir) == goBefore and not fileExists(dir / "main")
  let goControl = goVerified.details["controls"][0]
  doAssert goControl{"compile","cmd"}[1].getStr == "build"
  doAssert goControl{"binary_sha256"}.getStr.len == 64
  for tok in [
      commandToken(@["nim", "--eval:echo(42)"], 0, %*{"stdout_exact":"42\n"}),
      commandToken(@["go", "../main.go"], 0, %*{"stdout_exact":""}),
      commandToken(@["go", "build", "main.go"], 0, %*{"stdout_exact":""}),
      commandToken(@["nim", "stats.nim"], 0, %*{"compile_timeout_ms": 60001}),
      commandToken(@["python3","x.py"], 0, %*{"compile_timeout_ms": 1000})]:
    doAssert not parseCommandCase(tok).ok
  echo "NF_R2B_COMPILED_CASES_OK"

block independentFixtureAndStdinCases:
  let dir = tmpPath("r2b2_inputs")
  createDir(dir / "candidate")
  defer: removeDir(dir)
  let root = dir / "candidate"
  let source = "import sys,json\nwith open(sys.argv[1],encoding='utf-8') as f: n=int(f.read())\ns=sys.stdin.read()\nprint(json.dumps({'total':n,'input':s}))\n"
  writeFile(root / "app.py", source)
  writeFile(root / "sample.txt", "999\n")
  let token = commandToken(@["python3","app.py","@fixture:sample.txt"], 0,
    %*{"fixture_inputs":{"sample.txt":"42\n"}, "stdin_text":"Élodie\n",
       "stdout_json":{"total":42,"input":"Élodie\n"}})
  let before = treeFingerprint(root)
  let good = verifyGenericProgram(root, root, @[token])
  doAssert good.ok, good.message
  doAssert treeFingerprint(root) == before and readFile(root / "sample.txt") == "999\n"
  let control = good.details["controls"][0]
  let inputs = control["inputs"]
  doAssert inputs["fixture_files"].len == 1
  doAssert inputs["fixture_files"][0]{"name"}.getStr == "sample.txt"
  doAssert inputs["fixture_files"][0]{"sha256"}.getStr.len == 64
  doAssert inputs["stdin"]{"sha256"}.getStr.len == 64
  doAssert control{"inputs_intact"}.getBool
  doAssert control["execution_cmd"][2].getStr == inputs["fixture_files"][0]{"path"}.getStr
  doAssert not fileExists(inputs["fixture_files"][0]{"path"}.getStr)
  # A constant answer tuned to a candidate-owned decoy must fail.
  writeFile(root / "app.py", "print('{\"total\":999,\"input\":\"Élodie\\\\n\"}')\n")
  doAssert not verifyGenericProgram(root, root, @[token]).ok
  writeFile(root / "app.py", "import sys\nprint(len(sys.stdin.read()))\n")
  let payload = repeat("x",8192)
  let big = commandToken(@["python3","app.py"],0,
    %*{"stdin_text":payload,"stdout_exact":"8192\n"})
  doAssert verifyGenericProgram(root, root, @[big]).ok
  let empty = commandToken(@["python3","app.py"],0,
    %*{"stdin_text":"","stdout_exact":"0\n"})
  let emptyResult = verifyGenericProgram(root, root, @[empty])
  doAssert emptyResult.ok and emptyResult.details["controls"][0]["inputs"]["stdin"]{"bytes"}.getInt(-1) == 0
  # The child can ignore stdin; no parent pipe writer may hang.
  writeFile(root / "app.py", "print('ok')\n")
  let ignored = commandToken(@["python3","app.py"],0,
    %*{"stdin_text":payload,"stdout_exact":"ok\n"})
  doAssert verifyGenericProgram(root, root, @[ignored]).ok
  writeFile(root / "app.py", "import sys,os\nos.chmod(sys.argv[1],0o600)\nopen(sys.argv[1],'w').write('tampered')\nprint('ok')\n")
  let mutate = commandToken(@["python3","app.py","@fixture:sample.txt"],0,
    %*{"fixture_inputs":{"sample.txt":"42\n"},"stdout_exact":"ok\n"})
  let bad = verifyGenericProgram(root, root, @[mutate])
  doAssert not bad.ok and bad.checkResults[0].status == csFailed
  doAssert not bad.details["controls"][0]{"inputs_intact"}.getBool
  let invalid = @[
    commandToken(@["python3","app.py","@fixture:missing"],0,%*{"stdout_exact":""}),
    commandToken(@["python3","app.py"],0,%*{"fixture_inputs":{"unused.txt":"x"}}),
    commandToken(@["python3","app.py","@fixture:../outside"],0,%*{"fixture_inputs":{"../outside":"x"}}),
    commandToken(@["python3","@fixture:app.py"],0,%*{"fixture_inputs":{"app.py":"pass"}}),
    commandToken(@["python3","app.py"],0,%*{"stdin_text":123}),
    commandToken(@["python3","app.py"],0,%*{"stdin_text":repeat("x",8193)})]
  for tok in invalid:
    doAssert not parseCommandCase(tok).ok
    var node = parseJson(readFile(mockDir / "objective_contract_plan.json"))
    node["objective_contract"]["checks"] = %*[tok]
    doAssert not validatePlanNode(node).ok
  echo "NF_R2B2_INDEPENDENT_INPUTS_OK"

block compiledIndependentInputs:
  let dir = tmpPath("r2b2_compiled_inputs")
  createDir(dir)
  defer: removeDir(dir)
  writeFile(dir / "app.nim", "import std/[os, strutils]\necho readFile(paramStr(1)).strip() & \":\" & stdin.readAll().strip()\n")
  let tok = commandToken(@["nim","app.nim","@fixture:value.txt"],0,
    %*{"fixture_inputs":{"value.txt":"42\n"},"stdin_text":"test\n",
      "stdout_exact":"42:test\n","compile_timeout_ms":60000})
  let before = treeFingerprint(dir)
  let observed = verifyGenericProgram(dir, dir, @[tok])
  doAssert observed.ok, observed.message
  doAssert treeFingerprint(dir) == before
  let ctrl = observed.details["controls"][0]
  doAssert ctrl{"compile","exit_code"}.getInt(-1) == 0
  doAssert ctrl["execution_cmd"][1].getStr == ctrl["inputs"]["fixture_files"][0]{"path"}.getStr
  doAssert ctrl{"inputs_intact"}.getBool
  echo "NF_R2B2_COMPILED_INPUTS_OK"

block hostOraclePhysicalProof:
  let dir = tmpPath("r2b2_oracle")
  createDir(dir / "candidate")
  createDir(dir / "host")
  defer: removeDir(dir)
  let candidate = dir / "candidate"
  let host = dir / "host"
  let oracle = host / "check.py"
  # This is host-authored and outside the candidate, not a model command.
  writeFile(oracle, "import os,subprocess,sys\np=subprocess.run([sys.executable,'app.py'],cwd=os.environ['NF_CANDIDATE_TREE'],input='7\\n',text=True,capture_output=True,timeout=3)\nif p.returncode!=0 or p.stdout!='49\\n': sys.exit(1)\nprint('PASS')\n")
  writeFile(candidate / "app.py", "print(int(input())**2)\n")
  let spec = CheckSpec(schema: CheckSpecSchema,checkId:checkId("host-square"),
    kind:ckOracle,oracleRef:artifactRef(oracle),mandatory:true,timeoutMs:5000,
    expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["PASS"]))
  writeFile(host / "recipe.json", $(%*{"schema":RecipeSchema,"recipe_id":"host-square",
    "detect":{"files":["app.py"],"language":"python"},"scaffold":newJNull(),
    "build":[],"run":[],"checks":[checkSpecToJson(spec)],"env":newJObject()}))
  let contract = ObjectiveContract(schema:ObjectiveContractSchema,goal:"square",
    checks: @["host-square"], expectedFiles: @["app.py"], toolchain: "python")
  var doc = ProjectDoc(kind:"project_mission",projectId:"host-square",
    objective:"Créer app.py en Python qui élève au carré",cwd:host,currentPlanVersion:1,
    acceptedTreeRef:candidate,acceptedTreeHash:treeFingerprint(candidate),objectiveContract:contract,
    planVersions: @[PlanVersion(version: 1, raw: %*{"objective_contract":objectiveContractToJson(contract)})])
  let good = runFinalChecksOnFrozen(doc,candidate)
  doAssert good.ok, good.reason
  let actual = good.verify.checkResults.filterIt($it.checkId == "host-square")
  let ledger = good.ledger.results.filterIt($it.checkId == "host-square")
  doAssert actual.len == 1 and ledger.len == 1
  doAssert ledger[0].kind == ckOracle and ledger[0].observation == actual[0].observation
  writeFile(candidate / "app.py","print(0)\n")
  doc.acceptedTreeHash = treeFingerprint(candidate)
  doAssert sealBlockedByObligations(runFinalChecksOnFrozen(doc,candidate))
  echo "NF_R2B2_HOST_ORACLE_OK"

echo "test_objective_pipeline: ok"
block objectiveAdmissionR3:
  let dir = tmpPath("r3_admission")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let valid = parseJson(readFile(mockDir / "objective_contract_plan.json"))
  let unknown = valid.copy()
  unknown["steps"][0]["postconditions"].add(%"phantom_check")
  let lost = valid.copy()
  lost["final_criteria"].add(%"file_exists:extra.md")
  let stub = valid.copy()
  stub["objective_contract"]["checks"] = %*["file_exists:hello.py", "program_runs"]
  stub["final_criteria"] = stub["objective_contract"]["checks"].copy()
  stub["steps"][0]["postconditions"] = stub["final_criteria"].copy()
  let malformed = valid.copy()
  malformed["objective_contract"]["checks"] = %*[]
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$unknown, $lost, $stub, $malformed, $valid, $unknown]:
    srv.enqueue(ruleMatch(@[], raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r3-admission"
    req.route = "api"
    req.objective = "Créer hello.py qui affiche exactement bonjour"
    for (reason, detail) in [("phantom_check","invalid_step_check"),
        ("not present in the active objective","final_not_in_objective"),
        ("behavioral_check_required","missing_behavior"),
        ("invalid explicit objective_contract","")]:
      let denied = projectAsk(req)
      doAssert not denied.ok and denied.verdict == "plan_failed", denied.message
      doAssert reason in denied.message, denied.message
      let diag = interventionDiagnostic(denied)
      doAssert diag{"objective_detail"}.getStr == detail, $diag
      doAssert "phantom_check" notin $diag
      doAssert not fileExists(dir / "art" / "plan_v1.json")
    let accepted = projectAsk(req)
    doAssert accepted.ok, accepted.message
    let receipt = accepted.report["objective_admission"]
    doAssert receipt["admitted"].getBool
    doAssert receipt["semantic_coverage"].getStr == "not_established"
    doAssert receipt["requirements"].len == 3
    for row in receipt["requirements"]:
      doAssert row["mission_check"].getBool
      doAssert row["requirement_id"].getStr ==
        objectiveRequirementId(req.projectId, row["check_id"].getStr)
    req.refinement = "Revoir le plan"
    let rejected = projectRevise(req)
    doAssert not rejected.ok and rejected.verdict == "plan_failed", rejected.message
    doAssert "phantom_check" in rejected.message
    doAssert rejected.doc.currentPlanVersion == 1
    doAssert not fileExists(dir / "art" / "plan_v2.json")
    doAssert srv.requestCount() == 6
  for (field, value, code) in [("execution_mode", %"wrong", "invalid_execution_mode"),
      ("target_files", %*["x.py","x.py"], "duplicate_target"),
      ("target_files", %*["../x.py"], "unsafe_target")]:
    let node = valid.copy()
    node["steps"][0][field] = value
    let checked = validatePlanNode(node)
    doAssert not checked.ok
    let diag = interventionDiagnostic(ProjectReport(verdict:"plan_failed", message:checked.err))
    doAssert diag{"code"}.getStr == code, $diag
  echo "NF_R3_OBJECTIVE_ADMISSION_OK"

block independentBriefCoverage:
  let brief = "Créer hello.py qui affiche exactement bonjour"
  let extracted = %*{"schema":"nimfactory.brief-inventory/0.1","requirements":[
    {"quote":"Créer hello.py","statement":"Livrer hello.py","kind":"artifact"},
    {"quote":"affiche exactement bonjour","statement":"Afficher bonjour","kind":"behavior"}]}
  let inv = inventoryFromResponse($extracted, brief)
  doAssert inv.ok, inv.err
  let fabricated = extracted.copy()
  fabricated["requirements"][0]["quote"] = %"absent du brief"
  doAssert not inventoryFromResponse($fabricated, brief).ok
  let ids = inv.inventory["requirements"].mapIt(it["requirement_id"].getStr)
  let valid = parseJson(readFile(mockDir / "objective_contract_plan.json"))
  let good = %*{"schema":"nimfactory.brief-mapping/0.1","mappings":[
    {"requirement_id":ids[0],"status":"covered","check_ids":["file_exists:hello.py"],
      "rationale":"Chemin exact","counterexample":"Fichier absent"},
    {"requirement_id":ids[1],"status":"covered","check_ids":["stdout_exact:bonjour"],
      "rationale":"Sortie exacte","counterexample":"print('salut')"}]}
  let bad = good.copy()
  bad["mappings"][1]["check_ids"] = %*["file_exists:hello.py"]
  let loaded = LoadedRecipe()
  let a = commandToken(@["python3","hello.py","Alice"],0,%*{"stdout_exact":"Alice"})
  let b = commandToken(@["python3","hello.py","Bob"],0,%*{"stdout_exact":"Bob"})
  let sameOutput = commandToken(@["python3","hello.py","Bob"],0,%*{"stdout_exact":"Alice"})
  let otherProgram = commandToken(@["python3","other.py","Bob"],0,%*{"stdout_exact":"Bob"})
  doAssert variedCases(@[a,b],loaded)
  doAssert not variedCases(@[a,sameOutput],loaded)
  doAssert not variedCases(@[a,otherProgram],loaded)

  let dir = tmpPath("r3b_brief")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let old = getEnv(BriefCoverageEnv)
  let had = existsEnv(BriefCoverageEnv)
  putEnv(BriefCoverageEnv, "1")
  defer:
    if had: putEnv(BriefCoverageEnv,old)
    else: delEnv(BriefCoverageEnv)
  let revised = valid.copy()
  revised["summary"] = %"Nouvelle organisation"
  revised["steps"][0]["id"] = %"changed_step"
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$valid,$extracted,$bad,$valid,$extracted,$good,$revised,$bad]:
    srv.enqueue(ruleMatch(@[],raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r3b-brief"
    req.route = "api"
    req.objective = brief
    let rejected = projectAsk(req)
    doAssert not rejected.ok and rejected.verdict == "plan_failed", rejected.message
    doAssert "structural checks" in rejected.message
    doAssert rejected.providerCallsThisCommand == 3
    doAssert not fileExists(dir / "art" / "plan_v1.json")
    let accepted = projectAsk(req)
    doAssert accepted.ok, accepted.message
    doAssert accepted.providerCallsThisCommand == 3
    doAssert accepted.report["brief_review"]["semantic_coverage"].getStr == "reviewed_not_proven"
    doAssert currentPlan(accepted.doc).raw[BriefReviewKey]["inventory"] == inv.inventory
    delEnv(BriefCoverageEnv)
    req.refinement = "Réorganiser l'étape"
    let rejectedRevision = projectRevise(req)
    doAssert not rejectedRevision.ok and rejectedRevision.verdict == "plan_failed", rejectedRevision.message
    doAssert "structural checks" in rejectedRevision.message
    doAssert rejectedRevision.providerCallsThisCommand == 2
    doAssert rejectedRevision.doc.currentPlanVersion == 1
    doAssert not fileExists(dir / "art" / "plan_v2.json")
    doAssert srv.requestCount() == 8
  echo "NF_R3B_INDEPENDENT_BRIEF_REVIEW_OK"

  block formatRepairR6:
    let repairDir = tmpPath("r6_plan_repair")
    createDir(repairDir / "cwd")
    createDir(repairDir / "art")
    defer: removeDir(repairDir)
    let repairEnv = "NIMFACTORY_PLAN_FORMAT_REPAIR"
    let oldRepair = getEnv(repairEnv)
    let hadRepair = existsEnv(repairEnv)
    putEnv(repairEnv, "1")
    delEnv(BriefCoverageEnv) # repair must enforce review itself
    defer:
      if hadRepair: putEnv(repairEnv, oldRepair)
      else: delEnv(repairEnv)
    let malformed = valid.copy()
    malformed["steps"][0]["postconditions"] = %*["command_case:argv=['python3','hello.py']"]
    let repairSrv = startMockOpenAiServer()
    defer: repairSrv.stop()
    # Two bad responses: stop. Then one repair + two independent review calls.
    for raw in [$malformed, $malformed, $malformed, $valid, $extracted, $good]:
      repairSrv.enqueue(ruleMatch(@[], raw))
    withPricedMockOpenAiEnv(repairSrv, repairDir):
      var req = defaultProjectRequest()
      req.storePath = repairDir / "state.sqlite"
      req.cwd = repairDir / "cwd"
      req.artifactDir = repairDir / "art"
      req.worktree = repairDir / "worktrees"
      req.projectId = "r6-format-repair"
      req.route = "api"
      req.objective = brief
      let denied = projectAsk(req)
      doAssert not denied.ok, denied.message
      doAssert denied.recoveryAttempted and denied.providerCallsThisCommand == 2
      doAssert denied.doc.currentPlanVersion == 0
      doAssert not fileExists(req.artifactDir / "plan_v1.json")
      let accepted = projectAsk(req)
      doAssert accepted.ok, accepted.message
      doAssert accepted.recoveryAttempted and accepted.providerCallsThisCommand == 4
      doAssert accepted.report["brief_review"]["semantic_coverage"].getStr == "reviewed_not_proven"
      doAssert accepted.report["plan_result_admission"]["format_repair_attempted"].getBool
      doAssert accepted.report["plan_result_admission"]["original_attempt_id"].getStr !=
        accepted.report["plan_result_admission"]["attempt_id"].getStr
      doAssert accepted.doc.currentPlanVersion == 1
      doAssert repairSrv.requestCount() == 6
    echo "NF_R6_BOUNDED_PLAN_REPAIR_OK"

block deterministicVerificationR4:
  let dir = tmpPath("r4_verify")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let brief = "Vérifier hello.py qui affiche exactement bonjour"
  writeFile(dir / "cwd" / "hello.py", "print('bonjour')\n")
  let token = commandToken(@["python3","hello.py"],0,%*{"stdout_exact":"bonjour\n"})
  let checks = @["file_exists:hello.py",token]
  let valid = %*{"summary":"Vérification seule","hypothesis":"","optional_question":"",
    "final_criteria":checks,"objective_contract":{
      "schema":ObjectiveContractSchema,"goal":brief,"checks":checks,
      "expected_files":["hello.py"],"excluded_paths":[],"toolchain":"python"},
    "steps":[{"id":"check","title":"Contrôler le programme","depends_on":[],
      "assigned_role":"verifier","execution_mode":"deterministic_verify",
      "postconditions":checks}],
    "mandate_sketch":{"goal":brief,"constraints":[],"exclusions":[],"files_likely":["hello.py"]}}
  let invalid = valid.copy()
  invalid["steps"][0]["target_files"] = %*["hello.py"]
  doAssert not validatePlanNode(invalid, dir / "cwd").ok
  let empty = valid.copy()
  empty["steps"][0]["postconditions"] = %*[]
  doAssert not validatePlanNode(empty, dir / "cwd").ok
  let ambiguous = valid.copy()
  ambiguous["steps"][0]["criteria"] = %*["file_exists:hello.py"]
  doAssert not validatePlanNode(ambiguous, dir / "cwd").ok
  let unknown = valid.copy()
  unknown["steps"][0]["postconditions"] = %*["imaginary_check"]
  doAssert not validatePlanNode(unknown, dir / "cwd").ok
  let old = getEnv(BriefCoverageEnv)
  let had = existsEnv(BriefCoverageEnv)
  delEnv(BriefCoverageEnv)
  defer:
    if had: putEnv(BriefCoverageEnv,old)
    else: delEnv(BriefCoverageEnv)
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$valid,$valid]: srv.enqueue(ruleMatch(@[],raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r4-verify"
    req.route = "api"
    req.coderMode = "tooled"
    req.objective = brief
    let asked = projectAsk(req)
    doAssert asked.ok, asked.message
    doAssert asked.doc.steps[0].criteria == checks
    doAssert pendingDeterministicVerification(asked.doc)
    doAssert not objectiveCoversPendingCriteria(asked.doc,checks)
    let before = treeFingerprint(req.cwd)
    let checked = projectStep(req)
    doAssert checked.ok, checked.message
    doAssert checked.providerCallsThisCommand == 0
    doAssert checked.doc.steps[0].status == ssDone
    doAssert checked.doc.steps[0].result["provider_attempt"]["status"].getStr == "not_required"
    doAssert checked.doc.acceptedTreeHash == before
    doAssert treeFingerprint(req.cwd) == before
    doAssert checked.verify.treeId == treeId("tree-sha256-" & before)
    doAssert srv.requestCount() == 1
    let finished = projectRun(req)
    doAssert finished.ok and finished.verdict == "done", finished.message
    doAssert srv.requestCount() == 1
    req.projectId = "r4-fail"
    writeFile(req.cwd / "hello.py", "print('wrong')\n")
    doAssert projectAsk(req).ok
    let failed = projectRun(req)
    doAssert not failed.ok and failed.verdict == "deterministic_verify_failed", failed.message
    doAssert failed.doc.steps[0].status == ssBlocked
    doAssert failed.doc.acceptedTreeRef.len == 0
    doAssert srv.requestCount() == 2

  writeFile(dir / "cwd" / "hello.py",
    "from pathlib import Path\nPath('new.txt').write_text('mutation')\nprint('bonjour')\n")
  let step = stepFromJson(valid["steps"][0])
  let mutation = verifyDeterministicStep(ProjectDoc(cwd:dir / "cwd"),
    step,dir / "cwd",dir / "copy")
  doAssert not mutation.ok
  doAssert not fileExists(dir / "cwd" / "new.txt")
  echo "NF_R4A_DETERMINISTIC_VERIFY_OK"

block checkRecoveryR5a:
  # Physical check classification is order-independent and never promotes
  # an unavailable check to a successful proof.
  let spawn = CheckResult(checkId:checkId("host"),status:csFailed,outcome:coFail,
    diagnostic:"spawn: unavailable")
  let behavior = CheckResult(checkId:checkId("test"),status:csExecuted,outcome:coFail,
    diagnostic:"behavior: wrong stdout")
  let mixed = checkRecoveryDirective(ProjectVerifyResult(ok:false,checkResults: @[spawn,behavior]))
  doAssert mixed["category"].getStr == "mixed"
  doAssert checkRecoveryDirective(ProjectVerifyResult(ok:false,checkResults: @[behavior,spawn]))["category"].getStr == "mixed"
  doAssert not checkRecoveryDirective(ProjectVerifyResult(ok:false,checkResults: @[behavior]))["hold"].getBool
  doAssert checkRecoveryDirective(ProjectVerifyResult(ok:false,checkResults: @[
    CheckResult(status:csFailed,outcome:coFail,diagnostic:"integrity: mutation")]))["recheck_allowed"].getBool == false

  let dir = tmpPath("r5a_recheck")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let executable = dir / "host-check"
  let spec = CheckSpec(schema:CheckSpecSchema,checkId:checkId("host-check"),
    kind:ckCommand,cmd: @[executable],expect:Expectation(hasExitCode:true,exitCode:0),
    mandatory:true,timeoutMs:5000)
  writeFile(dir / "cwd" / "recipe.json", $(%*{"schema":RecipeSchema,"recipe_id":"r5-host",
    "detect":{"files":["hello.py"],"language":"python"},"scaffold":newJNull(),
    "build":[],"run":[],"checks":[checkSpecToJson(spec)],"env":newJObject()}))
  let brief = "Créer hello.py en Python avec contrôle hôte"
  let checks = @["file_exists:hello.py","host-check"]
  let plan = %*{"summary":"Livrer hello.py","hypothesis":"","optional_question":"",
    "final_criteria":checks,"objective_contract":{
      "schema":ObjectiveContractSchema,"goal":brief,"checks":checks,
      "expected_files":["hello.py"],"excluded_paths":[],"toolchain":"python"},
    "steps":[{"id":"create","title":"Créer hello.py","depends_on":[],
      "target_files":["hello.py"],"assigned_role":"implementer","execution_mode":"json_patch",
      "postconditions":checks}],
    "mandate_sketch":{"goal":brief,"constraints":[],"exclusions":[],"files_likely":["hello.py"]}}
  let patch = %*{"target_file":"hello.py","decision":"create",
    "patched_content":"print('bonjour')\n"}
  let old = getEnv(BriefCoverageEnv)
  let had = existsEnv(BriefCoverageEnv)
  delEnv(BriefCoverageEnv)
  defer:
    if had: putEnv(BriefCoverageEnv,old)
    else: delEnv(BriefCoverageEnv)
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$plan,$patch,$plan,$patch]: srv.enqueue(ruleMatch(@[],raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r5a-config"
    req.route = "api"
    req.coderMode = "json_patch"
    req.objective = brief
    let blocked = projectRun(req)
    doAssert not blocked.ok and blocked.verdict == "check_recovery_required", blocked.message
    doAssert blocked.doc.nextAction == "fix_check_config"
    doAssert not blocked.doc.revisePlanPending
    doAssert blocked.doc.acceptedTreeRef.len == 0
    let receipt = activeCheckRecovery(blocked.doc)
    doAssert receipt["category"].getStr == "configuration"
    doAssert receipt["recheck_allowed"].getBool
    let candidate = receipt["candidate_tree"].getStr
    doAssert fileExists(candidate / "hello.py")
    doAssert receipt["candidate_hash"].getStr == treeFingerprint(candidate)
    doAssert srv.requestCount() == 2
    let again = projectRun(req)
    doAssert again.verdict == "check_recovery_required" and again.providerCallsThisCommand == 0
    doAssert srv.requestCount() == 2
    let stillMissing = projectStep(req)
    doAssert not stillMissing.ok and stillMissing.providerCallsThisCommand == 0
    doAssert srv.requestCount() == 2
    writeFile(executable,"#!/bin/sh\ntest -f hello.py\n")
    setFilePermissions(executable,{fpUserRead,fpUserWrite,fpUserExec})
    let rechecked = projectStep(req)
    doAssert rechecked.ok, rechecked.message
    doAssert rechecked.providerCallsThisCommand == 0
    doAssert rechecked.doc.acceptedTreeHash == receipt["candidate_hash"].getStr
    doAssert rechecked.doc.steps[0].status == ssDone
    doAssert activeCheckRecovery(rechecked.doc).kind == JNull
    let done = projectRun(req)
    doAssert done.ok and done.verdict == "done", done.message
    doAssert srv.requestCount() == 2

    # A changed candidate is not the same candidate, even after fixing host.
    removeFile(executable)
    req.projectId = "r5a-tamper"
    req.worktree = dir / "worktrees-tamper"
    req.artifactDir = dir / "art-tamper"
    let held = projectRun(req)
    doAssert held.verdict == "check_recovery_required", held.message
    let path = activeCheckRecovery(held.doc)["candidate_tree"].getStr
    writeFile(path / "hello.py","print('different')\n")
    writeFile(executable,"#!/bin/sh\nexit 0\n")
    setFilePermissions(executable,{fpUserRead,fpUserWrite,fpUserExec})
    let stale = projectStep(req)
    doAssert not stale.ok and stale.verdict == "check_recovery_required"
    doAssert "identity" in stale.message
    doAssert stale.doc.acceptedTreeRef.len == 0
    doAssert srv.requestCount() == 4
  echo "NF_R5A_CHECK_RECOVERY_OK"

block targetedRepairR5b:
  let dir = tmpPath("r5b_local")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let brief = "Créer hello.py qui affiche exactement bonjour"
  let token = commandToken(@["python3","hello.py"],0,%*{"stdout_exact":"bonjour\n"})
  let checks = @["file_exists:hello.py",token]
  let plan = %*{"summary":"Livrer hello.py","hypothesis":"","optional_question":"",
    "final_criteria":checks,"objective_contract":{
      "schema":ObjectiveContractSchema,"goal":brief,"checks":checks,
      "expected_files":["hello.py"],"excluded_paths":[],"toolchain":"python"},
    "steps":[{"id":"create","title":"Créer hello.py","depends_on":[],
      "target_files":["hello.py"],"assigned_role":"implementer","execution_mode":"json_patch",
      "postconditions":checks}],
    "mandate_sketch":{"goal":brief,"constraints":[],"exclusions":[],"files_likely":["hello.py"]}}
  let bad = %*{"target_file":"hello.py","decision":"create",
    "patched_content":"print('wrong')\n"}
  let repair = %*{"target_file":"hello.py","decision":"fix behavior",
    "edits":[{"oldText":"print('wrong')","newText":"print('bonjour')"}]}
  let outside = %*{"target_file":"other.py","decision":"unsafe",
    "patched_content":"print('bonjour')\n"}
  let renamed = plan.copy()
  renamed["steps"][0]["id"] = %"create_renamed"
  renamed["steps"][0]["title"] = %"Nouvelle formulation"
  renamed["summary"] = %"Nouveau résumé"
  let old = getEnv(BriefCoverageEnv)
  let had = existsEnv(BriefCoverageEnv)
  delEnv(BriefCoverageEnv)
  defer:
    if had: putEnv(BriefCoverageEnv,old)
    else: delEnv(BriefCoverageEnv)
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in [$plan,$bad,$repair,$plan,$bad,$outside,$renamed]:
    srv.enqueue(ruleMatch(@[],raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r5b-repair"
    req.route = "api"
    req.coderMode = "json_patch"
    req.objective = brief
    let completed = projectRun(req)
    doAssert completed.ok and completed.verdict == "done", completed.message
    doAssert completed.providerCallsThisCommand == 3
    doAssert completed.doc.currentPlanVersion == 1
    let receipt = completed.doc.steps[0].result["local_repair"]
    doAssert receipt["attempted"].getBool and receipt["accepted"].getBool
    doAssert receipt["candidate_hash"].getStr != receipt["repaired_hash"].getStr
    doAssert receipt["repaired_hash"].getStr == completed.doc.acceptedTreeHash
    doAssert readFile(completed.doc.acceptedTreeRef / "hello.py") == "print('bonjour')\n"
    doAssert not fileExists(req.cwd / "hello.py")
    doAssert srv.requestCount() == 3

    req.projectId = "r5b-refused"
    req.artifactDir = dir / "art-refused"
    req.worktree = dir / "worktrees-refused"
    doAssert projectAsk(req).ok
    let failed = projectStep(req)
    doAssert not failed.ok and failed.verdict == "verify_failed", failed.message
    doAssert failed.doc.revisePlanPending
    doAssert failed.doc.acceptedTreeRef.len == 0
    doAssert failed.doc.steps[0].result["local_repair"]["outcome"].getStr == "proposal_refused"
    doAssert not fileExists(failed.doc.worktree / "other.py")
    doAssert failed.providerCallsThisCommand == 2
    let revision = projectRevise(req)
    doAssert not revision.ok and revision.verdict == "revise_equivalent", revision.message
    doAssert revision.doc.currentPlanVersion == 1
    doAssert "failed local repair strategy unchanged" in revision.message
    doAssert srv.requestCount() == 7
  echo "NF_R5B_TARGETED_REPAIR_OK"

block nativeTraceR0b:
  let dir = tmpPath("r0b_native")
  createDir(dir / "cwd")
  createDir(dir / "art")
  createDir(dir / "private")
  defer: removeDir(dir)
  let traceRoot = dir / "private"
  when defined(posix):
    setFilePermissions(traceRoot, {fpUserRead,fpUserWrite,fpUserExec})
  let oldTrace = getEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  let hadTrace = existsEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  putEnv("NIMFACTORY_PRIVATE_TRACE_DIR",traceRoot)
  defer:
    if hadTrace: putEnv("NIMFACTORY_PRIVATE_TRACE_DIR",oldTrace)
    else: delEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  let oldReview = getEnv(BriefCoverageEnv)
  let hadReview = existsEnv(BriefCoverageEnv)
  delEnv(BriefCoverageEnv)
  defer:
    if hadReview: putEnv(BriefCoverageEnv,oldReview)
    else: delEnv(BriefCoverageEnv)
  let brief = "Créer hello.py qui affiche exactement bonjour"
  let token = commandToken(@["python3","hello.py"],0,%*{"stdout_exact":"bonjour\n"})
  let checks = @["file_exists:hello.py",token]
  let plan = %*{"summary":"Livrer hello.py","hypothesis":"","optional_question":"",
    "final_criteria":checks,"objective_contract":{
      "schema":ObjectiveContractSchema,"goal":brief,"checks":checks,
      "expected_files":["hello.py"],"excluded_paths":[],"toolchain":"python"},
    "steps":[{"id":"create","title":"Créer hello.py","depends_on":[],
      "target_files":["hello.py"],"assigned_role":"coder","execution_mode":"tooled",
      "postconditions":checks}],
    "mandate_sketch":{"goal":brief,"constraints":[],"exclusions":[],"files_likely":["hello.py"]}}
  let toolArguments = $(%*{"path":"hello.py","content":"print('bonjour')\n"})
  let toolResponse = %*{"id":"chatcmpl-native-r0b","object":"chat.completion",
    "created":1732800001,"model":"gpt-4o-mini",
    "choices":[{"index":0,"message":{"role":"assistant","content":newJNull(),
      "tool_calls":[{"id":"call_r0b_create","type":"function","function":{
        "name":"workCreate","arguments":toolArguments}}]},
      "finish_reason":"tool_calls"}],
    "usage":{"prompt_tokens":120,"completion_tokens":48,"total_tokens":168}}
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@[],$plan))
  srv.enqueue(ruleRaw(@[],"200 OK",$toolResponse))
  srv.enqueue(ruleMatch(@[],"Created hello.py."))
  withPricedMockOpenAiEnv(srv, dir):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r0b-native"
    req.route = "api"
    req.coderMode = "tooled"
    req.objective = brief
    let completed = projectRun(req)
    doAssert completed.ok and completed.verdict == "done", completed.message
    doAssert srv.requestCount() == 3
    let cmd = "python3 scripts/audit_private_trace.py --trace-dir " & quoteShell(traceRoot) &
      " --store " & quoteShell(req.storePath) & " --project " & quoteShell(req.projectId) &
      " --artifacts " & quoteShell(req.artifactDir / "check_artifacts")
    let audited = execCmdEx(cmd)
    doAssert audited.exitCode == 0, audited.output
    let counts = parseJson(audited.output)["counts"]
    doAssert counts["agent_records"].getInt == 1
    doAssert counts["physical_exchanges_observed"].getInt == 3
    doAssert counts["planned_records"].getInt == 1
    doAssert counts["native_journal_events"].getInt > 0
    var journal = ""
    for kind,path in walkDir(traceRoot):
      if kind == pcDir and path.extractFilename.startsWith("agent-"):
        journal = path / "journal.jsonl"
        break
    doAssert journal.len > 0
    writeFile(journal,readFile(journal) & "{")
    let tampered = execCmdEx(cmd)
    doAssert tampered.exitCode == 2, tampered.output
    doAssert "file_hash_mismatch" in tampered.output
    doAssert "truncated_jsonl" in tampered.output
  echo "NF_R0B_NATIVE_TRACE_OK"

block r6LiveP01ProofIdentityReplay:
  # Select actual plan and ChangeSet payloads from the published P01, not the
  # tester's verdict. The initial malformed verifier must now fail admission.
  # Then replay with that one role corrected, including both truncation paths.
  let evidence = parseFile(mockDir / "r6_p01_replay.json")
  let original = evidence["plan_v1"]
  let corrected = original.copy()
  corrected["steps"][2]["execution_mode"] = %"deterministic_verify"
  corrected["steps"][2].delete("target_files")
  corrected["steps"][2]["task_goal"] = %"Exécuter les contrôles sans écrire."
  let rev = evidence["plan_v2"]
  let dir = tmpPath("r6_p01_replay")
  createDir(dir / "cwd")
  createDir(dir / "art")
  defer: removeDir(dir)
  let envKeys = [BriefCoverageEnv, "NIMFACTORY_PLAN_FORMAT_REPAIR"]
  var envBefore: seq[tuple[key, value: string, present: bool]]
  for key in envKeys:
    envBefore.add((key, getEnv(key), existsEnv(key)))
    putEnv(key, "0")
  defer:
    for old in envBefore:
      if old.present: putEnv(old.key, old.value)
      else: delEnv(old.key)
  doAssert not validatePlanNode(original, dir / "cwd").ok
  doAssert "verifier requires deterministic_verify" in validatePlanNode(original, dir / "cwd").err
  doAssert validatePlanNode(corrected, dir / "cwd").ok
  doAssert validatePlanNode(rev, dir / "cwd").ok
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@[], $original, promptTokens=100, completionTokens=50))
  srv.enqueue(ruleMatch(@[], "{\"summary\":", promptTokens=2460, completionTokens=4096,
    finishReason="length"))
  srv.enqueue(ruleMatch(@[], $corrected, promptTokens=2095, completionTokens=2106))
  srv.enqueue(ruleMatch(@[], evidence["greet_proposal"].getStr,
    promptTokens=6059, completionTokens=926))
  srv.enqueue(ruleMatch(@[], "{\"summary\":", promptTokens=1000, completionTokens=400,
    finishReason="length"))
  srv.enqueue(ruleMatch(@[], $rev, promptTokens=3238, completionTokens=3409))
  srv.enqueue(ruleMatch(@[], evidence["deps_proposal"].getStr,
    promptTokens=6297, completionTokens=3599))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "state.sqlite"
    req.cwd = dir / "cwd"
    req.artifactDir = dir / "art"
    req.worktree = dir / "worktrees"
    req.projectId = "r6-p01-replay"
    req.objective = evidence["brief"].getStr
    req.route = "api"
    req.coderMode = "json_patch"
    req.maxSteps = 6
    let refused = projectAsk(req)
    doAssert not refused.ok and refused.doc.currentPlanVersion == 0, refused.message
    doAssert refused.report{"usage_checkpoint"}.getStr == "committed"
    doAssert refused.report{"usage_by_role","_total","calls"}.getInt == 1
    doAssert not fileExists(req.artifactDir / "plan_v1.json")
    let asked = projectAsk(req)
    doAssert asked.ok, asked.message
    doAssert asked.recoveryAttempted and asked.providerCallsThisCommand == 2
    doAssert asked.report{"usage_by_role","_total","calls"}.getInt == 3
    doAssert asked.report{"usage_by_role","_total","prompt_tokens"}.getInt == 4655
    doAssert asked.report{"usage_by_role","_total","completion_tokens"}.getInt == 6252
    doAssert "file_exists:greet.py" in asked.doc.steps[0].criteria
    doAssert "file_exists" notin asked.doc.steps[0].criteria
    let first = projectStep(req)
    doAssert first.ok and first.doc.steps[0].status == ssDone, first.message
    let firstHash = first.doc.steps[0].result{"accepted_tree_hash"}.getStr
    doAssert firstHash.len == 64
    req.refinement = "Clarifier le contrôle des imports et garder les preuves valides."
    let revised = projectRevise(req)
    doAssert revised.ok and revised.doc.currentPlanVersion == 2, revised.message
    doAssert revised.recoveryAttempted and revised.providerCallsThisCommand == 2
    doAssert revised.doc.steps[0].status == ssDone
    doAssert revised.doc.steps[0].result{"accepted_tree_hash"}.getStr == firstHash
    doAssert "file_exists:greet.py" in revised.doc.steps[0].criteria
    doAssert revised.report{"usage_by_role","_total","calls"}.getInt == 6
    req.refinement = ""
    let finished = projectRun(req)
    doAssert finished.ok and finished.verdict == "done", finished.verdict & ": " & finished.message
    doAssert finished.doc.steps.len == 3 and finished.doc.steps.allIt(it.status == ssDone)
    doAssert finished.doc.steps[2].result{"provider_attempt","status"}.getStr == "not_required"
    doAssert srv.requestCount() == 7
    let total = finished.report{"usage_by_role","_total"}
    doAssert total{"calls"}.getInt == srv.requestCount(), $total
    doAssert total{"prompt_tokens"}.getInt == 21249, $total
    doAssert total{"completion_tokens"}.getInt == 14586, $total
    let stored = openProjectStore(req.storePath)
    let durable = loadProject(stored, req.projectId)
    closeProjectStore(stored)
    doAssert durable.ok and durable.doc.lastVerdict == "done"
    doAssert incompletePlanReason(durable.doc).len == 0
    doAssert fileExists(durable.doc.acceptedTreeRef / "greet.py")
    doAssert not fileExists(req.cwd / "greet.py") # candidate-only policy
    for name in ["Élodie", "Zed 42", "東京"]:
      let actual = execCmdEx("python3 " & quoteShell(durable.doc.acceptedTreeRef / "greet.py") &
        " " & quoteShell(name))
      doAssert actual.exitCode == 0 and actual.output == "Bonjour, " & name & "!\n", actual.output
    for args in ["", " a b"]:
      let actual = execCmdEx("python3 " & quoteShell(durable.doc.acceptedTreeRef / "greet.py") & args)
      doAssert actual.exitCode == 2 and actual.output.len == 0
    echo "NF_R6_8_P01_REPLAY_DONE"

block compactReviewClasses:
  let brief = "Rejeter les entrées invalides et conserver la même sortie sur deux entrées valides."
  let extraction = %*{"schema":"nimfactory.brief-inventory/0.1","requirements":[
    {"quote":"Rejeter les entrées invalides","statement":"Deux rejets","kind":"input_rejection"},
    {"quote":"conserver la même sortie sur deux entrées valides","statement":"Invariance","kind":"invariance"}]}
  let inv = inventoryFromResponse($extraction, brief)
  doAssert inv.ok, inv.err
  let bad1 = commandToken(@["python3","check.py"],2,%*{"stdout_exact":""})
  let bad2 = commandToken(@["python3","check.py","a","b"],2,%*{"stdout_exact":""})
  let good1 = commandToken(@["python3","check.py","a"],0,%*{"stdout_exact":"ok\n"})
  let good2 = commandToken(@["python3","check.py","b"],0,%*{"stdout_exact":"ok\n"})
  let loaded = LoadedRecipe()
  doAssert pairedCases(@[bad1,bad2],loaded,"input_rejection")
  doAssert not variedCases(@[bad1,bad2],loaded)
  doAssert pairedCases(@[good1,good2],loaded,"invariance")
  doAssert not variedCases(@[good1,good2],loaded)
  doAssert not pairedCases(@[bad1,bad1],loaded,"input_rejection")
  doAssert not pairedCases(@[good1,bad1],loaded,"invariance")
  let checks = @[bad1,bad2,good1,good2]
  let contract = ObjectiveContract(schema: ObjectiveContractSchema, goal: brief,
    checks: checks, expectedFiles: @["check.py"], toolchain: "python")
  let raw = %*{"final_criteria":checks}
  let admission = admitObjectivePlan(raw,contract,@[],"","compact-classes",brief)
  doAssert admission.ok, admission.err
  let wire = %*{"schema":CompactBriefMappingSchema,"mappings":{
    "r1":{"status":"covered","check_ids":["c1","c2"],"rationale":"Rejets",
      "counterexample":"Accepte plusieurs arguments"},
    "r2":{"status":"covered","check_ids":["c3","c4"],"rationale":"Invariance",
      "counterexample":"Sortie différente pour b"}}}
  let reviewed = validateBriefMapping($wire,inv.inventory,brief,contract,admission.receipt,loaded)
  doAssert reviewed.ok, reviewed.err
  doAssert reviewed.receipt["mappings"][0]["check_ids"] == %*[bad1,bad2]
  let compactInput = parseJson(compactBriefReviewInput(brief,inv.inventory,contract,admission.receipt))
  doAssert compactInput["requirements"].len == 2 and compactInput["checks"]["c1"].kind == JObject
  let missing = wire.copy()
  missing["mappings"].delete("r2")
  let missingResult = validateBriefMapping($missing,inv.inventory,brief,contract,admission.receipt,loaded)
  doAssert not missingResult.ok and missingResult.receipt["failure_kind"].getStr == "shape"
  let wrong = wire.copy()
  wrong["mappings"]["r1"]["check_ids"] = %*["c1","c3"]
  let gap = validateBriefMapping($wrong,inv.inventory,brief,contract,admission.receipt,loaded)
  doAssert not gap.ok and gap.receipt["failure_kind"].getStr == "coverage_gap"
  let unknown = wire.copy()
  unknown["mappings"]["r1"]["check_ids"] = %*["c999"]
  doAssert not validateBriefMapping($unknown,inv.inventory,brief,contract,admission.receipt,loaded).ok
  echo "NF_R6_9_REVIEW_CLASSES_OK"

block hostPythonConstraintChecks:
  let dir = tmpPath("r6_host_ast")
  createDir(dir)
  defer: removeDir(dir)
  # The host must parse this source, not execute its top-level side effect.
  writeFile(dir / "app.py", "import sys\ndef sum_values(x):\n    return sum(x)\nopen('executed.txt','w').write('bad')\n")
  writeFile(dir / "ast.py", "raise RuntimeError('candidate shadow module')\n")
  let checks = @["python_stdlib_imports:app.py","python_no_network_imports:app.py",
    "python_defines:app.py::sum_values"]
  let loaded = tryLoadProjectRecipe(dir)
  for token in checks: doAssert criterionAdmissionError(token,loaded,checks).len == 0
  let passed = verifyStepCriteria(loaded,dir,dir,checks)
  doAssert passed.ok, passed.message
  doAssert passed.checkResults.len == 3
  doAssert proofCoversCriteria(verifyToJson(passed),checks)
  doAssert not fileExists(dir / "executed.txt")
  writeFile(dir / "app.py","import requests\nimport socket\n# def sum_values(x): pass\n")
  let failed = verifyStepCriteria(loaded,dir,dir,checks)
  doAssert not failed.ok
  doAssert failed.checkResults.len == 3
  doAssert failed.checkResults.allIt(it.outcome != coPass)
  doAssert not proofCoversCriteria(verifyToJson(failed),checks)
  writeFile(dir / "app.py","__import__('requests')\n")
  doAssert not verifyStepCriteria(loaded,dir,dir,@[checks[0]]).ok
  doAssert criterionAdmissionError("python_defines:../app.py::sum_values",loaded,checks).len > 0
  doAssert criterionAdmissionError("python_defines:app.py::bad symbol",loaded,checks).len > 0
  let missing = verifyStepCriteria(loaded,dir,dir,@["python_stdlib_imports:missing.py"])
  doAssert not missing.ok
  writeFile(dir / "app.py", "from calc import total\n")
  writeFile(dir / "calc.py", "import statistics\ndef total(xs): return sum(xs)\n")
  let projectImports = @["python_project_imports:app.py"]
  doAssert criterionAdmissionError(projectImports[0], loaded, projectImports).len == 0
  doAssert verifyStepCriteria(loaded,dir,dir,projectImports).ok
  doAssert not verifyStepCriteria(loaded,dir,dir,@[checks[0]]).ok
  writeFile(dir / "calc.py", "import requests\n")
  doAssert not verifyStepCriteria(loaded,dir,dir,projectImports).ok
  writeFile(dir / "calc.py", "import app\n")
  doAssert verifyStepCriteria(loaded,dir,dir,projectImports).ok
  removeFile(dir / "calc.py")
  doAssert not verifyStepCriteria(loaded,dir,dir,projectImports).ok
  createDir(dir / "pkg")
  writeFile(dir / "app.py", "from pkg import calc\n")
  writeFile(dir / "pkg" / "__init__.py", "")
  writeFile(dir / "pkg" / "calc.py", "from .helper import total\n")
  writeFile(dir / "pkg" / "helper.py", "def total(xs): return sum(xs)\n")
  doAssert verifyStepCriteria(loaded,dir,dir,projectImports).ok
  writeFile(dir / "pkg" / "helper.py", "import requests\n")
  doAssert not verifyStepCriteria(loaded,dir,dir,projectImports).ok
  writeFile(dir / "pkg" / "helper.py", "__import__('requests')\n")
  doAssert not verifyStepCriteria(loaded,dir,dir,projectImports).ok
  doAssert not fileExists(dir / "executed.txt")
  echo "NF_R6_9_HOST_AST_CHECKS_OK"

block compactStrictPlanningRecovery:
  let brief = "Créer greet.py, afficher exactement bonjour et refuser zéro argument."
  let extraction = %*{"schema":"nimfactory.brief-inventory/0.1","requirements":[
    {"quote":"Créer greet.py","statement":"Fichier greet.py","kind":"artifact"},
    {"quote":"afficher exactement bonjour","statement":"Sortie bonjour","kind":"behavior"},
    {"quote":"refuser zéro argument","statement":"Erreur sans argument","kind":"behavior"}]}
  let initial = %*{"schema":CompactPlanWireSchema,"summary":"Créer la CLI",
    "check_catalog":{"file":"file_exists:greet.py",
      "greet":{"argv":["python3","greet.py","Alice"],"exit_code":0,
        "stdout_exact":"bonjour\n"}},
    "objective_contract":{"checks":["@check:file","@check:greet"],
      "expected_files":["greet.py"],"excluded_paths":[]},
    "steps":[{"id":"create","title":"Créer greet.py","depends_on":[],
      "target_files":["greet.py"],"assigned_role":"coder","execution_mode":"json_patch",
      "postconditions":["@check:file","@check:greet"]}]}
  let repaired = initial.copy()
  repaired["check_catalog"]["reject"] = %*{"argv":["python3","greet.py"],
    "exit_code":2,"stdout_exact":""}
  repaired["objective_contract"]["checks"].add(%"@check:reject")
  repaired["steps"][0]["postconditions"].add(%"@check:reject")
  let gap = %*{"schema":CompactBriefMappingSchema,"mappings":{
    "r1":{"status":"covered","check_ids":["c1"],"rationale":"Fichier",
      "counterexample":"Fichier absent"},
    "r2":{"status":"covered","check_ids":["c2"],"rationale":"Sortie",
      "counterexample":"Mauvaise salutation"},
    "r3":{"status":"uncovered","check_ids":[],"rationale":"Aucun cas sans argument",
      "counterexample":""}}}
  let incomplete = gap.copy()
  incomplete["mappings"].delete("r3")
  let complete = gap.copy()
  complete["mappings"]["r3"] = %*{"status":"covered","check_ids":["c3"],
    "rationale":"Rejet sans argument","counterexample":"Accepte zéro argument"}
  let patch = %*{"target_file":"greet.py","decision":"create",
    "patched_content":"import sys\nif len(sys.argv) != 2:\n    sys.exit(2)\nprint('bonjour')\n"}
  let keys = [CompactPlanningEnv, BriefCoverageEnv, "NIMFACTORY_PLAN_FORMAT_REPAIR"]
  var before: seq[tuple[key,value:string,present:bool]]
  for key in keys:
    before.add((key,getEnv(key),existsEnv(key)))
    putEnv(key,"1")
  defer:
    for old in before:
      if old.present: putEnv(old.key,old.value)
      else: delEnv(old.key)
  for variant in ["direct_success", "direct_gap", "format_success", "format_gap"]:
    let success = variant.endsWith("success")
    let fixFormat = variant.startsWith("format")
    let dir = tmpPath("r6_compact_" & variant)
    createDir(dir / "cwd")
    createDir(dir / "art")
    defer: removeDir(dir)
    let srv = startMockOpenAiServer()
    defer: srv.stop()
    srv.enqueue(ruleMatch(@[], $extraction))
    if fixFormat:
      let malformed = initial.copy()
      malformed["steps"][0]["execution_mode"] = %"unsupported_mode"
      srv.enqueue(ruleMatch(@[], $malformed))
    srv.enqueue(ruleMatch(@[], $initial))
    srv.enqueue(ruleMatch(@[], $incomplete))
    srv.enqueue(ruleMatch(@[], $gap))
    srv.enqueue(ruleMatch(@[], $(if success: repaired else: initial)))
    srv.enqueue(ruleMatch(@[], $(if success: complete else: gap)))
    if success: srv.enqueue(ruleMatch(@[], $patch))
    withPricedMockOpenAiEnv(srv, dir):
      var req = defaultProjectRequest()
      req.storePath = dir / "state.sqlite"
      req.cwd = dir / "cwd"
      req.artifactDir = dir / "art"
      req.worktree = dir / "worktrees"
      req.projectId = "r6-compact-" & variant
      req.objective = brief
      req.route = "api"
      req.coderMode = "json_patch"
      let ask = projectAsk(req)
      let expected = 6 + ord(fixFormat)
      doAssert ask.providerCallsThisCommand == expected, ask.message
      doAssert ask.recoveryAttempted and ask.recoveryReason == "brief_gap"
      doAssert ask.planFormatRepairAttempted == fixFormat
      doAssert ask.briefGapRepairAttempted
      doAssert srv.requestCount() == expected
      doAssert ask.report["plan_result_admission"]["brief_gap_repair_attempted"].getBool
      doAssert ask.report["plan_result_admission"]{"format_repair_attempted"}.getBool == fixFormat
      if fixFormat:
        let admission = ask.report["plan_result_admission"]
        doAssert admission["format_repair_response_sha256"].getStr.len == 64
        doAssert admission["format_repair_attempt_id"].getStr.len > 0
        doAssert admission["format_repair_attempt_id"] != admission["attempt_id"]
      if success:
        doAssert ask.ok and ask.doc.currentPlanVersion == 1, ask.message
        doAssert ask.doc.objectiveContract.checks.len == 3
        doAssert ask.report["brief_review"]["admitted"].getBool
        doAssert ask.report["brief_review"]["brief_gap_repair"]["inventory_reused"].getBool
        doAssert ask.report["plan_result_admission"]["brief_gap_repair_attempted"].getBool
        let finished = projectRun(req)
        doAssert finished.ok and finished.verdict == "done", finished.message
        doAssert srv.requestCount() == expected + 1
        doAssert finished.report{"usage_by_role","_total","calls"}.getInt == expected + 1
      else:
        doAssert not ask.ok and ask.doc.currentPlanVersion == 0
        doAssert not fileExists(req.artifactDir / "plan_v1.json")
        doAssert ask.report{"brief_review","failure_kind"}.getStr == "coverage_gap"
  echo "NF_R6_9_BOUNDED_BRIEF_GAP_REPAIR_OK"
