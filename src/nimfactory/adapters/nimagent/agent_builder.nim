## AgentBuilderPort adapter backed by vendor NimAgentLibrary + BrokerPort + BudgetLedger.
## All model inference routes through BrokerPort; all tool security & HITL gates route
## through NimAgent's ToolRegistry + ConfirmationCallback -> HostServices.confirm.
## Tool dispatch runs exclusively inside NimAgent's agent execution loop.

import std/[json, sequtils, strutils, tables, times, monotimes, atomics, options, os]
import nimagent
import nimagent/normalization/normalizer as sdkNormalization
import ../../contracts/[ids, errors, context, ports, pricing, provider_execution]
import ../../contracts/canonical as canonical
import ../../mission/provider
import ./broker_adapter
import ./private_trace
import ./capability_binding
import ./knowledge_binding
import ./profile_bindings
import ./structured_schema
import ../../agents/profile_context
import ../../agents/profile_lock
import ../../contracts/agent_contract_v1
import nimagent/context/builder as sdkContext
import ../../contracts/agent_capabilities

type
  AbortFlag = ref object
    flag: bool

  BrokerLlmProvider = ref object of LLMProvider
    broker: BrokerPort
    spec: AgentSpec
    host: HostServices
    ledger: BudgetLedger
    aborted: AbortFlag
    cancelToken: BrokerCancelToken
    seqCounter: int
    traceAgentId: string
    brokerInvokes: int
    costTotal: int64
    costUncertain: bool
    costEstimated: bool
    lastPromptTokens: int
    lastCompletionTokens: int
    lastErrorCode: string
    lastErrorMsg: string
    guardFailure: string
    guardFailurePhase: string
    profileActive: bool
    profileLimits: AgentEnvelopeLimitsV1
    profileTools: seq[string]
    profileToolDispatches: int
    profileInputLast, profileInputPeak, profileInputRefusals: int
    profileStarted: MonoTime
    toolRoundTrips: int
    lastCostMicroUsd: string
    lastCostKnown: bool
    lastAccountingKind: string
    executionReceipts: JsonNode
    nativeRequestOptions: JsonNode
    normalizedResponses: JsonNode

  NimagentAgentBuilder* = ref object of AgentBuilderPort
    broker*: BrokerPort
    workspaceRoot*: string
    confirmCache*: Table[string, ConfirmDecision]
    registeredTools*: Table[string, Tool]
    defaultMaxMicroUsdPerSend*: string

var gAttemptSeq: Atomic[int]

proc nextInferenceAttemptId(role: string; localSeq: int): string =
  ## Unique across providers in-process: ms alone collides under fast back-to-back sends.
  let ticks = getMonoTime().ticks
  let globalSeq = gAttemptSeq.fetchAdd(1) + 1
  "att-" & role.replace(" ", "_") & "-" & $ticks & "-" & $globalSeq & "-" & $localSeq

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

proc noteUnknownCost(p: BrokerLlmProvider) =
  p.costUncertain = true
  p.lastCostKnown = false
  p.lastCostMicroUsd = "unknown"
  p.lastAccountingKind = "unknown"

proc noteCost(p: BrokerLlmProvider; resp: BrokerResponse) =
  if not resp.costKnown or resp.accountingKind notin ["reported","estimated"] or
     resp.costMicroUsd.len == 0:
    p.noteUnknownCost()
    return
  var amount: int64
  try: amount = parseBiggestInt(resp.costMicroUsd)
  except ValueError:
    p.noteUnknownCost()
    return
  if amount < 0 or amount > high(int64) - p.costTotal:
    p.noteUnknownCost()
    return
  p.costTotal += amount
  p.costEstimated = p.costEstimated or resp.accountingKind == "estimated"
  if not p.costUncertain:
    p.lastCostKnown = true
    p.lastCostMicroUsd = $p.costTotal
    p.lastAccountingKind = if p.costEstimated: "estimated" else: "reported"

proc estimateSendReserveMicroUsd(broker: BrokerPort; spec: AgentSpec;
                                 fallbackMicroUsd: string): string =
  let maxOut =
    if spec.limits.maxTokens > 0: spec.limits.maxTokens
    elif spec.binding.maxTokens > 0: spec.binding.maxTokens
    elif spec.context.outputReserveTokens > 0: spec.context.outputReserveTokens
    else: 1024
  let maxIn =
    if spec.context.maxInputTokens > 0: spec.context.maxInputTokens
    else: 2048
  if not broker.isNil:
    let quote = broker.quoteCost(spec.binding, maxIn, maxOut)
    if quote.costKnown and quote.accountingKind in ["estimated", "reported"] and
        quote.costMicroUsd.len > 0 and quote.costMicroUsd.allCharsInSet({'0'..'9'}):
      try:
        discard parseBiggestInt(quote.costMicroUsd)
        return quote.costMicroUsd
      except ValueError:
        discard
  # Historical admission reserve, not a quoted price or a global spending cap.
  # An unknown response keeps the ledger reservation unresolved.
  fallbackMicroUsd

proc sdkRoleToBroker(role: Role): string =
  case role
  of Role.System: "system"
  of Role.User: "user"
  of Role.Assistant: "assistant"
  of Role.Tool: "tool"

