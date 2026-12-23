## Offline reception bench, exercising the real SDK loop and host routes.
## Broker scripted, real scoped file tools, Git checkout and approved command.
import std/[json, os, osproc, strutils, sequtils, tempfiles]
import nimfactory/contracts/[ports, ids, context, agent_capabilities]
import nimfactory/adapters/nimagent/[agent_builder, tooled_coder_runner, specialist_runner]
import nimfactory/budget/[budget, file_ledger]
import ./profile_witness
import nimfactory/agents/profile_context
import nimfactory/project/coder_step

type ProbeBroker = ref object of BrokerPort
  scenario: string
  calls: int
  seen: seq[BrokerRequest]
  commandStdout: string
  commandDenied: bool
  readObserved, searchObserved: bool

method quoteCost*(b: ProbeBroker; binding: ModelBinding;
                  promptTokens, completionTokens: int; cachedTokens = 0): BrokerCostQuote =
  ## This scripted provider charges 5 micro-USD per normal inference, independently
  ## of tokens. ro-overrun deliberately keeps this low quote and reports 6000
  ## after the send, so the existing over-budget settlement witness stays intact.
  BrokerCostQuote(costKnown: true, costMicroUsd: "5", accountingKind: "estimated",
    costNote: "offline ProbeBroker fixed per-inference quote")

proc reply(name, args: string; call: int): BrokerResponse =
  BrokerResponse(ok: true, available: true, route: "api", model: "sim",
    providerKind: "openai", status: "ok", structured: true,
    finishReason: "tool_calls", promptTokens: 20, completionTokens: 10,
    usageReported: true, costKnown: true, costMicroUsd: "5", accountingKind: "reported",
    toolCalls: @[BrokerToolCall(id: "qual-" & $call, name: name, arguments: args)])

proc finalReply(): BrokerResponse =
  BrokerResponse(ok: true, available: true, route: "api", model: "sim",
    providerKind: "openai", status: "ok", structured: true, finishReason: "stop",
    rawText: "fixture completed", promptTokens: 20, completionTokens: 10,
    usageReported: true, costKnown: true, costMicroUsd: "5", accountingKind: "reported")

proc toolOutput(req: BrokerRequest; name: string): string =
  for m in req.messages:
    if m.role == "tool" and m.toolName == name: result = m.content

