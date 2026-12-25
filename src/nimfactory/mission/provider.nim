## Provider binding for planned API and local micro-patch roles.
## P2: delegates live LLM calls through BrokerPort (never imports external SDK).

import std/[os, json, strutils, tables, monotimes, atomics, options]
import nimfactory/contracts/[ports, pricing, output_budget, provider_catalog]
import nimfactory/contracts/canonical as canonical
import nimfactory/configuration/providers as configuredProviders
import ./context
import nimfactory/agents/direct_profile

type
  ProviderCallResult* = object
    ok*: bool
    available*: bool
    route*: string
    model*: string
    providerKind*: string
    providerProtocol*: string
    structuredOutputMode*: string
    rawText*: string
    providerRawText*: string ## original provider text retained when consumer normalization is enabled
    executionReceipt*: JsonNode
    normalizationReceipt*: JsonNode
    usageReceipt*: JsonNode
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

proc isLoopbackUrl*(rawUrl: string): bool =
  configuredProviders.isLoopbackUrl(rawUrl)

proc keysFileAllowed*(): bool =
  configuredProviders.keysFileAllowed()

proc loadKeysFileInMemory*(): Table[string, string] =
  configuredProviders.loadKeysFileInMemory()

proc resolveApiKeyInMemory*(provider: string): string =
  configuredProviders.resolveApiKeyInMemory(provider)

proc defaultModelForProvider*(provider: string): string =
  configuredProviders.defaultModelForProvider(provider)

proc defaultBaseUrlForProvider*(provider: string): string =
  configuredProviders.defaultBaseUrlForProvider(provider)

proc resolvePlannedBinding*(): ModelBinding =
  configuredProviders.resolvePlannedBinding()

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
  result.binding.generation = configuredProviders.configuredGenerationOptions(
    roleEnvKey(roleName, "GENERATION_OPTIONS"))
  result.providerSource =
    if globalProv.len > 0: "global_env" else: "default"
  result.modelSource =
    if globalModel.len > 0: "global_env" else: "default"
  result.baseUrlSource =
    if globalBase.len > 0: "global_env" else: "default"

  if roleProv.len > 0:
    result.binding.provider = normalizeProvider(roleProv)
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
    "base_url_source": rb.baseUrlSource,
    "generation": providerExecutionOptionsToJson(rb.binding.generation)
  }

proc apiKeyPresent*(provider = ""): bool =
  let p = if provider.len > 0: provider else: resolvePlannedBinding().provider
  resolveApiKeyInMemory(p).len > 0

proc openaiKeyPresent*(): bool =
  resolveApiKeyInMemory("openai").len > 0

