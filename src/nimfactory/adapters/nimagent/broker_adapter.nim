## NimAgent BrokerPort adapter (P2: sole boundary invoking NimAgent providers).
## Provider billing identity is separate from the SDK transport dialect.
## Native Ollama Cloud and named OpenAI-compatible suppliers share this boundary.

import std/[os, strutils, options, json, times]
import nimagent
import ../../contracts/[ports, pricing, provider_catalog, validate]
import ../../configuration/providers
import ../../agents/direct_profile
import ./private_trace

type
  NimAgentBrokerAdapter* = ref object of BrokerPort

proc silenceAgentConsole*() =
  ## Keep machine-mode CLI stdout JSON-only.
  enableConsoleLog = false
  setLogLevel(lvlError)

proc newNimAgentBrokerAdapter*(): NimAgentBrokerAdapter =
  NimAgentBrokerAdapter()

proc openaiNeedsMaxCompletionTokens*(model: string): bool =
  ## Newer OpenAI chat models reject `max_tokens` and require `max_completion_tokens`.
  let m = model.strip().toLowerAscii()
  if m.len == 0:
    return false
  if m.startsWith("gpt-5") or m.startsWith("gpt-6"):
    return true
  if m.startsWith("o1") or m.startsWith("o3") or m.startsWith("o4"):
    return true
  false

proc resolveReasoningEffort*(model: string): string =
  ## Optional wire: NIMFACTORY_REASONING_EFFORT; otherwise leave empty (provider default).
  let envEffort = getEnv("NIMFACTORY_REASONING_EFFORT").strip().toLowerAscii()
  if envEffort.len > 0:
    return envEffort
  discard model
  ""

proc needsCompletionTokenParameter(identity, model: string): bool =
  identity in ["groq", "xai"] or
    (identity == "openai" and openaiNeedsMaxCompletionTokens(model))

proc applyGenerationBindingOptions(provider: LLMProvider; binding: ModelBinding) =
  if binding.temperature > 0.0:
    provider.options.temperature = some(binding.temperature)
  if binding.maxTokens > 0:
    provider.options.maxTokens = some(binding.maxTokens)
  if needsCompletionTokenParameter(binding.provider, binding.model):
    provider.options.useMaxCompletionTokens = true
  let effort = resolveReasoningEffort(binding.model)
  if effort.len > 0:
    provider.options.reasoningEffort = effort

proc isRateLimit429(code, msg: string): bool =
  let c = code.toLowerAscii()
  let m = msg.toLowerAscii()
  ("429" in c) or ("429" in m) or
    ("rate limit" in m) or ("rate_limit" in c) or
    ("too many requests" in m)

proc brokerRoleToSdk(role: string): Role =
  case role.strip().toLowerAscii()
  of "system": Role.System
  of "assistant": Role.Assistant
  of "tool": Role.Tool
  else: Role.User

proc brokerMessagesToSdk(messages: seq[BrokerMessage]): seq[Message] =
  result = @[]
  for m in messages:
    var calls: seq[ToolCall] = @[]
    for tc in m.toolCalls:
      calls.add(ToolCall(id: tc.id, name: tc.name, arguments: tc.arguments))
    result.add(Message(
      role: brokerRoleToSdk(m.role),
      content: m.content,
      toolCallId: m.toolCallId,
      toolName: m.toolName,
      toolCalls: calls,
      finishReason: m.finishReason
    ))

proc requestGenerationOptions(provider: LLMProvider; req: BrokerRequest): GenerationOptions =
  result = snapshotGenerationOptions(provider.options)
  if req.binding.temperature > 0.0:
    result.temperature = some(req.binding.temperature)
  elif req.options.temperature > 0.0:
    result.temperature = some(req.options.temperature)
  if req.binding.maxTokens > 0:
    result.maxTokens = some(req.binding.maxTokens)
  if needsCompletionTokenParameter(req.binding.provider, req.binding.model):
    result.useMaxCompletionTokens = true
  let effort = resolveReasoningEffort(req.binding.model)
  if effort.len > 0:
    result.reasoningEffort = effort
  if req.options.timeoutMs > 0:
    result.timeoutMs = req.options.timeoutMs
  if req.options.maxRetries >= 0:
    result.maxRetries = req.options.maxRetries
  if not req.options.cancel.isNil:
    let token = req.options.cancel
    result.cancellation = newRunCancellation(proc(): bool = token.requested)