proc messagesToBroker(messages: seq[Message]): seq[BrokerMessage] =
  result = @[]
  for m in messages:
    var calls: seq[BrokerToolCall] = @[]
    for tc in m.toolCalls:
      calls.add(BrokerToolCall(id: tc.id, name: tc.name, arguments: tc.arguments))
    result.add(BrokerMessage(
      role: sdkRoleToBroker(m.role),
      content: m.content,
      toolCallId: m.toolCallId,
      toolName: m.toolName,
      toolCalls: calls,
      finishReason: m.finishReason
    ))

proc tryParseBrokerToolEnvelope(rawText: string): tuple[hasTools: bool, content: string, toolCalls: seq[ToolCall]] =
  ## Legacy envelope fallback for ScriptedBroker / historical captures that still
  ## embed tool_calls in rawText JSON. Prefer BrokerResponse.toolCalls.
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

proc guardAgentEffect(p: BrokerLlmProvider; phase: string): string =
  ## Sticky for this run: a lost authority cannot be reacquired by the agent.
  if p.guardFailure.len > 0: return p.guardFailure
  if p.profileActive:
    if (getMonoTime() - p.profileStarted).inMilliseconds >= p.profileLimits.timeoutMs:
      result = "profile_timeout"
    elif phase == "before_reserve" and p.brokerInvokes >= p.profileLimits.maxInferences:
      result = "profile_inference_limit"
    elif phase == "before_reserve" and p.profileInputLast > p.profileLimits.maxInputTokens:
      inc p.profileInputRefusals
      result = "profile_input_budget_exceeded"
    elif phase.startsWith("before_tool:"):
      let name = phase["before_tool:".len .. ^1]
      if name notin p.profileTools: result = "profile_tool_denied"
      elif p.profileToolDispatches >= p.profileLimits.maxToolCalls: result = "profile_tool_limit"
      else: inc p.profileToolDispatches
  if result.len == 0 and p.host.effectGuard != nil:
    try:
      {.cast(gcsafe).}:
        result = p.host.effectGuard(phase)
    except CatchableError:
      result = "effect_guard_unavailable"
  if result.len > 0:
    p.guardFailure = result
    p.guardFailurePhase = phase
    p.lastErrorCode = result
    p.lastErrorMsg = "Host refused agent effect at " & phase & ": " & result
    if p.cancelToken != nil: p.cancelToken.requested = true

proc requireAgentEffect(p: BrokerLlmProvider; phase: string) =
  if p.guardAgentEffect(phase).len > 0:
    raise newFactoryError(fecSafetyGateDenied, p.lastErrorMsg, phase = "agent")

proc initialNativeOptions(spec: AgentSpec): GenerationOptions =
  ## Seed the SDK's snapshots from the host request, without deciding whether a
  ## real provider supports it. The single BrokerPort resolver makes that decision.
  result = defaultGenerationOptions()
  if spec.binding.temperature > 0: result.temperature = some(spec.binding.temperature)
  if spec.binding.maxTokens > 0: result.maxTokens = some(spec.binding.maxTokens)
  let declared = copyProviderExecutionOptions(spec.binding.generation)
  if declared.temperature.isSome: result.temperature = declared.temperature
  if declared.topP.isSome: result.topP = declared.topP
  if declared.maxOutputTokens.isSome: result.maxTokens = declared.maxOutputTokens
  if declared.timeoutMs.isSome: result.timeoutMs = declared.timeoutMs.get
  if declared.maxRetries.isSome: result.maxRetries = declared.maxRetries.get
  if declared.stop.isSome: result.stop = @(declared.stop.get)
  if declared.reasoningEffort.isSome: result.reasoningEffort = declared.reasoningEffort.get
  if declared.useMaxCompletionTokens.isSome:
    result.useMaxCompletionTokens = declared.useMaxCompletionTokens.get
  if declared.schemaName.isSome: result.schemaName = declared.schemaName.get
  result.responseSchema = declared.responseSchema

proc nativeRequestGeneration(p: BrokerLlmProvider; requested: GenerationOptions;
                             forceJson: bool): ProviderExecutionOptions =
  ## SDK options without presence bits must not manufacture false/empty host
  ## overrides. A host-declared false or empty value remains explicit.
  result = copyProviderExecutionOptions(p.spec.binding.generation)
  result.temperature = requested.temperature
  result.topP = requested.topP
  result.maxOutputTokens = requested.maxTokens
  result.timeoutMs = some(requested.timeoutMs)
  result.maxRetries = some(requested.maxRetries)
  if forceJson: result.forceJson = some(true)
  if requested.stop.len > 0 or result.stop.isSome:
    result.stop = some(@(requested.stop))
  if requested.reasoningEffort.len > 0 or result.reasoningEffort.isSome:
    result.reasoningEffort = some(requested.reasoningEffort)
  if requested.useMaxCompletionTokens or result.useMaxCompletionTokens.isSome:
    result.useMaxCompletionTokens = some(requested.useMaxCompletionTokens)
  if requested.responseSchema != nil:
    result.responseSchema = requested.responseSchema.copy()
  else:
    result.responseSchema = nil
  if (requested.responseSchema != nil and requested.responseSchema.kind != JNull) or result.schemaName.isSome or
      requested.schemaName notin ["", "structured_output"]:
    result.schemaName = some(requested.schemaName)

