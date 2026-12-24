import std/[json, options, strutils, unittest]
import nimfactory/contracts/[provider_execution, canonical, validate]

proc sampleReceipt(): ProviderExecutionReceipt =
  let selection = ProviderSelection(provider: "openai-compatible",
    baseUrl: "https://example.invalid/v1", model: "exact-model")
  let generation = ProviderExecutionOptions(temperature: some(0.0),
    topP: some(1.0), maxOutputTokens: some(128), timeoutMs: some(120000),
    maxRetries: some(0), forceJson: some(false), useMaxCompletionTokens: some(false),
    finalNormalizationProfile: some("off"))
  ProviderExecutionReceipt(schema: ProviderExecutionSchema,
    requested: ProviderExecutionRequest(selection: selection, options: generation),
    effective: ProviderEffectiveExecution(selection: selection, protocol: "openai",
      route: "api", options: generation, outputMode: "text",
      outputTokenParameter: "max_tokens"), hasEffective: true,
    capabilities: @[
      ProviderCapabilityDecision(id: "transport.text", required: true,
        support: "supported", resolution: "native", evidenceRef: "offline.transport.text/1"),
      ProviderCapabilityDecision(id: "model.compatibility", required: false,
        support: "unknown", resolution: "unverified", evidenceRef: "")],
    admitted: true, reason: "execution_options_admitted")

proc signed(node: JsonNode): JsonNode =
  result = node.copy()
  result.delete("fingerprint")
  result["fingerprint"] = %sha256Hex(canonicalJson(result))