proc unknownQuote(note: string): BrokerCostQuote =
  BrokerCostQuote(costKnown: false, costMicroUsd: "unknown",
    accountingKind: "unknown", costNote: note)

proc quoteResolvedCost(config: ProviderConfig; promptTokens, completionTokens,
                       cachedTokens: int): BrokerCostQuote =
  if config.errorCode.len > 0: return unknownQuote(config.errorCode)
  if promptTokens < 0 or completionTokens < 0 or cachedTokens < 0 or cachedTokens > promptTokens:
    return unknownQuote("invalid_usage")
  if config.localOnly:
    return BrokerCostQuote(costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      costNote: "host-attested local-only provider execution; provider_cost_microusd = 0; no provider charge")
  let snapshot = loadConfiguredProviderCatalog()
  if snapshot.found:
    if not snapshot.ok: return unknownQuote(snapshot.error)
    let atUtc = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
    let quoted = quoteCatalogCost(snapshot.catalog, config.provider, config.model,
      int64(promptTokens), int64(completionTokens), atUtc,
      int64(cachedTokens), baseUrl = config.baseUrl)
    result = BrokerCostQuote(costKnown: quoted["known"].getBool,
      costMicroUsd: quoted["cost_microusd"].getStr,
      accountingKind: quoted["accounting_kind"].getStr,
      costNote: quoted["reason"].getStr)
    if result.costKnown:
      result.costNote.add("; source=" & quoted["source_url"].getStr &
        "; observed_at=" & quoted["observed_at"].getStr &
        "; expires_at=" & quoted["expires_at"].getStr)
    return
  # Retain exact historical estimates only for their original public endpoint.
  # This is not a fresh quote or proof of a spend ceiling. Custom hosts/resellers
  # require an endpoint-bound catalogue, even if they reuse an OpenAI model ID.
  let definition = providerDefinition(config.provider)
  if config.provider notin ["gemini", "openai", "anthropic"] or
      config.baseUrl != canonicalEndpoint(definition["base_url"].getStr, config.protocol):
    return unknownQuote("no_fresh_endpoint_price")
  let estimated = estimateCostMicroUsd(config.provider, config.model,
    promptTokens, completionTokens, cachedTokens)
  if not estimated.known: return unknownQuote("unlisted_exact_model_price")
  BrokerCostQuote(costKnown: true, costMicroUsd: $estimated.microUsd,
    accountingKind: estimated.accountingKind,
    costNote: "legacy reference estimate; price freshness not established; not a hard spend ceiling")

proc quoteConfiguredCost*(binding: ModelBinding; promptTokens, completionTokens: int;
                          cachedTokens = 0): BrokerCostQuote =
  quoteResolvedCost(resolveProviderConfig(binding), promptTokens, completionTokens, cachedTokens)

method quoteCost*(b: NimAgentBrokerAdapter; binding: ModelBinding;
                  promptTokens, completionTokens: int; cachedTokens = 0): BrokerCostQuote =
  quoteConfiguredCost(binding, promptTokens, completionTokens, cachedTokens)

proc fillUsageAndCost(result: var BrokerResponse; config: ProviderConfig; usage: TokenUsage) =
  let hasUsage = usage.isReported or usage.promptTokens > 0 or
    usage.completionTokens > 0 or usage.totalTokens > 0
  result.usageReported = hasUsage
  if hasUsage:
    result.promptTokens = usage.promptTokens
    result.completionTokens = usage.completionTokens
    result.cachedTokens = usage.cacheTokens
    result.reasoningTokens = usage.reasoningTokens
  let quote = if hasUsage or config.localOnly:
      quoteResolvedCost(config, result.promptTokens, result.completionTokens, result.cachedTokens)
    else: unknownQuote("usage_not_reported")
  result.costKnown = quote.costKnown
  result.costMicroUsd = quote.costMicroUsd
  result.accountingKind = quote.accountingKind
  result.costNote = quote.costNote

