## Offline native boundary: the real SDK loop, a recording BrokerPort and local
## tool callbacks. Including the adapter lets the request-options overload be
## exercised directly without adding a production bypass or test-only API.
import std/[unittest, options]
include ../../src/nimfactory/adapters/nimagent/agent_builder

type RecordingBroker = ref object of BrokerPort
  requests: seq[BrokerRequest]
  replies: seq[BrokerResponse]

type RecordingLedger = ref object of BudgetLedger
  reservations, settlements, unknown, releases: int
  settledUsage: JsonNode

method reserve*(ledger: RecordingLedger; scope, attemptId: string; maxSends: int;
                maxMicroUsd: string): JsonNode {.gcsafe.} =
  inc ledger.reservations
  %*{"reservation_id": "offline-reservation-" & $ledger.reservations}

method settle*(ledger: RecordingLedger; reservationId: string; usage: JsonNode) {.gcsafe.} =
  inc ledger.settlements
  ledger.settledUsage = usage.copy()

method markUnknown*(ledger: RecordingLedger; reservationId, reason: string) {.gcsafe.} =
  inc ledger.unknown

method releaseBeforeSend*(ledger: RecordingLedger; reservationId: string) {.gcsafe.} =
  inc ledger.releases

method invoke*(b: RecordingBroker; req: BrokerRequest): BrokerResponse =
  b.requests.add(req)
  if b.replies.len == 0:
    return BrokerResponse(ok: true, available: true, rawText: "done", status: "ok",
      finishReason: "stop", promptTokens: 7, completionTokens: 3,
      usageReported: true, costKnown: true, costMicroUsd: "5", accountingKind: "reported",
      executionReceipt: %*{"schema": "fixture-execution", "attempt_id": req.attemptId})
  b.replies[min(b.requests.high, b.replies.high)]

proc nativeSpec(): AgentSpec =
  AgentSpec(roleId: roleId("native-options-test"), budgetScope: "default",
    binding: ModelBinding(provider: "openai-compatible", model: "fixture-only",
      baseUrl: "http://127.0.0.1:0", maxTokens: 256),
    limits: RunLimits(maxSteps: 3, maxTokens: 256, timeoutMs: 2000))

proc nativeProvider(broker: RecordingBroker; spec = nativeSpec()): BrokerLlmProvider =
  BrokerLlmProvider(broker: broker, spec: spec, options: defaultGenerationOptions(),
    cancelToken: BrokerCancelToken(), lastCostKnown: true,
    lastCostMicroUsd: "0", lastAccountingKind: "reported")

proc output(text = "done"; calls: seq[BrokerToolCall] = @[]): BrokerResponse =
  BrokerResponse(ok: true, available: true, rawText: text, status: "ok",
    finishReason: (if calls.len > 0: "tool_calls" else: "stop"),
    promptTokens: 7, completionTokens: 3, usageReported: true,
    costKnown: true, costMicroUsd: "5", accountingKind: "reported", toolCalls: calls,
    executionReceipt: %*{"schema": "fixture-execution", "route": "scripted"})

proc lookupTool(observed: ptr seq[string]; customSchema: JsonNode = nil): Tool =
  Tool(name: "lookup", description: "Fixture lookup, no external effect",
    schema: (if customSchema != nil: customSchema else:
      %*{"type": "object", "properties": {"value": {"type": "string"}},
      "required": ["value"], "additionalProperties": false}),
    permissions: defaultSafePermissions(),
    action: proc(args: JsonNode): Future[string] {.async.} =
      observed[].add(args["value"].getStr)
      return "observed")

proc withLookup(broker: RecordingBroker; observed: ptr seq[string];
                profile = "json.fence/1"; tooled = false;
                customSchema: JsonNode = nil): AgentResult =
  let builder = newNimagentAgentBuilder(broker = broker)
  builder.registerTool(lookupTool(observed, customSchema))
  var spec = nativeSpec()
  spec.tools = @[toolRef("lookup")]
  spec.toolNormalizationProfile = profile
  if tooled:
    builder.runTooledCoder(spec, HostServices(), "lookup", "", "")
  else:
    builder.buildAgent(spec, HostServices()).runPrompt("lookup")

