## Pure contract for requested/effective provider execution configuration.
## No environment, clock, credentials, I/O, SDK, model registry or price authority.
## This receipt describes admission and adaptation; it is not live qualification.

import std/[json, options, strutils, sets]
import ./[canonical, validate, provider_catalog]

const
  ProviderExecutionSchema* = "nimfactory.provider-execution/0.1"
  ProviderExecutionOptionFields* = ["temperature", "top_p", "max_output_tokens",
    "timeout_ms", "max_retries", "context_window", "force_json",
    "use_max_completion_tokens", "reasoning_effort", "tool_reasoning_effort",
    "schema_name", "stop", "response_schema", "final_normalization_profile"]

type
  ProviderExecutionOptions* = object
    temperature*, topP*: Option[float]
    maxOutputTokens*, timeoutMs*, maxRetries*, contextWindow*: Option[int]
    forceJson*, useMaxCompletionTokens*: Option[bool]
    reasoningEffort*, toolReasoningEffort*, schemaName*: Option[string]
    stop*: Option[seq[string]]
    responseSchema*: JsonNode ## nil absent; JSON null explicitly clears a schema.
    finalNormalizationProfile*: Option[string] ## Factory policy, never a provider wire field.

  ProviderSelection* = object
    provider*, baseUrl*, model*: string

  ProviderExecutionRequest* = object
    selection*: ProviderSelection
    options*: ProviderExecutionOptions

  ProviderEffectiveExecution* = object
    selection*: ProviderSelection
    protocol*, route*: string
    options*: ProviderExecutionOptions
    outputMode*, outputTokenParameter*: string

  ProviderCapabilityDecision* = object
    id*: string
    required*: bool
    support*, resolution*, evidenceRef*: string

  ProviderAdaptation* = object
    id*, version*, field*: string
    requested*, effective*: JsonNode
    reason*: string

  ProviderExecutionReceipt* = object
    schema*: string
    requested*: ProviderExecutionRequest
    effective*: ProviderEffectiveExecution
    hasEffective*: bool
    capabilities*: seq[ProviderCapabilityDecision]
    adaptations*: seq[ProviderAdaptation]
    admitted*: bool
    reason*, fingerprint*: string

proc invalid(message: string) {.noreturn.} =
  raise newException(ValueError, "provider execution: " & message)

proc text(node: JsonNode; key, path: string; allowEmpty = false): string =
  requireField(node, key, {JString}, path)
  result = node[key].getStr
  if not allowEmpty and result.strip.len == 0: invalid(path & "." & key & " is empty")

proc copyNode(node: JsonNode): JsonNode =
  if node.isNil: newJNull() else: node.copy()

proc sameJson(a, b: JsonNode): bool = canonicalJson(a) == canonicalJson(b)

proc validateOptions(value: ProviderExecutionOptions) =
  for item in [value.temperature, value.topP]:
    if item.isSome:
      let n = item.get
      if n != n or n == Inf or n == NegInf or n < 0: invalid("invalid generation number")
  if value.topP.isSome and value.topP.get > 1: invalid("top_p must be in [0,1]")
  for item in [value.maxOutputTokens, value.timeoutMs, value.maxRetries, value.contextWindow]:
    if item.isSome and item.get < 0: invalid("generation integers must be >= 0")
  # Empty reasoning explicitly clears an inherited/default effort. schema_name
  # is an identifier and cannot use that clearing convention.
  if value.schemaName.isSome and value.schemaName.get.strip.len == 0:
    invalid("explicit schema_name is empty")
  if value.finalNormalizationProfile.isSome and
      value.finalNormalizationProfile.get notin ["off", "json.fence/1"]:
    invalid("unknown final_normalization_profile")
  if not value.responseSchema.isNil:
    if value.responseSchema.kind notin {JObject, JNull}: invalid("response_schema must be an object or null")
    rejectNonFiniteNumbers(value.responseSchema, "response_schema")

