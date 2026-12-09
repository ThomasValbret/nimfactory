## NimAgent BrokerPort adapter (P2: sole boundary invoking NimAgent providers).
## Supports Gemini, OpenAI (+ OPENAI_BASE_URL/OPENAI_API_BASE), Anthropic,
## Ollama (+ OLLAMA_HOST), LM Studio (+ LMSTUDIO_HOST), and llama.cpp (+ LLAMACPP_HOST).

import std/[os, strutils, tables, options, uri]
import nimagent
import ../../contracts/[ports, pricing]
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

proc nonEmptyEnv(key, fallback: string): string =
  let v = getEnv(key).strip()
  if v.len > 0: v else: fallback

proc isLoopbackUrl(rawUrl: string): bool =
  let u = rawUrl.strip()
  if u.len == 0:
    return false
  try:
    let parsed = parseUri(u)
    let host = parsed.hostname.strip().toLowerAscii()
    return host in ["127.0.0.1", "localhost", "::1", "[::1]", "0.0.0.0"]
  except CatchableError:
    return false

proc keysFileAllowed(): bool =
  getEnv("NIMFACTORY_ALLOW_NETWORK") != "0" and
  getEnv("NIMFACTORY_DISABLE_KEYS_FILE") != "1"

proc loadKeysFromFileInMemory(): Table[string, string] =
  result = initTable[string, string]()
  if not keysFileAllowed():
    return
  let overridePath = getEnv("NIMFACTORY_KEYS_FILE").strip()
  let candidates =
    if overridePath.len > 0: @[overridePath]
    else: @[getCurrentDir() / ".keys", getCurrentDir() / ".keys" / "api_provider_key"]
  for path in candidates:
    try:
      if fileExists(path):
        let parsed = parseKeysContent(readFile(path))
        for k, v in parsed:
          if not result.hasKey(k):
            result[k] = v
        if result.len > 0:
          break
    except CatchableError:
      discard

proc resolveKeyInMemory(provider: string): string =
  case provider
  of "gemini":
    let g = getEnv("GEMINI_API_KEY").strip()
    if g.len > 0: return g
    let gg = getEnv("GOOGLE_API_KEY").strip()
    if gg.len > 0: return gg
    if keysFileAllowed():
      return loadKeysFromFileInMemory().getOrDefault("GEMINI_API_KEY", "")
  of "openai":
    let o = getEnv("OPENAI_API_KEY").strip()
    if o.len > 0: return o
    if keysFileAllowed():
      return loadKeysFromFileInMemory().getOrDefault("OPENAI_API_KEY", "")
  of "anthropic":
    let a = getEnv("ANTHROPIC_API_KEY").strip()
    if a.len > 0: return a
    if keysFileAllowed():
      return loadKeysFromFileInMemory().getOrDefault("ANTHROPIC_API_KEY", "")
  else:
    discard
  ""

proc inferDefaultProvider(): string =
  let envProv = getEnv("NIMFACTORY_PROVIDER").strip().toLowerAscii()
  if envProv.len > 0:
    return envProv
  if (getEnv("OPENAI_BASE_URL").strip().len > 0 or
      getEnv("OPENAI_API_BASE").strip().len > 0) and
      getEnv("OPENAI_API_KEY").strip().len > 0:
    return "openai"
  if getEnv("GEMINI_API_KEY").strip().len > 0 or
     getEnv("GOOGLE_API_KEY").strip().len > 0:
    return "gemini"
  if getEnv("OPENAI_API_KEY").strip().len > 0:
    return "openai"
  if getEnv("ANTHROPIC_API_KEY").strip().len > 0:
    return "anthropic"
  if keysFileAllowed():
    let keys = loadKeysFromFileInMemory()
    if keys.getOrDefault("GEMINI_API_KEY", "").len > 0: return "gemini"
    if keys.getOrDefault("OPENAI_API_KEY", "").len > 0: return "openai"
    if keys.getOrDefault("ANTHROPIC_API_KEY", "").len > 0: return "anthropic"
  "gemini"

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

proc applyGenerationBindingOptions(provider: LLMProvider; binding: ModelBinding) =
  if binding.temperature > 0.0:
    provider.options.temperature = some(binding.temperature)
  if binding.maxTokens > 0:
    provider.options.maxTokens = some(binding.maxTokens)
  if openaiNeedsMaxCompletionTokens(binding.model):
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
  if openaiNeedsMaxCompletionTokens(req.binding.model):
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

