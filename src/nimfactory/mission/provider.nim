## Provider binding for planned API and local micro-patch roles.
## P2: delegates live LLM calls through BrokerPort (never imports external SDK).

import std/[os, json, strutils, tables, uri, monotimes, atomics]
import nimfactory/contracts/[ports, pricing, output_budget]
import ./context
import nimfactory/agents/direct_profile

type
  ProviderCallResult* = object
    ok*: bool
    available*: bool
    route*: string
    model*: string
    providerKind*: string
    rawText*: string
    status*: string
    code*: string
    message*: string
    promptTokens*: int
    completionTokens*: int
    cachedTokens*: int
    reasoningTokens*: int
    usageReported*: bool
    costKnown*: bool
    costMicroUsd*: string
    accountingKind*: string
    costNote*: string
    directProfileReceipt*: JsonNode ## admission and actual broker invocation, not business verdict

  ## Resolved model binding for a project role (planner / implementer / reviser / …).
  ## Precedence per field: role env → global env → provider defaults.
  RoleBinding* = object
    role*: string
    binding*: ModelBinding
    providerSource*: string   ## "role_env" | "global_env" | "default"
    modelSource*: string
    baseUrlSource*: string

const
  PlannedApiModel* = "gpt-4o-mini"
  PlannedApiProvider* = "openai"
  ## Live host key target (NIMFACTORY_MODEL / real_api). Offline fixtures may still
  ## name specific model strings for pricing tables; they must not hard-depend on this default.
  DefaultGeminiModel* = "gemini-3.8-flash"
  DefaultAnthropicModel* = "claude-3-5-haiku-latest"
  LocalMicroPatchModel* = "qwen2.5-coder:7b"
  ## Canonical project roles used by the pipeline (env suffix = uppercased).
  KnownProjectRoles* = ["planner", "implementer", "reviser", "recovery", "repair"]

var defaultBroker: BrokerPort = nil

proc registerDefaultBroker*(b: BrokerPort) =
  defaultBroker = b

proc getDefaultBroker*(): BrokerPort =
  defaultBroker

proc nonEmptyEnv(key, fallback: string): string =
  let v = getEnv(key).strip()
  if v.len > 0: v else: fallback

proc isLoopbackUrl*(rawUrl: string): bool =
  let u = rawUrl.strip()
  if u.len == 0:
    return false
  try:
    let parsed = parseUri(u)
    let host = parsed.hostname.strip().toLowerAscii()
    return host in ["127.0.0.1", "localhost", "::1", "[::1]", "0.0.0.0"]
  except CatchableError:
    return false

proc keysFileAllowed*(): bool =
  getEnv("NIMFACTORY_ALLOW_NETWORK") != "0" and
  getEnv("NIMFACTORY_DISABLE_KEYS_FILE") != "1"

proc loadKeysFileInMemory*(): Table[string, string] =
  ## Read `.keys` purely in memory (never calls putEnv, never logs/prints keys).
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

proc resolveApiKeyInMemory*(provider: string): string =
  let p = provider.strip().toLowerAscii()
  case p
  of "gemini":
    let g = getEnv("GEMINI_API_KEY").strip()
    if g.len > 0: return g
    let gg = getEnv("GOOGLE_API_KEY").strip()
    if gg.len > 0: return gg
    if keysFileAllowed():
      return loadKeysFileInMemory().getOrDefault("GEMINI_API_KEY", "")
  of "openai":
    let o = getEnv("OPENAI_API_KEY").strip()
    if o.len > 0: return o
    if keysFileAllowed():
      return loadKeysFileInMemory().getOrDefault("OPENAI_API_KEY", "")
  of "anthropic":
    let a = getEnv("ANTHROPIC_API_KEY").strip()
    if a.len > 0: return a
    if keysFileAllowed():
      return loadKeysFileInMemory().getOrDefault("ANTHROPIC_API_KEY", "")
  else:
    discard
  ""