proc providerExecutionOptionsToJson*(value: ProviderExecutionOptions): JsonNode =
  validateOptions(value)
  result = newJObject()
  template emitOption(optionValue: untyped; key: string) =
    if optionValue.isSome: result[key] = %optionValue.get
  emitOption(value.temperature, "temperature")
  emitOption(value.topP, "top_p")
  emitOption(value.maxOutputTokens, "max_output_tokens")
  emitOption(value.timeoutMs, "timeout_ms")
  emitOption(value.maxRetries, "max_retries")
  emitOption(value.contextWindow, "context_window")
  emitOption(value.forceJson, "force_json")
  emitOption(value.useMaxCompletionTokens, "use_max_completion_tokens")
  emitOption(value.reasoningEffort, "reasoning_effort")
  emitOption(value.toolReasoningEffort, "tool_reasoning_effort")
  emitOption(value.schemaName, "schema_name")
  emitOption(value.stop, "stop")
  emitOption(value.finalNormalizationProfile, "final_normalization_profile")
  if not value.responseSchema.isNil: result["response_schema"] = value.responseSchema.copy()

proc providerExecutionOptionsFromJson*(node: JsonNode; path = "generation"): ProviderExecutionOptions =
  requireObject(node, path)
  rejectUnknownKeys(node, ProviderExecutionOptionFields, path)
  rejectNonFiniteNumbers(node, path)
  template number(target: untyped; key: string) =
    if node.hasKey(key):
      requireField(node, key, {JInt, JFloat}, path)
      target = some(if node[key].kind == JInt: float(node[key].getBiggestInt) else: node[key].getFloat)
  template integer(target: untyped; key: string) =
    if node.hasKey(key):
      requireField(node, key, {JInt}, path)
      let n = node[key].getBiggestInt
      if n < 0 or n > BiggestInt(high(int)): invalid(path & "." & key & " out of range")
      target = some(int(n))
  template boolean(target: untyped; key: string) =
    if node.hasKey(key):
      requireField(node, key, {JBool}, path)
      target = some(node[key].getBool)
  template stringOption(target: untyped; key: string) =
    if node.hasKey(key): target = some(text(node, key, path))
  number(result.temperature, "temperature")
  number(result.topP, "top_p")
  integer(result.maxOutputTokens, "max_output_tokens")
  integer(result.timeoutMs, "timeout_ms")
  integer(result.maxRetries, "max_retries")
  integer(result.contextWindow, "context_window")
  boolean(result.forceJson, "force_json")
  boolean(result.useMaxCompletionTokens, "use_max_completion_tokens")
  if node.hasKey("reasoning_effort"):
    result.reasoningEffort = some(text(node, "reasoning_effort", path, true))
  if node.hasKey("tool_reasoning_effort"):
    result.toolReasoningEffort = some(text(node, "tool_reasoning_effort", path, true))
  stringOption(result.schemaName, "schema_name")
  stringOption(result.finalNormalizationProfile, "final_normalization_profile")
  if node.hasKey("stop"):
    requireField(node, "stop", {JArray}, path)
    var stops: seq[string]
    for stop in node["stop"]:
      if stop.kind != JString: invalid(path & ".stop must contain strings")
      stops.add(stop.getStr)
    result.stop = some(stops)
  if node.hasKey("response_schema"):
    requireField(node, "response_schema", {JObject, JNull}, path)
    result.responseSchema = node["response_schema"].copy()
  validateOptions(result)

proc providerExecutionOptionsFromJsonStrict*(raw: string): ProviderExecutionOptions =
  providerExecutionOptionsFromJson(parseJsonStrict(raw))

proc copyProviderExecutionOptions*(value: ProviderExecutionOptions): ProviderExecutionOptions =
  ## Codecs allocate fresh sequence and schema trees, including explicit null.
  providerExecutionOptionsFromJson(providerExecutionOptionsToJson(value))

