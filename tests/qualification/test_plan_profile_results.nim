## Real project ask/revise pipeline, pinned SDK loopback HTTP, durable store.
import std/[json, os, strutils, tempfiles]
import nimfactory/application/compose
import nimfactory/contracts/plan_result
import nimfactory/contracts/ports
import nimfactory/contracts/[planning, command_cases]
import nimfactory/agents/direct_profile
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

block earlyStructuredRejection:
  let tmp = createTempDir("nf-plan-early-rejection-", "")
  defer: removeDir(tmp)
  let ws = tmp / "workspace"
  let art = tmp / "artifacts"
  let storePath = tmp / "state.sqlite"
  createDir(ws)
  createDir(art)
  let malformed = """{"plan_delta":{},"plan_delta":{}}"""
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@[], readFile("tests/fixtures/mock_llm/objective_contract_plan.json")))
  srv.enqueue(ruleMatch(@[], malformed))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "early-rejection"
    req.cwd = ws
    req.objective = "Créer hello.py qui affiche exactement bonjour"
    req.route = "api"
    req.artifactDir = art
    let accepted = projectAsk(req)
    doAssert accepted.ok and accepted.doc.currentPlanVersion == 1, accepted.message
    req.refinement = "Add verification"
    let denied = projectRevise(req)
    doAssert not denied.ok and denied.provider.code == "structured_output_invalid"
    doAssert not denied.recoveryAttempted and denied.providerCallsThisCommand == 1
    doAssert srv.requestCount() == 2
    let proof = denied.report{"plan_result_admission"}
    doAssert proof{"profile_id"}.getStr == "reviser", $denied.report
    doAssert proof{"profile_version"}.getStr == "1.1.0"
    doAssert proof{"stage"}.getStr == "parse_rejected"
    doAssert proof{"wire_format"}.getStr == "revision_unparsed"
    doAssert not proof{"published"}.getBool and proof{"published_plan_version"}.getInt == 0
    doAssert proof{"attempt_id"}.getStr.len > 0
    doAssert proof{"attempt_id"}.getStr == denied.provider.directProfileReceipt{"attempt_id"}.getStr
    doAssert proof{"response_sha256"}.getStr == planCanonical.sha256Hex(malformed)
    doAssert proof{"normalized_plan_sha256"}.getStr.len == 0
    doAssert denied.provider.usageReported
    doAssert denied.provider.promptTokens == 120 and denied.provider.completionTokens == 48
    doAssert not denied.provider.costKnown and denied.provider.costMicroUsd == "unknown"
    doAssert not fileExists(art / "plan_v2.json")
    let store = openProjectStore(storePath)
    let saved = loadProject(store, req.projectId)
    doAssert saved.ok and saved.doc.currentPlanVersion == 1
    doAssert planCanonical.canonicalJson(planToJson(currentPlan(saved.doc))) ==
      planCanonical.canonicalJson(planToJson(currentPlan(accepted.doc)))
    closeProjectStore(store)
    let status = projectStatus(req)
    let usage = status.report{"usage_by_role", "reviser"}
    doAssert usage{"calls"}.getInt == 1 and usage{"prompt_tokens"}.getInt == 120
    doAssert usage{"completion_tokens"}.getInt == 48
    doAssert usage{"cost_microusd"}.getStr == "unknown"
    # A transport failure is not evidence that a plan was parsed and rejected.
    srv.setFailure()
    for operation in ["ask", "revise"]:
      req.projectId = if operation == "ask": "transport-refusal" else: "early-rejection"
      let before = srv.requestCount()
      let failed = if operation == "ask": projectAsk(req) else: projectRevise(req)
      doAssert not failed.ok and failed.provider.code != "structured_output_invalid"
      doAssert not failed.recoveryAttempted and failed.providerCallsThisCommand == 1
      doAssert srv.requestCount() == before + 1
      doAssert not failed.report.hasKey("plan_result_admission"), $failed.report
    echo "NF_PLAN_EARLY_REJECTION_OK revise_receipt=1 persisted_usage=1 transport_refusals=2 calls=4"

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
  # Full-plan dialects must apply the same proof-reference rules as deltas.
  let hybrid = valid.copy()
  hybrid["schema"] = %"nimfactory.revision-proposal/0.2"
  hybrid["revision_id"] = %"qualification-hybrid"
  hybrid["progress_claim"] = %"Add a separate hybrid check"
  hybrid["invalidates"] = %*["create_hello"]
  hybrid["steps"].add(validDelta["plan_delta"]["added"][0].copy())
  hybrid["steps"].add(%*{"id": "hybrid_extra", "title": "Hybrid check",
    "depends_on": ["verify_extra"], "postconditions": ["file_exists:hello.py"]})
  let invalidHybrid = hybrid.copy()
  invalidHybrid["invalidates"] = %*["unknown-proof"]
  let legacy = hybrid.copy()
  legacy.delete("schema")
  legacy.delete("revision_id")
  legacy["steps"].add(%*{"id": "legacy_extra", "title": "Legacy check",
    "depends_on": ["hybrid_extra"], "postconditions": ["file_exists:hello.py"]})
  let invalidLegacy = legacy.copy()
  invalidLegacy["invalidates"] = %*["create_hello", "create_hello"]
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  for raw in ["""{"steps":[],"steps":[{}]}""", $emptyStep, $cyclic, validRaw, $invalidDelta, $validDelta,
      $invalidHybrid, $hybrid, $invalidLegacy, $legacy]:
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
    var variants = newJArray()
    for (wire, version, id) in [("hybrid_full_plan", 3, "hybrid_extra"),
                                ("legacy_full_plan", 4, "legacy_extra")]:
      req.refinement = "Add " & id
      let denied = projectRevise(req)
      doAssert not denied.ok and denied.doc.currentPlanVersion == version - 1
      doAssert "invalid proof invalidation" in denied.message, denied.message
      doAssert denied.report{"plan_result_admission", "stage"}.getStr == "parse_rejected"
      doAssert not denied.report{"plan_result_admission", "published"}.getBool
      doAssert not fileExists(art / ("plan_v" & $version & ".json"))
      let afterReject = openProjectStore(storePath)
      doAssert loadProject(afterReject, req.projectId).doc.currentPlanVersion == version - 1
      closeProjectStore(afterReject)
      let acceptedVariant = projectRevise(req)
      doAssert acceptedVariant.ok, acceptedVariant.message
      let receipt = acceptedVariant.report{"plan_result_admission"}
      doAssert receipt{"published"}.getBool and receipt{"wire_format"}.getStr == wire
      doAssert receipt{"published_plan_version"}.getInt == version
      let reloaded = openProjectStore(storePath)
      let persisted = loadProject(reloaded, req.projectId)
      doAssert persisted.ok and persisted.doc.currentPlanVersion == version
      doAssert receipt{"published_plan_sha256"}.getStr ==
        planCanonical.sha256Hex(planCanonical.canonicalJson(planToJson(currentPlan(persisted.doc))))
      var found = false
      for step in persisted.doc.steps:
        if step.id == id: found = true
      doAssert found
      closeProjectStore(reloaded)
      variants.add(%*{"wire_format": wire, "version": version,
        "rejected_unknown_or_duplicate_invalidation": true, "persisted_step": id,
        "published_plan_sha256": receipt{"published_plan_sha256"}.getStr})
    doAssert srv.requestCount() == 10
    echo "NF_PLAN_VARIANTS_WITNESS " & $(%*{"variants": variants,
      "observed_http_calls": srv.requestCount()})
  echo "plan_profile_results: ok"