proc fillUsageAndCost(
    result: var BrokerResponse;
    provKind, effModel: string;
    usage: TokenUsage
) =
  let hasUsage =
    usage.isReported or
    usage.promptTokens > 0 or
    usage.completionTokens > 0 or
    usage.totalTokens > 0
  result.usageReported = hasUsage
  if hasUsage:
    result.promptTokens = usage.promptTokens
    result.completionTokens = usage.completionTokens
    result.cachedTokens = usage.cacheTokens
    result.reasoningTokens = usage.reasoningTokens
  if provKind in ["ollama", "lmstudio", "llamacpp"]:
    result.costKnown = true
    result.costMicroUsd = "0"
    result.accountingKind = "reported"
    result.costNote = "local " & provKind & "; provider_cost_microusd = 0"
  elif hasUsage:
    let est = estimateCostMicroUsd(
      provKind, effModel,
      result.promptTokens, result.completionTokens, result.cachedTokens
    )
    if est.known:
      result.costKnown = true
      result.costMicroUsd = $est.microUsd
      result.accountingKind = est.accountingKind
      result.costNote = "estimated " & provKind & "/" & effModel &
                        " cost_microusd = " & $est.microUsd
    else:
      result.costKnown = false
      result.costMicroUsd = "unknown"
      result.accountingKind = "unknown"
      result.costNote = "unknown (unlisted model pricing)"
  else:
    result.costKnown = false
    result.costMicroUsd = "unknown"
    result.accountingKind = "unknown"
    result.costNote = "unknown (usage not reported)"

proc runStructuredWithProvider(
    provider: LLMProvider;
    provKind, effModel, route, apiKey: string;
    req: BrokerRequest
): BrokerResponse =
  ## Native structured path: messages + toolsSchema + per-request options.
  ## Does not flatten turns into two strings and does not nest a tool-less agent.
  result.route = route
  result.model = effModel
  result.providerKind = provKind
  result.structured = true
  let secrets = if apiKey.len > 0: @[apiKey] else: @[]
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
      msgs, req.toolsSchema, req.options.forceJson, opts)
    result.available = true
    result.status = "rsCompleted"
    result.code = ""
    result.message = ""
    result.rawText = redactSecrets(reply.content, secrets)
    result.finishReason = reply.finishReason
    for tc in reply.toolCalls:
      result.toolCalls.add(BrokerToolCall(
        id: tc.id, name: tc.name, arguments: tc.arguments))
    fillUsageAndCost(result, provKind, effModel, reply.usage)
    result.ok = reply.content.len > 0 or reply.toolCalls.len > 0
    if not result.ok and result.message.len == 0:
      result.message =
        if route == "local": "local model call did not complete with usable text"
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
    provKind, effModel, route, apiKey: string;
    req: BrokerRequest
): BrokerResponse =
  if not req.directComposition.isNil:
    # Single native provider.generate call, not the legacy agent/retry loop.
    # Preserve legacy prompt fields for BrokerPort clients and offline captures.
    var direct = req
    if req.systemPrompt.len > 0:
      direct.messages.add(BrokerMessage(role: "system", content: req.systemPrompt))
    direct.messages.add(BrokerMessage(role: "user", content: req.userPrompt))
    return runStructuredWithProvider(provider, provKind, effModel, route, apiKey, direct)
  if req.messages.len > 0:
    return runStructuredWithProvider(provider, provKind, effModel, route, apiKey, req)

  result.route = route
  result.model = effModel
  result.providerKind = provKind
  let secrets = if apiKey.len > 0: @[apiKey] else: @[]
  let max429 =
    if req.options.maxRetries >= 0: req.options.maxRetries
    else: 2
  const BackoffMs = [150, 300, 600, 1200]
  try:
    silenceAgentConsole()
    applyGenerationBindingOptions(provider, req.binding)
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
    fillUsageAndCost(result, provKind, effModel, reply.usage)

    result.ok = reply.status == rsCompleted and reply.text.len > 0
    if not result.ok and result.message.len == 0:
      result.message =
        if route == "local": "local model call did not complete with usable text"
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