suite "Provider execution pure contract":
  test "absent options stay absent while zero false and empty sequences are explicit":
    let absent = providerExecutionOptionsToJson(ProviderExecutionOptions())
    check absent == newJObject()
    let explicit = providerExecutionOptionsToJson(ProviderExecutionOptions(
      temperature: some(0.0), topP: some(0.0), maxRetries: some(0),
      forceJson: some(false), useMaxCompletionTokens: some(false),
      stop: some(newSeq[string]())))
    for key in ["temperature", "top_p", "max_retries", "force_json",
        "use_max_completion_tokens", "stop"]:
      check explicit.hasKey(key)
    let roundtrip = providerExecutionOptionsFromJson(explicit)
    check roundtrip.temperature == some(0.0)
    check roundtrip.topP == some(0.0)
    check roundtrip.maxRetries == some(0)
    check roundtrip.forceJson == some(false)
    check roundtrip.useMaxCompletionTokens == some(false)
    check roundtrip.stop.isSome and roundtrip.stop.get.len == 0
    check roundtrip.timeoutMs.isNone
    check providerExecutionOptionsFromJsonStrict("{\"temperature\":0}").temperature == some(0.0)

  test "all options roundtrip and schema null is distinct from absence":
    let options = ProviderExecutionOptions(temperature: some(0.25), topP: some(0.5),
      maxOutputTokens: some(256), timeoutMs: some(120000), maxRetries: some(0),
      contextWindow: some(32768), forceJson: some(true),
      useMaxCompletionTokens: some(true), reasoningEffort: some("none"),
      toolReasoningEffort: some("low"), schemaName: some("answer"),
      stop: some(@["END", "STOP"]),
      responseSchema: %*{"type":"object", "properties":{"answer":{"type":"string"}}},
      finalNormalizationProfile: some("json.fence/1"))
    let wire = providerExecutionOptionsToJson(options)
    check providerExecutionOptionsToJson(providerExecutionOptionsFromJsonStrict($wire)) == wire
    let explicitNull = providerExecutionOptionsToJson(
      ProviderExecutionOptions(responseSchema: newJNull()))
    check explicitNull.hasKey("response_schema") and explicitNull["response_schema"].kind == JNull
    check not providerExecutionOptionsToJson(ProviderExecutionOptions()).hasKey("response_schema")

  test "explicit empty reasoning clears inherited policy and stays distinct from absence":
    let base = ProviderExecutionOptions(reasoningEffort: some("high"),
      toolReasoningEffort: some("medium"))
    let clear = providerExecutionOptionsFromJsonStrict(
      "{\"reasoning_effort\":\"\",\"tool_reasoning_effort\":\"\"}")
    let merged = mergeProviderExecutionOptions(base, clear)
    check merged.reasoningEffort == some("")
    check merged.toolReasoningEffort == some("")
    check providerExecutionOptionsToJson(merged).hasKey("reasoning_effort")
    check not providerExecutionOptionsToJson(ProviderExecutionOptions()).hasKey("reasoning_effort")
    expect CatchableError:
      discard providerExecutionOptionsFromJsonStrict("{\"schema_name\":\"\"}")

  test "codec and merge deep-copy schemas and stop sequences":
    var base = ProviderExecutionOptions(temperature: some(0.75), forceJson: some(true),
      stop: some(@["base"]), responseSchema: %*{"type":"object", "title":"original"})
    var override = ProviderExecutionOptions(temperature: some(0.0), forceJson: some(false),
      stop: some(@["override"]))
    let merged = mergeProviderExecutionOptions(base, override)
    check merged.temperature == some(0.0) and merged.forceJson == some(false)
    check merged.stop.get == @["override"]
    base.responseSchema["title"] = %"changed"
    override.stop.get[0] = "changed"
    check merged.responseSchema["title"].getStr == "original"
    check merged.stop.get == @["override"]
    let copied = copyProviderExecutionOptions(merged)
    var wire = providerExecutionOptionsToJson(merged)
    wire["response_schema"]["title"] = %"wire changed"
    wire["stop"].elems[0] = %"wire changed"
    check copied.responseSchema["title"].getStr == "original"
    check merged.stop.get == @["override"]
    let parsed = providerExecutionOptionsFromJson(wire)
    wire["response_schema"]["title"] = %"later change"
    check parsed.responseSchema["title"].getStr == "wire changed"

  test "explicit schema clearing also clears only an inherited schema name":
    let base = ProviderExecutionOptions(schemaName: some("inherited"),
      responseSchema: %*{"type":"object"})
    let clear = ProviderExecutionOptions(responseSchema: newJNull())
    let merged = mergeProviderExecutionOptions(base, clear)
    check not merged.responseSchema.isNil and merged.responseSchema.kind == JNull
    check merged.schemaName.isNone
    check not providerExecutionOptionsToJson(merged).hasKey("schema_name")
    check base.schemaName == some("inherited")
    check base.responseSchema.kind == JObject
    check mergeProviderExecutionOptions(base, ProviderExecutionOptions()).schemaName == some("inherited")
    let explicitName = mergeProviderExecutionOptions(base, ProviderExecutionOptions(
      responseSchema: newJNull(), schemaName: some("explicit")))
    check explicitName.schemaName == some("explicit")
    check explicitName.responseSchema.kind == JNull

  test "closed option codec rejects invalid types unknown fields and non-finite numbers":
    for raw in ["{\"temperature\":null}", "{\"temperature\":-1}",
        "{\"top_p\":1.1}", "{\"max_retries\":-1}", "{\"timeout_ms\":1.5}",
        "{\"force_json\":0}", "{\"stop\":[1]}", "{\"response_schema\":[]}",
        "{\"api_key\":\"secret\"}", "{\"extra\":true}",
        "{\"temperature\":0,\"temperature\":1}",
        "{\"final_normalization_profile\":\"invented\"}"]:
      expect CatchableError:
        discard providerExecutionOptionsFromJsonStrict(raw)
    expect CatchableError:
      discard providerExecutionOptionsToJson(ProviderExecutionOptions(temperature: some(Inf)))

  test "receipt roundtrip is stable and optional unknown model capability stays unverified":
    let receipt = sampleReceipt()
    let wire = providerExecutionReceiptToJson(receipt)
    check wire["fingerprint"].getStr.len == 64
    check wire["fingerprint"].getStr == providerExecutionFingerprint(receipt)
    let parsed = providerExecutionReceiptFromJsonStrict($wire)
    check parsed.admitted and parsed.hasEffective
    check parsed.capabilities[1].support == "unknown"
    check parsed.capabilities[1].resolution == "unverified"
    check providerExecutionReceiptToJson(parsed) == wire

  test "fingerprint binds identity options capabilities and versioned adaptations":
    let original = providerExecutionReceiptToJson(sampleReceipt())
    for field in ["base_url", "model", "provider"]:
      let changed = original.copy()
      let value = case field
        of "base_url": "https://other.invalid/v1"
        of "model": "another-model"
        else: "openrouter"
      changed["requested"]["selection"][field] = %value
      changed["effective"]["selection"][field] = %value
      let parsed = providerExecutionReceiptFromJson(signed(changed))
      check providerExecutionFingerprint(parsed) != original["fingerprint"].getStr
    var changed = sampleReceipt()
    changed.effective.protocol = "anthropic"
    check providerExecutionFingerprint(changed) != original["fingerprint"].getStr
    changed = sampleReceipt()
    changed.requested.options.temperature = none(float)
    changed.effective.options.temperature = none(float)
    check providerExecutionFingerprint(changed) != original["fingerprint"].getStr
    changed = sampleReceipt()
    changed.capabilities[1].evidenceRef = "model.declaration/1"
    check providerExecutionFingerprint(changed) != original["fingerprint"].getStr

  test "changed options require a versioned truthful adaptation":
    var receipt = sampleReceipt()
    receipt.requested.options.forceJson = some(true)
    receipt.effective.outputMode = "consumer_json"
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)
    receipt.adaptations = @[ProviderAdaptation(id: "factory.consumer-json", version: "1",
      field: "options.force_json", requested: %true, effective: %false,
      reason: "native_json_unavailable_consumer_validation_required")]
    let wire = providerExecutionReceiptToJson(receipt)
    check wire["effective"]["output_mode"].getStr == "consumer_json"
    let first = wire["fingerprint"].getStr
    receipt.adaptations[0].version = "2"
    check providerExecutionReceiptToJson(receipt)["fingerprint"].getStr != first
    receipt.adaptations[0].effective = %true
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)

  test "effective defaults and dropped options are both visible adaptations":
    var receipt = sampleReceipt()
    receipt.effective.options.topP = none(float)
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)
    receipt.adaptations = @[ProviderAdaptation(id: "factory.omit-top-p", version: "1",
      field: "options.top_p", requested: %1.0, effective: newJNull(),
      reason: "explicit_policy_omits_parameter")]
    discard providerExecutionReceiptToJson(receipt)
    receipt.effective.options.timeoutMs = some(200000)
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)

  test "required capabilities cannot be admitted as unknown or unsupported":
    for state in ["unknown", "unsupported"]:
      var receipt = sampleReceipt()
      receipt.capabilities[0].support = state
      receipt.capabilities[0].resolution = "refused"
      expect CatchableError:
        discard providerExecutionReceiptToJson(receipt)
      receipt.admitted = false
      receipt.reason = "required_capability_unavailable"
      let wire = providerExecutionReceiptToJson(receipt)
      check not providerExecutionReceiptFromJson(wire).admitted

  test "refusal without an effective selection is explicit and fingerprinted":
    var receipt = sampleReceipt()
    receipt.admitted = false
    receipt.hasEffective = false
    receipt.reason = "provider_configuration"
    let wire = providerExecutionReceiptToJson(receipt)
    check wire["effective"].kind == JNull
    check not providerExecutionReceiptFromJsonStrict($wire).hasEffective
    receipt.admitted = true
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)

  test "no silent provider model or endpoint substitution":
    for field in ["provider", "model", "base_url"]:
      var receipt = sampleReceipt()
      case field
      of "provider": receipt.effective.selection.provider = "openai"
      of "model": receipt.effective.selection.model = "substituted"
      else: receipt.effective.selection.baseUrl = "https://other.invalid/v1"
      expect CatchableError:
        discard providerExecutionReceiptToJson(receipt)

  test "canonical selection normalization is recorded and never changes identity":
    var receipt = sampleReceipt()
    receipt.requested.selection = ProviderSelection(provider: " OPENAI ",
      model: " exact-model ", baseUrl: "https://EXAMPLE.invalid:443/v1/")
    receipt.effective.selection.provider = "openai"
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)

    for (field, before, after) in [
        ("selection.provider", " OPENAI ", "openai"),
        ("selection.model", " exact-model ", "exact-model"),
        ("selection.base_url", "https://EXAMPLE.invalid:443/v1/", "https://example.invalid/v1")]:
      receipt.adaptations.add(ProviderAdaptation(id: "factory.canonical-selection", version: "1",
        field: field, requested: %before, effective: %after, reason: "canonical_selection_normalization"))
    let wire = providerExecutionReceiptToJson(receipt)
    check wire["requested"]["selection"]["provider"].getStr == " OPENAI "
    check wire["requested"]["selection"]["model"].getStr == " exact-model "
    check wire["requested"]["selection"]["base_url"].getStr.endsWith("/")
    check providerExecutionReceiptFromJson(wire).effective.selection.model == "exact-model"
    receipt.requested.selection.baseUrl = "https://example.invalid/another-api"
    receipt.adaptations[2].requested = %receipt.requested.selection.baseUrl
    expect CatchableError:
      discard providerExecutionReceiptToJson(receipt)

  test "whitespace-only selection stays requested while explicit defaults are recorded":
    var receipt = sampleReceipt()
    receipt.requested.selection = ProviderSelection(provider: " ", model: " ", baseUrl: " ")
    for (field, after) in [("selection.provider", "openai-compatible"),
        ("selection.model", "exact-model"), ("selection.base_url", "https://example.invalid/v1")]:
      receipt.adaptations.add(ProviderAdaptation(id: "factory.explicit-default", version: "1",
        field: field, requested: %" ", effective: %after, reason: "empty_selection_resolved_by_configuration"))
    let wire = providerExecutionReceiptToJson(receipt)
    check wire["requested"]["selection"]["base_url"].getStr == " "
    check providerExecutionReceiptFromJson(wire).effective.selection.baseUrl == "https://example.invalid/v1"

  test "closed receipts reject forged fingerprints schemas extra fields and URL secrets":
    let original = providerExecutionReceiptToJson(sampleReceipt())
    for variant in ["fingerprint", "schema", "extra", "secret_url", "nested_extra", "duplicate_capability"]:
      let node = original.copy()
      case variant
      of "fingerprint": node["fingerprint"] = %repeat('0', 64)
      of "schema": node["schema"] = %"nimfactory.provider-execution/9.0"
      of "extra": node["api_key"] = %"secret"
      of "secret_url":
        node["requested"]["selection"]["base_url"] = %"https://user:secret@example.invalid/v1"
      of "nested_extra": node["effective"]["authorization"] = %"Bearer secret"
      else: node["capabilities"].add(node["capabilities"][0].copy())
      expect CatchableError:
        discard providerExecutionReceiptFromJson(if variant == "fingerprint": node else: signed(node))
    let missing = original.copy()
    missing.delete("fingerprint")
    expect CatchableError:
      discard providerExecutionReceiptFromJson(missing)

  test "receipt codec makes independent copies of adaptation payloads":
    var receipt = sampleReceipt()
    let requested = providerExecutionOptionsToJson(receipt.requested.options)
    receipt.effective.options.responseSchema = %*{"type":"object", "title":"effective"}
    let effective = providerExecutionOptionsToJson(receipt.effective.options)
    receipt.adaptations = @[ProviderAdaptation(id: "factory.explicit-schema", version: "1",
      field: "options", requested: requested, effective: effective, reason: "host_schema_selected")]
    let wire = providerExecutionReceiptToJson(receipt)
    receipt.effective.options.responseSchema["title"] = %"mutated"
    receipt.adaptations[0].effective["response_schema"]["title"] = %"mutated"
    check wire["effective"]["options"]["response_schema"]["title"].getStr == "effective"
    check wire["adaptations"][0]["effective"]["response_schema"]["title"].getStr == "effective"

  test "shared independent-wire fixtures carry accepted and rejected receipts":
    for name in ["valid_consumer_json", "valid_refusal"]:
      let raw = readFile("tests/fixtures/provider_execution/" & name & ".json")
      let parsed = providerExecutionReceiptFromJsonStrict(raw)
      check parsed.admitted == (name == "valid_consumer_json")
      check providerExecutionReceiptToJson(parsed) == parseJsonStrict(raw)
    for name in ["invalid_unrecorded_option", "invalid_extra_option", "invalid_fingerprint"]:
      expect CatchableError:
        discard providerExecutionReceiptFromJsonStrict(
          readFile("tests/fixtures/provider_execution/" & name & ".json"))

echo "NF_PROVIDER_EXECUTION_CONTRACT_END"