proc outputMode(config: ProviderConfig; req: BrokerRequest): string =
  if not req.options.forceJson: "text"
  elif config.jsonMode == "unsupported": "consumer_json"
  else: "native_json"

proc validateConsumerJson(result: var BrokerResponse) =
  if not result.ok or result.structuredOutputMode != "consumer_json": return
  try:
    let parsed = parseJsonStrict(result.rawText)
    if parsed.kind != JObject:
      raise newException(ValueError, "direct structured result must be a JSON object")
  except CatchableError:
    # The model already ran. Retain its usage and monetary estimate on refusal.
    result.ok = false
    result.status = "refused"
    result.code = "structured_output_invalid"
    result.message = "provider text is not one strict JSON object; downstream domain validation was not reached"

proc runStructuredWithProvider(
    provider: LLMProvider;
    config: ProviderConfig;
    req: BrokerRequest
): BrokerResponse =
  ## Native structured path: messages + toolsSchema + per-request options.
  ## Does not flatten turns into two strings and does not nest a tool-less agent.
  result.route = config.route
  result.model = config.model
  result.providerKind = config.provider
  result.providerProtocol = config.protocol
  result.structuredOutputMode = outputMode(config, req)
  result.structured = true
  let secrets = if config.apiKey.len > 0: @[config.apiKey] else: @[]
  if not req.options.cancel.isNil and req.options.cancel.requested:
    result.ok = false
    result.available = true
    result.status = "cancelled"
    result.code = "aborted"
    result.message = "BrokerPort send cancelled before provider call"
    result.costKnown = false
    result.costMicroUsd = "unknown"
    result.accountingKind = "unknown"
    result.costNote = "unknown (cancelled before send)"
    return
  try:
    silenceAgentConsole()
    applyGenerationBindingOptions(provider, req.binding)
    let msgs = brokerMessagesToSdk(req.messages)
    let opts = requestGenerationOptions(provider, req)
    let reply = waitFor provider.generate(
      msgs, req.toolsSchema, result.structuredOutputMode == "native_json", opts)
    result.available = true
    result.status = "rsCompleted"
    result.code = ""
    result.message = ""
    result.rawText = redactSecrets(reply.content, secrets)
    result.finishReason = reply.finishReason
    for tc in reply.toolCalls:
      result.toolCalls.add(BrokerToolCall(
        id: tc.id, name: tc.name, arguments: tc.arguments))
    fillUsageAndCost(result, config, reply.usage)
    result.ok = reply.content.len > 0 or reply.toolCalls.len > 0
    if not result.ok and result.message.len == 0:
      result.message =
        if config.route == "local": "local model call did not complete with usable text"
        else: "API call did not complete with usable text"
  except CatchableError as e:
    result.ok = false
    result.available = false
    result.status = "failed"
    result.code = "provider_error"
    result.costKnown = false
    result.costMicroUsd = "unknown"
    result.accountingKind = "unknown"
    result.costNote = "unknown (provider error)"
    result.message = redactSecrets(e.msg, secrets)