proc nativeUsage(resp: BrokerResponse): TokenUsage =
  result = TokenUsage(promptTokens: resp.promptTokens,
    completionTokens: resp.completionTokens,
    totalTokens: resp.promptTokens + resp.completionTokens,
    cacheTokens: resp.cachedTokens, reasoningTokens: resp.reasoningTokens,
    isReported: resp.usageReported)
  # Legacy/custom BrokerPort implementations retain the SDK's historical
  # all-or-none contract. A new receipt supplies exact counter presence.
  if resp.usageReceipt != nil:
    var present: set[UsageCounter]
    let receipt = resp.usageReceipt
    result.isReported = receipt{"reported"}.getBool(false)
    let presence = receipt{"counter_presence"}
    if presence != nil and presence.kind == JArray:
      for name in presence:
        case name.getStr
        of "input_tokens": present.incl(ucInput)
        of "output_tokens": present.incl(ucOutput)
        of "total_tokens": present.incl(ucTotal)
        of "cached_tokens": present.incl(ucCache)
        of "reasoning_tokens": present.incl(ucReasoning)
        else: discard
    result.counterPresence = some(present)
    if ucTotal in present:
      result.totalTokens = receipt{"counters", "total_tokens"}.getInt

proc unsupportedSdkCeiling(registry: ProviderSendRegistry): bool =
  ## SDK transport ceilings cannot be acknowledged by a BrokerPort adapter
  ## which does not observe physical POSTs. Refuse them before reserving money.
  var current = registry
  var visited: seq[ProviderSendRegistry]
  while current != nil:
    if current.maxPosts > 0 or current in visited or visited.len >= 64: return true
    visited.add(current)
    current = current.parent

proc normalizedBrokerContent(p: BrokerLlmProvider; resp: BrokerResponse;
                             attemptId: string): string =
  result = resp.rawText
  let receipt = resp.normalizationReceipt
  if receipt.isNil or receipt{"profile"}.getStr != "json.fence/1": return
  let changed = resp.rawText != resp.normalizedText
  if receipt{"schema"}.getStr != "nimfactory.provider-normalization/0.1" or
      receipt{"changed"}.getBool != changed or
      receipt{"raw_sha256"}.getStr != canonical.sha256Hex(resp.rawText) or
      receipt{"normalized_sha256"}.getStr != canonical.sha256Hex(resp.normalizedText):
    p.lastErrorCode = "normalization_receipt_invalid"
    p.lastErrorMsg = "Broker normalization receipt does not match the two response representations"
    raise newFactoryError(fecValidationFailed, p.lastErrorMsg, phase = "agent")
  if receipt{"accepted"}.getBool and resp.ok:
    result = resp.normalizedText
  if changed or not receipt{"accepted"}.getBool:
    if p.normalizedResponses.isNil: p.normalizedResponses = newJArray()
    p.normalizedResponses.add(%*{"attempt_id": attemptId, "raw_text": resp.rawText,
      "normalized_text": resp.normalizedText, "receipt": receipt.copy()})

