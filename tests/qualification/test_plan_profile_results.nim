## Real project ask/revise pipeline, pinned SDK loopback HTTP, durable store.
import std/[json, os, strutils, tempfiles]
import nimfactory/application/compose
import nimfactory/contracts/plan_result
import nimfactory/contracts/canonical as planCanonical
import nimfactory/project/[pipeline, types, store]
import ../helpers/mock_openai_server

proc delta(id, kind: string): JsonNode =
  let item = %*{"id": id, "title": "Add a check", "depends_on": ["create_hello"],
    "postconditions": ["file_exists:hello.py"]}
  var added = newJArray()
  var modified = newJArray()
  if kind == "add": added.add(item)
  else: modified.add(item)
  %*{"schema": "nimfactory.revision-proposal/0.2", "revision_id": "qualification-" & kind,
    "motivation": "Extend verification", "progress_claim": "Additional verification step",
    "plan_delta": {"added": added, "modified": modified, "removed": []},
    "invalidates": ["create_hello"]}

proc rejectedWire(raw: string): bool =
  try: discard parseProfiledPlanObject(raw)
  except CatchableError: return true

doAssert rejectedWire("""{"steps":[],"steps":[{}]}""")
doAssert rejectedWire("""{} {}""")
doAssert rejectedWire("""[]""")
doAssert rejectedWire("prose {}")
doAssert parseProfiledPlanObject("```json\n{\"a\":1}\n```")["a"].getInt == 1

block persistedDomainResults:
  let tmp = createTempDir("nf-profile-plan-result-", "")
  defer: removeDir(tmp)
  let ws = tmp / "workspace"
  let art = tmp / "artifacts"
  let storePath = tmp / "state.sqlite"
  createDir(ws)
  createDir(art)
  let validRaw = readFile("tests/fixtures/mock_llm/objective_contract_plan.json")
  let valid = parseJson(validRaw)
  let untrusted = valid.copy()
  untrusted["steps"][0]["status"] = %"done"
  untrusted["steps"][0]["result"] = %*{"verify": {"ok": true}}
  let safeSteps = stepsFromPlanNode(untrusted, "mandate_v1")
  doAssert safeSteps.len == 1 and safeSteps[0].status == ssPending
  doAssert safeSteps[0].result.kind == JObject and safeSteps[0].result.len == 0
  var emptyStep = valid.copy()
  emptyStep["steps"] = newJArray()
  emptyStep["steps"].add(newJObject())
  var cyclic = valid.copy()
  cyclic["steps"][0]["depends_on"] = %*["create_hello"]
  let invalidDelta = delta("unknown-step", "modify")
  let validDelta = delta("verify_extra", "add")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in ["""{"steps":[],"steps":[{}]}""", $emptyStep, $cyclic, validRaw, $invalidDelta, $validDelta]:
    srv.enqueue(ruleMatch(@[], raw))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "profile-plan-results"
    req.cwd = ws
    req.objective = "Créer hello.py qui affiche exactement bonjour"
    req.route = "api"
    req.artifactDir = art
    for stage in ["parse_rejected", "domain_rejected", "domain_rejected"]:
      let failed = projectAsk(req)
      doAssert not failed.ok, failed.verdict
      let proof = failed.report{"plan_result_admission"}
      doAssert proof{"profile_id"}.getStr == "planner", $failed.report
      doAssert proof{"profile_version"}.getStr == "1.1.0"
      doAssert proof{"stage"}.getStr == stage and not proof{"published"}.getBool
      doAssert proof{"attempt_id"}.getStr.len > 0 and proof{"response_sha256"}.getStr.len == 64
      doAssert not fileExists(art / "plan_v1.json")
      let store = openProjectStore(storePath)
      let saved = loadProject(store, req.projectId)
      doAssert not saved.ok or saved.doc.currentPlanVersion == 0
      closeProjectStore(store)
    let accepted = projectAsk(req)
    doAssert accepted.ok and accepted.doc.currentPlanVersion == 1, accepted.message
    let plannerProof = accepted.report{"plan_result_admission"}
    doAssert plannerProof{"published"}.getBool and plannerProof{"profile_id"}.getStr == "planner"
    doAssert plannerProof{"published_plan_version"}.getInt == 1
    doAssert plannerProof{"normalized_plan_sha256"}.getStr.len == 64
    doAssert fileExists(art / "plan_v1.json")
    req.refinement = "Add verification"
    let rejected = projectRevise(req)
    doAssert not rejected.ok and rejected.doc.currentPlanVersion == 1, rejected.message
    doAssert "invalid modified step" in rejected.message
    let reviseRefusal = rejected.report{"plan_result_admission"}
    doAssert reviseRefusal{"profile_id"}.getStr == "reviser" and not reviseRefusal{"published"}.getBool
    doAssert not fileExists(art / "plan_v2.json")
    let revised = projectRevise(req)
    doAssert revised.ok and revised.doc.currentPlanVersion == 2, revised.message
    let reviseProof = revised.report{"plan_result_admission"}
    doAssert reviseProof{"profile_id"}.getStr == "reviser" and reviseProof{"published"}.getBool
    doAssert reviseProof{"wire_format"}.getStr == "canonical_delta"
    doAssert reviseProof{"published_plan_version"}.getInt == 2
    doAssert reviseProof{"attempt_id"}.getStr != reviseRefusal{"attempt_id"}.getStr
    let store = openProjectStore(storePath)
    let saved = loadProject(store, req.projectId)
    doAssert saved.ok and saved.doc.currentPlanVersion == 2
    doAssert reviseProof{"published_plan_sha256"}.getStr ==
      planCanonical.sha256Hex(planCanonical.canonicalJson(planToJson(currentPlan(saved.doc))))
    doAssert plannerProof{"published_plan_sha256"}.getStr ==
      planCanonical.sha256Hex(planCanonical.canonicalJson(planToJson(saved.doc.planVersions[0])))
    var added = false
    for step in saved.doc.steps:
      if step.id == "verify_extra": added = true
    doAssert added and saved.doc.steps.len == 2
    closeProjectStore(store)
    doAssert fileExists(art / "plan_v2.json") and srv.requestCount() == 6
    echo "NF_PLAN_RESULT_WITNESS " & $(%*{
      "planner": plannerProof, "reviser": reviseProof,
      "invalid_plans_refused": 3, "invalid_delta_refused": true,
      "persisted_plan_version": saved.doc.currentPlanVersion, "observed_http_calls": srv.requestCount(),
      "reloaded_delta_step": added})
  echo "plan_profile_results: ok"
