## AgentBuilderPort adapter backed by vendor NimAgentLibrary + BrokerPort + BudgetLedger.
## All model inference routes through BrokerPort; all tool security & HITL gates route
## through NimAgent's ToolRegistry + ConfirmationCallback -> HostServices.confirm.
## Tool dispatch runs exclusively inside NimAgent's agent execution loop.

import std/[json, sequtils, strutils, tables, times]
import nimagent
import ../../contracts/[ids, errors, context, ports, pricing]
import ../../mission/provider
import ./broker_adapter

type
  AbortFlag = ref object
    flag: bool

  BrokerLlmProvider = ref object of LLMProvider
    broker: BrokerPort
    spec: AgentSpec
    host: HostServices
    ledger: BudgetLedger
    aborted: AbortFlag
    seqCounter: int
    lastPromptTokens: int
    lastCompletionTokens: int
    lastErrorCode: string
    lastErrorMsg: string

  NimagentAgentBuilder* = ref object of AgentBuilderPort
    broker*: BrokerPort
    workspaceRoot*: string
    confirmCache*: Table[string, ConfirmDecision]
    registeredTools*: Table[string, Tool]
    defaultMaxMicroUsdPerSend*: string

proc newNimagentAgentBuilder*(
    broker: BrokerPort = nil;
    workspaceRoot: string = "";
    defaultMaxMicroUsdPerSend: string = "50000"
): NimagentAgentBuilder =
  var effBroker = broker
  if effBroker.isNil:
    {.cast(gcsafe).}:
      effBroker = getDefaultBroker()
  if effBroker.isNil:
    effBroker = newNimAgentBrokerAdapter()
  NimagentAgentBuilder(
    broker: effBroker,
    workspaceRoot: workspaceRoot,
    confirmCache: initTable[string, ConfirmDecision](),
    registeredTools: initTable[string, Tool](),
    defaultMaxMicroUsdPerSend: (if defaultMaxMicroUsdPerSend.len > 0: defaultMaxMicroUsdPerSend else: "50000")
  )

proc registerTool*(b: NimagentAgentBuilder; tool: Tool) =
  if b.isNil or tool.name.strip().len == 0:
    return
  b.registeredTools[tool.name] = tool

proc buildConfirmKey(commandId, toolName: string): string =
  commandId & "\0" & toolName

proc evaluateToolConfirmation*(
    b: NimagentAgentBuilder;
    host: HostServices;
    missionId: string;
    stepId: string;
    commandId: string;
    toolName: string;
    args: JsonNode;
    reason: string = ""
): ConfirmDecision =
  ## Fail-closed idempotent confirmation gate backed by HostServices.confirm.
  let effCmdId =
    if commandId.strip().len > 0: commandId.strip()
    else: missionId & ":" & stepId & ":" & toolName
  let cacheKey = buildConfirmKey(effCmdId, toolName)
  if not b.isNil and cacheKey in b.confirmCache:
    return b.confirmCache[cacheKey]
  if host.confirm.isNil:
    return ConfirmDecision(
      approved: false,
      commandId: effCmdId,
      reason: "confirm_handler_missing"
    )
  let req = ConfirmRequest(
    missionId: missionId,
    stepId: stepId,
    commandId: effCmdId,
    toolName: toolName,
    reason: (if reason.len > 0: reason else: "tool_confirmation_required"),
    payload: (if args.isNil: newJObject() else: args)
  )
  let dec = host.confirm(req)
  let norm = ConfirmDecision(
    approved: dec.approved,
    commandId: (if dec.commandId.len > 0: dec.commandId else: effCmdId),
    reason: dec.reason
  )
  if not b.isNil:
    b.confirmCache[cacheKey] = norm
  norm

proc estimateSendReserveMicroUsd(spec: AgentSpec; fallbackMicroUsd: string): string =
  let maxOut =
    if spec.limits.maxTokens > 0: spec.limits.maxTokens
    elif spec.binding.maxTokens > 0: spec.binding.maxTokens
    elif spec.context.outputReserveTokens > 0: spec.context.outputReserveTokens
    else: 1024
  let maxIn =
    if spec.context.maxInputTokens > 0: spec.context.maxInputTokens
    else: 2048
  let est = estimateCostMicroUsd(spec.binding.provider, spec.binding.model, maxIn, maxOut)
  if est.known and est.microUsd > 0'i64:
    return $est.microUsd
  fallbackMicroUsd

