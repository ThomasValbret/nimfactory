## Host configuration only: no HTTP, credentials or model calls.
import std/[unittest, os, json, options, tables, strutils]
import nimfactory/contracts/[context, provider_execution, ports]
import nimfactory/contracts/canonical as canonical
import nimfactory/configuration/providers as configuration
import nimfactory/mission/provider as roles
import nimfactory/mission/context as missionContext

type EchoConfigurationBroker = ref object of BrokerPort
  calls: int
  lastRequest: BrokerRequest
  hasReply: bool
  reply: BrokerResponse

method invoke(b: EchoConfigurationBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  b.lastRequest = req
  if b.hasReply: return b.reply
  BrokerResponse(ok: true, available: true,
    rawText: "echo synthetic-active-credential",
    normalizedText: "echo synthetic-active-credential",
    costKnown: true, costMicroUsd: "0", accountingKind: "reported")

template hermetic(body: untyped) =
  block:
    var before = initTable[string, tuple[present: bool, value: string]]()
    for key in ["NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL",
                "NIMFACTORY_GENERATION_OPTIONS", "NIMFACTORY_REASONING_EFFORT",
                "NIMFACTORY_ROLE_PLANNER_GENERATION_OPTIONS",
                "NIMFACTORY_ROLE_PLANNER_PROVIDER", "NIMFACTORY_ROLE_PLANNER_MODEL",
                "NIMFACTORY_ROLE_PLANNER_BASE_URL", "NIMFACTORY_LOCAL_ONLY",
                "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_ALLOW_NETWORK",
                "OPENAI_COMPATIBLE_API_KEY"]:
      before[key] = (existsEnv(key), getEnv(key))
      delEnv(key)
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    putEnv("NIMFACTORY_PROVIDER", "openai-compatible")
    putEnv("NIMFACTORY_MODEL", "synthetic-model")
    putEnv("NIMFACTORY_BASE_URL", "http://127.0.0.1:19876/v1")
    try: body
    finally:
      for key, old in before:
        if old.present: putEnv(key, old.value)
        else: delEnv(key)

suite "shared presence-aware generation configuration":
  test "planned requests keep the legacy unspecified temperature sentinel":
    hermetic:
      let broker = EchoConfigurationBroker()
      discard roles.callPlannedApi(missionContext.MissionContext(userPrompt: "fixture"),
        broker = broker, profileId = "direct", bindingOverride = ModelBinding(
          provider: "openai-compatible", model: "synthetic-model",
          baseUrl: "http://127.0.0.1:19876/v1", temperature: 0.4))
      check broker.calls == 1
      check broker.lastRequest.binding.temperature == 0.4
      check broker.lastRequest.options.temperature == -1.0

  test "direct routes require the same normalization proof as native routes":
    hermetic:
      let raw = "```json\n{\"answer\":\"raw\"}\n```"
      let normalized = "{\"answer\":\"raw\"}"
      let broker = EchoConfigurationBroker(hasReply: true,
        reply: BrokerResponse(ok: true, available: true, rawText: raw,
          normalizedText: normalized, promptTokens: 2, completionTokens: 3,
          usageReported: true, costKnown: true, costMicroUsd: "5", accountingKind: "reported"))
      let plain = roles.callPlannedApi(missionContext.MissionContext(userPrompt: "fixture"),
        broker = broker, profileId = "direct")
      check plain.rawText == raw
      broker.reply.normalizationReceipt = %*{"schema": "nimfactory.provider-normalization/0.1",
        "profile": "json.fence/1", "accepted": true, "changed": true,
        "raw_sha256": canonical.sha256Hex(raw), "normalized_sha256": canonical.sha256Hex(normalized)}
      let accepted = roles.callPlannedApi(missionContext.MissionContext(userPrompt: "fixture"),
        broker = broker, profileId = "direct")
      check accepted.ok
      check accepted.rawText == normalized
      check accepted.providerRawText == raw
      broker.reply.normalizationReceipt["schema"] = %"unsupported-version"
      let rejected = roles.callPlannedApi(missionContext.MissionContext(userPrompt: "fixture"),
        broker = broker, profileId = "direct")
      check not rejected.ok
      check rejected.code == "normalization_receipt_invalid"
      check rejected.rawText == raw
      check rejected.costKnown and rejected.costMicroUsd == "5"
      check rejected.promptTokens == 2 and rejected.completionTokens == 3
      check broker.calls == 3

  test "both provider representations keep the active credential redacted":
    hermetic:
      putEnv("OPENAI_COMPATIBLE_API_KEY", "synthetic-active-credential")
      let broker = EchoConfigurationBroker()
      let response = roles.callPlannedApi(missionContext.MissionContext(userPrompt: "fixture"),
        broker = broker, profileId = "direct")
      check broker.calls == 1
      check response.ok
      check "synthetic-active-credential" notin response.rawText
      check "synthetic-active-credential" notin response.providerRawText
      let view = roles.providerToJson(response)
      check "synthetic-active-credential" notin view["raw_text"].getStr
      check "synthetic-active-credential" notin view["normalized_text"].getStr

  test "role options merge field by field and can explicitly clear reasoning":
    hermetic:
      putEnv("NIMFACTORY_GENERATION_OPTIONS", """{"temperature":0.7,"top_p":0.8,"reasoning_effort":"high","stop":["END"]}""")
      putEnv("NIMFACTORY_ROLE_PLANNER_GENERATION_OPTIONS", """{"temperature":0,"reasoning_effort":"","stop":[]}""")
      let binding = roles.resolveRoleBinding("planner")
      check binding.binding.generation.temperature == some(0.0)
      check binding.binding.generation.topP == some(0.8)
      check binding.binding.generation.reasoningEffort == some("")
      check binding.binding.generation.stop.get.len == 0
      let view = roles.roleBindingToJson(binding)
      check view["generation"]["temperature"].getFloat == 0.0
      check view["generation"]["stop"].len == 0
      let effective = configuration.resolveProviderConfig(binding.binding)
      check effective.errorCode.len == 0
      check effective.generation.reasoningEffort == some("")
      check effective.generation.topP == some(0.8)

  test "explicit binding values override global configuration without aliasing":
    hermetic:
      putEnv("NIMFACTORY_GENERATION_OPTIONS", """{"force_json":true,"temperature":0.9}""")
      var binding = ModelBinding(provider: "openai-compatible", model: "synthetic-model",
        baseUrl: "http://127.0.0.1:19876/v1")
      binding.generation = providerExecutionOptionsFromJsonStrict(
        """{"force_json":false,"temperature":0,"response_schema":{"type":"object"}}""")
      var effective = configuration.resolveProviderConfig(binding)
      check effective.errorCode.len == 0
      check effective.generation.forceJson == some(false)
      check effective.generation.temperature == some(0.0)
      effective.generation.responseSchema["description"] = %"changed copy"
      check not binding.generation.responseSchema.hasKey("description")

  test "legacy effort alias is a fallback and an explicit empty role value clears it":
    hermetic:
      putEnv("NIMFACTORY_REASONING_EFFORT", "high")
      check configuration.configuredGenerationOptions().reasoningEffort == some("high")
      putEnv("NIMFACTORY_GENERATION_OPTIONS", """{"reasoning_effort":"low"}""")
      check configuration.configuredGenerationOptions().reasoningEffort == some("low")
      putEnv("NIMFACTORY_ROLE_PLANNER_GENERATION_OPTIONS", """{"reasoning_effort":""}""")
      check roles.resolveRoleBinding("planner").binding.generation.reasoningEffort == some("")

  test "malformed or unknown host options refuse before a provider is considered":
    hermetic:
      let binding = ModelBinding(provider: "openai-compatible", model: "synthetic-model",
        baseUrl: "http://127.0.0.1:19876/v1")
      for raw in ["{", """{"temptemperature":0}""", """{"api_key":"synthetic-private-value"}"""]:
        putEnv("NIMFACTORY_GENERATION_OPTIONS", raw)
        let configured = configuration.resolveProviderConfig(binding)
        check configured.errorCode == "generation_options_invalid"
        check configured.error == "invalid host generation options (closed presence-aware contract required)"

  test "binding codec preserves old shape and roundtrips explicit options":
    let legacy = ModelBinding(provider: "openai", model: "example", maxTokens: 256)
    check not modelBindingToJson(legacy).hasKey("generation")
    var enriched = legacy
    enriched.generation = providerExecutionOptionsFromJsonStrict(
      """{"temperature":0,"force_json":false,"stop":[],"response_schema":null,"final_normalization_profile":"off"}""")
    let serialized = modelBindingToJson(enriched)
    let restored = modelBindingFromJson(serialized)
    check providerExecutionOptionsToJson(restored.generation) == serialized["generation"]
    var broken = serialized.copy()
    broken["generation"]["unknown_field"] = %true
    expect CatchableError:
      discard modelBindingFromJson(broken)