proc defaultModelForProvider*(provider: string): string =
  case provider.strip().toLowerAscii()
  of "gemini": DefaultGeminiModel
  of "openai": PlannedApiModel
  of "anthropic": DefaultAnthropicModel
  of "ollama": "llama3.2"
  of "lmstudio", "llamacpp": "local-model"
  else: ""

proc defaultBaseUrlForProvider*(provider: string): string =
  case provider.strip().toLowerAscii()
  of "gemini":
    getEnv("GEMINI_BASE_URL").strip()
  of "openai":
    let b1 = getEnv("OPENAI_BASE_URL").strip()
    if b1.len > 0: b1 else: getEnv("OPENAI_API_BASE").strip()
  of "anthropic":
    getEnv("ANTHROPIC_BASE_URL").strip()
  of "ollama":
    nonEmptyEnv("OLLAMA_HOST", "http://localhost:11434")
  of "lmstudio":
    nonEmptyEnv("LMSTUDIO_HOST", "http://localhost:1234/v1")
  of "llamacpp":
    nonEmptyEnv("LLAMACPP_HOST", "http://localhost:8080")
  else:
    ""

proc resolvePlannedBinding*(): ModelBinding =
  ## Global planned binding: NIMFACTORY_PROVIDER / active key cascade → defaults.
  let envProv = getEnv("NIMFACTORY_PROVIDER").strip().toLowerAscii()
  let envModel = getEnv("NIMFACTORY_MODEL").strip()
  let envBase = getEnv("NIMFACTORY_BASE_URL").strip()

  proc pickModel(p: string): string =
    if envModel.len > 0: envModel else: defaultModelForProvider(p)
  proc pickBase(p: string): string =
    if envBase.len > 0: envBase else: defaultBaseUrlForProvider(p)

  if envProv.len > 0:
    return ModelBinding(
      provider: envProv,
      model: pickModel(envProv),
      baseUrl: pickBase(envProv)
    )

  let openaiBase = defaultBaseUrlForProvider("openai")
  if openaiBase.len > 0 and getEnv("OPENAI_API_KEY").strip().len > 0:
    return ModelBinding(
      provider: "openai",
      model: pickModel("openai"),
      baseUrl: (if envBase.len > 0: envBase else: openaiBase)
    )

  if getEnv("GEMINI_API_KEY").strip().len > 0 or getEnv("GOOGLE_API_KEY").strip().len > 0:
    return ModelBinding(
      provider: "gemini",
      model: pickModel("gemini"),
      baseUrl: pickBase("gemini")
    )
  if getEnv("OPENAI_API_KEY").strip().len > 0:
    return ModelBinding(
      provider: "openai",
      model: pickModel("openai"),
      baseUrl: pickBase("openai")
    )
  if getEnv("ANTHROPIC_API_KEY").strip().len > 0:
    return ModelBinding(
      provider: "anthropic",
      model: pickModel("anthropic"),
      baseUrl: pickBase("anthropic")
    )

  if keysFileAllowed():
    let keys = loadKeysFileInMemory()
    if keys.getOrDefault("GEMINI_API_KEY", "").len > 0:
      return ModelBinding(
        provider: "gemini",
        model: pickModel("gemini"),
        baseUrl: pickBase("gemini")
      )
    if keys.getOrDefault("OPENAI_API_KEY", "").len > 0:
      return ModelBinding(
        provider: "openai",
        model: pickModel("openai"),
        baseUrl: pickBase("openai")
      )
    if keys.getOrDefault("ANTHROPIC_API_KEY", "").len > 0:
      return ModelBinding(
        provider: "anthropic",
        model: pickModel("anthropic"),
        baseUrl: pickBase("anthropic")
      )

  ModelBinding(
    provider: "gemini",
    model: pickModel("gemini"),
    baseUrl: pickBase("gemini")
  )

