## M8 Lot A: ask_plan emits ObjectiveContract; fallback event; verify/apply consume it.

import std/[os, json, strutils, times, sequtils]
import nimfactory/application/compose
import nimfactory/contracts/planning
import nimfactory/mission/apply
import nimfactory/project/[pipeline, types, store, plan_context, verify, objective_requirements]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let mockDir = root / "tests" / "fixtures" / "mock_llm"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_oc_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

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

echo "test_objective_pipeline: ok"