## Request-scoped translation into the pinned SDK. This module owns no provider,
## registry, ledger or model call. Its receipt describes a resolved configuration,
## never a promise that an untested model accepts that configuration.
import std/[json, options, strutils, os]
import nimagent
import ../../contracts/[ports, provider_execution]
import ../../configuration/providers
import ../../agents/profile_lock
import ./structured_schema

const GenerationAdapterVersion* = "nimfactory.generation/0.1"
const ProviderSdkRevision = block:
  var revision = ""
  for line in staticRead(currentSourcePath().parentDir / "../../../../SOURCE_REVISION").splitLines:
    if line.startsWith("NimAgentLibrary="):
      revision = line.split('=', 1)[1].strip()
  revision

type ResolvedGeneration* = object
  ok*: bool
  code*, message*, outputMode*: string
  options*: GenerationOptions
  receipt*: JsonNode
  consumerSchema*: JsonNode
  finalNormalizationProfile*: string

proc finalNormalizationAdmissionError*(profile: string;
    strictProfileLock = ProfileLockEnabledV1): string =
  if profile notin ["off", "json.fence/1"]:
    return "normalization_profile_unsupported"
  if profile != "off" and strictProfileLock:
    # The existing lock witnesses the composition, not this new transformation.
    return "normalization_profile_unqualified"

proc usesCompletionTokens*(identity, model: string): bool =
  let m = model.strip().toLowerAscii()
  identity in ["groq", "xai"] or (identity == "openai" and
    (m.startsWith("gpt-5") or m.startsWith("gpt-6") or
     m.startsWith("o1") or m.startsWith("o3") or m.startsWith("o4")))

proc requestedGeneration(config: ProviderConfig; req: BrokerRequest): ProviderExecutionOptions =
  # Legacy numeric defaults remain backwards compatible. The presence-aware
  # contract is the way to express a binding temperature of exactly zero.
  if req.binding.temperature > 0.0: result.temperature = some(req.binding.temperature)
  if req.binding.maxTokens > 0: result.maxOutputTokens = some(req.binding.maxTokens)
  if req.options.temperature >= 0.0: result.temperature = some(req.options.temperature)
  if req.options.timeoutMs > 0: result.timeoutMs = some(req.options.timeoutMs)
  if req.options.maxRetries >= 0: result.maxRetries = some(req.options.maxRetries)
  result.forceJson = some(req.options.forceJson)
  result = mergeProviderExecutionOptions(result, config.generation)
  result = mergeProviderExecutionOptions(result, req.options.generation)

proc describeOptions(opts: GenerationOptions; forceJson: bool;
                     contextWindow: Option[int]; requested: ProviderExecutionOptions): ProviderExecutionOptions =
  result.temperature = opts.temperature
  result.maxOutputTokens = opts.maxTokens
  result.topP = opts.topP
  if opts.stop.len > 0 or requested.stop.isSome: result.stop = some(@(opts.stop))
  result.timeoutMs = some(opts.timeoutMs)
  result.maxRetries = some(opts.maxRetries)
  result.forceJson = some(forceJson)
  result.useMaxCompletionTokens = some(opts.useMaxCompletionTokens)
  result.contextWindow = contextWindow
  if opts.reasoningEffort.len > 0 or requested.reasoningEffort.isSome:
    result.reasoningEffort = some(opts.reasoningEffort)
  if requested.toolReasoningEffort.isSome:
    result.toolReasoningEffort = requested.toolReasoningEffort
  if not opts.responseSchema.isNil:
    result.responseSchema = opts.responseSchema.copy()
    result.schemaName = some(opts.schemaName)
  elif not requested.responseSchema.isNil:
    result.responseSchema = newJNull()
  result.finalNormalizationProfile = some(requested.finalNormalizationProfile.get("off"))