suite "Native generation options, no hidden mutation":
  test "request overload forwards schema, zero, sampling, effort and token parameter":
    let broker = RecordingBroker()
    let provider = nativeProvider(broker)
    var opts = defaultGenerationOptions()
    opts.temperature = some(0.0)
    opts.topP = some(0.6)
    opts.maxTokens = some(123)
    opts.timeoutMs = 321
    opts.maxRetries = 4
    opts.stop = @["END"]
    opts.reasoningEffort = "low"
    opts.useMaxCompletionTokens = true
    opts.schemaName = "fixture_result"
    opts.responseSchema = %*{"type": "object", "properties": {"value": {"type": "string"}},
      "required": ["value"], "additionalProperties": false}
    discard waitFor provider.generate(@[userMsg("test")], nil, true, opts)
    check broker.requests.len == 1
    let received = broker.requests[0].options.generation
    check received.temperature == some(0.0)
    check received.topP == some(0.6)
    check received.maxOutputTokens == some(123)
    check received.timeoutMs == some(321)
    check received.maxRetries == some(0)
    check received.stop == some(@["END"])
    check received.reasoningEffort == some("low")
    check received.useMaxCompletionTokens == some(true)
    check received.forceJson == some(true)
    check received.schemaName == some("fixture_result")
    check received.responseSchema == opts.responseSchema
    check provider.options.temperature.isNone
    check provider.options.timeoutMs == 60000
    check provider.options.maxRetries == 2
    check provider.options.responseSchema.isNil

  test "consecutive requests own their schema and stop lists":
    let broker = RecordingBroker()
    let provider = nativeProvider(broker)
    var first = defaultGenerationOptions()
    first.temperature = some(0.0)
    first.stop = @["FIRST"]
    first.responseSchema = %*{"type": "object", "properties": {"x": {"type": "string"}}}
    first.schemaName = "first"
    discard waitFor provider.generate(@[userMsg("first")], nil, false, first)
    first.responseSchema["properties"]["x"]["type"] = %"integer"
    first.stop[0] = "MUTATED"
    var second = defaultGenerationOptions()
    second.temperature = some(0.7)
    second.stop = @["SECOND"]
    discard waitFor provider.generate(@[userMsg("second")], nil, false, second)
    check broker.requests[0].options.generation.responseSchema["properties"]["x"]["type"].getStr == "string"
    check broker.requests[0].options.generation.stop.get == @["FIRST"]
    check broker.requests[1].options.generation.temperature == some(0.7)
    check broker.requests[1].options.generation.stop.get == @["SECOND"]
    check broker.requests[1].options.generation.responseSchema.isNil

  test "native SDK loop retains explicit binding options including false and empty stop":
    let broker = RecordingBroker()
    let builder = newNimagentAgentBuilder(broker = broker)
    var spec = nativeSpec()
    spec.binding.generation = ProviderExecutionOptions(temperature: some(0.0),
      topP: some(0.4), maxOutputTokens: some(91), timeoutMs: some(999),
      forceJson: some(false), useMaxCompletionTokens: some(false), stop: some(newSeq[string]()),
      reasoningEffort: some("medium"), schemaName: some("native_result"),
      responseSchema: %*{"type": "object", "properties": {"result": {"type": "string"}}})
    let result = builder.buildAgent(spec, HostServices()).runPrompt("test")
    check result.ok
    check broker.requests.len == 1
    let options = broker.requests[0].options.generation
    check options.temperature == some(0.0)
    check options.topP == some(0.4)
    check options.maxOutputTokens == some(91)
    check options.timeoutMs == some(999)
    check options.forceJson == some(false)
    check options.useMaxCompletionTokens == some(false)
    check options.stop == some(newSeq[string]())
    check options.reasoningEffort == some("medium")
    check options.schemaName == some("native_result")
    check options.responseSchema == spec.binding.generation.responseSchema
    check result.executionReceipts.kind == JArray
    check result.executionReceipts.len == 1
    check result.executionReceipts[0]["schema"].getStr == "fixture-execution"

  test "explicit schema removal never invents an SDK default schema name":
    let cleared = ProviderExecutionOptions(responseSchema: newJNull())
    let inherited = ProviderExecutionOptions(responseSchema: %*{"type": "object"},
      schemaName: some("inherited_result"))
    for generation in [cleared, mergeProviderExecutionOptions(inherited, cleared)]:
      let broker = RecordingBroker()
      var spec = nativeSpec()
      spec.binding.generation = generation
      check spec.binding.generation.schemaName.isNone
      let result = newNimagentAgentBuilder(broker = broker).buildAgent(spec, HostServices()).runPrompt("test")
      check result.ok
      check broker.requests.len == 1
      check broker.requests[0].options.generation.responseSchema.kind == JNull
      check broker.requests[0].options.generation.schemaName.isNone

  test "output envelope is clamped in both binding and generation":
    let broker = RecordingBroker()
    var spec = nativeSpec()
    spec.limits.maxTokens = 80
    let provider = nativeProvider(broker, spec)
    var opts = defaultGenerationOptions()
    opts.maxTokens = some(200)
    discard waitFor provider.generate(@[userMsg("test")], nil, false, opts)
    check broker.requests[0].binding.maxTokens == 80
    check broker.requests[0].options.generation.maxOutputTokens == some(80)

  test "exact usage counter presence survives the SDK bridge":
    var partial = output()
    partial.usageReceipt = %*{"schema": "nimfactory.provider-usage/0.1", "reported": true,
      "counter_presence": ["input_tokens"], "counters": {"input_tokens": 7},
      "complete_for_token_quote": false}
    let broker = RecordingBroker(replies: @[partial])
    let response = waitFor nativeProvider(broker).generate(@[userMsg("test")])
    check response.usage.isReported
    check response.usage.hasCounter(ucInput)
    check not response.usage.hasCounter(ucOutput)
    check not response.usage.hasCounter(ucTotal)
    check not response.usage.hasCounter(ucCache)
    var zeros = output()
    zeros.promptTokens = 0
    zeros.completionTokens = 0
    zeros.usageReceipt = %*{"schema": "nimfactory.provider-usage/0.1", "reported": true,
      "counter_presence": ["input_tokens", "output_tokens", "total_tokens"],
      "counters": {"input_tokens": 0, "output_tokens": 0, "total_tokens": 0},
      "complete_for_token_quote": true}
    let zeroBroker = RecordingBroker(replies: @[zeros])
    let measured = waitFor nativeProvider(zeroBroker).generate(@[userMsg("zeros")])
    check measured.usage.isReported
    check measured.usage.hasCounter(ucInput)
    check measured.usage.hasCounter(ucOutput)
    check measured.usage.hasCounter(ucTotal)
    check measured.usage.totalTokens == 0

  test "pre-send refusal keeps its execution receipt and never becomes unknown cost":
    for rejection in ["generation_option_unsupported", "profile_admission_denied"]:
      let receipt = %*{"schema": "fixture-execution", "admitted": false,
        "reason": rejection}
      let broker = RecordingBroker(replies: @[BrokerResponse(ok: false,
        status: "rejected", code: rejection, executionReceipt: receipt)])
      let ledger = RecordingLedger()
      let result = newNimagentAgentBuilder(broker = broker).buildAgent(nativeSpec(),
        HostServices(ledger: ledger)).runPrompt("test")
      check not result.ok
      check result.status == rejection
      check broker.requests.len == 1
      check result.executionReceipts.len == 1
      check result.executionReceipts[0] == receipt
      check result.costKnown
      check result.costMicroUsd == "0"
      check ledger.reservations == 1
      check ledger.releases == 1
      check ledger.settlements == 0
      check ledger.unknown == 0

  test "an unsupported SDK POST ceiling is refused without a broker send":
    let broker = RecordingBroker()
    var opts = defaultGenerationOptions()
    opts.sendRegistry = newProviderSendRegistry(1)
    let provider = nativeProvider(broker)
    expect FactoryError:
      discard waitFor provider.generate(@[userMsg("test")], nil, false, opts)
    check broker.requests.len == 0
    check provider.lastErrorCode == "generation_option_unsupported"

  test "accepted broker final normalization keeps its original and charge":
    let raw = "```json\n{\"result\":\"ok\"}\n```"
    let normalized = "{\"result\":\"ok\"}"
    var reply = output(raw)
    reply.normalizedText = normalized
    reply.normalizationReceipt = %*{"schema": "nimfactory.provider-normalization/0.1",
      "profile": "json.fence/1", "accepted": true, "changed": true,
      "raw_sha256": canonical.sha256Hex(raw),
      "normalized_sha256": canonical.sha256Hex(normalized), "rules": []}
    let broker = RecordingBroker(replies: @[reply])
    let result = newNimagentAgentBuilder(broker = broker).buildAgent(nativeSpec(), HostServices()).runPrompt("test")
    check result.ok
    check result.rawText == normalized
    check broker.requests.len == 1
    check result.costKnown and result.costMicroUsd == "5"
    check result.normalizationReceipt["final_responses"].len == 1
    let pair = result.normalizationReceipt["final_responses"][0]
    check pair["attempt_id"].getStr == broker.requests[0].attemptId
    check pair["raw_text"].getStr == raw
    check pair["normalized_text"].getStr == normalized
    check pair["receipt"] == reply.normalizationReceipt

  test "normalized text without a matching accepted receipt is never substituted":
    var reply = output("original")
    reply.normalizedText = "replacement"
    let broker = RecordingBroker(replies: @[reply])
    let provider = nativeProvider(broker)
    let unchanged = waitFor provider.generate(@[userMsg("test")])
    check unchanged.content == "original"
    reply.normalizationReceipt = %*{"profile": "json.fence/1", "accepted": true,
      "changed": true, "raw_sha256": "mismatched", "normalized_sha256": "mismatched"}
    let invalidBroker = RecordingBroker(replies: @[reply])
    let invalid = nativeProvider(invalidBroker)
    expect FactoryError:
      discard waitFor invalid.generate(@[userMsg("test")])
    check invalidBroker.requests.len == 1
    check invalid.lastCostKnown and invalid.lastCostMicroUsd == "5"
    check invalid.lastErrorCode == "normalization_receipt_invalid"

  test "a differently typed normalization receipt cannot authorize substitution":
    var reply = output("original")
    reply.normalizedText = "replacement"
    reply.normalizationReceipt = %*{"schema": "another-contract/99",
      "profile": "json.fence/1", "accepted": true, "changed": true,
      "raw_sha256": canonical.sha256Hex(reply.rawText),
      "normalized_sha256": canonical.sha256Hex(reply.normalizedText)}
    let broker = RecordingBroker(replies: @[reply])
    let provider = nativeProvider(broker)
    expect FactoryError:
      discard waitFor provider.generate(@[userMsg("test")])
    check broker.requests.len == 1
    check provider.lastErrorCode == "normalization_receipt_invalid"
    check provider.lastCostKnown and provider.lastCostMicroUsd == "5"

  test "a post-response schema refusal settles its known bill and never retries":
    var rejected = output("invalid JSON")
    rejected.ok = false
    rejected.code = "structured_output_invalid"
    rejected.status = "rejected"
    rejected.message = "schema validation failed"
    let broker = RecordingBroker(replies: @[rejected])
    let ledger = RecordingLedger()
    let result = newNimagentAgentBuilder(broker = broker).buildAgent(nativeSpec(),
      HostServices(ledger: ledger)).runPrompt("test")
    check not result.ok
    check result.status == "structured_output_invalid"
    check broker.requests.len == 1
    check result.costKnown
    check result.costMicroUsd == "5"
    check result.promptTokens == 7
    check result.completionTokens == 3
    check ledger.reservations == 1
    check ledger.settlements == 1
    check ledger.settledUsage["cost_microusd"].getStr == "5"
    check ledger.unknown == 0
    check ledger.releases == 0

  test "a completed empty native response settles usage but never executes or retries":
    var empty = output("")
    empty.ok = false
    empty.code = "empty_response"
    empty.status = "rsCompleted"
    empty.usageReceipt = %*{"schema":"nimfactory.provider-usage/0.1",
      "reported":true, "complete_for_token_quote":true,
      "counter_presence":["input_tokens","output_tokens"],
      "counters":{"input_tokens":7,"output_tokens":3}}
    for variant in ["known","missing_usage","unknown_cost","transport","missing_counter"]:
      var reply = empty
      case variant
      of "missing_usage": reply.usageReported = false
      of "unknown_cost": reply.costKnown = false
      of "transport": reply.status = "unknown"
      of "missing_counter":
        reply.usageReceipt = empty.usageReceipt.copy()
        reply.usageReceipt["counters"].delete("output_tokens")
      else: discard
      let broker = RecordingBroker(replies: @[reply])
      let ledger = RecordingLedger()
      let result = newNimagentAgentBuilder(broker = broker).buildAgent(nativeSpec(),
        HostServices(ledger: ledger)).runPrompt("test")
      check not result.ok
      check broker.requests.len == 1
      check ledger.reservations == 1 and ledger.releases == 0
      if variant == "known":
        check result.status == "empty_response"
        check result.costKnown and result.costMicroUsd == "5"
        check ledger.settlements == 1 and ledger.unknown == 0
      else:
        check ledger.settlements == 0 and ledger.unknown == 1
        check not result.costKnown