proc formatMessagesForBroker(messages: seq[Message]): tuple[systemPrompt: string, userPrompt: string] =
  var sysParts: seq[string] = @[]
  var turnParts: seq[string] = @[]
  for m in messages:
    case m.role
    of Role.System:
      if m.content.strip().len > 0:
        sysParts.add(m.content)
    of Role.User:
      turnParts.add(m.content)
    of Role.Assistant:
      if m.toolCalls.len > 0:
        turnParts.add("[assistant tool_calls=" & $m.toolCalls.len & "] " & m.content)
      elif m.content.len > 0:
        turnParts.add("[assistant] " & m.content)
    of Role.Tool:
      turnParts.add("[tool:" & m.toolName & ":" & m.toolCallId & "] " & m.content)
  result.systemPrompt = sysParts.join("\n\n")
  if turnParts.len == 1 and messages.countIt(it.role != Role.System) == 1:
    result.userPrompt = turnParts[0]
  else:
    result.userPrompt = turnParts.join("\n\n")

proc tryParseBrokerToolEnvelope(rawText: string): tuple[hasTools: bool, content: string, toolCalls: seq[ToolCall]] =
  let trimmed = rawText.strip()
  if not (trimmed.startsWith("{") and trimmed.endsWith("}")):
    return (false, "", @[])
  var node: JsonNode
  try:
    node = parseJson(trimmed)
  except CatchableError:
    return (false, "", @[])
  if node.kind != JObject or not node.hasKey("tool_calls") or node["tool_calls"].kind != JArray:
    return (false, "", @[])
  var calls: seq[ToolCall] = @[]
  for idx, item in node["tool_calls"].getElems():
    if item.kind != JObject:
      continue
    let name = item{"name"}.getStr("")
    if name.len == 0:
      continue
    let cid = item{"id"}.getStr("tc-" & $(idx + 1))
    let argsNode = item.getOrDefault("arguments")
    let argsStr =
      if argsNode.isNil or argsNode.kind == JNull: "{}"
      elif argsNode.kind == JString: argsNode.getStr()
      else: $argsNode
    calls.add(ToolCall(id: cid, name: name, arguments: argsStr))
  if calls.len == 0:
    return (false, "", @[])
  (true, node{"content"}.getStr(""), calls)

method resolvedModel*(p: BrokerLlmProvider): string =
  if p.spec.binding.model.len > 0: p.spec.binding.model else: "broker-default"

method providerKind*(p: BrokerLlmProvider): string =
  if p.spec.binding.provider.len > 0: p.spec.binding.provider else: "broker"

method modelSelectionId*(p: BrokerLlmProvider): string =
  p.providerKind() & ":" & p.resolvedModel()

method knownContextTokens*(p: BrokerLlmProvider): int =
  if p.spec.context.maxInputTokens > 0: p.spec.context.maxInputTokens else: 32768

method supportsTools*(p: BrokerLlmProvider): bool = true

method validateConfiguration*(p: BrokerLlmProvider) =
  discard