proc mergeProviderExecutionOptions*(base, override: ProviderExecutionOptions): ProviderExecutionOptions =
  result = copyProviderExecutionOptions(base)
  let replacement = copyProviderExecutionOptions(override)
  template replace(target, source: untyped) =
    if source.isSome: target = source
  replace(result.temperature, replacement.temperature)
  replace(result.topP, replacement.topP)
  replace(result.maxOutputTokens, replacement.maxOutputTokens)
  replace(result.timeoutMs, replacement.timeoutMs)
  replace(result.maxRetries, replacement.maxRetries)
  replace(result.contextWindow, replacement.contextWindow)
  replace(result.forceJson, replacement.forceJson)
  replace(result.useMaxCompletionTokens, replacement.useMaxCompletionTokens)
  replace(result.reasoningEffort, replacement.reasoningEffort)
  replace(result.toolReasoningEffort, replacement.toolReasoningEffort)
  replace(result.schemaName, replacement.schemaName)
  replace(result.stop, replacement.stop)
  replace(result.finalNormalizationProfile, replacement.finalNormalizationProfile)
  if not replacement.responseSchema.isNil:
    result.responseSchema = replacement.responseSchema
    # A name inherited for the cleared schema must not survive its removal.
    # Keep an explicit name so admission can reject that inconsistent request.
    if replacement.responseSchema.kind == JNull and replacement.schemaName.isNone:
      result.schemaName = none(string)

proc selectionToJson(value: ProviderSelection): JsonNode =
  %*{"provider": value.provider, "base_url": value.baseUrl, "model": value.model}

proc selectionFromJson(node: JsonNode; path: string): ProviderSelection =
  requireObject(node, path)
  rejectUnknownKeys(node, ["provider", "base_url", "model"], path)
  ProviderSelection(provider: text(node, "provider", path, true),
    baseUrl: text(node, "base_url", path, true), model: text(node, "model", path, true))

proc validateSelection(value: ProviderSelection; effective: bool) =
  for s in [value.provider, value.model]:
    for ch in s:
      if ord(ch) < 32 or ord(ch) == 127: invalid("invalid selection characters")
  if value.baseUrl.strip.len > 0: discard canonicalProviderBaseUrl(value.baseUrl)
  if effective:
    if not providerSupported(value.provider) or value.provider != normalizeProvider(value.provider):
      invalid("effective provider must be a canonical supported identity")
    if value.model.len == 0 or value.model != value.model.strip: invalid("effective model must be exact and non-empty")
    if value.baseUrl.len == 0 or value.baseUrl != canonicalProviderBaseUrl(value.baseUrl):
      invalid("effective base_url must be canonical and non-empty")

proc receiptBody(value: ProviderExecutionReceipt): JsonNode =
  result = %*{"schema": ProviderExecutionSchema,
    "requested": {"selection": selectionToJson(value.requested.selection),
      "options": providerExecutionOptionsToJson(value.requested.options)},
    "effective": newJNull(), "capabilities": newJArray(), "adaptations": newJArray(),
    "admitted": value.admitted, "reason": value.reason}
  if value.hasEffective:
    result["effective"] = %*{"selection": selectionToJson(value.effective.selection),
      "protocol": value.effective.protocol, "route": value.effective.route,
      "options": providerExecutionOptionsToJson(value.effective.options),
      "output_mode": value.effective.outputMode,
      "output_token_parameter": value.effective.outputTokenParameter}
  for cap in value.capabilities:
    result["capabilities"].add(%*{"id": cap.id, "required": cap.required,
      "support": cap.support, "resolution": cap.resolution, "evidence_ref": cap.evidenceRef})
  for adaptation in value.adaptations:
    result["adaptations"].add(%*{"id": adaptation.id, "version": adaptation.version,
      "field": adaptation.field, "requested": copyNode(adaptation.requested),
      "effective": copyNode(adaptation.effective), "reason": adaptation.reason})

proc valueOrNull(node: JsonNode; key: string): JsonNode =
  if node.hasKey(key): node[key] else: newJNull()

proc canonicalProviderExecutionEndpoint*(baseUrl: string; protocol = ""; provider = ""): string =
  ## Exact SDK API-root spelling, without choosing another origin or API path.
  ## Configuration adapters can share this pure normalization function.
  result = canonicalProviderBaseUrl(baseUrl)
  if protocol == "ollama":
    if result.endsWith("/api"): result.setLen(result.len - 4)
    elif result.endsWith("/v1"): result.setLen(result.len - 3)
  if (protocol == "anthropic" or provider in ["lmstudio", "llamacpp"]) and
      not result.endsWith("/v1"):
    result.add("/v1")