proc fromBrokerResponse(r: BrokerResponse): ProviderCallResult =
  result = ProviderCallResult(
    ok: r.ok,
    available: r.available,
    route: r.route,
    model: r.model,
    providerKind: r.providerKind,
    providerProtocol: r.providerProtocol,
    structuredOutputMode: r.structuredOutputMode,
    rawText: r.rawText,
    providerRawText: r.rawText,
    executionReceipt: r.executionReceipt,
    normalizationReceipt: r.normalizationReceipt,
    usageReceipt: r.usageReceipt,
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
  let receipt = r.normalizationReceipt
  if receipt != nil and receipt{"profile"}.getStr == "json.fence/1":
    var valid = false
    try:
      valid = receipt{"schema"}.getStr == "nimfactory.provider-normalization/0.1" and
        receipt{"changed"}.getBool == (r.rawText != r.normalizedText) and
        receipt{"raw_sha256"}.getStr == canonical.sha256Hex(r.rawText) and
        receipt{"normalized_sha256"}.getStr == canonical.sha256Hex(r.normalizedText)
    except CatchableError: discard
    if not valid:
      result.ok = false
      result.status = "refused"
      result.code = "normalization_receipt_invalid"
      result.message = "Broker normalization receipt does not match the two response representations"
    elif r.ok and receipt{"accepted"}.getBool:
      result.rawText = r.normalizedText

proc budgetRoleFor*(role: string): string =
  ## Map RoleBinding / pipeline role hints onto Lot C output-budget roles.
  case role.strip().toLowerAscii()
  of "planner", "ask": "planner"
  of "reviser", "revise": "reviser"
  else: "implementer"

proc withEffectiveOutputBudget*(binding: ModelBinding; role = "implementer"): ModelBinding =
  ## A presence-aware explicit output request precedes the legacy role default.
  ## A caller-supplied positive host ceiling remains authoritative. The
  ## direct/profile admission and SDK adapter still reject excessive values.
  result = binding
  if result.maxTokens <= 0:
    let declared = binding.generation.maxOutputTokens.get(0)
    result.maxTokens = if declared > 0: declared
      else: providerMaxOutputTokens(result.provider, budgetRoleFor(role))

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
  result.directProfileReceipt["provider_protocol"] = %response.providerProtocol
  result.directProfileReceipt["structured_output_mode"] = %response.structuredOutputMode
  if not response.executionReceipt.isNil:
    result.directProfileReceipt["provider_execution"] = response.executionReceipt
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
  let configured = configuredProviders.resolveProviderConfig(binding)
  binding.provider = configured.provider
  binding.model = configured.model
  binding.baseUrl = configured.baseUrl
  result.route = configured.route
  result.providerKind = configured.provider
  result.providerProtocol = configured.protocol
  result.model = configured.model
  result.costKnown = false
  result.costMicroUsd = "unknown"
  result.accountingKind = "unknown"
  result.costNote = "unknown (call not executed)"
  if configured.errorCode.len > 0:
    result.status = "unavailable"
    result.code = configured.errorCode
    result.message = configured.error
    return
  if not configuredProviders.networkAllowedForEndpoint(configured.baseUrl):
    result.status = "unavailable"
    result.code = "provider_unavailable"
    result.message = "network disabled (NIMFACTORY_ALLOW_NETWORK=0); provider cannot be called"
    return
  let activeSecret = configured.apiKey
  if configured.requiresApiKey and activeSecret.len == 0:
    result.status = "unavailable"
    result.code = "provider_unavailable"
    result.message = configured.provider & " API key unset (env or .keys); planned API cannot be called"
    return
  if configured.model.len == 0:
    result.status = "unavailable"
    result.code = "provider_configuration"
    result.message = "explicit model required for " & configured.provider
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
    options: BrokerRequestOptions(temperature: -1.0),
    systemPrompt: ctx.systemPrompt,
    userPrompt: ctx.userPrompt, attemptId: attemptId, budgetScope: budgetScope
  )
  let selectedProfile = if profileId.len > 0: profileId else: directProfileForRoleV1(role)
  result = invokeProfiledDirect(b, req, selectedProfile,
    (if mandateRef.len > 0: mandateRef else: "mission/" & selectedProfile))
  let extras = if activeSecret.len > 0: @[activeSecret] else: @[]
  result.message = redactSecrets(result.message, extras)
  result.rawText = redactSecrets(result.rawText, extras)
  result.providerRawText = redactSecrets(result.providerRawText, extras)

proc callLocalMicroPatch*(ctx: MissionContext;
                          model = LocalMicroPatchModel;
                          baseUrl = "";
                          broker: BrokerPort = nil): ProviderCallResult =
  ## Same admission and accounting as every other binding; localhost may relay Cloud.
  let url = if baseUrl.len > 0: baseUrl else: defaultBaseUrlForProvider("ollama")
  callPlannedApi(ctx, broker = broker, role = "implementer",
    bindingOverride = ModelBinding(provider: "ollama", model: model,
      baseUrl: url, temperature: 0.1),
    profileId = "direct", mandateRef = "mission/local-micro-patch")

proc providerToJson*(r: ProviderCallResult): JsonNode =
  %*{
    "ok": r.ok,
    "available": r.available,
    "route": r.route,
    "model": r.model,
    "provider_kind": r.providerKind,
    "provider_protocol": r.providerProtocol,
    "structured_output_mode": r.structuredOutputMode,
    "status": r.status,
    "code": r.code,
    "message": r.message,
    "raw_text": (if r.providerRawText.len > 0: r.providerRawText else: r.rawText),
    "normalized_text": r.rawText,
    "provider_execution": (if r.executionReceipt.isNil: newJNull() else: r.executionReceipt),
    "normalization": (if r.normalizationReceipt.isNil: newJNull() else: r.normalizationReceipt),
    "provider_usage": (if r.usageReceipt.isNil: newJNull() else: r.usageReceipt),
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