proc runWithProviderUncaptured(
    provider: LLMProvider;
    config: ProviderConfig;
    req: BrokerRequest
): BrokerResponse =
  if not req.directComposition.isNil or (req.options.forceJson and req.messages.len == 0):
    # Single native provider.generate call, not the legacy agent/retry loop.
    # Preserve legacy prompt fields for BrokerPort clients and offline captures.
    var direct = req
    if req.systemPrompt.len > 0:
      direct.messages.add(BrokerMessage(role: "system", content: req.systemPrompt))
    direct.messages.add(BrokerMessage(role: "user", content: req.userPrompt))
    return runStructuredWithProvider(provider, config, direct)
  if req.messages.len > 0:
    return runStructuredWithProvider(provider, config, req)

  result.route = config.route
  result.model = config.model
  result.providerKind = config.provider
  result.providerProtocol = config.protocol
  result.structuredOutputMode = outputMode(config, req)
  let secrets = if config.apiKey.len > 0: @[config.apiKey] else: @[]
  let max429 =
    if req.options.maxRetries >= 0: req.options.maxRetries
    else: 2
  const BackoffMs = [150, 300, 600, 1200]
  try:
    silenceAgentConsole()
    applyGenerationBindingOptions(provider, req.binding)
    provider.options.maxRetries = 0
    var cfg = defaultConfig()
    cfg.enableTracing = false
    var reply: nimagent.RunResult
    var attempt = 0
    while true:
      if not req.options.cancel.isNil and req.options.cancel.requested:
        result.ok = false
        result.available = true
        result.status = "cancelled"
        result.code = "aborted"
        result.message = "BrokerPort send cancelled before provider call"
        result.costKnown = false
        result.costMicroUsd = "unknown"
        result.accountingKind = "unknown"
        result.costNote = "unknown (cancelled before send)"
        return
      try:
        var directCfg = cfg
        if req.systemPrompt.len > 0:
          directCfg.systemPrompt = req.systemPrompt
        let agent = nimagent.buildAgent("nf-broker",
          AgentOptions(provider: provider, config: directCfg,
            security: true, executionMode: emDirect))
        reply = agent.runSync(req.userPrompt)
        let rateLimited =
          (not (reply.status == rsCompleted and reply.text.len > 0)) and
          isRateLimit429(reply.code, reply.message)
        if rateLimited and attempt < max429:
          let delay = BackoffMs[min(attempt, BackoffMs.high)]
          sleep(delay)
          inc attempt
          continue
        break
      except CatchableError as e:
        if isRateLimit429("", e.msg) and attempt < max429:
          let delay = BackoffMs[min(attempt, BackoffMs.high)]
          sleep(delay)
          inc attempt
          continue
        raise
    result.available = true
    result.status = $reply.status
    result.code = reply.code
    result.message = redactSecrets(reply.message, secrets)
    result.rawText = redactSecrets(reply.text, secrets)
    if reply.status == rsCompleted:
      fillUsageAndCost(result, config, reply.usage)
    else:
      result.usageReported = reply.usage.isReported
      result.promptTokens = reply.usage.promptTokens
      result.completionTokens = reply.usage.completionTokens
      result.costKnown = false
      result.costMicroUsd = "unknown"
      result.accountingKind = "unknown"
      result.costNote = "unknown (provider execution did not complete)"

    result.ok = reply.status == rsCompleted and reply.text.len > 0
    if not result.ok and result.message.len == 0:
      result.message =
        if config.route == "local": "local model call did not complete with usable text"
        else: "API call did not complete with usable text"
  except CatchableError as e:
    result.ok = false
    result.available = false
    result.status = "failed"
    result.code = "provider_error"
    result.costKnown = false
    result.costMicroUsd = "unknown"
    result.accountingKind = "unknown"
    result.costNote = "unknown (provider error)"
    result.message = redactSecrets(e.msg, secrets)