proc validateReceipt(value: ProviderExecutionReceipt; checkFingerprint: bool) =
  if value.schema notin ["", ProviderExecutionSchema]: invalid("unsupported receipt schema")
  if value.reason.strip.len == 0: invalid("receipt reason is required")
  validateSelection(value.requested.selection, false)
  validateOptions(value.requested.options)
  if value.admitted and not value.hasEffective: invalid("admission requires effective configuration")
  if value.hasEffective:
    validateSelection(value.effective.selection, true)
    validateOptions(value.effective.options)
    if value.effective.protocol notin ["openai", "anthropic", "gemini", "ollama"]:
      invalid("unknown effective protocol")
    if value.effective.route notin ["api", "local"]: invalid("unknown effective route")
    if value.effective.outputMode notin ["text", "native_json", "consumer_json"]:
      invalid("unknown output_mode")
    if value.effective.outputTokenParameter notin ["", "max_tokens", "max_completion_tokens",
        "max_output_tokens", "maxOutputTokens", "num_predict"]:
      invalid("unknown output_token_parameter")
  var ids = initHashSet[string]()
  for cap in value.capabilities:
    if cap.id.strip.len == 0 or cap.id in ids: invalid("empty or duplicate capability id")
    ids.incl(cap.id)
    if cap.support notin ["supported", "unsupported", "unknown"]: invalid("unknown capability support")
    if cap.resolution notin ["native", "adapted", "unverified", "refused"]:
      invalid("unknown capability resolution")
    if cap.support != "supported" and cap.resolution in ["native", "adapted"]:
      invalid("unproven capability cannot claim a native or adapted resolution")
    if cap.support == "supported" and cap.resolution in ["native", "adapted"] and cap.evidenceRef.strip.len == 0:
      invalid("supported capability needs an evidence reference")
    if value.admitted and cap.required and
        (cap.support != "supported" or cap.resolution notin ["native", "adapted"]):
      invalid("required capability is not satisfied")
  var fields = initHashSet[string]()
  let requested = providerExecutionOptionsToJson(value.requested.options)
  let effective = if value.hasEffective: providerExecutionOptionsToJson(value.effective.options) else: newJObject()
  for adaptation in value.adaptations:
    if adaptation.id.strip.len == 0 or adaptation.version.strip.len == 0 or adaptation.reason.strip.len == 0:
      invalid("adaptation id version and reason are required")
    if adaptation.field in fields: invalid("duplicate adaptation field")
    fields.incl(adaptation.field)
    rejectNonFiniteNumbers(copyNode(adaptation.requested), "adaptation.requested")
    rejectNonFiniteNumbers(copyNode(adaptation.effective), "adaptation.effective")
    if not value.hasEffective: invalid("adaptation requires an effective configuration")
    if adaptation.field == "options":
      if not sameJson(adaptation.requested, requested) or not sameJson(adaptation.effective, effective):
        invalid("whole-options adaptation does not describe the receipt")
    elif adaptation.field.startsWith("options."):
      let key = adaptation.field["options.".len .. ^1]
      if key notin ProviderExecutionOptionFields: invalid("unknown adaptation option")
      if not sameJson(adaptation.requested, valueOrNull(requested, key)) or
          not sameJson(adaptation.effective, valueOrNull(effective, key)):
        invalid("option adaptation does not describe the receipt")
    elif adaptation.field in ["selection.provider", "selection.base_url", "selection.model"]:
      let key = adaptation.field["selection.".len .. ^1]
      if not sameJson(adaptation.requested, selectionToJson(value.requested.selection)[key]) or
          not sameJson(adaptation.effective, selectionToJson(value.effective.selection)[key]):
        invalid("selection adaptation does not describe the receipt")
    elif adaptation.field in ["protocol", "route", "output_mode", "output_token_parameter"]:
      let actual = case adaptation.field
        of "protocol": value.effective.protocol
        of "route": value.effective.route
        of "output_mode": value.effective.outputMode
        else: value.effective.outputTokenParameter
      if not sameJson(adaptation.effective, %actual): invalid("transport adaptation does not describe the receipt")
      if not adaptation.requested.isNil and adaptation.requested.kind notin {JNull, JString}:
        invalid("transport adaptation requested value must be string or null")
    else: invalid("unknown adaptation field")
  if value.admitted:
    let before = value.requested.selection
    let after = value.effective.selection
    if before.provider.strip.len > 0 and normalizeProvider(before.provider) != after.provider:
      invalid("explicit provider substitution is forbidden")
    if before.provider.len > 0 and before.provider != after.provider and "selection.provider" notin fields:
      invalid("provider normalization requires an explicit adaptation")
    if before.model.strip.len > 0 and before.model.strip != after.model:
      invalid("explicit model substitution is forbidden")
    if before.model.len > 0 and before.model != after.model and "selection.model" notin fields:
      invalid("model normalization requires an explicit adaptation")
    if before.baseUrl.strip.len > 0:
      if canonicalProviderExecutionEndpoint(before.baseUrl, value.effective.protocol, after.provider) != after.baseUrl:
        invalid("explicit endpoint substitution is forbidden")
    if before.baseUrl.len > 0 and before.baseUrl != after.baseUrl and "selection.base_url" notin fields:
      invalid("endpoint normalization requires an explicit adaptation")
    for key in ProviderExecutionOptionFields:
      let changed = requested.hasKey(key) != effective.hasKey(key) or
        not sameJson(valueOrNull(requested, key), valueOrNull(effective, key))
      if changed and "options" notin fields and ("options." & key) notin fields:
        invalid("unrecorded option adaptation: " & key)
    let jsonRequested = (value.requested.options.forceJson.isSome and value.requested.options.forceJson.get) or
      (not value.requested.options.responseSchema.isNil and value.requested.options.responseSchema.kind == JObject)
    if jsonRequested and value.effective.outputMode == "text": invalid("requested JSON result became plain text")
    if value.effective.outputMode == "consumer_json" and
        value.effective.options.forceJson.isSome and value.effective.options.forceJson.get:
      invalid("consumer_json must not claim native force_json")
  if checkFingerprint and value.fingerprint.len > 0:
    if value.fingerprint != sha256Hex(canonicalJson(receiptBody(value))): invalid("receipt fingerprint mismatch")

