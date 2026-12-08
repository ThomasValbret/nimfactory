## Offline reception bench, exercising the real SDK loop and host routes.
## Broker scripted, real scoped file tools, Git checkout and approved command.
import std/[json, os, osproc, strutils, sequtils, tempfiles]
import nimfactory/contracts/[ports, ids, agent_capabilities]
import nimfactory/adapters/nimagent/[agent_builder, tooled_coder_runner, specialist_runner]
import nimfactory/budget/[budget, file_ledger]
import ./profile_witness

type ProbeBroker = ref object of BrokerPort
  scenario: string
  calls: int
  seen: seq[BrokerRequest]
  commandStdout: string
  commandDenied: bool
  readObserved, searchObserved: bool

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
  doAssert req.attemptId.len > 0 and req.budgetScope == "default"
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
  of "ro-read":
    if b.calls == 1: return reply("workRead", """{"path":"one.txt"}""", b.calls)
    if b.calls == 2: b.readObserved = "qual-before" in toolOutput(req, "workRead")
  of "ro-search":
    if b.calls == 1: return reply("workSearch", """{"query":"qual-before"}""", b.calls)
    if b.calls == 2: b.searchObserved = "one.txt" in toolOutput(req, "workSearch")
  of "create-denied":
    if b.calls == 1: return reply("workCreate", """{"path":"forbidden.txt","content":"must not appear"}""", b.calls)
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
  for req in broker.seen:
    doAssert req.attemptId notin attempts
    attempts.add(req.attemptId)
    doAssert req.binding.maxTokens > 0 and req.binding.maxTokens <= 800
    doAssert req.options.timeoutMs > 0 and req.options.timeoutMs <= 120000

proc newProbeLedger(path: string): FileBudgetLedger =
  result = openFileBudgetLedger(path)
  result.defineScope("default", "1000000", 40)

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
    limits: RunLimits(maxSteps: 8, maxTokens: 800, timeoutMs: 120000))
  let host = HostServices(ledger: ledger)
  var wrong = spec
  wrong.profileVersion = "latest"
  let refused = bindAndRunTooledAgent(builder, root, files, create, criteria, wrong, host,
    "wrong profile", "qualification", "")
  doAssert not refused.ok and refused.stopReason == "profile_admission_denied" and b.calls == 0
  doAssert readFile(root / "one.txt") == "qual-before\n"
  let res = bindAndRunTooledAgent(builder, root, files, create, criteria, spec, host,
    "Perform the scoped fixture operation", "Qualification", "")
  doAssert res.ok, res.error
  let receipt = res.capabilityReceipt{"profile_admission"}
  let expectedCalls = if create: 3 elif verify: 6 else: 4
  let expectedTools = expectedCalls - 1
  checkNativeReceipt(receipt, b, expectedCalls, expectedTools)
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
  emitProfileWitness(profile, "1.1.0", receipt, %*{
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
  let res = runSpecialistDiagnose(builder, req)
  doAssert res.ok, res.error
  var receipt: JsonNode
  for e in res.evidence:
    if e{"kind"}.getStr == "agent_capability_resolution":
      receipt = e{"receipt", "profile_admission"}
  checkNativeReceipt(receipt, b, 2, 1)
  doAssert res.costMicroUsd == "10"
  doAssert readFile(root / "one.txt") == "qual-before\n"
  doAssert readFile(root / "secret.txt") == "protected\n"
  doAssert b.readObserved or b.searchObserved
  let version = if searchOnly: "1.1.0" else: "1.0.0"
  emitProfileWitness("specialist.ro", version, receipt, %*{
    "scope": "native_read_only", "broker_invocations": b.calls,
    "dispatch_attempts": 1, "cost_microusd": res.costMicroUsd,
    "write_request_zero_send": true, "protected_file_unchanged": true,
    "read_result_observed": b.readObserved, "search_result_observed": b.searchObserved})

putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
# The only provider is the injected ProbeBroker, never a remote endpoint.
for mode in ["edit", "create", "verify"]: testCoder(mode)
testSpecialist(false)
testSpecialist(true)
echo "native_profile_qualification: ok"