method generate*(
    p: BrokerLlmProvider;
    messages: seq[Message];
    toolsSchema: JsonNode = nil;
    forceJson: bool = false
): Future[Message] {.async.} =
  if p.aborted != nil and p.aborted.flag:
    p.lastErrorCode = "aborted"
    p.lastErrorMsg = "Agent run aborted before send"
    raise newFactoryError(fecSafetyGateDenied, p.lastErrorMsg, phase = "agent")
  if p.broker.isNil:
    p.lastErrorCode = "broker_not_configured"
    p.lastErrorMsg = "BrokerPort is nil"
    raise newFactoryError(fecMissingRequiredInput, p.lastErrorMsg, phase = "agent")

  inc p.seqCounter
  let attemptId =
    "att-" & ($p.spec.roleId).replace(" ", "_") & "-" &
      $int64(epochTime() * 1000.0) & "-" & $p.seqCounter
  let scope =
    if p.spec.budgetScope.strip().len > 0: p.spec.budgetScope.strip()
    else: "default"
  let reserveStr = estimateSendReserveMicroUsd(p.spec, "50000")

  var reservationId = ""
  if not p.ledger.isNil:
    var resNode: JsonNode
    {.cast(gcsafe).}:
      resNode = p.ledger.reserve(scope, attemptId, 1, reserveStr)
    reservationId = resNode{"reservation_id"}.getStr("")

  let (sysPrompt, userPrompt) = formatMessagesForBroker(messages)
  var req = BrokerRequest(
    binding: p.spec.binding,
    systemPrompt: sysPrompt,
    userPrompt: userPrompt,
    budgetScope: scope,
    attemptId: attemptId
  )
  if req.binding.maxTokens <= 0 and p.spec.limits.maxTokens > 0:
    req.binding.maxTokens = p.spec.limits.maxTokens

  var resp: BrokerResponse
  try:
    {.cast(gcsafe).}:
      resp = p.broker.invoke(req)
  except FactoryError as fe:
    if reservationId.len > 0 and not p.ledger.isNil:
      {.cast(gcsafe).}:
        if fe.code in {fecValidationFailed, fecMissingRequiredInput, fecSafetyGateDenied, fecBudgetExhausted}:
          try: p.ledger.releaseBeforeSend(reservationId)
          except CatchableError: discard
        else:
          try: p.ledger.markUnknown(reservationId, "broker_factory_error:" & fe.msg)
          except CatchableError: discard
    p.lastErrorCode = $fe.code
    p.lastErrorMsg = fe.msg
    raise
  except CatchableError as e:
    if reservationId.len > 0 and not p.ledger.isNil:
      {.cast(gcsafe).}:
        try: p.ledger.markUnknown(reservationId, "broker_exception:" & e.msg)
        except CatchableError: discard
    p.lastErrorCode = "provider_unknown"
    p.lastErrorMsg = e.msg
    raise

  if not resp.ok:
    p.lastErrorCode = resp.code
    p.lastErrorMsg = if resp.message.len > 0: resp.message else: resp.status
    if reservationId.len > 0 and not p.ledger.isNil:
      {.cast(gcsafe).}:
        if resp.code in ["provider_unavailable", "broker_not_configured", "budget_exhausted"]:
          try: p.ledger.releaseBeforeSend(reservationId)
          except CatchableError: discard
        else:
          try: p.ledger.markUnknown(reservationId, p.lastErrorMsg)
          except CatchableError: discard
    raise newFactoryError(fecEffectOutcomeUnknown,
      "BrokerPort invoke failed (" & resp.code & "): " & p.lastErrorMsg,
      phase = "agent", retryable = true)

  p.lastPromptTokens += resp.promptTokens
  p.lastCompletionTokens += resp.completionTokens

  if reservationId.len > 0 and not p.ledger.isNil:
    let accKind =
      if resp.accountingKind in ["reported", "estimated"]: resp.accountingKind
      else: ""
    {.cast(gcsafe).}:
      if resp.costKnown and resp.costMicroUsd.len > 0 and accKind.len > 0:
        let usageJson = %*{
          "schema": "nimfactory.usage-receipt/0.1",
          "inference_attempt_id": attemptId,
          "reservation_id": reservationId,
          "accounting_kind": accKind,
          "input_tokens": resp.promptTokens,
          "output_tokens": resp.completionTokens,
          "cached_tokens": resp.cachedTokens,
          "cost_microusd": resp.costMicroUsd,
          "role": $p.spec.roleId
        }
        p.ledger.settle(reservationId, usageJson)
      else:
        p.ledger.markUnknown(reservationId,
          if resp.costNote.len > 0: resp.costNote else: "cost_unknown_after_send")

  let usageObj = TokenUsage(
    promptTokens: resp.promptTokens,
    completionTokens: resp.completionTokens,
    totalTokens: resp.promptTokens + resp.completionTokens,
    cacheTokens: resp.cachedTokens,
    reasoningTokens: resp.reasoningTokens,
    isReported: resp.usageReported
  )
  let parsedTools = tryParseBrokerToolEnvelope(resp.rawText)
  if parsedTools.hasTools:
    return assistantMsg(parsedTools.content, toolCalls = parsedTools.toolCalls, usage = usageObj)
  return assistantMsg(resp.rawText, usage = usageObj)

method generate*(
    p: BrokerLlmProvider;
    messages: seq[Message];
    toolsSchema: JsonNode;
    forceJson: bool;
    requestOptions: GenerationOptions
): Future[Message] {.async.} =
  await p.generate(messages, toolsSchema, forceJson)

proc buildWorkspaceTools(b: NimagentAgentBuilder; spec: AgentSpec): ToolRegistry =
  result = newToolRegistry()
  for tref in spec.tools:
    let tname = ($tref).strip()
    if tname.len == 0:
      continue
    if tname in b.registeredTools:
      let t = b.registeredTools[tname]
      result.register(t)
      result.setToolSecurity(tname, t.securityLevel)