proc validateProviderExecutionReceipt*(value: ProviderExecutionReceipt) = validateReceipt(value, true)

proc providerExecutionFingerprint*(value: ProviderExecutionReceipt): string =
  validateReceipt(value, false)
  sha256Hex(canonicalJson(receiptBody(value)))

proc providerExecutionReceiptToJson*(value: ProviderExecutionReceipt): JsonNode =
  validateReceipt(value, true)
  result = receiptBody(value)
  result["fingerprint"] = %sha256Hex(canonicalJson(result))

proc providerExecutionReceiptFromJson*(node: JsonNode): ProviderExecutionReceipt =
  requireObject(node, "provider_execution")
  rejectUnknownKeys(node, ["schema", "requested", "effective", "capabilities",
    "adaptations", "admitted", "reason", "fingerprint"], "provider_execution")
  rejectNonFiniteNumbers(node, "provider_execution")
  result.schema = text(node, "schema", "provider_execution")
  if result.schema != ProviderExecutionSchema: invalid("unsupported receipt schema")
  requireField(node, "requested", {JObject}, "provider_execution")
  let requested = node["requested"]
  rejectUnknownKeys(requested, ["selection", "options"], "requested")
  requireField(requested, "selection", {JObject}, "requested")
  requireField(requested, "options", {JObject}, "requested")
  result.requested.selection = selectionFromJson(requested["selection"], "requested.selection")
  result.requested.options = providerExecutionOptionsFromJson(requested["options"], "requested.options")
  requireField(node, "effective", {JObject, JNull}, "provider_execution")
  if node["effective"].kind == JObject:
    result.hasEffective = true
    let effective = node["effective"]
    rejectUnknownKeys(effective, ["selection", "protocol", "route", "options",
      "output_mode", "output_token_parameter"], "effective")
    requireField(effective, "selection", {JObject}, "effective")
    requireField(effective, "options", {JObject}, "effective")
    result.effective.selection = selectionFromJson(effective["selection"], "effective.selection")
    result.effective.options = providerExecutionOptionsFromJson(effective["options"], "effective.options")
    result.effective.protocol = text(effective, "protocol", "effective")
    result.effective.route = text(effective, "route", "effective")
    result.effective.outputMode = text(effective, "output_mode", "effective")
    result.effective.outputTokenParameter = text(effective, "output_token_parameter", "effective", true)
  requireField(node, "capabilities", {JArray}, "provider_execution")
  for item in node["capabilities"]:
    requireObject(item, "capability")
    rejectUnknownKeys(item, ["id", "required", "support", "resolution", "evidence_ref"], "capability")
    requireField(item, "required", {JBool}, "capability")
    result.capabilities.add(ProviderCapabilityDecision(id: text(item, "id", "capability"),
      required: item["required"].getBool, support: text(item, "support", "capability"),
      resolution: text(item, "resolution", "capability"), evidenceRef: text(item, "evidence_ref", "capability", true)))
  requireField(node, "adaptations", {JArray}, "provider_execution")
  for item in node["adaptations"]:
    requireObject(item, "adaptation")
    rejectUnknownKeys(item, ["id", "version", "field", "requested", "effective", "reason"], "adaptation")
    if not item.hasKey("requested") or not item.hasKey("effective"): invalid("adaptation values are required")
    result.adaptations.add(ProviderAdaptation(id: text(item, "id", "adaptation"),
      version: text(item, "version", "adaptation"), field: text(item, "field", "adaptation"),
      requested: item["requested"].copy(), effective: item["effective"].copy(),
      reason: text(item, "reason", "adaptation")))
  requireField(node, "admitted", {JBool}, "provider_execution")
  result.admitted = node["admitted"].getBool
  result.reason = text(node, "reason", "provider_execution")
  result.fingerprint = text(node, "fingerprint", "provider_execution")
  if result.fingerprint.len != 64: invalid("receipt fingerprint must have 64 hexadecimal characters")
  for ch in result.fingerprint:
    if ch notin {'0'..'9', 'a'..'f'}: invalid("receipt fingerprint must be lowercase hexadecimal")
  validateReceipt(result, true)