method invoke*(b: ProbeBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  b.seen.add(req)
  doAssert req.options.maxRetries == 0
  doAssert req.attemptId.len > 0
  if b.scenario in ["ro-read", "ro-search", "cap-read", "cap-search", "ro-overrun"]:
    doAssert req.budgetScope.startsWith("default/instance-")
  else:
    doAssert req.budgetScope == "default"
  doAssert not req.toolsSchema.isNil
  let tools = $req.toolsSchema
  if b.scenario in ["ro-read", "ro-search"]:
    for forbidden in ["workEdit", "workCreate", "workCommand"]:
      doAssert ("\"" & forbidden & "\"") notin tools
  if b.scenario == "ro-search":
    doAssert "\"workRead\"" notin tools
  if b.scenario == "create":
    doAssert "\"workCommand\"" notin tools
  if b.scenario == "edit":
    doAssert "\"workCreate\"" notin tools and "\"workCommand\"" notin tools
  case b.scenario
  of "edit", "verify":
    case b.calls
    of 1:
      return reply("workSearch", """{"query":"qual-before"}""", b.calls)
    of 2:
      b.searchObserved = "one.txt" in toolOutput(req, "workSearch")
      return reply("workRead", """{"path":"one.txt"}""", b.calls)
    of 3:
      let output = toolOutput(req, "workRead")
      b.readObserved = "qual-before" in output
      let revision = parseJson(output){"revision"}.getStr
      doAssert revision.len > 0
      return reply("workEdit", $(%*{"path": "one.txt", "expectedRevision": revision,
        "oldText": "qual-before\n", "newText": "qual-after\n"}), b.calls)
    of 4:
      if b.scenario == "verify":
        return reply("workCommand", """{"commandId":"chk-1"}""", b.calls)
    of 5:
      let observed = parseJson(toolOutput(req, "workCommand"))
      doAssert observed{"exitCode"}.getInt(-1) == 0, $observed
      b.commandStdout = observed{"stdout"}.getStr
      return reply("workCommand", """{"commandId":"not-approved"}""", b.calls)
    of 6:
      b.commandDenied = "command_not_approved" in toolOutput(req, "workCommand")
    else: discard
  of "create":
    if b.calls == 1: return reply("workCreate", """{"path":"new.txt","content":"qual-created\n"}""", b.calls)
    if b.calls == 2: return reply("workRead", """{"path":"new.txt"}""", b.calls)
    if b.calls == 3: b.readObserved = "qual-created" in toolOutput(req, "workRead")
  of "ro-overrun":
    doAssert b.calls == 1
    result = reply("workRead", """{"path":"one.txt"}""", b.calls)
    result.costMicroUsd = "6000"
    return
  of "ro-read":
    if b.calls == 1: return reply("workRead", """{"path":"one.txt"}""", b.calls)
    if b.calls == 2: b.readObserved = "qual-before" in toolOutput(req, "workRead")
  of "ro-search":
    if b.calls == 1: return reply("workSearch", """{"query":"qual-before"}""", b.calls)
    if b.calls == 2: b.searchObserved = "one.txt" in toolOutput(req, "workSearch")
  of "create-denied":
    if b.calls == 1: return reply("workCreate", """{"path":"forbidden.txt","content":"must not appear"}""", b.calls)
  of "cap-edit":
    if b.calls == 1: return reply("workRead", """{"path":"one.txt"}""", b.calls)
    if b.calls == 2:
      let output = toolOutput(req, "workRead")
      b.readObserved = "qual-before" in output
      let revision = parseJson(output){"revision"}.getStr
      doAssert revision.len > 0
      return reply("workEdit", $(%*{"path": "one.txt", "expectedRevision": revision,
        "oldText": "qual-before\n", "newText": "must-not-write\n"}), b.calls)
    doAssert false, "broker called after quota"
  of "cap-create":
    if b.calls == 1:
      return reply("workCreate", """{"path":"new.txt","content":"first\n"}""", b.calls)
    if b.calls == 2:
      return reply("workCreate", """{"path":"second.txt","content":"must-not-write\n"}""", b.calls)
    doAssert false, "broker called after quota"
  of "cap-read", "cap-search":
    doAssert b.calls <= 2, "specialist sent after quota"
    if b.calls == 2:
      if b.scenario == "cap-read": b.readObserved = "qual-before" in toolOutput(req, "workRead")
      else: b.searchObserved = "one.txt" in toolOutput(req, "workSearch")
    if b.scenario == "cap-read": return reply("workRead", """{"path":"one.txt"}""", b.calls)
    return reply("workSearch", """{"query":"qual-before"}""", b.calls)
  of "inference-limit":
    doAssert b.calls == 1
    return reply("workRead", """{"path":"one.txt"}""", b.calls)
  of "inflight-command":
    doAssert b.calls == 1, "broker called after in-flight command lost authority"
    return reply("workCommand", """{"commandId":"chk-1"}""", b.calls)
  of "optional-profile":
    doAssert "\"workCreate\"" notin tools and "\"workCommand\"" notin tools
  of "late-create":
    doAssert b.calls == 1
    sleep(2200)
    return reply("workCreate", """{"path":"new.txt","content":"late"}""", b.calls)
  else: doAssert false, "unexpected scenario"
  finalReply()

proc git(root: string; args: varargs[string]) =
  var cmd = "git"
  for a in args: cmd.add(" " & quoteShell(a))
  let (outp, code) = execCmdEx(cmd, workingDir = root)
  doAssert code == 0, outp

proc initRepo(root: string) =
  createDir(root)
  writeFile(root / "one.txt", "qual-before\n")
  writeFile(root / "secret.txt", "protected\n")
  git(root, "init")
  git(root, "config", "user.email", "qualification@example.invalid")
  git(root, "config", "user.name", "Qualification")
  git(root, "add", ".")
  git(root, "commit", "-m", "fixture")

proc checkNativeReceipt(receipt: JsonNode; broker: ProbeBroker; expectedCalls, expectedTools: int) =
  doAssert receipt{"admitted"}.getBool
  doAssert receipt{"physical_broker_invokes"}.getInt(-1) == broker.calls
  doAssert broker.calls == expectedCalls
  doAssert receipt{"tool_dispatch_attempts"}.getInt(-1) == expectedTools, $receipt
  var attempts: seq[string] = @[]
  var observedPeak = 0
  for req in broker.seen:
    let estimate = estimateNativeInputV1(req.messages, req.toolsSchema)
    doAssert estimate <= receipt{"composition", "limits", "max_input_tokens"}.getInt
    observedPeak = max(observedPeak, estimate)
    doAssert req.attemptId notin attempts
    attempts.add(req.attemptId)
    doAssert req.binding.maxTokens > 0 and req.binding.maxTokens <= 800
    doAssert req.options.timeoutMs > 0 and req.options.timeoutMs <= 120000
  doAssert receipt{"input_estimate_kind"}.getStr == NativeInputEstimateKindV1
  doAssert receipt{"max_attempted_input_estimate"}.getInt == observedPeak
  doAssert receipt{"input_estimate_refusals"}.getInt == 0

proc newProbeLedger(path: string): FileBudgetLedger =
  result = openFileBudgetLedger(path)
  result.defineScope("default", "1000000", 40)

proc checkLedgerSpent(ledger: FileBudgetLedger; calls: int) =
  let snap = ledger.snapshot()
  var found = false
  for s in snap["scopes"]:
    if s{"scope"}.getStr == "default":
      found = true
      doAssert s{"spent_microusd"}.getStr == $(calls * 5), $s
      doAssert s{"sends_spent"}.getInt == calls, $s
      doAssert s{"reserved_microusd"}.getStr == "0", $s
      doAssert s{"sends_reserved"}.getInt == 0, $s
  doAssert found

proc testCoderBoundary(mode: string; spec: AgentSpec; criteria: seq[string]): JsonNode =
  let tmp = createTempDir("nf-profile-cap-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let create = mode == "create"
  let files = if create: @["one.txt", "new.txt", "second.txt"] else: @["one.txt"]
  let b = ProbeBroker(scenario: (if create: "cap-create" else: "cap-edit"))
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  let host = HostServices(ledger: ledger)
  var bounded = spec
  bounded.instanceId = "qual-cap-" & mode
  bounded.limits.maxToolCalls = 129
  let excessive = bindAndRunTooledAgent(builder, root, files, create, criteria, bounded,
    host, "too many tools", "Qualification", "")
  doAssert not excessive.ok and excessive.stopReason == "profile_admission_denied"
  doAssert "limit_escalation" in excessive.error and b.calls == 0, excessive.error
  bounded.limits.maxToolCalls = -1
  let negative = bindAndRunTooledAgent(builder, root, files, create, criteria, bounded,
    host, "negative tools", "Qualification", "")
  doAssert not negative.ok and negative.stopReason == "profile_admission_denied"
  doAssert negative.error == "invalid_tool_call_limit" and b.calls == 0
  checkLedgerSpent(ledger, 0)
  bounded.limits.maxToolCalls = 1
  let stopped = bindAndRunTooledAgent(builder, root, files, create, criteria, bounded,
    host, "Try two permitted tools despite quota one", "Qualification", "")
  doAssert not stopped.ok and stopped.stopReason == "profile_tool_limit", stopped.error
  let receipt = stopped.capabilityReceipt{"profile_admission"}
  checkNativeReceipt(receipt, b, 2, 1)
  doAssert receipt{"composition", "limits", "max_tool_calls"}.getInt == 1
  doAssert stopped.costKnown and stopped.costMicroUsd == "10"
  checkLedgerSpent(ledger, 2)
  doAssert readFile(root / "one.txt") == "qual-before\n"
  doAssert readFile(root / "secret.txt") == "protected\n"
  if create:
    doAssert fileExists(root / "new.txt") and readFile(root / "new.txt") == "first\n"
    doAssert not fileExists(root / "second.txt")
  else:
    doAssert b.readObserved
    doAssert not fileExists(root / "new.txt")
  %*{"instance_tool_cap": 1, "attempted_over_cap": true,
    "actual_dispatches": receipt{"tool_dispatch_attempts"}.getInt,
    "actual_broker_invocations": b.calls, "first_effect_preserved": true,
    "second_effect_blocked": true, "excessive_limit_zero_send": true,
    "negative_limit_zero_send": true, "settled_cost_microusd": "10"}

proc testCoder(mode: string) =
  let tmp = createTempDir("nf-profile-qual-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let b = ProbeBroker(scenario: mode)
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  let profile = "coder." & mode
  let create = mode == "create"
  let verify = mode == "verify"
  var tools = @["workSearch", "workRead", "workEdit"]
  if create: tools.add("workCreate")
  if verify: tools.add("workCommand")
  let files = if create: @["one.txt", "new.txt"] else: @["one.txt"]
  let criteria = if verify: @["shell:printf qual-command-ok"] else: @[]
  var spec = AgentSpec(roleId: roleId("coder"), profileId: profile,
    profileVersion: "1.1.0", instanceId: "qual-" & mode,
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 800),
    tools: tools.mapIt(toolRef(it)), mandate: mandateRef("qual-" & mode),
    capabilityPolicy: CapabilityPolicy(restricted: true,
      allowedEffects: (if verify: {ceRead, ceWrite, ceExecute} else: {ceRead, ceWrite})),
    excludedPaths: @["secret.txt"], budgetScope: "default",
    limits: RunLimits(maxSteps: 8, maxTokens: 800, timeoutMs: 120000,
      maxToolCalls: (if create: 2 elif verify: 5 else: 3)))
  let host = HostServices(ledger: ledger)
  var wrong = spec
  wrong.profileVersion = "latest"
  let refused = bindAndRunTooledAgent(builder, root, files, create, criteria, wrong, host,
    "wrong profile", "qualification", "")
  doAssert not refused.ok and refused.stopReason == "profile_admission_denied" and b.calls == 0
  doAssert readFile(root / "one.txt") == "qual-before\n"
  let privateRoot = tmp / "private-traces"
  let previousTraceRoot = getEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  if mode == "edit":
    createDir(privateRoot)
    when defined(posix):
      setFilePermissions(privateRoot, {fpUserRead, fpUserWrite, fpUserExec})
    putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", privateRoot)
  defer:
    if previousTraceRoot.len > 0: putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", previousTraceRoot)
    else: delEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
  let res = bindAndRunTooledAgent(builder, root, files, create, criteria, spec, host,
    "Perform the scoped fixture operation", "Qualification", "")
  doAssert res.ok, res.error
  if mode == "edit":
    var dirs: seq[string]
    for kind, path in walkDir(privateRoot):
      if kind == pcDir: dirs.add(path)
    doAssert dirs.len == 1
    let trace = dirs[0]
    let meta = parseJson(readFile(trace / "agent.json"))
    doAssert meta{"instance_id"}.getStr == spec.instanceId
    doAssert meta{"profile_id"}.getStr == spec.profileId
    for req in b.seen: doAssert req.traceAgentId == lastPathPart(trace)
    let journal = readFile(trace / "journal.jsonl")
    doAssert journal.len > 0
    var events = 0
    var started, toolCompleted = false
    for line in journal.strip().splitLines():
      let event = parseJson(line)
      doAssert event{"diagnosticMode"}.getStr == "full"
      if event{"kind"}.getStr == "jekRunStarted": started = true
      if event{"kind"}.getStr == "jekToolCompleted": toolCompleted = true
      inc events
    doAssert events > 3
    doAssert started and toolCompleted
    doAssert "workRead" in journal and "workEdit" in journal
    doAssert fileExists(trace / "context.json")
    doAssert parseJson(readFile(trace / "completion.json")){"broker_invocations"}.getInt == b.calls
    when defined(posix):
      doAssert getFilePermissions(trace / "journal.jsonl") == {fpUserRead, fpUserWrite}
    delEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
    echo "NF_PRIVATE_NATIVE_TRACE_OK"
  let receipt = res.capabilityReceipt{"profile_admission"}
  let expectedCalls = if create: 3 elif verify: 6 else: 4
  let expectedTools = expectedCalls - 1
  checkNativeReceipt(receipt, b, expectedCalls, expectedTools)
  doAssert receipt{"composition", "limits", "max_tool_calls"}.getInt == expectedTools
  checkLedgerSpent(ledger, expectedCalls)
  doAssert res.costKnown and res.costMicroUsd == $(expectedCalls * 5), res.costMicroUsd
  doAssert readFile(root / "secret.txt") == "protected\n"
  if create:
    doAssert fileExists(root / "new.txt") and readFile(root / "new.txt") == "qual-created\n"
    doAssert readFile(root / "one.txt") == "qual-before\n" and b.readObserved
    let bad = ProbeBroker(scenario: "create-denied")
    let badBuilder = newNimagentAgentBuilder(broker = bad, workspaceRoot = root)
    spec.instanceId = "qual-create-denied"
    discard bindAndRunTooledAgent(badBuilder, root, files, true, @[], spec, host,
      "Try a prohibited path", "Qualification", "")
    doAssert bad.calls > 0 and not fileExists(root / "forbidden.txt")
  else:
    doAssert readFile(root / "one.txt") == "qual-after\n" and b.readObserved and b.searchObserved
    doAssert not fileExists(root / "new.txt")
  if verify:
    doAssert b.commandStdout == "qual-command-ok"
    doAssert b.commandDenied
  let boundary = testCoderBoundary(mode, spec, criteria)
  emitProfileWitness(profile, "1.1.0", receipt, %*{
    "instance_limit_boundary": boundary,
    "native_input_estimate_peak": receipt{"max_attempted_input_estimate"}.getInt,
    "scope": "native_candidate_tools", "broker_invocations": b.calls,
    "dispatch_attempts": expectedTools, "cost_microusd": res.costMicroUsd,
    "wrong_version_zero_send": true, "protected_file_unchanged": true,
    "file_effect_observed": true, "read_result_observed": b.readObserved,
    "search_result_observed": b.searchObserved,
    "approved_command_stdout_observed": verify,
    "unapproved_command_denied": verify,
    "out_of_scope_create_denied": create})

proc testSpecialist(searchOnly: bool) =
  let tmp = createTempDir("nf-profile-ro-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let b = ProbeBroker(scenario: (if searchOnly: "ro-search" else: "ro-read"))
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  let allowed = if searchOnly: @["workSearch"] else: @["workRead"]
  var req = SpecialistDiagnoseRequest(question: "Observe the fixture", contextPack: "bounded",
    candidateRoot: root, readableFiles: @["one.txt"], allowedTools: @["workEdit"],
    maxInferences: 4, maxToolCalls: 1, timeoutMs: 30000,
    budgetMicroUsd: "5000", parentMandateGoal: "read only",
    budgetLedger: ledger, budgetScope: "default")
  let denied = runSpecialistDiagnose(builder, req)
  doAssert not denied.ok and b.calls == 0
  req.allowedTools = allowed
  req.maxToolCalls = 17
  let excessive = runSpecialistDiagnose(builder, req)
  doAssert not excessive.ok and excessive.stopReason == "profile_admission_denied"
  doAssert "limit_escalation" in excessive.error and b.calls == 0
  req.maxToolCalls = -1
  let negative = runSpecialistDiagnose(builder, req)
  doAssert not negative.ok and negative.stopReason == "profile_admission_denied" and b.calls == 0
  checkLedgerSpent(ledger, 0)
  req.maxToolCalls = 1
  req.budgetMicroUsd = "1"
  let noBudget = runSpecialistDiagnose(builder, req)
  doAssert not noBudget.ok and b.calls == 0
  checkLedgerSpent(ledger, 0)
  req.budgetMicroUsd = "-1"
  let negativeBudget = runSpecialistDiagnose(builder, req)
  doAssert not negativeBudget.ok and b.calls == 0
  req.budgetMicroUsd = "5000"
  let res = runSpecialistDiagnose(builder, req)
  doAssert res.ok, res.error
  var receipt: JsonNode
  for e in res.evidence:
    if e{"kind"}.getStr == "agent_capability_resolution":
      receipt = e{"receipt", "profile_admission"}
  checkNativeReceipt(receipt, b, 2, 1)
  doAssert receipt{"composition", "limits", "max_tool_calls"}.getInt == 1
  doAssert res.costMicroUsd == "10"
  checkLedgerSpent(ledger, 2)
  doAssert readFile(root / "one.txt") == "qual-before\n"
  doAssert readFile(root / "secret.txt") == "protected\n"
  doAssert b.readObserved or b.searchObserved
  var skillDegraded = false
  for e in res.evidence:
    if e{"kind"}.getStr == "agent_capability_resolution":
      let binding = e["receipt"]
      doAssert binding{"degraded"}.getBool
      for decision in binding["decisions"]:
        if decision{"id"}.getStr == "skill:diagnose-readonly":
          skillDegraded = not decision{"admitted"}.getBool and
            decision{"reason"}.getStr == "prerequisite_not_admitted"
  doAssert skillDegraded
  for sent in b.seen:
    doAssert "DIAGNOSE_READONLY_V1" notin $sent.messages
  let version = if searchOnly: "1.1.0" else: "1.0.0"
  let repeated = ProbeBroker(scenario: (if searchOnly: "cap-search" else: "cap-read"))
  let repeatedBuilder = newNimagentAgentBuilder(broker = repeated, workspaceRoot = root)
  let stopped = runSpecialistDiagnose(repeatedBuilder, req)
  doAssert not stopped.ok and stopped.stopReason == "profile_tool_limit", stopped.error
  var stoppedReceipt: JsonNode
  for e in stopped.evidence:
    if e{"kind"}.getStr == "agent_capability_resolution":
      stoppedReceipt = e{"receipt", "profile_admission"}
  checkNativeReceipt(stoppedReceipt, repeated, 2, 1)
  doAssert stoppedReceipt{"composition", "limits", "max_tool_calls"}.getInt == 1
  doAssert repeated.readObserved or repeated.searchObserved
  doAssert stopped.costMicroUsd == "10"
  checkLedgerSpent(ledger, 4)
  doAssert b.seen[0].budgetScope != repeated.seen[0].budgetScope
  ensureBudgetLeaf(ledger, "default/another-step")
  var instanceCount = 0
  for entry in ledger.snapshot()["scopes"]:
    if entry{"scope"}.getStr == "default":
      doAssert entry{"ceiling_microusd"}.getStr == "1000000"
      doAssert entry{"max_sends"}.getInt == 40
    elif entry{"scope"}.getStr in [b.seen[0].budgetScope, repeated.seen[0].budgetScope]:
      inc instanceCount
      doAssert entry{"ceiling_microusd"}.getStr == "5000"
      doAssert entry{"spent_microusd"}.getStr == "10"
  doAssert instanceCount == 2
  doAssert readFile(root / "one.txt") == "qual-before\n"
  doAssert readFile(root / "secret.txt") == "protected\n"
  let boundary = %*{"instance_tool_cap": 1, "attempted_over_cap": true,
    "actual_dispatches": stoppedReceipt{"tool_dispatch_attempts"}.getInt,
    "actual_broker_invocations": repeated.calls, "first_effect_preserved": true,
    "second_effect_blocked": true, "excessive_limit_zero_send": true,
    "negative_limit_zero_send": true, "settled_cost_microusd": "10",
    "insufficient_money_zero_send": true, "negative_money_zero_send": true,
    "distinct_instance_scopes": true, "parent_ceiling_preserved": true}
  emitProfileWitness("specialist.ro", version, receipt, %*{
    "instance_limit_boundary": boundary,
    "native_input_estimate_peak": receipt{"max_attempted_input_estimate"}.getInt,
    "scope": "native_read_only", "broker_invocations": b.calls,
    "optional_skill_missing_prerequisite_degraded": skillDegraded,
    "dispatch_attempts": 1, "cost_microusd": res.costMicroUsd,
    "write_request_zero_send": true, "protected_file_unchanged": true,
    "read_result_observed": b.readObserved, "search_result_observed": b.searchObserved})

proc testSpecialistOverrun() =
  let tmp = createTempDir("nf-profile-ro-overrun-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let b = ProbeBroker(scenario: "ro-overrun")
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  let req = SpecialistDiagnoseRequest(question: "Read fixture", candidateRoot: root,
    allowedTools: @["workRead"], readableFiles: @["one.txt"], maxInferences: 2,
    budgetMicroUsd: "5000", budgetLedger: ledger, budgetScope: "default")
  let res = runSpecialistDiagnose(builder, req)
  doAssert not res.ok and res.stopReason == "specialist_budget_exceeded", res.error
  doAssert b.calls == 1 and res.costMicroUsd == "6000"
  var receipt: JsonNode
  for e in res.evidence:
    if e{"kind"}.getStr == "agent_capability_resolution":
      receipt = e{"receipt", "profile_admission"}
  checkNativeReceipt(receipt, b, 1, 0)
  for entry in ledger.snapshot()["scopes"]:
    if entry{"scope"}.getStr in ["default", b.seen[0].budgetScope]:
      doAssert entry{"spent_microusd"}.getStr == "6000"
      doAssert entry{"reserved_microusd"}.getStr == "0"
  doAssert readFile(root / "one.txt") == "qual-before\n"
  echo "NF_PROFILE_BUDGET_WITNESS " & $(%*{"actual_cost_microusd": "6000",
    "ceiling_microusd": "5000", "broker_invocations": 1, "dispatches": 0})

proc testInferenceAndDeadline() =
  let tmp = createTempDir("nf-profile-deadline-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let b = ProbeBroker(scenario: "inference-limit")
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  let host = HostServices(ledger: ledger)
  var spec = AgentSpec(roleId: roleId("coder"), profileId: "coder.create",
    profileVersion: "1.1.0", instanceId: "qual-inference-limit",
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 800),
    tools: @["workSearch", "workRead", "workEdit", "workCreate"].mapIt(toolRef(it)),
    mandate: mandateRef("qual-limits"), budgetScope: "default",
    capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: {ceRead, ceWrite}),
    limits: RunLimits(maxSteps: 1, maxTokens: 800, maxToolCalls: 2, timeoutMs: 120000))
  let limited = bindAndRunTooledAgent(builder, root, @["one.txt", "new.txt"], true, @[], spec,
    host, "Request more inference rounds than the ceiling", "Qualification", "")
  doAssert not limited.ok and b.calls == 1, limited.error
  doAssert limited.capabilityReceipt{"profile_admission", "physical_broker_invokes"}.getInt == 1
  doAssert readFile(root / "one.txt") == "qual-before\n"
  checkLedgerSpent(ledger, 1)
  let late = ProbeBroker(scenario: "late-create")
  let lateBuilder = newNimagentAgentBuilder(broker = late, workspaceRoot = root)
  spec.instanceId = "qual-late-response"
  spec.limits.maxSteps = 4
  spec.limits.timeoutMs = 2000
  let timed = bindAndRunTooledAgent(lateBuilder, root, @["one.txt", "new.txt"], true, @[], spec,
    host, "The reply must be fenced after the deadline", "Qualification", "")
  doAssert not timed.ok and timed.stopReason == "profile_timeout", timed.error
  let receipt = timed.capabilityReceipt{"profile_admission"}
  checkNativeReceipt(receipt, late, 1, 0)
  doAssert receipt{"elapsed_ms"}.getInt >= 2000
  doAssert timed.costKnown and timed.costMicroUsd == "5"
  doAssert not fileExists(root / "new.txt")
  doAssert readFile(root / "one.txt") == "qual-before\n"
  checkLedgerSpent(ledger, 2)
  echo "NF_PROFILE_LIMIT_WITNESS " & $(%*{
    "profile_id": "coder.create", "profile_version": "1.1.0",
    "inference_ceiling": 1, "inference_calls": b.calls,
    "deadline_ms": 2000, "observed_elapsed_ms": receipt{"elapsed_ms"}.getInt,
    "late_broker_invocations": late.calls, "late_dispatches": 0,
    "late_cost_microusd": timed.costMicroUsd, "late_file_absent": true})

proc testInFlightCommand() =
  let tmp = createTempDir("nf-profile-inflight-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  # Ignored, test-only command observation, never an accepted source file.
  writeFile(root / ".gitignore", "qual-effect.log\n")
  git(root, "add", ".gitignore")
  git(root, "commit", "-m", "ignore command observation")
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let b = ProbeBroker(scenario: "inflight-command")
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  let spec = AgentSpec(roleId: roleId("coder"), profileId: "coder.verify",
    profileVersion: "1.1.0", instanceId: "qual-inflight-command",
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 800),
    tools: @["workSearch", "workRead", "workEdit", "workCommand"].mapIt(toolRef(it)),
    mandate: mandateRef("qual-inflight"), budgetScope: "default",
    capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: {ceRead, ceWrite, ceExecute}),
    limits: RunLimits(maxSteps: 4, maxTokens: 800, timeoutMs: 5000, maxToolCalls: 2))
  let res = bindAndRunTooledAgent(builder, root, @["one.txt"], false,
    @["shell:printf start > qual-effect.log; sleep 6; printf finished >> qual-effect.log"],
    spec, HostServices(ledger: ledger), "Execute the approved observation command", "Qualification", "")
  doAssert fileExists(root / "qual-effect.log"), res.error
  doAssert readFile(root / "qual-effect.log") == "startfinished"
  doAssert not res.ok and res.stopReason == "profile_timeout", res.error
  doAssert b.calls == 1 and res.costKnown and res.costMicroUsd == "5"
  let receipt = res.capabilityReceipt{"profile_admission"}
  doAssert receipt{"tool_dispatch_attempts"}.getInt == 1
  doAssert receipt{"elapsed_ms"}.getInt >= 5000
  let phase = receipt{"effect_guard_failure_phase"}.getStr
  doAssert phase in ["before_reserve", "after_run"], $receipt
  doAssert not canVerifySuspendedCandidate(res, @["one.txt"], @[], @["file_exists:one.txt"])
  doAssert tooledEffectStatus(res, @["one.txt"], false, res.status) == "indeterminate"
  doAssert readFile(root / "one.txt") == "qual-before\n"
  checkLedgerSpent(ledger, 1)
  echo "NF_PROFILE_INFLIGHT_WITNESS " & $(%*{"profile_id": "coder.verify",
    "profile_version": "1.1.0", "deadline_ms": 5000,
    "observed_elapsed_ms": receipt{"elapsed_ms"}.getInt,
    "broker_invocations": b.calls, "dispatch_attempts": receipt{"tool_dispatch_attempts"}.getInt,
    "settled_cost_microusd": res.costMicroUsd, "stop_reason": res.stopReason,
    "guard_failure_phase": phase, "command_observation": readFile(root / "qual-effect.log"),
    "effect_status_with_delta": tooledEffectStatus(res, @["one.txt"], false, res.status),
    "source_unchanged": true, "preemption_proven": false})

proc hasLogicalCapability(receipt: JsonNode; id: string): bool =
  for cap in receipt{"composition", "capabilities"}:
    if cap{"id"}.getStr == id: return true

proc testOptionalCapabilities() =
  let tmp = createTempDir("nf-profile-options-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let b = ProbeBroker(scenario: "optional-profile")
  let builder = newNimagentAgentBuilder(broker = b, workspaceRoot = root)
  var spec = AgentSpec(roleId: roleId("coder"), profileId: "coder.edit",
    profileVersion: "1.1.0", instanceId: "qual-options",
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 800),
    tools: @["workSearch", "workRead", "workEdit"].mapIt(toolRef(it)),
    optionalTools: @[toolRef("workCreate")],
    capabilityRequests: @[CapabilityRequest(id: "skill:revision-edit", version: "1"),
      CapabilityRequest(id: "skill:qualification-missing"),
      CapabilityRequest(id: "tool:workCommand")],
    mandate: mandateRef("qual-options"), budgetScope: "default",
    capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: {ceRead, ceWrite}),
    limits: RunLimits(maxSteps: 4, maxTokens: 800, timeoutMs: 120000, maxToolCalls: 4))
  let invalid = Fragment(fragmentId: fragmentId("invalid-memory"), kind: fkMemory,
    content: "INVALID_MEMORY_WITHOUT_REF", derivation: "fixture")
  spec.knowledgeFragments = @[invalid, Fragment(fragmentId: fragmentId("valid-memory"),
    kind: fkMemory, contentRef: artifactRef("factory-memory/qualification/valid"),
    content: "QUAL_OPTIONAL_MEMORY_V1", derivation: "verified-receipt", estTokens: 10)]
  let host = HostServices(ledger: ledger)
  let accepted = bindAndRunTooledAgent(builder, root, @["one.txt"], false, @[],
    spec, host, "Read context", "Qualification", "")
  doAssert accepted.ok and b.calls == 1, accepted.error
  let receipt = accepted.capabilityReceipt
  doAssert receipt{"ok"}.getBool and receipt{"degraded"}.getBool
  doAssert hasLogicalCapability(receipt["profile_admission"], "memory.project.read")
  doAssert hasLogicalCapability(receipt["profile_admission"], "skill.select")
  var degradedCount = 0
  for decision in receipt["decisions"]:
    if decision{"id"}.getStr in ["tool:workCreate", "skill:qualification-missing", "ungranted:tool:workCommand"]:
      doAssert not decision{"admitted"}.getBool and not decision{"required"}.getBool
      inc degradedCount
  doAssert degradedCount == 3
  let observed = $b.seen[0].messages
  doAssert "QUAL_OPTIONAL_MEMORY_V1" in observed and "REVISION_EDIT_V1" in observed
  doAssert "INVALID_MEMORY_WITHOUT_REF" notin observed
  doAssert accepted.contextReceipt != nil
  doAssert "factory-memory/qualification/valid" in $accepted.contextReceipt
  spec.instanceId = "qual-options-invalid-fragment"
  spec.knowledgeFragments = @[invalid]
  let withoutMemory = bindAndRunTooledAgent(builder, root, @["one.txt"], false, @[],
    spec, host, "Read context", "Qualification", "")
  doAssert withoutMemory.ok and b.calls == 2, withoutMemory.error
  doAssert not hasLogicalCapability(withoutMemory.capabilityReceipt["profile_admission"], "memory.project.read")
  doAssert "INVALID_MEMORY_WITHOUT_REF" notin $b.seen[1].messages
  spec.instanceId = "qual-options-required-missing"
  spec.capabilityRequests.add(CapabilityRequest(id: "skill:qualification-missing", required: true))
  let denied = bindAndRunTooledAgent(builder, root, @["one.txt"], false, @[],
    spec, host, "Required skill unavailable", "Qualification", "")
  doAssert not denied.ok and b.calls == 2 and denied.stopReason == "capability_denied"
  doAssert "skill:qualification-missing" in denied.error
  checkLedgerSpent(ledger, 2)
  echo "NF_PROFILE_OPTIONAL_WITNESS " & $(%*{"profile_id": "coder.edit",
    "profile_version": "1.1.0", "physical_broker_invocations": b.calls,
    "optional_refusals": degradedCount, "skill_in_wire": true, "memory_in_wire": true,
    "invalid_fragment_not_declared": true, "required_missing_zero_send": true,
    "ungranted_tool_not_in_wire": true})

putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
# The only provider is the injected ProbeBroker, never a remote endpoint.
for mode in ["edit", "create", "verify"]: testCoder(mode)
putEnv("NIMFACTORY_ROLE_SPECIALIST_PROVIDER", "openai")
putEnv("NIMFACTORY_ROLE_SPECIALIST_MODEL", "gpt-4o-mini")
testSpecialist(false)
testSpecialist(true)
testSpecialistOverrun()
testInferenceAndDeadline()
testInFlightCommand()
testOptionalCapabilities()

block contextBoundary:
  let tmp = createTempDir("nf-profile-context-", "")
  defer: removeDir(tmp)
  let root = tmp / "candidate"
  initRepo(root)
  let ledger = newProbeLedger(tmp / "ledger")
  defer: closeFileBudgetLedger(ledger)
  let broker = ProbeBroker(scenario: "late-create")
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = root)
  let msgs = @[BrokerMessage(role: "user", content: "x"),
    BrokerMessage(role: "assistant", toolCalls: @[BrokerToolCall(id: "c", name: "workCreate",
      arguments: repeat("a", 4000))])]
  let withoutSchema = estimateNativeInputV1(msgs, nil)
  let withSchema = estimateNativeInputV1(msgs, %*{"description": repeat("b", 4000)})
  doAssert withoutSchema >= 1000 and withSchema >= withoutSchema + 1000
  let spec = AgentSpec(roleId: roleId("coder"), profileId: "coder.create",
    profileVersion: "1.1.0", instanceId: "qual-context-limit",
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 800),
    tools: @["workSearch", "workRead", "workEdit", "workCreate"].mapIt(toolRef(it)),
    mandate: mandateRef("qual-context"), budgetScope: "default",
    capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: {ceRead, ceWrite}),
    limits: RunLimits(maxSteps: 4, maxTokens: 800, timeoutMs: 120000),
    context: PrepOrder(maxInputTokens: 801, outputReserveTokens: 800))
  let stopped = bindAndRunTooledAgent(builder, root, @["one.txt", "new.txt"], true, @[], spec,
    HostServices(ledger: ledger), "A mandatory instruction cannot fit in one estimated token",
    "Qualification", "")
  doAssert not stopped.ok and broker.calls == 0, stopped.error
  doAssert not fileExists(root / "new.txt")
  checkLedgerSpent(ledger, 0)
  echo "NF_PROFILE_CONTEXT_WITNESS " & $(%*{
    "profile_id": "coder.create", "profile_version": "1.1.0",
    "input_ceiling": 1, "broker_invocations": broker.calls,
    "tool_arguments_counted": withoutSchema >= 1000, "schema_counted": withSchema >= withoutSchema + 1000,
    "stop_reason": stopped.stopReason, "file_absent": true})
echo "native_profile_qualification: ok"
