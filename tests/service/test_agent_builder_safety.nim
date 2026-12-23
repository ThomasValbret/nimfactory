## AgentBuilderPort safety & BudgetLedger lifecycle tests:
## 1. Zero direct registry.callTool / .callTool( anywhere in src/nimfactory/
## 2. HostServices.confirm fail-closed when nil, deny blocks tool, allow permits tool
## 3. Idempotent confirmation by (commandId, toolName)
## 4. BudgetLedger reserve -> settle, reserve -> releaseBeforeSend, reserve -> markUnknown, ceiling block

import std/[json, os, strutils]
import nimagent
import nimfactory/contracts/[ids, context, ports, agent_capabilities]
import nimfactory/budget/file_ledger
import nimfactory/adapters/nimagent

type
  ScriptedBroker = ref object of BrokerPort
    replies: seq[BrokerResponse]
    calls*: int
    prompts*: seq[string]
    requests*: seq[BrokerRequest]

method invoke*(b: ScriptedBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  b.prompts.add(req.userPrompt)
  b.requests.add(req)
  let idx = min(b.calls - 1, b.replies.high)
  b.replies[idx]

proc makeSpec(scope: string; model = "gpt-4o-mini"): AgentSpec =
  AgentSpec(
    roleId: roleId("implementer"),
    binding: ModelBinding(
      provider: "openai",
      model: model,
      baseUrl: "http://127.0.0.1:0",
      temperature: 0.0,
      maxTokens: 256
    ),
    tools: @[toolRef("write_note")],
    mandate: mandateRef("m-safety-1"),
    budgetScope: scope,
    limits: RunLimits(maxSteps: 4, maxTokens: 256, timeoutMs: 5000),
    context: PrepOrder(
      schema: PrepOrderSchema,
      stage: "step",
      purpose: "test",
      maxInputTokens: 2048,
      outputReserveTokens: 256
    )
  )

proc buildWriteNoteTool(execCounter: ptr int): Tool =
  Tool(
    name: "write_note",
    description: "Write a protected note (requires confirmation)",
    schema: %*{
      "type": "object",
      "properties": {
        "command_id": {"type": "string"},
        "note": {"type": "string"}
      },
      "required": ["command_id", "note"]
    },
    securityLevel: secAlways,
    permissions: defaultWritePermissions(),
    action: proc(args: JsonNode): Future[string] {.async.} =
      inc execCounter[]
      return "wrote:" & args{"note"}.getStr("")
  )

proc tmpLedgerPath(tag: string): string =
  getTempDir() / ("nf_agent_safety_" & tag & "_" & $getCurrentProcessId())

# 1. Static architecture guard: never bypass NimAgent's execution loop via direct .callTool(
block staticZeroDirectCallTool:
  let root = currentSourcePath().parentDir.parentDir.parentDir / "src" / "nimfactory"
  var violations: seq[string] = @[]
  for path in walkDirRec(root):
    if not path.endsWith(".nim"):
      continue
    let raw = readFile(path)
    if ".callTool(" in raw or "registry.callTool" in raw:
      violations.add(path)
  doAssert violations.len == 0,
    "Direct ToolRegistry.callTool calls found in src/nimfactory/: " & violations.join(", ")
  echo "static_zero_direct_callTool: ok"

# 2. HostServices.confirm fail-closed when nil
block confirmNilFailClosed:
  var execCount = 0
  let broker = ScriptedBroker(replies: @[
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: """{"content":"","tool_calls":[{"id":"c1","name":"write_note","arguments":{"command_id":"cmd-nil-1","note":"alpha"}}]}""",
      status: "ok", promptTokens: 40, completionTokens: 15, usageReported: true,
      costKnown: true, costMicroUsd: "15", accountingKind: "reported"
    ),
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: "finished_without_tool", status: "ok",
      promptTokens: 50, completionTokens: 10, usageReported: true,
      costKnown: true, costMicroUsd: "14", accountingKind: "reported"
    )
  ])
  let builder = newNimagentAgentBuilder(broker = broker)
  builder.registerTool(buildWriteNoteTool(addr execCount))
  let host = HostServices(confirm: nil)
  let handle = builder.buildAgent(makeSpec("default"), host)
  let res = handle.run(seedFromPrompt("Run protected tool"))
  doAssert res.ok
  doAssert execCount == 0, "Tool must NOT execute when HostServices.confirm is nil; count=" & $execCount
  doAssert broker.calls == 2
  let directDec = builder.evaluateToolConfirmation(
    host, "m1", "s1", "cmd-nil-direct", "write_note", %*{"note": "x"})
  doAssert not directDec.approved
  doAssert directDec.reason == "confirm_handler_missing"
  echo "confirm_nil_fail_closed: ok"