proc runWithSeedText(
    b: NimagentAgentBuilder;
    spec: AgentSpec;
    host: HostServices;
    promptText: string;
    systemOverride: string;
    abortedFlag: AbortFlag
): AgentResult =
  if abortedFlag != nil and abortedFlag.flag:
    return AgentResult(ok: false, status: "aborted", error: "Agent handle aborted")

  var brokerToUse = b.broker
  if brokerToUse.isNil:
    brokerToUse = getDefaultBroker()
  if brokerToUse.isNil:
    return AgentResult(ok: false, status: "broker_not_configured", error: "No BrokerPort configured")

  let provider = BrokerLlmProvider(
    broker: brokerToUse,
    spec: spec,
    host: host,
    ledger: host.ledger,
    aborted: abortedFlag,
    options: defaultGenerationOptions()
  )
  let registry = b.buildWorkspaceTools(spec)
  var cfg = defaultConfig()
  cfg.maxSteps = if spec.limits.maxSteps > 0: spec.limits.maxSteps else: 8
  cfg.model = spec.binding.model
  cfg.workspaceRoot = b.workspaceRoot
  cfg.enableTracing = false
  if systemOverride.len > 0:
    cfg.systemPrompt = systemOverride

  let confirmCb: ConfirmationCallback = proc(
      agent: Agent; toolName: string; args: JsonNode; reason: string
  ): Future[bool] {.async.} =
    let cmdId =
      if not args.isNil and args.kind == JObject and args.hasKey("command_id"):
        args["command_id"].getStr("")
      else:
        ""
    var dec: ConfirmDecision
    {.cast(gcsafe).}:
      dec = b.evaluateToolConfirmation(
        host = host,
        missionId = $spec.mandate,
        stepId = $spec.roleId,
        commandId = cmdId,
        toolName = toolName,
        args = args,
        reason = reason
      )
    return dec.approved

  let hasTools = registry != nil and registry.tools.len > 0
  let mode = if hasTools: emReAct else: emDirect
  let agent = newAgent(
    name = "nf-" & ($spec.roleId).replace(" ", "_"),
    provider = provider,
    tools = registry,
    config = cfg,
    confirmationHandler = confirmCb,
    systemPrompt = cfg.systemPrompt,
    security = true,
    executionMode = mode,
    offline = false
  )

  try:
    let rr = agent.runSync(promptText)
    let isOk = rr.status == rsCompleted
    AgentResult(
      ok: isOk,
      status: (if isOk: "completed" elif provider.lastErrorCode.len > 0: provider.lastErrorCode else: $rr.status),
      rawText: rr.text,
      error: (if isOk: "" elif provider.lastErrorMsg.len > 0: provider.lastErrorMsg else: rr.message),
      promptTokens: max(rr.usage.promptTokens, provider.lastPromptTokens),
      completionTokens: max(rr.usage.completionTokens, provider.lastCompletionTokens)
    )
  except CatchableError as e:
    AgentResult(
      ok: false,
      status: (if provider.lastErrorCode.len > 0: provider.lastErrorCode else: "agent_error"),
      rawText: "",
      error: (if provider.lastErrorMsg.len > 0: provider.lastErrorMsg else: e.msg),
      promptTokens: provider.lastPromptTokens,
      completionTokens: provider.lastCompletionTokens
    )

method buildAgent*(b: NimagentAgentBuilder; spec: AgentSpec; host: HostServices): AgentHandle =
  let abortedFlag = AbortFlag(flag: false)
  let specCopy = spec
  let hostCopy = host
  let builderRef = b

  AgentHandle(
    run: proc(seed: Seed): AgentResult =
      var sysParts: seq[string] = @[]
      var userParts: seq[string] = @[]
      for f in seed.fragments:
        if f.kind == fkInstruction:
          if f.content.len > 0:
            sysParts.add(f.content)
        else:
          if f.content.len > 0:
            userParts.add(f.content)
          elif ($f.contentRef).len > 0:
            userParts.add("[" & $f.kind & ":" & $f.contentRef & "]")
      let prompt =
        if userParts.len > 0: userParts.join("\n\n")
        else: seedRenderText(seed)
      runWithSeedText(builderRef, specCopy, hostCopy, prompt, sysParts.join("\n\n"), abortedFlag)
    ,
    runPrompt: proc(prompt: string): AgentResult =
      runWithSeedText(builderRef, specCopy, hostCopy, prompt, "", abortedFlag)
    ,
    abort: proc() =
      abortedFlag.flag = true
  )