proc runWithProvider(provider: LLMProvider; config: ProviderConfig;
                     req: BrokerRequest): BrokerResponse =
  var capture: PrivateBrokerCapture
  try:
    capture = startPrivateBrokerCapture(req, config.provider, config.model, config.apiKey,
      config.protocol, outputMode(config, req))
  except CatchableError:
    return BrokerResponse(ok: false, available: true, route: config.route,
      providerKind: config.provider, providerProtocol: config.protocol,
      structuredOutputMode: outputMode(config, req), model: config.model, status: "refused",
      code: "trace_unavailable", message: "private trace destination unavailable before send",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  defer: finishPrivateBrokerCapture(capture, result)
  result = runWithProviderUncaptured(provider, config, req)
  validateConsumerJson(result)

proc unavailable(config: ProviderConfig; code, message: string): BrokerResponse =
  BrokerResponse(ok: false, available: false, route: config.route,
    providerKind: config.provider, providerProtocol: config.protocol, model: config.model,
    status: "unavailable", code: code, message: message,
    costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
    costNote: "unknown (provider call not executed)")

method invoke*(b: NimAgentBrokerAdapter; req: BrokerRequest): BrokerResponse =
  if not req.directComposition.isNil:
    let admission = validateDirectRequestV1(req)
    if not admission.ok:
      return BrokerResponse(ok: false, available: true, status: "refused",
        code: "profile_admission_denied", message: admission.reason,
        costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  let config = resolveProviderConfig(req.binding)
  if config.errorCode.len > 0:
    return unavailable(config, config.errorCode, config.error)
  if not networkAllowedForEndpoint(config.baseUrl):
    return unavailable(config, "provider_unavailable",
      "network disabled (NIMFACTORY_ALLOW_NETWORK=0); " & config.provider & " API cannot be called")
  if config.requiresApiKey and config.apiKey.len == 0:
    let keyName = providerDefinition(config.provider)["key_env"].getStr
    return unavailable(config, "provider_unavailable", keyName &
      " unset (env or .keys); " & config.provider & " API cannot be called")
  if config.model.len == 0:
    return unavailable(config, "provider_configuration", "explicit model required for " & config.provider)
  if req.options.forceJson and config.jsonMode == "unsupported" and req.directComposition.isNil:
    return unavailable(config, "structured_output_unsupported",
      "provider has no native JSON mode; an admitted direct profile with consumer validation is required")
  # Normalize only after direct-profile admission. That admission still requires
  # forceJson for planner/reviser; transport fallback is explicit in the receipt.
  var request = req
  request.binding.provider = config.provider
  request.binding.model = config.model
  request.binding.baseUrl = config.baseUrl
  try:
    var provider: LLMProvider
    case config.protocol
    of "gemini":
      provider = newGeminiProvider(apiKey = config.apiKey, model = config.model, baseUrl = config.baseUrl)
    of "anthropic":
      # The pinned native SDK adds /v1/messages itself. Catalogue identity keeps
      # the API root /v1; both base spellings resolve to the same wire endpoint.
      let root = if config.baseUrl.endsWith("/v1"): config.baseUrl[0 ..< config.baseUrl.len - 3]
        else: config.baseUrl
      provider = newAnthropicProvider(apiKey = config.apiKey, model = config.model, baseUrl = root)
    of "ollama":
      provider = newOllamaProvider(apiKey = config.apiKey, model = config.model,
        baseUrl = config.baseUrl,
        temperature = (if req.binding.temperature > 0.0: req.binding.temperature else: 0.1))
    of "openai":
      if config.provider == "lmstudio":
        provider = newLMStudioProvider(apiKey = config.apiKey, model = config.model, baseUrl = config.baseUrl)
      elif config.provider == "llamacpp":
        provider = newLlamaCppProvider(apiKey = config.apiKey, model = config.model, baseUrl = config.baseUrl)
      else:
        provider = newOpenAIProvider(apiKey = config.apiKey, model = config.model, baseUrl = config.baseUrl)
    else:
      return unavailable(config, "unsupported_provider", "unsupported provider protocol")
    if provider of OllamaProvider:
      OllamaProvider(provider).maxRetries = 1 # SDK legacy sync interprets this as total attempts.
    # Unknown transport outcomes are not replayed by a default SDK retry policy.
    provider.options.maxRetries = 0
    return runWithProvider(provider, config, request)
  except CatchableError as e:
    result = unavailable(config, "provider_error", redactSecrets(e.msg, @[config.apiKey]))
    result.status = "failed"
    result.costNote = "unknown (provider error)"