# 3. HostServices.confirm deny blocks tool; allow permits tool; idempotent by (commandId, toolName)
block confirmDenyAllowAndIdempotent:
  var denyExec = 0
  var denyPrompts = 0
  let denyBroker = ScriptedBroker(replies: @[
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: """{"content":"","tool_calls":[{"id":"c1","name":"write_note","arguments":{"command_id":"cmd-deny-1","note":"beta"}}]}""",
      status: "ok", promptTokens: 30, completionTokens: 10, usageReported: true,
      costKnown: true, costMicroUsd: "11", accountingKind: "reported"
    ),
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: "tool_was_denied", status: "ok",
      promptTokens: 35, completionTokens: 8, usageReported: true,
      costKnown: true, costMicroUsd: "10", accountingKind: "reported"
    )
  ])
  let denyBuilder = newNimagentAgentBuilder(broker = denyBroker)
  denyBuilder.registerTool(buildWriteNoteTool(addr denyExec))
  let denyHost = HostServices(
    confirm: proc(req: ConfirmRequest): ConfirmDecision =
      inc denyPrompts
      ConfirmDecision(approved: false, commandId: req.commandId, reason: "human_denied")
  )
  let denyHandle = denyBuilder.buildAgent(makeSpec("default"), denyHost)
  let denyRes = denyHandle.run(seedFromPrompt("Attempt denied write"))
  doAssert denyRes.ok
  doAssert denyPrompts == 1
  doAssert denyExec == 0, "Denied tool executed unexpectedly"

  var allowExec = 0
  var allowPrompts = 0
  let allowBroker = ScriptedBroker(replies: @[
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: """{"content":"","tool_calls":[{"id":"c1","name":"write_note","arguments":{"command_id":"cmd-allow-1","note":"gamma"}}]}""",
      status: "ok", promptTokens: 40, completionTokens: 12, usageReported: true,
      costKnown: true, costMicroUsd: "13", accountingKind: "reported"
    ),
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: "tool_executed_ok", status: "ok",
      promptTokens: 45, completionTokens: 10, usageReported: true,
      costKnown: true, costMicroUsd: "13", accountingKind: "reported"
    )
  ])
  let allowBuilder = newNimagentAgentBuilder(broker = allowBroker)
  allowBuilder.registerTool(buildWriteNoteTool(addr allowExec))
  let allowHost = HostServices(
    confirm: proc(req: ConfirmRequest): ConfirmDecision =
      inc allowPrompts
      ConfirmDecision(approved: true, commandId: req.commandId, reason: "approved_by_pilot")
  )
  let allowHandle = allowBuilder.buildAgent(makeSpec("default"), allowHost)
  let allowRes = allowHandle.run(seedFromPrompt("Run approved write"))
  doAssert allowRes.ok
  doAssert allowExec == 1
  doAssert allowPrompts == 1

  # Repeat same (commandId, toolName) -> cached idempotently without re-prompting
  let rep = allowBuilder.evaluateToolConfirmation(
    allowHost, "m1", "s1", "cmd-allow-1", "write_note", %*{"command_id": "cmd-allow-1", "note": "gamma"})
  doAssert rep.approved
  doAssert allowPrompts == 1, "Idempotent confirmation key re-prompted unexpectedly"

  # Different commandId -> prompts again
  let fresh = allowBuilder.evaluateToolConfirmation(
    allowHost, "m1", "s1", "cmd-allow-2", "write_note", %*{"command_id": "cmd-allow-2", "note": "delta"})
  doAssert fresh.approved
  doAssert allowPrompts == 2
  echo "confirm_deny_allow_idempotent: ok"