proc providerExecutionReceiptFromJsonStrict*(raw: string): ProviderExecutionReceipt =
  providerExecutionReceiptFromJson(parseJsonStrict(raw))

proc completeUsageReceipt*(receipt: JsonNode): bool =
  ## Presence comes from the broker receipt, never from positive rollup totals.
  if receipt.isNil or receipt.kind != JObject or
      receipt{"schema"}.getStr != "nimfactory.provider-usage/0.1" or
      not receipt{"reported"}.getBool: return false
  let presence = receipt{"counter_presence"}
  let counters = receipt{"counters"}
  if presence.isNil or presence.kind != JArray or counters.isNil or counters.kind != JObject:
    return false
  var seen: seq[string]
  for item in presence:
    if item.kind != JString: return false
    let name = item.getStr
    if name notin ["input_tokens", "output_tokens", "total_tokens", "cached_tokens", "reasoning_tokens"] or
        name in seen or not counters.hasKey(name) or counters[name].kind != JInt or
        counters[name].getBiggestInt < 0: return false
    seen.add(name)
  if counters.len != seen.len: return false
  "input_tokens" in seen and "output_tokens" in seen

proc matchesReportedUsage*(receipt: JsonNode; input, output: int): bool =
  ## Require the provider's actual counters, including genuine zeroes.
  completeUsageReceipt(receipt) and receipt{"complete_for_token_quote"}.getBool and
    receipt["counters"]["input_tokens"].getBiggestInt == input and
    receipt["counters"]["output_tokens"].getBiggestInt == output