suite "Explicit bounded native tool normalization":
  test "unsupported tool schema is refused before a broker invocation":
    var observed: seq[string]
    let broker = RecordingBroker()
    let result = withLookup(broker, addr observed, customSchema =
      %*{"type": "object", "properties": {"value": {"type": "string", "pattern": "^a$"}}})
    check not result.ok
    check result.status == "normalization_schema_unsupported"
    check broker.requests.len == 0
    check observed.len == 0
    check result.costKnown and result.costMicroUsd == "0"

  test "unsafe floating integers never reach native tools, with or without a fence":
    for raw in ["{\"value\":1e30}", "```json\n{\"value\":1e30}\n```"]:
      var observed: seq[string]
      let broker = RecordingBroker(replies: @[
        output("", @[BrokerToolCall(id: "call-a", name: "lookup", arguments: raw)]), output()])
      let result = withLookup(broker, addr observed, customSchema =
        %*{"type": "object", "properties": {"value": {"type": "integer"}}, "required": ["value"]})
      check observed.len == 0
      check broker.requests.len == 2
      check result.costKnown and result.costMicroUsd == "10"
      check result.normalizationReceipt["events"][^1]["rule"].getStr == "factory.schema"
      check result.normalizationReceipt["events"][^1]["status"].getStr == "refused"
      check result.normalizationReceipt["calls"][0]["raw_arguments"].getStr == raw
      check result.normalizationReceipt["calls"][0]["normalized_arguments"].getStr == raw

  test "exact JSON fence is normalized for both native and tooled entrypoints":
    for tooled in [false, true]:
      var observed: seq[string]
      let raw = "```json\n{\"value\":\"alpha\"}\n```"
      let broker = RecordingBroker(replies: @[
        output("", @[BrokerToolCall(id: "call-a", name: "lookup", arguments: raw)]),
        output()])
      let result = withLookup(broker, addr observed, tooled = tooled)
      check result.ok
      check observed == @["alpha"]
      check broker.requests.len == 2
      check result.costKnown
      check result.costMicroUsd == "10"
      check result.promptTokens == 14
      check result.completionTokens == 6
      let receipt = result.normalizationReceipt
      check receipt["profile"].getStr == "json.fence/1"
      check not receipt["homologated"].getBool
      check receipt["max_bytes"].getInt == 65536
      check receipt["calls"].len == 1
      check receipt["calls"][0]["call_id"].getStr == "call-a"
      check receipt["calls"][0]["tool"].getStr == "lookup"
      check receipt["calls"][0]["raw_arguments"].getStr == raw
      check receipt["calls"][0]["normalized_arguments"].getStr == "{\"value\":\"alpha\"}"
      check receipt["events"][0]["rule"].getStr == "json.fence"
      check receipt["events"][0]["version"].getStr == "1"
      check receipt["events"][0]["status"].getStr == "validated"
      var continued = false
      for message in broker.requests[1].messages:
        if message.role == "assistant" and message.toolCalls.len > 0:
          check message.toolCalls[0].id == "call-a"
          check message.toolCalls[0].arguments == "{\"value\":\"alpha\"}"
          continued = true
      check continued

  test "normalization stays off by default":
    var observed: seq[string]
    let broker = RecordingBroker(replies: @[
      output("", @[BrokerToolCall(id: "call-a", name: "lookup",
        arguments: "```json\n{\"value\":\"alpha\"}\n```")]), output()])
    let result = withLookup(broker, addr observed, profile = "")
    check observed.len == 0
    check result.normalizationReceipt["enabled"].getBool == false
    check result.normalizationReceipt["calls"].len == 0

  test "invalid, oversized or nonexact envelopes never dispatch a tool":
    for raw in ["```json\n{\"value\":\"a\",\"value\":\"b\"}\n```",
                "```json\n{\"wrong\":\"a\"}\n```",
                "```json\n{\"value\":2}\n```",
                "before```json\n{\"value\":\"a\"}\n```",
                "```json\n{\"value\":\"" & repeat("x", 65536) & "\"}\n```"]:
      var observed: seq[string]
      let broker = RecordingBroker(replies: @[
        output("", @[BrokerToolCall(id: "call-a", name: "lookup", arguments: raw)]), output()])
      let result = withLookup(broker, addr observed)
      check observed.len == 0
      check result.normalizationReceipt["calls"][0]["raw_arguments"].getStr == raw
      check result.normalizationReceipt["calls"][0]["normalized_arguments"].getStr == raw
      check result.normalizationReceipt["events"][^1]["status"].getStr == "refused"
      check broker.requests.len == 2
      check result.costMicroUsd == "10"

  test "plain valid JSON is unchanged and several calls retain order":
    var observed: seq[string]
    let broker = RecordingBroker(replies: @[
      output("", @[BrokerToolCall(id: "call-a", name: "lookup", arguments: "{\"value\":\"a\"}"),
                   BrokerToolCall(id: "call-b", name: "lookup", arguments: "```json\n{\"value\":\"b\"}\n```")]), output()])
    let result = withLookup(broker, addr observed)
    check observed == @["a", "b"]
    check result.normalizationReceipt["calls"].len == 2
    check result.normalizationReceipt["calls"][0]["raw_arguments"] == result.normalizationReceipt["calls"][0]["normalized_arguments"]
    check result.normalizationReceipt["events"][0]["status"].getStr == "unchanged"
    check result.normalizationReceipt["calls"][1]["call_id"].getStr == "call-b"

  test "text mentioning a tool is not converted into a structured call":
    var observed: seq[string]
    let raw = "{\"tool_calls\":[{\"id\":\"call-a\",\"name\":\"lookup\",\"arguments\":{\"value\":\"alpha\"}}]}"
    let broker = RecordingBroker(replies: @[output(raw)])
    let result = withLookup(broker, addr observed)
    check result.ok
    check observed.len == 0
    check broker.requests.len == 1
    check result.rawText == raw
    check result.normalizationReceipt["calls"].len == 0

  test "unknown normalization profile is refused before a broker invocation":
    var observed: seq[string]
    let broker = RecordingBroker()
    let result = withLookup(broker, addr observed, profile = "repair-everything/latest")
    check not result.ok
    check result.status == "normalization_profile_unsupported"
    check broker.requests.len == 0
    check observed.len == 0
    check result.costKnown and result.costMicroUsd == "0"

  test "old qualification lock cannot authorize a new normalization profile":
    let denied = nativeNormalizationAdmission("json.fence/1", strictProfileLock = true)
    check not denied.ok
    check denied.reason == "normalization_profile_unqualified"
    check not denied.receipt["homologated"].getBool