proc generateNative(
    p: BrokerLlmProvider;
    messages: seq[Message];
    toolsSchema: JsonNode;
    forceJson: bool;
    requestOptions: GenerationOptions
): Future[Message] {.async.} =
  let requested = snapshotGenerationOptions(requestOptions)
  if unsupportedSdkCeiling(requested.sendRegistry) or unsupportedSdkCeiling(p.sendRegistry):
    p.lastErrorCode = "generation_option_unsupported"
    p.lastErrorMsg = "SDK sendRegistry POST ceilings require a physical-transport binding; use the Factory host envelope"
    raise newFactoryError(fecMissingRequiredInput, p.lastErrorMsg, phase = "agent", retryable = false)
  if p.cancelToken.isNil:
    p.cancelToken = BrokerCancelToken(requested: false)
  if requested.cancellation != nil and requested.cancellation.cancellationRequested():
    p.cancelToken.requested = true
  if p.cancelToken.requested:
    p.lastErrorCode = "aborted"
    p.lastErrorMsg = "Agent request cancelled before send"
    raise newFactoryError(fecSafetyGateDenied, p.lastErrorMsg, phase = "agent")
  if p.aborted != nil and p.aborted.flag:
    p.lastErrorCode = "aborted"
    p.lastErrorMsg = "Agent run aborted before send"
    raise newFactoryError(fecSafetyGateDenied, p.lastErrorMsg, phase = "agent")
  if p.broker.isNil:
    p.lastErrorCode = "broker_not_configured"
    p.lastErrorMsg = "BrokerPort is nil"
    raise newFactoryError(fecMissingRequiredInput, p.lastErrorMsg, phase = "agent")

  let brokerMessages = messagesToBroker(messages)
  if p.profileActive:
    p.profileInputLast = estimateNativeInputV1(brokerMessages, toolsSchema)
    p.profileInputPeak = max(p.profileInputPeak, p.profileInputLast)
  p.requireAgentEffect("before_reserve")
  p.lastErrorCode = ""
  p.lastErrorMsg = ""
  inc p.seqCounter
  let attemptId = nextInferenceAttemptId($p.spec.roleId, p.seqCounter)
  let scope =
    if p.spec.budgetScope.strip().len > 0: p.spec.budgetScope.strip()
    else: "default"
  let reserveStr = estimateSendReserveMicroUsd(p.broker, p.spec, "50000")

  var reservationId = ""
  if not p.ledger.isNil:
    var resNode: JsonNode
    try:
      {.cast(gcsafe).}:
        resNode = p.ledger.reserve(scope, attemptId, 1, reserveStr)
    except FactoryError as fe:
      p.lastErrorCode = $fe.code
      p.lastErrorMsg = fe.msg
      raise
    reservationId = resNode{"reservation_id"}.getStr("")
    if reservationId.len == 0:
      p.lastErrorCode = "reservation_missing"
      p.lastErrorMsg = "Ledger did not return a reservation id"
      raise newFactoryError(fecValidationFailed, p.lastErrorMsg, phase = "agent")

  ## M11 §4.1: when a ledger is active, disable broker-internal 429 retries so
  ## each physical POST is reserved separately via a new generate()/attemptId.
  # The native loop owns attempts; never hide retries inside a broker call.
  let effectiveRetries = 0
  let requestedGeneration = p.nativeRequestGeneration(requested, forceJson)
  var reqOpts = BrokerRequestOptions(
    timeoutMs: (if requested.timeoutMs > 0: requested.timeoutMs
                elif p.spec.limits.timeoutMs > 0: int(p.spec.limits.timeoutMs)
                else: 0),
    maxRetries: effectiveRetries,
    temperature: -1.0,
    forceJson: forceJson,
    cancel: p.cancelToken,
    generation: copyProviderExecutionOptions(requestedGeneration)
  )
  var req = BrokerRequest(
    binding: p.spec.binding,
    messages: brokerMessages,
    toolsSchema: toolsSchema,
    options: reqOpts,
    budgetScope: scope,
    attemptId: attemptId,
    traceAgentId: p.traceAgentId
  )
  req.binding.generation = copyProviderExecutionOptions(p.spec.binding.generation)
  req.options.generation.maxRetries = some(effectiveRetries)
  if p.spec.limits.maxTokens > 0 and
      (req.binding.maxTokens <= 0 or req.binding.maxTokens > p.spec.limits.maxTokens):
    req.binding.maxTokens = p.spec.limits.maxTokens

  if p.profileActive:
    req.binding.maxTokens = p.profileLimits.maxOutputTokens
    let remaining = max(1'i64, p.profileLimits.timeoutMs - (getMonoTime() - p.profileStarted).inMilliseconds)
    if req.options.timeoutMs <= 0 or int64(req.options.timeoutMs) > remaining:
      req.options.timeoutMs = int(remaining)
  elif p.spec.limits.timeoutMs > 0 and
      (req.options.timeoutMs <= 0 or int64(req.options.timeoutMs) > p.spec.limits.timeoutMs):
    req.options.timeoutMs = int(p.spec.limits.timeoutMs)
  # The generation contract is what the broker applies. Legacy fields alone
  # cannot enforce an envelope when an explicit per-request value is present.
  if req.binding.maxTokens > 0:
    let wanted = req.options.generation.maxOutputTokens.get(req.binding.maxTokens)
    req.options.generation.maxOutputTokens = some(min(wanted, req.binding.maxTokens))
  req.options.generation.timeoutMs = some(req.options.timeoutMs)
  if p.nativeRequestOptions.isNil: p.nativeRequestOptions = newJArray()
  var adaptations = newJArray()
  adaptations.add(%*{"id": "native.no-hidden-retry", "version": "1",
    "field": "max_retries", "requested": requested.maxRetries,
    "effective": effectiveRetries, "reason": "one_reserved_attempt_per_broker_invocation"})
  if req.options.generation.maxOutputTokens != requestedGeneration.maxOutputTokens:
    adaptations.add(%*{"id": "native.output-envelope", "version": "1",
      "field": "max_output_tokens", "reason": "host_or_profile_ceiling"})
  if req.options.generation.timeoutMs != requestedGeneration.timeoutMs:
    adaptations.add(%*{"id": "native.timeout-envelope", "version": "1",
      "field": "timeout_ms", "reason": "host_or_profile_deadline"})
  p.nativeRequestOptions.add(%*{"attempt_id": attemptId,
    "requested": providerExecutionOptionsToJson(requestedGeneration),
    "effective": providerExecutionOptionsToJson(req.options.generation),
    "adaptations": adaptations,
    "transport_observer": (if requested.attemptObserver == nil: "not_requested"
      else: "not_forwarded_broker_does_not_expose_physical_attempts")})
  # The reservation is not a permission to send after authority is lost.
  if p.guardAgentEffect("before_send").len > 0:
    if reservationId.len > 0 and not p.ledger.isNil:
      {.cast(gcsafe).}:
        p.ledger.releaseBeforeSend(reservationId)
    raise newFactoryError(fecSafetyGateDenied, p.lastErrorMsg, phase = "agent")
  var resp: BrokerResponse
  try:
    inc p.brokerInvokes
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
    if fe.code notin {fecValidationFailed, fecMissingRequiredInput, fecSafetyGateDenied, fecBudgetExhausted}:
      p.noteUnknownCost()
    p.lastErrorCode = $fe.code
    p.lastErrorMsg = fe.msg
    raise
  except CatchableError as e:
    if reservationId.len > 0 and not p.ledger.isNil:
      {.cast(gcsafe).}:
        try: p.ledger.markUnknown(reservationId, "broker_exception:" & e.msg)
        except CatchableError: discard
    p.noteUnknownCost()
    p.lastErrorCode = "provider_unknown"
    p.lastErrorMsg = e.msg
    raise

  if p.executionReceipts.isNil: p.executionReceipts = newJArray()
  p.executionReceipts.add(if resp.executionReceipt.isNil: newJNull() else: resp.executionReceipt.copy())
  # An empty, completed SDK reply may have an exact bill. Never infer that
  # from a transport exception, an unreported counter or a partial response.
  let emptyObserved = resp.code == "empty_response" and resp.status == "rsCompleted" and
    resp.available and resp.rawText.len == 0 and resp.toolCalls.len == 0 and
    resp.usageReported and matchesReportedUsage(resp.usageReceipt, resp.promptTokens, resp.completionTokens) and
    resp.costKnown and resp.accountingKind in ["reported", "estimated"] and
    resp.costMicroUsd.len > 0 and resp.costMicroUsd.allCharsInSet({'0'..'9'})
  let responseValidationRejected = not resp.ok and
    (resp.code == "structured_output_invalid" or emptyObserved)
  if not resp.ok and not responseValidationRejected:
    p.lastErrorCode = resp.code
    p.lastErrorMsg = if resp.message.len > 0: resp.message else: resp.status
    if reservationId.len > 0 and not p.ledger.isNil:
      {.cast(gcsafe).}:
        if resp.code in BrokerPreSendRejectionCodes or resp.code == "aborted":
          try: p.ledger.releaseBeforeSend(reservationId)
          except CatchableError: discard
        else:
          try: p.ledger.markUnknown(reservationId, p.lastErrorMsg)
          except CatchableError: discard
    if resp.code notin BrokerPreSendRejectionCodes and resp.code != "aborted":
      p.noteUnknownCost()
    if resp.code in BrokerPreSendRejectionCodes:
      raise newFactoryError(
        (if resp.code == "budget_exhausted": fecBudgetExhausted else: fecMissingRequiredInput),
        "BrokerPort refused before send (" & resp.code & "): " & p.lastErrorMsg,
        phase = "agent", retryable = false)
    raise newFactoryError(fecEffectOutcomeUnknown,
      "BrokerPort invoke failed (" & resp.code & "): " & p.lastErrorMsg,
      phase = "agent", retryable = false)

  p.lastPromptTokens += resp.promptTokens
  p.lastCompletionTokens += resp.completionTokens
  if resp.toolCalls.len > 0:
    inc p.toolRoundTrips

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
        try:
          p.ledger.settle(reservationId, usageJson)
        except CatchableError as e:
          p.noteUnknownCost()
          p.lastErrorCode = "ledger_settlement_failed"
          p.lastErrorMsg = e.msg
          try: p.ledger.markUnknown(reservationId, "settlement_failed")
          except CatchableError: discard
          raise
        p.noteCost(resp)
      else:
        p.ledger.markUnknown(reservationId,
          if resp.costNote.len > 0: resp.costNote else: "cost_unknown_after_send")
        p.noteUnknownCost()
  else:
    p.noteCost(resp)

  # Account for the response first; never erase a bill because of a late abort.
  # Do not expose a late tool-call payload to the SDK after fencing.
  p.requireAgentEffect("after_response")
  let usageObj = nativeUsage(resp)
  let content = p.normalizedBrokerContent(resp, attemptId)
  if responseValidationRejected:
    # A rejected answer is still a received, potentially billable response.
    # Preserve its usage/settlement without declaring success or retrying it.
    p.lastErrorCode = resp.code
    p.lastErrorMsg = if resp.message.len > 0: resp.message else: resp.status
    raise newFactoryError(fecValidationFailed, p.lastErrorMsg, phase = "agent", retryable = false)
  if resp.toolCalls.len > 0:
    var calls: seq[ToolCall] = @[]
    for tc in resp.toolCalls:
      calls.add(ToolCall(id: tc.id, name: tc.name, arguments: tc.arguments))
    return Message(role: Role.Assistant, content: content, toolCalls: calls,
      usage: usageObj, finishReason: resp.finishReason)
  # The explicit normalization contract applies to decoded structured calls.
  # Its activation must not promote a textual example into an executable tool.
  let parsedTools = if p.spec.toolNormalizationProfile.len == 0:
    tryParseBrokerToolEnvelope(resp.rawText) else: (false, "", newSeq[ToolCall]())
  if parsedTools.hasTools:
    inc p.toolRoundTrips
    return Message(role: Role.Assistant, content: parsedTools.content, toolCalls: parsedTools.toolCalls,
      usage: usageObj, finishReason: resp.finishReason)
  return Message(role: Role.Assistant, content: content, usage: usageObj,
    finishReason: resp.finishReason)

method generate*(p: BrokerLlmProvider; messages: seq[Message];
    toolsSchema: JsonNode = nil; forceJson: bool = false): Future[Message] =
  p.generateNative(messages, toolsSchema, forceJson, snapshotGenerationOptions(p.options))

method generate*(
    p: BrokerLlmProvider;
    messages: seq[Message];
    toolsSchema: JsonNode;
    forceJson: bool;
    requestOptions: GenerationOptions
): Future[Message] =
  ## The snapshot is owned by this request; never stash fields on p.options.
  p.generateNative(messages, toolsSchema, forceJson, requestOptions)

proc countToolCompletions(agent: Agent): int =
  if agent.isNil or agent.journal.isNil:
    return 0
  for ev in agent.journal.events:
    if ev.kind == jekToolCompleted:
      inc result

proc nativeNormalizationAdmission(profile: string;
    strictProfileLock = ProfileLockEnabledV1): tuple[ok: bool, reason: string, receipt: JsonNode] =
  result.receipt = %*{"schema": "nimfactory.native-tool-normalization/0.1",
    "profile": profile, "enabled": profile.len > 0, "homologated": false,
    "max_bytes": 65536, "source": "sdk_session_and_journal_with_factory_validation",
    "adapter": StructuredNormalizationVersion,
    "rules": [], "calls": [], "events": []}
  if profile.len == 0:
    result.ok = true
    result.reason = "disabled"
  elif profile != "json.fence/1":
    result.reason = "normalization_profile_unsupported"
  else:
    result.receipt["rules"].add(%*{"id": "json.fence", "version": "1",
      "opening": "```json\n", "closing": "\n```",
      "validation": "exact_capture+admitted_schema+value_safety+sdk_validation"})
    let registry = %*{"schema": "nimfactory.normalization-registry/0.1",
      "profile": profile, "adapter": StructuredNormalizationVersion,
      "max_bytes": 65536, "rules": result.receipt["rules"]}
    result.receipt["registry_fingerprint"] = %canonical.sha256Hex(canonical.canonicalJson(registry))
    if strictProfileLock:
      # Existing profile witnesses do not contain this option. Do not let their
      # old fingerprint qualify an extra transformation by accident.
      result.reason = "normalization_profile_unqualified"
    else:
      result.ok = true
      result.reason = "candidate_unqualified"
  result.receipt["admitted"] = %result.ok
  result.receipt["reason"] = %result.reason

proc nativeNormalizationReceipt(agent: Agent; admitted: JsonNode): JsonNode =
  result = admitted.copy()
  if not admitted{"enabled"}.getBool or agent.isNil: return
  # The journal supplies the rule decisions; the session supplies both exact
  # representations. Neither is reconstructed from a prompt or a parsed object.
  if agent.journal != nil:
    for event in agent.journal.events:
      if event.kind == jekPolicyDecision and
          event.attributes{"stage"}.getStr == "normalization":
        result["events"].add(event.attributes.copy())
  if agent.session != nil:
    for entry in agent.session.entries:
      for i, call in entry.message.toolCalls:
        var raw = call.arguments
        for original in entry.originalToolArguments:
          if original.callIndex == i:
            raw = original.arguments
            break
        result["calls"].add(%*{"session_message_id": entry.messageId,
          "call_index": i, "call_id": call.id, "tool": call.name,
          "raw_arguments": raw, "normalized_arguments": call.arguments,
          "changed": raw != call.arguments})

proc runWithSeedText(
    b: NimagentAgentBuilder;
    spec: AgentSpec;
    host: HostServices;
    promptText: string;
    systemOverride: string;
    abortedFlag: AbortFlag;
    resumeKind = "";
    candidateTree = ""
): AgentResult =
  if abortedFlag != nil and abortedFlag.flag:
    return AgentResult(
      ok: false, status: "aborted", error: "Agent handle aborted",
      executionMode: "tooled", resumeKind: resumeKind, candidateTree: candidateTree)

  let normalization = nativeNormalizationAdmission(spec.toolNormalizationProfile)
  if not normalization.ok:
    return AgentResult(ok: false, status: normalization.reason,
      stopReason: normalization.reason, error: normalization.reason,
      executionMode: "tooled", resumeKind: resumeKind, candidateTree: candidateTree,
      costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      normalizationReceipt: normalization.receipt, executionReceipts: newJArray())

  var brokerToUse = b.broker
  if brokerToUse.isNil:
    brokerToUse = getDefaultBroker()
  if brokerToUse.isNil:
    return AgentResult(
      ok: false, status: "broker_not_configured", error: "No BrokerPort configured",
      executionMode: "tooled", resumeKind: resumeKind, candidateTree: candidateTree)

  let cancelTok = BrokerCancelToken(requested: false)
  let provider = BrokerLlmProvider(
    broker: brokerToUse,
    spec: spec,
    host: host,
    ledger: host.ledger,
    aborted: abortedFlag,
    cancelToken: cancelTok,
    options: initialNativeOptions(spec),
    lastCostKnown: true, lastCostMicroUsd: "0", lastAccountingKind: "reported"
  )
  let resolved = resolveAgentBinding(b.registeredTools, spec,
    (if candidateTree.len > 0: candidateTree else: b.workspaceRoot))
  let profile = admitNativeProfileV1(spec, resolved.resolution)
  resolved.receipt["profile_admission"] = profile.receipt
  resolved.receipt["tool_normalization"] = normalization.receipt.copy()
  if not resolved.resolution.ok:
    var reason = "capability_denied"
    var failures: seq[string] = @[]
    for decision in resolved.resolution.decisions:
      if not decision.admitted and decision.request.required:
        failures.add(decision.request.id & ": " & decision.reason)
        if decision.reason == "binding_missing" and decision.request.id.startsWith("tool:"):
          reason = "tool_binding_missing"
    return AgentResult(ok: false, status: reason, stopReason: reason,
      error: failures.join("; "), candidateTree: candidateTree, resumeKind: resumeKind,
      executionMode: "tooled", costKnown: true, costMicroUsd: "0",
      accountingKind: "reported", capabilityReceipt: sealCapabilityReceipt(resolved.receipt))
  if not profile.ok:
    return AgentResult(ok: false, status: "profile_admission_denied",
      stopReason: "profile_admission_denied", error: profile.reason,
      candidateTree: candidateTree, resumeKind: resumeKind, executionMode: "tooled",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      capabilityReceipt: sealCapabilityReceipt(resolved.receipt))
  provider.profileActive = profile.profiled
  provider.profileLimits = profile.limits
  provider.profileTools = profile.toolNames
  provider.profileStarted = getMonoTime()
  let selectedTools = resolved.tools
  if normalization.receipt["enabled"].getBool:
    for selected in selectedTools:
      let unsupported = schemaAdmissionError(selected.schema)
      if unsupported.len > 0:
        normalization.receipt["admitted"] = %false
        normalization.receipt["reason"] = %"normalization_schema_unsupported"
        normalization.receipt["tool"] = %selected.name
        normalization.receipt["schema_error"] = %unsupported
        resolved.receipt["tool_normalization"] = normalization.receipt.copy()
        return AgentResult(ok: false, status: "normalization_schema_unsupported",
          stopReason: "normalization_schema_unsupported", error: unsupported,
          candidateTree: candidateTree, resumeKind: resumeKind, executionMode: "tooled",
          costKnown: true, costMicroUsd: "0", accountingKind: "reported",
          capabilityReceipt: sealCapabilityReceipt(resolved.receipt),
          normalizationReceipt: normalization.receipt, executionReceipts: newJArray())
  var cfg = defaultConfig()
  cfg.maxSteps = if spec.limits.maxSteps > 0: spec.limits.maxSteps else: 8
  cfg.model = spec.binding.model
  cfg.workspaceRoot = (if candidateTree.len > 0: candidateTree else: b.workspaceRoot)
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
    if provider.guardAgentEffect("before_confirmation").len > 0:
      return false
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
    return dec.approved and provider.guardAgentEffect("after_confirmation").len == 0

  let ceiling = if spec.context.maxInputTokens > 0: spec.context.maxInputTokens
                elif profile.profiled: profile.limits.maxInputTokens + max(512, profile.limits.maxOutputTokens)
                else: 8192
  let outputCap = if profile.profiled: profile.limits.maxOutputTokens
                  elif spec.limits.maxTokens > 0: spec.limits.maxTokens
                  else: spec.binding.maxTokens
  let reserve = max(512, max(spec.context.outputReserveTokens, outputCap))
  let contributors = knowledgeContributors(spec.knowledgeFragments, resolved.skills,
    resolved.resolution, ceiling, reserve)
  if contributors.len > 0 or profile.profiled:
    cfg.maxContextTokens = ceiling
    cfg.contextBudget.reservedOutputTokens = reserve
  let hasTools = selectedTools.len > 0
  let mode = if hasTools: emReAct else: emDirect
  var agent: Agent
  try:
    agent = nimagent.buildAgent("nf-" & ($spec.roleId).replace(" ", "_"),
      AgentOptions(provider: provider, tools: selectedTools, config: cfg,
        confirmationHandler: confirmCb, security: true, executionMode: mode,
        requireExplicitPermissions: true, contributors: contributors))
    if normalization.receipt["enabled"].getBool:
      var rules = sdkNormalization.defaultNormalization()
      rules.removeRule("git.terminal-lf")
      rules.maxBytes = 65536
      let frozenRules = rules
      let registryId = normalization.receipt["registry_fingerprint"].getStr
      let previous = agent.session.getFact("_nimagent.normalization")
      if agent.normalizeArguments == nil and previous notin ["", "off", registryId]:
        raise newException(ValueError, "Restore the saved Factory normalization contract before resuming")
      let normalizer: CallNormalizer = proc(call: ToolCall; schema: JsonNode;
          guardedPatch: bool): CallAdjustment =
        # This Factory profile never modifies patch bytes. The SDK still owns
        # dispatch, schema validation and all effect/confirmation boundaries.
        normalizeWithSchema(frozenRules, call, schema)
      agent.attachNormalizer(normalizer, registryId)
  except CatchableError as e:
    return AgentResult(ok: false, status: "agent_assembly_failed",
      stopReason: "agent_assembly_failed", error: e.msg,
      candidateTree: candidateTree, resumeKind: resumeKind,
      costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      capabilityReceipt: sealCapabilityReceipt(resolved.receipt))
  var privateFolder = ""
  try:
    privateFolder = attachPrivateAgentJournal(agent.journal, spec)
    if privateFolder.len > 0:
      provider.traceAgentId = lastPathPart(privateFolder)
      # SDK executeResult calls syncTracerConfig before the run. Without this
      # matching path it disables our existing demFull JsonlJournalSink.
      # Keep enableTracing=false: console output must not pollute CLI JSON.
      agent.config.diagnosticJsonlPath = privateFolder / "journal.jsonl"
  except CatchableError:
    return AgentResult(ok: false, status: "trace_unavailable", stopReason: "trace_unavailable",
      error: "private native journal destination unavailable before run",
      candidateTree: candidateTree, resumeKind: resumeKind, executionMode: "tooled",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      capabilityReceipt: sealCapabilityReceipt(resolved.receipt))
  resolved.receipt["assembled"] = %true
  if host.effectGuard != nil or profile.profiled:
    agent.mandateRequired = true
    agent.mandateCheck = proc(active: Agent; name: string; args: JsonNode): MandateCheckResult =
      let denied = provider.guardAgentEffect("before_tool:" & name)
      if denied.len > 0:
        return denyMandate(msTool, denied, name, provider.lastErrorMsg)
      allowMandate()
  agent.runCancellation = newRunCancellation(proc(): bool =
    (abortedFlag != nil and abortedFlag.flag) or cancelTok.requested)

  try:
    let rr = agent.runSync(promptText)
    provider.requireAgentEffect("after_run")
    let isOk = rr.status == rsCompleted
    let toolCount = countToolCompletions(agent)
    result = AgentResult(
      ok: isOk,
      status: (if isOk: "completed" elif provider.lastErrorCode.len > 0: provider.lastErrorCode else: $rr.status),
      rawText: rr.text,
      error: (if isOk: "" elif provider.lastErrorMsg.len > 0: provider.lastErrorMsg else: rr.message),
      promptTokens: max(rr.usage.promptTokens, provider.lastPromptTokens),
      completionTokens: max(rr.usage.completionTokens, provider.lastCompletionTokens),
      toolInvocations: toolCount,
      brokerSends: provider.brokerInvokes,
      stopReason: (if isOk: "" elif provider.lastErrorCode.len > 0: provider.lastErrorCode else: rr.code),
      candidateTree: candidateTree,
      executionMode: (if hasTools: "tooled" else: "direct"),
      resumeKind: resumeKind,
      costMicroUsd: (if provider.lastCostMicroUsd.len > 0: provider.lastCostMicroUsd else: "unknown"),
      costKnown: provider.lastCostKnown,
      accountingKind: (if provider.lastAccountingKind.len > 0: provider.lastAccountingKind else: "unknown")
    )
  except CatchableError as e:
    # Even an SDK exception can return after an already dispatched effect.
    # Recheck the live host/deadline boundary; do not turn it into success.
    discard provider.guardAgentEffect("after_run")
    result = AgentResult(
      ok: false,
      status: (if provider.lastErrorCode.len > 0: provider.lastErrorCode else: "agent_error"),
      rawText: "",
      error: (if provider.lastErrorMsg.len > 0: provider.lastErrorMsg else: e.msg),
      promptTokens: provider.lastPromptTokens,
      completionTokens: provider.lastCompletionTokens,
      toolInvocations: countToolCompletions(agent),
      brokerSends: provider.brokerInvokes,
      stopReason: (if provider.lastErrorCode.len > 0: provider.lastErrorCode else: "agent_error"),
      candidateTree: candidateTree,
      executionMode: (if hasTools: "tooled" else: "direct"),
      resumeKind: resumeKind,
      costMicroUsd: (if provider.lastCostMicroUsd.len > 0: provider.lastCostMicroUsd else: "unknown"),
      costKnown: provider.lastCostKnown,
      accountingKind: (if provider.lastAccountingKind.len > 0: provider.lastAccountingKind else: "unknown")
    )
  if provider.guardFailure.len > 0:
    result.ok = false
    result.status = provider.guardFailure
    result.stopReason = provider.guardFailure
    result.error = provider.lastErrorMsg
  if profile.profiled:
    resolved.receipt["profile_admission"]["physical_broker_invokes"] = %provider.brokerInvokes
    resolved.receipt["profile_admission"]["tool_dispatch_attempts"] = %provider.profileToolDispatches
    resolved.receipt["profile_admission"]["input_estimate_kind"] = %NativeInputEstimateKindV1
    resolved.receipt["profile_admission"]["max_attempted_input_estimate"] = %provider.profileInputPeak
    resolved.receipt["profile_admission"]["input_estimate_refusals"] = %provider.profileInputRefusals
    resolved.receipt["profile_admission"]["elapsed_ms"] = %((getMonoTime() - provider.profileStarted).inMilliseconds)
    resolved.receipt["profile_admission"]["effect_guard_failure_phase"] = %provider.guardFailurePhase
    resolved.receipt["profile_admission"]["effect_guard_failure_reason"] = %provider.guardFailure
  resolved.receipt["native_request_options"] =
    (if provider.nativeRequestOptions.isNil: newJArray() else: provider.nativeRequestOptions)
  result.capabilityReceipt = sealCapabilityReceipt(resolved.receipt)
  result.executionReceipts =
    (if provider.executionReceipts.isNil: newJArray() else: provider.executionReceipts)
  result.normalizationReceipt = nativeNormalizationReceipt(agent, normalization.receipt)
  result.normalizationReceipt["final_responses"] =
    (if provider.normalizedResponses.isNil: newJArray() else: provider.normalizedResponses)
  if agent.lastContextManifest.isSome:
    result.contextReceipt = sdkContext.manifestToJson(agent.lastContextManifest.get)
  finishPrivateAgentJournal(privateFolder, result)

method buildAgent*(b: NimagentAgentBuilder; spec: AgentSpec; host: HostServices): AgentHandle =
  let abortedFlag = AbortFlag(flag: false)
  let specCopy = spec
  let hostCopy = host
  let builderRef = b
  let workspace = b.workspaceRoot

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
      runWithSeedText(
        builderRef, specCopy, hostCopy, prompt, sysParts.join("\n\n"),
        abortedFlag, resumeKind = "", candidateTree = workspace)
    ,
    runPrompt: proc(prompt: string): AgentResult =
      runWithSeedText(
        builderRef, specCopy, hostCopy, prompt, "", abortedFlag,
        resumeKind = "", candidateTree = workspace)
    ,
    abort: proc() =
      abortedFlag.flag = true
  )

proc runTooledCoder*(
    b: NimagentAgentBuilder;
    spec: AgentSpec;
    host: HostServices;
    promptText: string;
    systemOverride: string;
    candidateTree: string;
    resumeKind = ""
): AgentResult =
  ## Entry used by projectStep tooled path: bind workspace to the private candidate.
  let abortedFlag = AbortFlag(flag: false)
  result = runWithSeedText(
    b, spec, host, promptText, systemOverride, abortedFlag,
    resumeKind = resumeKind, candidateTree = candidateTree)