proc resolveGeneration*(provider: LLMProvider; config: ProviderConfig;
                        req: BrokerRequest): ResolvedGeneration =
  let selection = ProviderSelection(provider: config.provider,
    baseUrl: config.baseUrl, model: config.model)
  let requestedSelection = ProviderSelection(
    provider: (if req.binding.provider.len > 0: req.binding.provider else: config.provider),
    baseUrl: (if req.binding.baseUrl.len > 0: req.binding.baseUrl else: config.baseUrl),
    model: (if req.binding.model.len > 0: req.binding.model else: config.model))
  var receipt = ProviderExecutionReceipt(schema: "nimfactory.provider-execution/0.1",
    requested: ProviderExecutionRequest(selection: requestedSelection), admitted: false,
    reason: "not_resolved")
  let evidence = "sdk:" & ProviderSdkRevision & ":" & config.protocol
  template refuse(errorCode, explanation: string) =
    result.code = errorCode
    result.message = explanation
    receipt.reason = errorCode
    receipt.hasEffective = false
    result.receipt = providerExecutionReceiptToJson(receipt)
    return
  var requested: ProviderExecutionOptions
  try:
    requested = requestedGeneration(config, req)
    discard providerExecutionOptionsToJson(requested)
  except CatchableError:
    refuse("generation_options_invalid", "generation options violate the closed contract")
  receipt.requested.options = copyProviderExecutionOptions(requested)
  let hasTools = not req.toolsSchema.isNil and req.toolsSchema.kind == JArray and req.toolsSchema.len > 0
  if not req.toolsSchema.isNil and req.toolsSchema.kind notin {JNull, JArray}:
    refuse("generation_options_invalid", "tool schemas must be an array")
  if requested.maxOutputTokens.isSome and requested.maxOutputTokens.get <= 0:
    refuse("generation_options_invalid", "max_output_tokens must be positive")
  if requested.maxOutputTokens.isSome and req.binding.maxTokens > 0 and
      requested.maxOutputTokens.get > req.binding.maxTokens:
    refuse("generation_options_invalid", "requested output exceeds the host binding ceiling")
  if requested.timeoutMs.isSome and requested.timeoutMs.get <= 0:
    refuse("generation_options_invalid", "an explicit timeout must be positive")
  if requested.maxRetries.isSome and requested.maxRetries.get != 0:
    refuse("generation_option_unsupported", "automatic provider retries are not admitted; unknown outcomes require reconciliation")
  if not req.directComposition.isNil:
    if requested.forceJson.get(false) != req.options.forceJson:
      refuse("generation_options_invalid", "generation options cannot change an admitted direct result mode")
    if requested.timeoutMs.isSome and req.options.timeoutMs > 0 and
        requested.timeoutMs.get > req.options.timeoutMs:
      refuse("generation_options_invalid", "generation options cannot exceed the admitted direct timeout")
  if requested.contextWindow.isSome:
    if requested.contextWindow.get <= 0:
      refuse("generation_options_invalid", "context_window must be positive")
    if config.protocol != "ollama":
      refuse("generation_option_unsupported", "the pinned transport cannot set context_window for this protocol")
  let requestedSchema = not requested.responseSchema.isNil and requested.responseSchema.kind != JNull
  if requestedSchema:
    let schemaError = schemaAdmissionError(requested.responseSchema)
    if schemaError.len > 0:
      refuse("generation_option_unsupported", schemaError)
  if requested.schemaName.isSome and not requestedSchema:
    refuse("generation_options_invalid", "schema_name requires a response_schema")
  if requested.useMaxCompletionTokens.get(false) and config.protocol != "openai":
    refuse("generation_option_unsupported", "max_completion_tokens is an OpenAI-compatible transport option")
  let selectedEffort = if hasTools and requested.toolReasoningEffort.isSome:
      requested.toolReasoningEffort.get else: requested.reasoningEffort.get("")
  if selectedEffort.len > 0:
    if config.protocol notin ["openai", "ollama"] or
        (config.protocol == "ollama" and selectedEffort != "none"):
      refuse("generation_option_unsupported", "the pinned transport cannot express the requested reasoning effort")
  if requested.toolReasoningEffort.get("").len > 0 and config.protocol != "openai":
    refuse("generation_option_unsupported", "tool_reasoning_effort requires the OpenAI-compatible transport")
  let forceJson = requested.forceJson.get(false)
  let wantsStructured = forceJson or requestedSchema
  if wantsStructured and config.jsonMode == "unsupported" and req.directComposition.isNil:
    refuse("structured_output_unsupported", "consumer JSON requires an admitted direct profile on this endpoint")
  result.outputMode = if not wantsStructured: "text"
    elif config.jsonMode == "unsupported" or config.protocol == "anthropic": "consumer_json"
    else: "native_json"
  result.finalNormalizationProfile = requested.finalNormalizationProfile.get("off")
  if result.finalNormalizationProfile notin ["off", "json.fence/1"]:
    refuse("generation_options_invalid", "unknown final normalization profile")
  let normalizationAdmission = finalNormalizationAdmissionError(result.finalNormalizationProfile)
  if normalizationAdmission.len > 0:
    refuse("profile_admission_denied", normalizationAdmission)
  if result.finalNormalizationProfile != "off" and not wantsStructured:
    refuse("generation_options_invalid", "final normalization requires an explicit structured result contract")
  result.consumerSchema = if requestedSchema: requested.responseSchema.copy()
    else: %*{"type": "object"}
  result.options = snapshotGenerationOptions(provider.options)
  result.options.maxRetries = 0
  if requested.temperature.isSome: result.options.temperature = requested.temperature
  if requested.topP.isSome: result.options.topP = requested.topP
  if requested.maxOutputTokens.isSome: result.options.maxTokens = requested.maxOutputTokens
  if requested.timeoutMs.isSome: result.options.timeoutMs = requested.timeoutMs.get
  if requested.stop.isSome: result.options.stop = @(requested.stop.get)
  result.options.reasoningEffort = selectedEffort
  result.options.useMaxCompletionTokens = if requested.useMaxCompletionTokens.isSome:
      requested.useMaxCompletionTokens.get else: usesCompletionTokens(config.provider, config.model)
  if requestedSchema and config.jsonMode != "unsupported":
    result.options.responseSchema = requested.responseSchema.copy()
    result.options.schemaName = requested.schemaName.get("structured_output")
  elif wantsStructured and config.protocol == "anthropic":
    # This pinned SDK expresses Anthropic JSON by a system instruction. Keep
    # that instruction while accurately declaring consumer-side enforcement.
    result.options.responseSchema = result.consumerSchema.copy()
    result.options.schemaName = "structured_output"
  else:
    result.options.responseSchema = nil
  var contextWindow = none(int)
  if provider of OllamaProvider:
    if requested.contextWindow.isSome:
      OllamaProvider(provider).numCtx = requested.contextWindow.get
    contextWindow = some(OllamaProvider(provider).numCtx)
  if not req.options.cancel.isNil:
    let token = req.options.cancel
    result.options.cancellation = newRunCancellation(proc(): bool = token.requested)
  let effective = describeOptions(result.options, result.outputMode == "native_json",
    contextWindow, requested)
  let tokenParameter = case config.protocol
    of "openai": (if result.options.useMaxCompletionTokens: "max_completion_tokens" else: "max_tokens")
    of "gemini": "maxOutputTokens"
    of "ollama": "num_predict"
    else: "max_tokens"
  receipt.effective = ProviderEffectiveExecution(selection: selection,
    protocol: config.protocol, route: config.route, options: effective,
    outputMode: result.outputMode, outputTokenParameter: tokenParameter)
  receipt.hasEffective = true
  receipt.admitted = true
  receipt.reason = "configuration_resolved_not_live_qualified"
  for field in [("provider", requestedSelection.provider, selection.provider),
                ("model", requestedSelection.model, selection.model),
                ("base_url", requestedSelection.baseUrl, selection.baseUrl)]:
    if field[1] != field[2]:
      receipt.adaptations.add ProviderAdaptation(id: "selection.canonical", version: "1",
        field: "selection." & field[0], requested: %field[1], effective: %field[2],
        reason: "canonical alias, surrounding whitespace or SDK API-root normalization; no substitution")
  receipt.capabilities.add ProviderCapabilityDecision(id: "transport.generation_options",
    required: true, support: "supported", resolution: "native", evidenceRef: evidence)
  receipt.capabilities.add ProviderCapabilityDecision(id: "model.runtime_behavior",
    required: false, support: "unknown", resolution: "unverified", evidenceRef: "no_live_qualification_claim")
  if hasTools:
    receipt.capabilities.add ProviderCapabilityDecision(id: "transport.tools",
      required: true, support: "supported", resolution: "native", evidenceRef: evidence)
  if wantsStructured:
    receipt.capabilities.add ProviderCapabilityDecision(id: "consumer.structured_result",
      required: true, support: "supported", resolution: "adapted",
      evidenceRef: GenerationAdapterVersion & ":strict_json_and_schema_validation")
  let before = providerExecutionOptionsToJson(requested)
  let after = providerExecutionOptionsToJson(effective)
  for field, value in after:
    let prior = if before.hasKey(field): before[field] else: newJNull()
    if not before.hasKey(field) or prior != value:
      receipt.adaptations.add ProviderAdaptation(id: "generation.resolve", version: "1",
        field: "options." & field, requested: prior, effective: value,
        reason: "explicit host/SDK default or protocol translation; no model support inferred")
  for field, value in before:
    if not after.hasKey(field):
      receipt.adaptations.add ProviderAdaptation(id: "generation.resolve", version: "1",
        field: "options." & field, requested: value, effective: newJNull(),
        reason: "host validation or protocol-specific option; no silent drop")
  if result.outputMode == "consumer_json":
    receipt.adaptations.add ProviderAdaptation(id: "json.consumer_validation", version: "1",
      field: "output_mode", requested: %"structured_json", effective: %"consumer_json",
      reason: "the pinned transport does not constrain JSON natively here; consumer validates")
  receipt.adaptations.add ProviderAdaptation(id: "generation.output_parameter", version: "1",
    field: "output_token_parameter", requested: %"max_output_tokens", effective: %tokenParameter,
    reason: "exact parameter emitted by the selected SDK protocol")
  result.receipt = providerExecutionReceiptToJson(receipt)
  result.ok = true