block structuredCommandChecks:
  let command = %*{"schema": "nimfactory.command-case/0.1",
    "argv": ["python3", "hello.py", "Alice"], "exit_code": 0,
    "timeout_ms": 5000, "stdout_exact": "Bonjour, Alice!\n"}
  let legacy = "command_case:" & $command
  let original = %*{"final_criteria": [command],
    "objective_contract": {"checks": [command]},
    "steps": [{"postconditions": [command]}],
    "plan_delta": {"added": [{"postconditions": [command]}],
                   "modified": [{"postconditions": [command]}]}}
  let normalized = normalizePlanWire(original, @[legacy])
  doAssert original["final_criteria"][0].kind == JObject
  doAssert normalized["final_criteria"][0].getStr == legacy
  doAssert normalized["objective_contract"]["checks"][0].getStr == legacy
  doAssert normalized["steps"][0]["postconditions"][0].getStr == legacy
  doAssert normalized["plan_delta"]["added"][0]["postconditions"][0].getStr == legacy
  doAssert normalized["plan_delta"]["modified"][0]["postconditions"][0].getStr == legacy
  let malformed = original.copy()
  malformed["final_criteria"][0].delete("exit_code")
  var denied = false
  try: discard normalizePlanWire(malformed)
  except CatchableError: denied = true
  doAssert denied
  echo "NF_R6_STRUCTURED_CHECKS_WITNESS"