# 4. BudgetLedger reserve -> settle, reserve -> releaseBeforeSend, reserve -> markUnknown, ceiling block
block budgetLedgerLifecycle:
  # 4a. reserve -> settle
  let lpSettle = tmpLedgerPath("settle")
  defer:
    if dirExists(lpSettle): removeDir(lpSettle)
    if dirExists(lpSettle & ".ledger"): removeDir(lpSettle & ".ledger")
  let l1 = openFileBudgetLedger(lpSettle)
  defer: closeFileBudgetLedger(l1)
  l1.defineScope("default", "100000", 5)

  let bOk = ScriptedBroker(replies: @[
    BrokerResponse(
      ok: true, available: true, route: "api", model: "gpt-4o-mini",
      rawText: "settled reply", status: "ok",
      promptTokens: 1000, completionTokens: 2000, usageReported: true,
      costKnown: true, costMicroUsd: "1500", accountingKind: "reported"
    )
  ])
  var specNoTools = makeSpec("default")
  specNoTools.tools = @[]
  let builder1 = newNimagentAgentBuilder(broker = bOk)
  let r1 = builder1.buildAgent(specNoTools, HostServices(ledger: l1)).run(seedFromPrompt("hello"))
  doAssert r1.ok, r1.error
  let snap1 = l1.snapshot()
  let sc1 = snap1["scopes"][0]
  doAssert sc1["spent_microusd"].getStr == "1500"
  doAssert sc1["reserved_microusd"].getStr == "0"
  doAssert sc1["sends_spent"].getInt == 1

  # 4b. provider_unavailable -> releaseBeforeSend
  let lpRel = tmpLedgerPath("release")
  defer:
    if dirExists(lpRel): removeDir(lpRel)
    if dirExists(lpRel & ".ledger"): removeDir(lpRel & ".ledger")
  let l2 = openFileBudgetLedger(lpRel)
  defer: closeFileBudgetLedger(l2)
  l2.defineScope("default", "100000", 5)
  let bUnavail = ScriptedBroker(replies: @[
    BrokerResponse(
      ok: false, available: false, route: "api", model: "gpt-4o-mini",
      status: "failed", code: "provider_unavailable", message: "no key"
    )
  ])
  let r2 = newNimagentAgentBuilder(broker = bUnavail).buildAgent(
    specNoTools, HostServices(ledger: l2)).run(seedFromPrompt("hello"))
  doAssert not r2.ok
  let sc2 = l2.snapshot()["scopes"][0]
  doAssert sc2["spent_microusd"].getStr == "0"
  doAssert sc2["reserved_microusd"].getStr == "0"
  doAssert sc2["sends_spent"].getInt == 0

  # 4b-trace. Private trace admission fails before any provider send. The
  # broker was consulted, but its explicit refusal must release the reservation.
  let lpTrace = tmpLedgerPath("trace-presend")
  defer:
    if dirExists(lpTrace): removeDir(lpTrace)
    if dirExists(lpTrace & ".ledger"): removeDir(lpTrace & ".ledger")
  let traceLedger = openFileBudgetLedger(lpTrace)
  defer: closeFileBudgetLedger(traceLedger)
  traceLedger.defineScope("default", "100000", 5)
  let traceDenied = ScriptedBroker(replies: @[
    BrokerResponse(ok: false, available: true, route: "api", model: "gpt-4o-mini",
      status: "refused", code: "trace_unavailable",
      message: "private trace destination unavailable before send",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  ])
  let traceResult = newNimagentAgentBuilder(broker = traceDenied).buildAgent(
    specNoTools, HostServices(ledger: traceLedger)).run(seedFromPrompt("hello"))
  doAssert not traceResult.ok
  doAssert traceDenied.calls == 1, "broker admission must be consulted exactly once"
  let traceScope = traceLedger.snapshot()["scopes"][0]
  doAssert traceScope["reserved_microusd"].getStr == "0", $traceScope
  doAssert traceScope["spent_microusd"].getStr == "0"
  doAssert traceScope["sends_reserved"].getInt == 0
  doAssert traceScope["sends_spent"].getInt == 0
  # brokerSends counts BrokerPort invokes; the ledger counts provider sends.
  doAssert traceResult.brokerSends == traceDenied.calls and traceResult.brokerSends == 1,
    "broker consultation must be visible while provider sends remain zero"
  echo "trace_rejection_releases_before_send: ok"

  # 4c. http_500 / unknown outcome -> markUnknown (not settled as zero)
  let lpUnk = tmpLedgerPath("unknown")
  defer:
    if dirExists(lpUnk): removeDir(lpUnk)
    if dirExists(lpUnk & ".ledger"): removeDir(lpUnk & ".ledger")
  let l3 = openFileBudgetLedger(lpUnk)
  defer: closeFileBudgetLedger(l3)
  l3.defineScope("default", "100000", 5)
  let bErr = ScriptedBroker(replies: @[
    BrokerResponse(
      ok: false, available: true, route: "api", model: "gpt-4o-mini",
      status: "failed", code: "http_500", message: "server error"
    )
  ])
  let r3 = newNimagentAgentBuilder(broker = bErr).buildAgent(
    specNoTools, HostServices(ledger: l3)).run(seedFromPrompt("hello"))
  doAssert not r3.ok
  let snap3 = l3.snapshot()
  let sc3 = snap3["scopes"][0]
  doAssert sc3["spent_microusd"].getStr == "0"
  doAssert sc3["reserved_microusd"].getStr != "0"
  let journalRaw = readFile(snap3["ledger_dir"].getStr / "journal.ndjson")
  doAssert "\"mark_unknown\"" in journalRaw

  # 4d. Ceiling exhaustion blocks BEFORE BrokerPort.invoke
  let lpCeil = tmpLedgerPath("ceiling")
  defer:
    if dirExists(lpCeil): removeDir(lpCeil)
    if dirExists(lpCeil & ".ledger"): removeDir(lpCeil & ".ledger")
  let l4 = openFileBudgetLedger(lpCeil)
  defer: closeFileBudgetLedger(l4)
  l4.defineScope("default", "10", 5)
  let bNever = ScriptedBroker(replies: @[
    BrokerResponse(ok: true, available: true, rawText: "should never be called")
  ])
  let r4 = newNimagentAgentBuilder(broker = bNever).buildAgent(
    specNoTools, HostServices(ledger: l4)).run(seedFromPrompt("blocked by budget"))
  doAssert not r4.ok
  doAssert bNever.calls == 0, "Exhausted budget failed to block send before BrokerPort.invoke"
  doAssert r4.brokerSends == 0, "budget refusal is not a broker invocation"
  echo "budget_ledger_lifecycle: ok"


block aggregateCostAndFinishReason:
  var effects = 0
  proc receipt(text, cost, finish: string; known = true): BrokerResponse =
    BrokerResponse(ok: true, available: true, rawText: text,
      costKnown: known, costMicroUsd: cost, accountingKind: (if known: "reported" else: "unknown"),
      finishReason: finish, promptTokens: 10, completionTokens: 3, usageReported: known)
  let call = """{"tool_calls":[{"id":"c","name":"write_note","arguments":{"command_id":"cost-1","note":"n"}}]}"""
  let host = HostServices(confirm: proc(req: ConfirmRequest): ConfirmDecision =
    ConfirmDecision(approved: true, commandId: req.commandId))
  let broker = ScriptedBroker(replies: @[receipt(call,"11","tool_calls"), receipt("done","17","stop")])
  let builder = newNimagentAgentBuilder(broker = broker)
  builder.registerTool(buildWriteNoteTool(addr effects))
  let r = builder.buildAgent(makeSpec("default"),host).run(seedFromPrompt("do it"))
  doAssert r.ok and effects == 1 and r.brokerSends == 2
  doAssert r.costKnown and r.costMicroUsd == "28"
  let unknown = ScriptedBroker(replies: @[receipt(call,"unknown","tool_calls",false), receipt("done","17","stop")])
  let ub = newNimagentAgentBuilder(broker = unknown)
  ub.registerTool(buildWriteNoteTool(addr effects))
  let ur = ub.buildAgent(makeSpec("default"),host).run(seedFromPrompt("do it"))
  doAssert ur.ok and not ur.costKnown and ur.costMicroUsd == "unknown"
  let truncated = ScriptedBroker(replies: @[receipt(call,"11","length")])
  let tb = newNimagentAgentBuilder(broker = truncated)
  tb.registerTool(buildWriteNoteTool(addr effects))
  let before = effects
  let tr = tb.buildAgent(makeSpec("default"),host).run(seedFromPrompt("do it"))
  doAssert not tr.ok and tr.stopReason == "output_truncated"
  doAssert effects == before, "truncated tool call must never execute"
  let missing = ScriptedBroker(replies: @[receipt("unexpected","1","stop")])
  let mr = newNimagentAgentBuilder(broker = missing).buildAgent(makeSpec("default"),host).run(seedFromPrompt("do it"))
  doAssert not mr.ok and mr.stopReason == "tool_binding_missing" and missing.calls == 0
  echo "aggregate_cost_and_finish_reason: ok"

block explicitSdkAssemblyRespectsMandate:
  var effects = 0
  let reply = BrokerResponse(ok: true, available: true, rawText: "done",
    finishReason: "stop", costKnown: true, costMicroUsd: "2",
    accountingKind: "reported", usageReported: true)
  let broker = ScriptedBroker(replies: @[reply])
  let builder = newNimagentAgentBuilder(broker = broker)
  builder.registerTool(buildWriteNoteTool(addr effects))
  var extra = buildWriteNoteTool(addr effects)
  extra.name = "unselected_tool"
  builder.registerTool(extra)
  let selected = builder.buildAgent(makeSpec("default"), HostServices()).run(
    seedFromPrompt("inspect the selected tool schema"))
  doAssert selected.ok, selected.error
  doAssert broker.calls == 1 and effects == 0
  doAssert broker.requests[0].toolsSchema != nil
  let schema = $broker.requests[0].toolsSchema
  doAssert "write_note" in schema and "unselected_tool" notin schema, schema
  var direct = makeSpec("default")
  direct.tools = @[]
  let plain = builder.buildAgent(direct, HostServices()).run(seedFromPrompt("direct"))
  doAssert plain.ok, plain.error
  doAssert broker.calls == 2 and effects == 0
  let directSchema = broker.requests[1].toolsSchema
  doAssert directSchema == nil or "write_note" notin $directSchema
  echo "explicit_sdk_assembly_respects_mandate: ok"

block dynamicCapabilitiesBeforeSend:
  var effects = 0
  let reply = BrokerResponse(ok: true, available: true, rawText: "done",
    finishReason: "stop", costKnown: true, costMicroUsd: "2",
    accountingKind: "reported", usageReported: true)
  let broker = ScriptedBroker(replies: @[reply])
  let builder = newNimagentAgentBuilder(broker = broker)
  builder.registerTool(buildWriteNoteTool(addr effects))
  var optional = makeSpec("default")
  optional.tools = @[]
  optional.optionalTools = @[toolRef("missing_optional")]
  optional.capabilityRequests = @[CapabilityRequest(id: "skill:missing", required: false)]
  let degraded = builder.buildAgent(optional, HostServices()).run(seedFromPrompt("text only"))
  doAssert degraded.ok, degraded.error
  doAssert degraded.capabilityReceipt{"degraded"}.getBool
  doAssert degraded.capabilityReceipt{"assembled"}.getBool
  doAssert degraded.capabilityReceipt{"selected_tools"}.len == 0
  doAssert degraded.capabilityReceipt{"fingerprint"}.getStr.len == 64
  doAssert broker.calls == 1 and effects == 0

  var forbidden = makeSpec("default")
  forbidden.capabilityPolicy = CapabilityPolicy(restricted: true, allowedEffects: {ceRead})
  let denied = builder.buildAgent(forbidden, HostServices()).run(seedFromPrompt("write"))
  doAssert not denied.ok and denied.stopReason == "capability_denied"
  doAssert not denied.capabilityReceipt{"assembled"}.getBool
  doAssert broker.calls == 1 and effects == 0

  var opaque = buildWriteNoteTool(addr effects)
  opaque.name = "opaque"
  opaque.permissionsInferred = true
  builder.registerTool(opaque)
  forbidden = makeSpec("default")
  forbidden.tools = @[toolRef("opaque")]
  let invalid = builder.buildAgent(forbidden, HostServices()).run(seedFromPrompt("opaque"))
  doAssert not invalid.ok and "explicit_permissions_required" in invalid.error
  doAssert broker.calls == 1 and effects == 0

  var smuggle = makeSpec("default")
  smuggle.tools = @[]
  smuggle.capabilityRequests = @[CapabilityRequest(id: "tool:write_note", required: true)]
  let refused = builder.buildAgent(smuggle, HostServices()).run(seedFromPrompt("smuggle"))
  doAssert not refused.ok and broker.calls == 1 and effects == 0

  var requiredSkill = optional
  requiredSkill.capabilityRequests = @[CapabilityRequest(id: "skill:missing", required: true)]
  let missingSkill = builder.buildAgent(requiredSkill, HostServices()).run(seedFromPrompt("required skill"))
  doAssert not missingSkill.ok and broker.calls == 1 and effects == 0
  echo "dynamic_capabilities_before_send: ok"

block hostGuardBeforeAndAfterSend:
  var effects = 0
  let reply = BrokerResponse(ok: true, available: true, rawText: "done",
    finishReason: "stop", costKnown: true, costMicroUsd: "7",
    accountingKind: "reported", usageReported: true)
  let deniedBroker = ScriptedBroker(replies: @[reply])
  let deniedBuilder = newNimagentAgentBuilder(broker = deniedBroker)
  var direct = makeSpec("default")
  direct.tools = @[]
  let denied = deniedBuilder.buildAgent(direct, HostServices(
    effectGuard: proc(phase: string): string = "lease_conflict")).run(seedFromPrompt("no send"))
  doAssert not denied.ok and denied.stopReason == "lease_conflict"
  doAssert deniedBroker.calls == 0 and denied.brokerSends == 0

  let call = """{"tool_calls":[{"id":"late","name":"write_note","arguments":{"command_id":"late","note":"n"}}]}"""
  var toolReply = reply
  toolReply.rawText = call
  toolReply.finishReason = "tool_calls"
  let lateBroker = ScriptedBroker(replies: @[toolReply, reply])
  let lateBuilder = newNimagentAgentBuilder(broker = lateBroker)
  lateBuilder.registerTool(buildWriteNoteTool(addr effects))
  let late = lateBuilder.buildAgent(makeSpec("default"), HostServices(
    confirm: proc(req: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(approved: true, commandId: req.commandId),
    effectGuard: proc(phase: string): string =
      if phase == "after_response": "lease_conflict" else: "")).run(seedFromPrompt("late effect"))
  doAssert not late.ok and late.stopReason == "lease_conflict"
  doAssert lateBroker.calls == 1 and effects == 0
  doAssert late.costKnown and late.costMicroUsd == "7"

  let toolBroker = ScriptedBroker(replies: @[toolReply, reply])
  let toolBuilder = newNimagentAgentBuilder(broker = toolBroker)
  toolBuilder.registerTool(buildWriteNoteTool(addr effects))
  let toolDenied = toolBuilder.buildAgent(makeSpec("default"), HostServices(
    confirm: proc(req: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(approved: true, commandId: req.commandId),
    effectGuard: proc(phase: string): string =
      if phase.startsWith("before_tool:"): "aborted" else: "")).run(seedFromPrompt("abort tool"))
  doAssert not toolDenied.ok and toolDenied.stopReason == "aborted"
  doAssert effects == 0 and toolBroker.calls == 1
  echo "host_guard_before_and_after_send: ok"

block actualSkillAndMemoryAdmission:
  let reply = BrokerResponse(ok: true, available: true, rawText: "done",
    finishReason: "stop", costKnown: true, costMicroUsd: "2",
    accountingKind: "reported", usageReported: true)
  let broker = ScriptedBroker(replies: @[reply])
  let builder = newNimagentAgentBuilder(broker = broker)
  var spec = makeSpec("default")
  spec.tools = @[]
  spec.context.maxInputTokens = 8192
  spec.knowledgeFragments = @[Fragment(fragmentId: fragmentId("fact-1"), kind: fkMemory,
    contentRef: artifactRef("factory-memory/test/fact-1"), content: "MEMORY_WITNESS_P2E",
    derivation: "verified-receipt", estTokens: 10)]
  let done = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("Use relevant memory"))
  doAssert done.ok, done.error
  doAssert broker.calls == 1
  doAssert "MEMORY_WITNESS_P2E" in $broker.requests[0].messages
  doAssert done.contextReceipt != nil
  doAssert "factory-memory/test/fact-1" in $done.contextReceipt
  spec.capabilityRequests = @[CapabilityRequest(id: "skill:revision-edit", required: true)]
  let denied = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("Missing prerequisite"))
  doAssert not denied.ok and broker.calls == 1
  doAssert "prerequisite_not_admitted" in denied.error
  echo "actual_skill_and_memory_admission: ok"