proc runWithProvider(
    provider: LLMProvider; provKind, effModel, route, apiKey: string;
    req: BrokerRequest): BrokerResponse =
  var capture: PrivateBrokerCapture
  try:
    capture = startPrivateBrokerCapture(req, provKind, effModel, apiKey)
  except CatchableError:
    return BrokerResponse(ok: false, available: true, route: route,
      providerKind: provKind, model: effModel, status: "refused",
      code: "trace_unavailable", message: "private trace destination unavailable before send",
      costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  defer: finishPrivateBrokerCapture(capture, result)
  result = runWithProviderUncaptured(provider, provKind, effModel, route, apiKey, req)

method invoke*(b: NimAgentBrokerAdapter; req: BrokerRequest): BrokerResponse =
  if not req.directComposition.isNil:
    let admission = validateDirectRequestV1(req)
    if not admission.ok:
      return BrokerResponse(ok: false, available: true, status: "refused",
        code: "profile_admission_denied", message: admission.reason,
        costKnown: true, costMicroUsd: "0", accountingKind: "reported")
  let prov =
    if req.binding.provider.strip().len > 0:
      req.binding.provider.strip().toLowerAscii()
    else:
      inferDefaultProvider()

  case prov
  of "gemini":
    let effModel =
      if req.binding.model.strip().len > 0: req.binding.model.strip()
      else: nonEmptyEnv("NIMFACTORY_MODEL", "gemini-3.8-flash") # align mission/provider.DefaultGeminiModel
    let apiKey = resolveKeyInMemory("gemini")
    let effBaseUrl =
      if req.binding.baseUrl.strip().len > 0: req.binding.baseUrl.strip()
      elif getEnv("GEMINI_BASE_URL").strip().len > 0: getEnv("GEMINI_BASE_URL").strip()
      else: defaultGeminiBaseUrlForKey(apiKey)
    if apiKey.len == 0:
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "gemini",
        status: "unavailable", code: "provider_unavailable",
        message: "GEMINI_API_KEY unset (env or .keys); gemini API cannot be called",
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (provider unavailable)"
      )
    if getEnv("NIMFACTORY_ALLOW_NETWORK") == "0" and not isLoopbackUrl(effBaseUrl):
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "gemini",
        status: "unavailable", code: "provider_unavailable",
        message: "network disabled (NIMFACTORY_ALLOW_NETWORK=0); gemini API cannot be called",
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (network disabled)"
      )
    try:
      let provider = newGeminiProvider(apiKey = apiKey, model = effModel, baseUrl = effBaseUrl)
      return runWithProvider(provider, "gemini", effModel, "api", apiKey, req)
    except CatchableError as e:
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "gemini",
        status: "failed", code: "provider_error",
        message: redactSecrets(e.msg, @[apiKey]),
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (provider init error)"
      )

  of "openai":
    let effModel =
      if req.binding.model.strip().len > 0: req.binding.model.strip()
      else: nonEmptyEnv("NIMFACTORY_MODEL", "gpt-4o-mini")
    let effBaseUrl =
      if req.binding.baseUrl.strip().len > 0: req.binding.baseUrl.strip()
      elif getEnv("OPENAI_BASE_URL").strip().len > 0: getEnv("OPENAI_BASE_URL").strip()
      elif getEnv("OPENAI_API_BASE").strip().len > 0: getEnv("OPENAI_API_BASE").strip()
      else: "https://api.openai.com/v1"
    let apiKey = resolveKeyInMemory("openai")
    if apiKey.len == 0:
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "openai",
        status: "unavailable", code: "provider_unavailable",
        message: "OPENAI_API_KEY unset (env or .keys); openai API cannot be called",
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (provider unavailable)"
      )
    if getEnv("NIMFACTORY_ALLOW_NETWORK") == "0" and not isLoopbackUrl(effBaseUrl):
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "openai",
        status: "unavailable", code: "provider_unavailable",
        message: "network disabled (NIMFACTORY_ALLOW_NETWORK=0); openai API cannot be called",
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (network disabled)"
      )
    try:
      let provider = newOpenAIProvider(apiKey = apiKey, model = effModel, baseUrl = effBaseUrl)
      return runWithProvider(provider, "openai", effModel, "api", apiKey, req)
    except CatchableError as e:
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "openai",
        status: "failed", code: "provider_error",
        message: redactSecrets(e.msg, @[apiKey]),
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (provider init error)"
      )

  of "anthropic":
    let effModel =
      if req.binding.model.strip().len > 0: req.binding.model.strip()
      else: nonEmptyEnv("NIMFACTORY_MODEL", "claude-3-5-haiku-latest")
    let effBaseUrl =
      if req.binding.baseUrl.strip().len > 0: req.binding.baseUrl.strip()
      elif getEnv("ANTHROPIC_BASE_URL").strip().len > 0: getEnv("ANTHROPIC_BASE_URL").strip()
      else: "https://api.anthropic.com"
    let apiKey = resolveKeyInMemory("anthropic")
    if apiKey.len == 0:
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "anthropic",
        status: "unavailable", code: "provider_unavailable",
        message: "ANTHROPIC_API_KEY unset (env or .keys); anthropic API cannot be called",
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (provider unavailable)"
      )
    if getEnv("NIMFACTORY_ALLOW_NETWORK") == "0" and not isLoopbackUrl(effBaseUrl):
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "anthropic",
        status: "unavailable", code: "provider_unavailable",
        message: "network disabled (NIMFACTORY_ALLOW_NETWORK=0); anthropic API cannot be called",
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (network disabled)"
      )
    try:
      let provider = newAnthropicProvider(apiKey = apiKey, model = effModel, baseUrl = effBaseUrl)
      return runWithProvider(provider, "anthropic", effModel, "api", apiKey, req)
    except CatchableError as e:
      return BrokerResponse(
        ok: false, available: false, route: "api",
        model: effModel, providerKind: "anthropic",
        status: "failed", code: "provider_error",
        message: redactSecrets(e.msg, @[apiKey]),
        costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
        costNote: "unknown (provider init error)"
      )

  of "ollama":
    let effModel =
      if req.binding.model.strip().len > 0: req.binding.model.strip()
      else: "llama3.2"
    let effBaseUrl =
      if req.binding.baseUrl.strip().len > 0: req.binding.baseUrl.strip()
      else: nonEmptyEnv("OLLAMA_HOST", "http://localhost:11434")
    let temp =
      if req.binding.temperature > 0.0: req.binding.temperature
      else: 0.1
    let apiKey = getEnv("OLLAMA_API_KEY", "").strip()
    try:
      let provider = newOllamaProvider(
        baseUrl = effBaseUrl,
        model = effModel,
        apiKey = apiKey,
        temperature = temp
      )
      return runWithProvider(provider, "ollama", effModel, "local", apiKey, req)
    except CatchableError as e:
      return BrokerResponse(
        ok: false, available: false, route: "local",
        model: effModel, providerKind: "ollama",
        status: "failed", code: "provider_error",
        message: redactSecrets(e.msg, @[apiKey]),
        costKnown: true, costMicroUsd: "0", accountingKind: "reported",
        costNote: "local ollama; provider_cost_microusd = 0"
      )

  of "lmstudio":
    let effModel =
      if req.binding.model.strip().len > 0: req.binding.model.strip()
      else: "local-model"
    let effBaseUrl =
      if req.binding.baseUrl.strip().len > 0: req.binding.baseUrl.strip()
      else: nonEmptyEnv("LMSTUDIO_HOST", "http://localhost:1234/v1")
    let apiKey = getEnv("LMSTUDIO_API_KEY", "").strip()
    try:
      let provider = newLMStudioProvider(
        baseUrl = effBaseUrl,
        model = effModel,
        apiKey = apiKey
      )
      return runWithProvider(provider, "lmstudio", effModel, "local", apiKey, req)
    except CatchableError as e:
      return BrokerResponse(
        ok: false, available: false, route: "local",
        model: effModel, providerKind: "lmstudio",
        status: "failed", code: "provider_error",
        message: redactSecrets(e.msg, @[apiKey]),
        costKnown: true, costMicroUsd: "0", accountingKind: "reported",
        costNote: "local lmstudio; provider_cost_microusd = 0"
      )

  of "llamacpp":
    let effModel =
      if req.binding.model.strip().len > 0: req.binding.model.strip()
      else: "local-model"
    let effBaseUrl =
      if req.binding.baseUrl.strip().len > 0: req.binding.baseUrl.strip()
      else: nonEmptyEnv("LLAMACPP_HOST", "http://localhost:8080")
    let apiKey = getEnv("LLAMACPP_API_KEY", "").strip()
    try:
      let provider = newLlamaCppProvider(
        baseUrl = effBaseUrl,
        model = effModel,
        apiKey = apiKey
      )
      return runWithProvider(provider, "llamacpp", effModel, "local", apiKey, req)
    except CatchableError as e:
      return BrokerResponse(
        ok: false, available: false, route: "local",
        model: effModel, providerKind: "llamacpp",
        status: "failed", code: "provider_error",
        message: redactSecrets(e.msg, @[apiKey]),
        costKnown: true, costMicroUsd: "0", accountingKind: "reported",
        costNote: "local llamacpp; provider_cost_microusd = 0"
      )

  else:
    result.route = prov
    result.model = req.binding.model
    result.providerKind = prov
    result.ok = false
    result.available = false
    result.status = "failed"
    result.code = "unsupported_provider"
    result.costKnown = false
    result.costMicroUsd = "unknown"
    result.accountingKind = "unknown"
    result.costNote = "unknown (unsupported provider)"
    result.message = "unsupported provider: " & prov
