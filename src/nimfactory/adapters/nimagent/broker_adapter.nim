## NimAgent BrokerPort adapter (P2: sole boundary invoking NimAgent providers).
## Provider billing identity is separate from the SDK transport dialect.
## Native Ollama Cloud and named OpenAI-compatible suppliers share this boundary.

import std/[os, strutils, options, json, times]
import nimagent
import nimagent/normalization/normalizer as sdkNormalization
import nimagent/validation/json_schema as sdkJsonSchema
import ../../contracts/[ports, pricing, provider_catalog, validate]
import ../../contracts/canonical as factoryCanonical
import ../../configuration/providers
import ../../agents/direct_profile
import ./private_trace
import ./generation_adapter
import ./structured_schema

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
  let hasUsage = usage.isReported
  result.usageReported = hasUsage
  var presence = newJArray()
  var counters = newJObject()
  for item in [(ucInput, "input_tokens", usage.promptTokens),
               (ucOutput, "output_tokens", usage.completionTokens),
               (ucTotal, "total_tokens", usage.totalTokens),
               (ucCache, "cached_tokens", usage.cacheTokens),
               (ucReasoning, "reasoning_tokens", usage.reasoningTokens)]:
    if usage.hasCounter(item[0]):
      presence.add(%item[1])
      counters[item[1]] = %item[2]
  let complete = usage.hasCounter(ucInput) and usage.hasCounter(ucOutput)
  result.usageReceipt = %*{"schema": "nimfactory.provider-usage/0.1",
    "reported": hasUsage, "counter_presence": presence, "counters": counters,
    "complete_for_token_quote": complete}
  if hasUsage:
    result.promptTokens = usage.promptTokens
    result.completionTokens = usage.completionTokens
    result.cachedTokens = usage.cacheTokens
    result.reasoningTokens = usage.reasoningTokens
  let quote = if complete or config.localOnly:
      quoteResolvedCost(config, result.promptTokens, result.completionTokens, result.cachedTokens)
    else: unknownQuote(if hasUsage: "usage_incomplete_for_price" else: "usage_not_reported")
  result.costKnown = quote.costKnown
  result.costMicroUsd = quote.costMicroUsd
  result.accountingKind = quote.accountingKind
  result.costNote = quote.costNote

proc normalizeProviderText(result: var BrokerResponse; req: BrokerRequest;
                           generation: ResolvedGeneration) =
  result.normalizedText = result.rawText
  if not result.ok or result.toolCalls.len > 0 or generation.outputMode == "text": return
  var rules = newJArray()
  var refusal = ""
  if generation.finalNormalizationProfile == "json.fence/1":
    var policy = sdkNormalization.defaultNormalization()
    policy.removeRule("git.terminal-lf")
    let adjusted = normalizeWithSchema(policy,
      ToolCall(id: req.attemptId, name: "factory_final", arguments: result.rawText),
      generation.consumerSchema)
    refusal = adjusted.refusal
    if refusal.len == 0: result.normalizedText = adjusted.arguments
    for r in adjusted.receipts: rules.add(r)
  else:
    try:
      let parsed = parseJsonStrict(result.rawText)
      if parsed.kind != JObject or schemaValueSafetyError(parsed, generation.consumerSchema).len > 0 or
          sdkJsonSchema.validateToolArguments(parsed, generation.consumerSchema).len > 0:
        refusal = "invalid_structured_result"
    except CatchableError:
      refusal = "invalid_structured_result"
  result.normalizationReceipt = %*{"schema": "nimfactory.provider-normalization/0.1",
    "profile": generation.finalNormalizationProfile, "rules": rules,
    "changed": result.normalizedText != result.rawText, "accepted": refusal.len == 0,
    "reason": refusal, "input_bytes": result.rawText.len, "output_bytes": result.normalizedText.len,
    "raw_sha256": factoryCanonical.sha256Hex(result.rawText),
    "normalized_sha256": factoryCanonical.sha256Hex(result.normalizedText)}
  if refusal.len > 0:
    # Refusal after a completed generation never discards its usage or charge.
    result.ok = false
    result.status = "refused"
    result.code = "structured_output_invalid"
    result.message = "provider text does not satisfy the explicit structured-result contract"

proc runStructuredWithProvider(
    provider: LLMProvider;
    config: ProviderConfig;
    req: BrokerRequest;
    generation: ResolvedGeneration
): BrokerResponse =
  ## Native structured path: messages + toolsSchema + per-request options.
  ## Does not flatten turns into two strings and does not nest a tool-less agent.
  result.route = config.route
  result.model = config.model
  result.providerKind = config.provider
  result.providerProtocol = config.protocol
  result.structuredOutputMode = generation.outputMode
  result.executionReceipt = generation.receipt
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
    let msgs = brokerMessagesToSdk(req.messages)
    let opts = snapshotGenerationOptions(generation.options)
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
      result.code = "empty_response"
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
  var generation: ResolvedGeneration
  try:
    generation = resolveGeneration(provider, config, req)
  except CatchableError:
    return BrokerResponse(ok: false, available: true, route: config.route,
      providerKind: config.provider, providerProtocol: config.protocol, model: config.model,
      status: "refused", code: "generation_options_invalid",
      message: "generation configuration could not be resolved before send",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  if not generation.ok:
    return BrokerResponse(ok: false, available: true, route: config.route,
      providerKind: config.provider, providerProtocol: config.protocol, model: config.model,
      status: "refused", code: generation.code, message: generation.message,
      executionReceipt: generation.receipt, costKnown: true, costMicroUsd: "0",
      accountingKind: "reported", costNote: "no provider send occurred")
  var capture: PrivateBrokerCapture
  try:
    capture = startPrivateBrokerCapture(req, config.provider, config.model, config.apiKey,
      config.protocol, generation.outputMode, generation.receipt)
  except CatchableError:
    return BrokerResponse(ok: false, available: true, route: config.route,
      providerKind: config.provider, providerProtocol: config.protocol,
      structuredOutputMode: generation.outputMode, model: config.model, status: "refused",
      executionReceipt: generation.receipt,
      code: "trace_unavailable", message: "private trace destination unavailable before send",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  defer: finishPrivateBrokerCapture(capture, result)
  # Every route now uses exactly one request-scoped SDK generate call. Legacy
  # prompt fields are translated to messages without an additional agent/retry loop.
  var request = req
  if request.messages.len == 0:
    if req.systemPrompt.len > 0:
      request.messages.add(BrokerMessage(role: "system", content: req.systemPrompt))
    request.messages.add(BrokerMessage(role: "user", content: req.userPrompt))
  result = runStructuredWithProvider(provider, config, request, generation)
  normalizeProviderText(result, req, generation)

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
  # Preserve the caller's selection for the requested/effective receipt. The
  # provider constructor and transport always use the validated effective config.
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
    return runWithProvider(provider, config, req)
  except CatchableError as e:
    result = unavailable(config, "provider_error", redactSecrets(e.msg, @[config.apiKey]))
    result.status = "failed"
    result.costNote = "unknown (provider error)"