proc normalizeRoleEnvToken*(role: string): string =
  ## `planner` → `PLANNER`; `implementer_recovery` → `IMPLEMENTER_RECOVERY`.
  result = ""
  for ch in role.strip():
    if ch in {'a'..'z', 'A'..'Z', '0'..'9'}:
      result.add(ch.toUpperAscii())
    elif ch in {'-', '.', '/', ' '}:
      if result.len == 0 or result[^1] != '_':
        result.add('_')
    elif ch == '_':
      if result.len == 0 or result[^1] != '_':
        result.add('_')
  while result.endsWith("_"):
    result.setLen(result.len - 1)

proc roleEnvKey*(role, field: string): string =
  ## `NIMFACTORY_ROLE_<ROLE>_<FIELD>` — field is PROVIDER | MODEL | BASE_URL.
  "NIMFACTORY_ROLE_" & normalizeRoleEnvToken(role) & "_" & field.strip().toUpperAscii()

proc resolveRoleBinding*(role: string): RoleBinding =
  ## Per-role binding with precedence: role env → global env → defaults.
  ## Role env keys: NIMFACTORY_ROLE_<ROLE>_{PROVIDER,MODEL,BASE_URL}.
  let roleName = role.strip()
  result.role = roleName
  let roleProv = getEnv(roleEnvKey(roleName, "PROVIDER")).strip().toLowerAscii()
  let roleModel = getEnv(roleEnvKey(roleName, "MODEL")).strip()
  let roleBase = getEnv(roleEnvKey(roleName, "BASE_URL")).strip()
  let globalProv = getEnv("NIMFACTORY_PROVIDER").strip().toLowerAscii()
  let globalModel = getEnv("NIMFACTORY_MODEL").strip()
  let globalBase = getEnv("NIMFACTORY_BASE_URL").strip()

  let planned = resolvePlannedBinding()
  result.binding = planned
  result.providerSource =
    if globalProv.len > 0: "global_env" else: "default"
  result.modelSource =
    if globalModel.len > 0: "global_env" else: "default"
  result.baseUrlSource =
    if globalBase.len > 0: "global_env" else: "default"

  if roleProv.len > 0:
    result.binding.provider = roleProv
    result.providerSource = "role_env"
    if roleModel.len == 0:
      if globalModel.len > 0:
        result.binding.model = globalModel
        result.modelSource = "global_env"
      else:
        result.binding.model = defaultModelForProvider(roleProv)
        result.modelSource = "default"
    if roleBase.len == 0:
      if globalBase.len > 0:
        result.binding.baseUrl = globalBase
        result.baseUrlSource = "global_env"
      else:
        result.binding.baseUrl = defaultBaseUrlForProvider(roleProv)
        result.baseUrlSource = "default"

  if roleModel.len > 0:
    result.binding.model = roleModel
    result.modelSource = "role_env"
  if roleBase.len > 0:
    result.binding.baseUrl = roleBase
    result.baseUrlSource = "role_env"

proc roleBindingToJson*(rb: RoleBinding): JsonNode =
  %*{
    "role": rb.role,
    "provider": rb.binding.provider,
    "model": rb.binding.model,
    "base_url": rb.binding.baseUrl,
    "provider_source": rb.providerSource,
    "model_source": rb.modelSource,
    "base_url_source": rb.baseUrlSource
  }

proc apiKeyPresent*(provider = ""): bool =
  let p = if provider.len > 0: provider else: resolvePlannedBinding().provider
  resolveApiKeyInMemory(p).len > 0

proc openaiKeyPresent*(): bool =
  resolveApiKeyInMemory("openai").len > 0