block extendedTimeoutAdmission:
  let keys = [LocalDirectTimeoutEnv, "NF_STEP_LEASE_TTL_MS", "NF_RUN_LEASE_TTL_MS"]
  var originals: seq[tuple[key: string, value: string, present: bool]]
  for key in keys: originals.add((key, getEnv(key), existsEnv(key)))
  defer:
    for old in originals:
      if old.present: putEnv(old.key, old.value)
      else: delEnv(old.key)
  var request = BrokerRequest(
    binding: ModelBinding(provider: "ollama", model: "qwen3:8b",
      baseUrl: "http://127.0.0.1:11435", maxTokens: 4096),
    attemptId: "r6-timeout", budgetScope: "qualification",
    systemPrompt: "plan", userPrompt: "test")
  delEnv(LocalDirectTimeoutEnv)
  doAssert prepareDirectRequestV1(request, "planner", "mandate").ok
  doAssert request.options.timeoutMs == 120000
  doAssert request.directComposition["profile_version"].getStr == "1.1.0"
  putEnv(LocalDirectTimeoutEnv, "240000")
  putEnv("NF_STEP_LEASE_TTL_MS", "120000")
  putEnv("NF_RUN_LEASE_TTL_MS", "120000")
  doAssert not prepareDirectRequestV1(request, "planner", "mandate").ok
  putEnv("NF_STEP_LEASE_TTL_MS", "1260000")
  putEnv("NF_RUN_LEASE_TTL_MS", "1260000")
  doAssert prepareDirectRequestV1(request, "planner", "mandate").ok
  doAssert request.options.timeoutMs == 240000
  doAssert request.directComposition["profile_version"].getStr == "1.2.0"
  request.binding.baseUrl = "http://example.org:11434"
  doAssert not prepareDirectRequestV1(request, "planner", "mandate").ok
  request.binding.baseUrl = "http://127.0.0.1:11435"
  putEnv(LocalDirectTimeoutEnv, "300001")
  doAssert not prepareDirectRequestV1(request, "planner", "mandate").ok
  request.binding.provider = "openai"
  doAssert prepareDirectRequestV1(request, "planner", "mandate").ok
  doAssert request.options.timeoutMs == 120000
  echo "NF_R6_EXTENDED_DIRECT_TIMEOUT_OK"

block compactWireCompiler:
  let brief = "Créer greet.py avec une salutation variable"
  let wire = %*{"schema": CompactPlanWireSchema, "summary":"Salutation",
    "check_catalog":{"file":"file_exists:greet.py",
      "alice":{"argv":["python3","greet.py","Alice"],"exit_code":0,
        "stdout_exact":"Bonjour, Alice!\n"}},
    "objective_contract":{"checks":["@check:file","@check:alice"],
      "expected_files":["greet.py"],"excluded_paths":["secrets"]},
    "steps":[{"id":"create","title":"Créer greet.py","depends_on":[],
      "target_files":["greet.py"],"assigned_role":"coder","execution_mode":"json_patch",
      "postconditions":["@check:file","@check:alice"]}]}
  let normalized = normalizePlanWire(wire, brief = brief)
  doAssert wire.hasKey("check_catalog") and not normalized.hasKey("check_catalog")
  let contract = objectiveContractFromJson(normalized["objective_contract"])
  doAssert contract.goal == brief and contract.toolchain == "python"
  doAssert contract.excludedPaths == @["secrets"]
  doAssert normalized["final_criteria"] == normalized["objective_contract"]["checks"]
  doAssert normalized["mandate_sketch"]["files_likely"] == %*["greet.py"]
  let parsed = parseCommandCase(contract.checks[1])
  doAssert parsed.ok and parsed.payload["timeout_ms"].getInt == HostCommandTimeoutMs
  doAssert parsed.payload["stdout_exact"].getStr == "Bonjour, Alice!\n"
  doAssert validatePlanNode(normalized).ok
  let view = compactPlanForPrompt(normalized)
  doAssert view["check_catalog"].len == 2
  doAssert view["steps"][0]["postconditions"] == view["final_criteria"]
  doAssert normalizePlanWire(view) == normalized
  proc refused(w: JsonNode): bool =
    try: discard normalizePlanWire(w, brief = brief)
    except CatchableError: return true
  var invalid = wire.copy()
  invalid["check_catalog"]["alice"].delete("exit_code")
  doAssert refused(invalid)
  invalid = wire.copy()
  invalid["check_catalog"]["alice"]["timeout_ms"] = %0
  doAssert refused(invalid)
  invalid = wire.copy()
  invalid["check_catalog"]["alice"]["schema"] = %"wrong"
  doAssert refused(invalid)
  invalid = wire.copy()
  invalid["steps"][0]["postconditions"] = %*["@check:missing"]
  doAssert refused(invalid)
  invalid = wire.copy()
  invalid["check_catalog"]["extra"] = %"file_exists:unmentioned.py"
  doAssert refused(invalid)
  invalid = wire.copy()
  invalid["check_catalog"]["alice"]["invented"] = %true
  doAssert refused(invalid)
  invalid = wire.copy()
  invalid["objective_contract"]["goal"] = %"Different goal"
  doAssert refused(invalid)
  echo "NF_R6_9_COMPACT_WIRE_OK"