proc fromBrokerResponse(r: BrokerResponse): ProviderCallResult =
  ProviderCallResult(
    ok: r.ok,
    available: r.available,
    route: r.route,
    model: r.model,
    providerKind: r.providerKind,
    rawText: r.rawText,
    status: r.status,
    code: r.code,
    message: r.message,
    promptTokens: r.promptTokens,
    completionTokens: r.completionTokens,
    cachedTokens: r.cachedTokens,
    reasoningTokens: r.reasoningTokens,
    usageReported: r.usageReported,
    costKnown: r.costKnown,
    costMicroUsd: r.costMicroUsd,
    accountingKind: r.accountingKind,
    costNote: r.costNote
  )

proc budgetRoleFor*(role: string): string =
  ## Map RoleBinding / pipeline role hints onto Lot C output-budget roles.
  case role.strip().toLowerAscii()
  of "planner", "ask": "planner"
  of "reviser", "revise": "reviser"
  else: "implementer"

proc withEffectiveOutputBudget*(binding: ModelBinding; role = "implementer"): ModelBinding =
  ## Attach Lot C effective maxTokens when the caller left it unset.
  result = binding
  if result.maxTokens <= 0:
    result.maxTokens = providerMaxOutputTokens(result.provider, budgetRoleFor(role))

var directAttemptSeq: Atomic[int]

proc invokeProfiledDirect(b: BrokerPort; req: BrokerRequest; profileId, mandate: string): ProviderCallResult =
  var request = req
  if request.attemptId.len == 0:
    request.attemptId = "direct-" & $getMonoTime().ticks & "-" & $(directAttemptSeq.fetchAdd(1) + 1)
  if request.budgetScope.len == 0: request.budgetScope = "default"
  let admission = prepareDirectRequestV1(request, profileId, mandate)
  if not admission.ok:
    return ProviderCallResult(ok: false, available: true, status: "refused",
      code: "profile_admission_denied", message: admission.reason,
      model: request.binding.model, providerKind: request.binding.provider,
      costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      directProfileReceipt: admission.receipt)
  let response = b.invoke(request)
  result = fromBrokerResponse(response)
  result.directProfileReceipt = admission.receipt
  result.directProfileReceipt["broker_invoked"] = %true
  result.directProfileReceipt["attempt_id"] = %request.attemptId
  # The direct route cannot use an assistant tool request as a valid result.
  # Do not discard already incurred cost or usage when refusing it.
  if response.toolCalls.len > 0:
    result.ok = false
    result.code = "direct_tool_response_denied"
    result.status = "refused"
    result.message = "Direct profile received a tool call; no execution permitted"
  elif response.finishReason.strip.toLowerAscii in ["length", "max_tokens", "max_output_tokens", "model_context_window_exceeded"]:
    result.ok = false
    result.code = "output_truncated"
    result.status = "partial"
    result.message = "Provider output truncated"

proc callPlannedApi*(ctx: MissionContext; broker: BrokerPort = nil;
                     role = ""; bindingOverride = ModelBinding();
                     profileId = ""; attemptId = ""; budgetScope = ""; mandateRef = ""): ProviderCallResult =
  ## Planned binding: optional role → RoleBinding; else NIMFACTORY_PROVIDER / key cascade.
  ## `bindingOverride` (non-empty provider) wins over role/global resolution.
  ## Lot C: always send an effective output budget (maxTokens) to the provider.
  var binding =
    if bindingOverride.provider.strip().len > 0: bindingOverride
    elif role.strip().len > 0: resolveRoleBinding(role).binding
    else: resolvePlannedBinding()
  binding = withEffectiveOutputBudget(binding, role)
  let prov = binding.provider
  let isLocal = prov in ["ollama", "lmstudio", "llamacpp"]
  result.route = if isLocal: "local" else: "api"
  result.providerKind = prov
  result.model = binding.model
  result.costKnown = isLocal
  result.costMicroUsd = if isLocal: "0" else: "unknown"
  result.accountingKind = if isLocal: "reported" else: "unknown"
  result.costNote =
    if isLocal: "local " & prov & "; provider_cost_microusd = 0"
    else: "unknown (call not executed)"

  var activeSecret = ""
  if not isLocal:
    activeSecret = resolveApiKeyInMemory(prov)
    if activeSecret.len == 0:
      result.ok = false
      result.available = false
      result.status = "unavailable"
      result.code = "provider_unavailable"
      result.message =
        prov & " API key unset (env or .keys); planned API cannot be called"
      return
    if getEnv("NIMFACTORY_ALLOW_NETWORK") == "0" and not isLoopbackUrl(binding.baseUrl):
      result.ok = false
      result.available = false
      result.status = "unavailable"
      result.code = "provider_unavailable"
      result.message =
        "network disabled (NIMFACTORY_ALLOW_NETWORK=0); planned API cannot be called"
      return

  let b = if not broker.isNil: broker else: defaultBroker
  if b.isNil:
    result.ok = false
    result.available = false
    result.status = "unavailable"
    result.code = "broker_not_configured"
    result.message = "no BrokerPort registered for planned API call"
    return
  let req = BrokerRequest(
    binding: binding,
    systemPrompt: ctx.systemPrompt,
    userPrompt: ctx.userPrompt, attemptId: attemptId, budgetScope: budgetScope
  )
  let selectedProfile = if profileId.len > 0: profileId else: directProfileForRoleV1(role)
  result = invokeProfiledDirect(b, req, selectedProfile,
    (if mandateRef.len > 0: mandateRef else: "mission/" & selectedProfile))
  let extras = if activeSecret.len > 0: @[activeSecret] else: @[]
  result.message = redactSecrets(result.message, extras)
  result.rawText = redactSecrets(result.rawText, extras)

proc callLocalMicroPatch*(ctx: MissionContext;
                          model = LocalMicroPatchModel;
                          baseUrl = "";
                          broker: BrokerPort = nil): ProviderCallResult =
  ## Local route for the bounded micro-patch sub-mission via BrokerPort.
  result.route = "local"
  result.providerKind = "ollama"
  result.model = model
  result.costKnown = true
  result.costMicroUsd = "0"
  result.accountingKind = "reported"
  result.costNote = "local ollama; provider_cost_microusd = 0"
  let b = if not broker.isNil: broker else: defaultBroker
  if b.isNil:
    result.ok = false
    result.available = false
    result.status = "unavailable"
    result.code = "broker_not_configured"
    result.message = "no BrokerPort registered for local model call"
    return
  let url = if baseUrl.len > 0: baseUrl else: nonEmptyEnv("OLLAMA_HOST", "http://localhost:11434")
  var binding = withEffectiveOutputBudget(ModelBinding(
    provider: "ollama",
    model: model,
    baseUrl: url,
    temperature: 0.1
  ), "implementer")
  let req = BrokerRequest(
    binding: binding,
    systemPrompt: ctx.systemPrompt,
    userPrompt: ctx.userPrompt
  )
  invokeProfiledDirect(b, req, "direct", "mission/local-micro-patch")

proc providerToJson*(r: ProviderCallResult): JsonNode =
  %*{
    "ok": r.ok,
    "available": r.available,
    "route": r.route,
    "model": r.model,
    "provider_kind": r.providerKind,
    "status": r.status,
    "code": r.code,
    "message": r.message,
    "raw_text": r.rawText,
    "prompt_tokens": r.promptTokens,
    "completion_tokens": r.completionTokens,
    "cached_tokens": r.cachedTokens,
    "reasoning_tokens": r.reasoningTokens,
    "usage_reported": r.usageReported,
    "cost_known": r.costKnown,
    "cost_microusd": (if r.costMicroUsd.len > 0: r.costMicroUsd else: "unknown"),
    "accounting_kind": (if r.accountingKind.len > 0: r.accountingKind else: "unknown"),
    "cost_note": r.costNote,
    "direct_profile_admission": (if r.directProfileReceipt.isNil: newJNull() else: r.directProfileReceipt)
  }
