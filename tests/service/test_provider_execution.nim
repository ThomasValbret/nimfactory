## Independent acceptance witnesses at BrokerPort -> loopback HTTP.
## No real provider, real credential, price fetch or catalogue discovery is used.
import std/[os, json, strutils, tables, net, nativesockets, tempfiles, atomics, times, unittest, options]
import nimfactory/contracts/[ports, pricing, provider_catalog]
import nimfactory/configuration/providers
import nimfactory/adapters/nimagent/broker_adapter
import nimfactory/adapters/nimagent/generation_adapter
import nimfactory/agents/direct_profile

type
  ServerArgs = object
    stop: ptr Atomic[bool]
    ports: ptr Channel[int]
    captures: ptr Channel[string]
  WireServer = object
    stopFlag: Atomic[bool]
    ports: Channel[int]
    captures: Channel[string]
    worker: Thread[ServerArgs]
    port: int

const Families = [
  (provider: "openai", protocol: "openai", suffix: "/v1"),
  (provider: "gemini", protocol: "gemini", suffix: "/v1beta"),
  (provider: "anthropic", protocol: "anthropic", suffix: "/v1"),
  (provider: "ollama", protocol: "ollama", suffix: "")
]

proc wireResponse(protocol, mode: string; content = "wire-witness-ok"): JsonNode =
  let inputPresent = mode in ["complete", "input", "zero"]
  let outputPresent = mode in ["complete", "output", "zero"]
  let inputCount = if mode == "zero": 0 else: 100
  let outputCount = if mode == "zero": 0 else: 50
  var usage = newJObject()
  case protocol
  of "gemini":
    result = %*{"candidates": [{"content": {"role": "model", "parts": [{"text": content}]},
      "finishReason": "STOP"}]}
    if inputPresent: usage["promptTokenCount"] = %inputCount
    if outputPresent: usage["candidatesTokenCount"] = %outputCount
    if mode == "total": usage["totalTokenCount"] = %150
    if mode != "absent": result["usageMetadata"] = usage
  of "anthropic":
    result = %*{"id": "synthetic", "type": "message", "role": "assistant",
      "content": [{"type": "text", "text": content}], "stop_reason": "end_turn"}
    if inputPresent: usage["input_tokens"] = %inputCount
    if outputPresent: usage["output_tokens"] = %outputCount
    if mode != "absent": result["usage"] = usage
  of "ollama":
    result = %*{"model": "synthetic-model", "message": {"role": "assistant", "content": content},
      "done": true, "done_reason": "stop"}
    if inputPresent: result["prompt_eval_count"] = %inputCount
    if outputPresent: result["eval_count"] = %outputCount
  else:
    result = %*{"id": "synthetic", "object": "chat.completion", "choices": [
      {"index": 0, "message": {"role": "assistant", "content": content}, "finish_reason": "stop"}]}
    if inputPresent: usage["prompt_tokens"] = %inputCount
    if outputPresent: usage["completion_tokens"] = %outputCount
    if mode == "total": usage["total_tokens"] = %150
    if mode != "absent": result["usage"] = usage

proc serve(args: ServerArgs) {.thread, gcsafe.} =
  {.cast(gcsafe).}:
    let server = newSocket()
    server.setSockOpt(OptReuseAddr, true)
    server.bindAddr(Port(0), "127.0.0.1")
    server.listen()
    args.ports[].send(int(server.getLocalAddr()[1]))
    defer: server.close()
    while not args.stop[].load():
      var ready = @[server.getFd()]
      if selectRead(ready, 25) <= 0: continue
      var client: Socket
      try:
        server.accept(client)
        var line, headers, target: string
        var length = 0
        client.readLine(line, timeout = 2000)
        target = line.strip()
        while true:
          client.readLine(line, timeout = 2000)
          if line in ["", "\r\n"]: break
          headers.add(line.strip() & "\n")
          if line.toLowerAscii().startsWith("content-length:"):
            length = parseInt(line.split(':', 1)[1].strip())
        var body = newString(length)
        var received = 0
        while received < length:
          let n = client.recv(addr body[received], length - received)
          if n <= 0: break
          received += n
        body.setLen(received)
        args.captures[].send($(%*{"target": target, "headers": headers, "body": body}))
        if "wire-drop-after-send" in body: continue
        let protocol = if ":generateContent" in target: "gemini"
          elif "/v1/messages" in target: "anthropic"
          elif "/api/chat" in target: "ollama"
          else: "openai"
        var mode = "complete"
        for candidate in ["input", "output", "total", "absent", "zero"]:
          if "wire-usage-" & candidate in body: mode = candidate
        let content = if "wire-json-fence" in body: "```json\n{\"result\":\"ok\"}\n```"
          elif "wire-json-prose" in body: "Outside text.\n```json\n{\"result\":\"ok\"}\n```"
          elif "wire-json-invalid" in body: "```json\n{\"result\":\n```"
          elif "wire-json-oversize" in body: "```json\n{\"result\":\"" & repeat('x', 65536) & "\"}\n```"
          elif "wire-json-plain" in body: "{\"result\":\"ok\"}"
          else: "wire-witness-ok"
        let payload = $wireResponse(protocol, mode, content)
        client.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " &
          $payload.len & "\r\nConnection: close\r\n\r\n" & payload)
      except CatchableError: discard
      finally:
        if not client.isNil: client.close()

proc start(server: var WireServer) =
  server.stopFlag.store(false)
  server.ports.open()
  server.captures.open()
  createThread(server.worker, serve, ServerArgs(stop: addr server.stopFlag,
    ports: addr server.ports, captures: addr server.captures))
  server.port = server.ports.recv()

proc stop(server: var WireServer) =
  server.stopFlag.store(true)
  joinThread(server.worker)
  server.ports.close()
  server.captures.close()

proc drain(server: var WireServer): seq[JsonNode] =
  while true:
    let item = server.captures.tryRecv()
    if not item.dataAvailable: break
    result.add(parseJson(item.msg))

template hermetic(body: untyped) =
  block:
    var before = initTable[string, tuple[present: bool, value: string]]()
    var names = @["NIMFACTORY_ALLOW_NETWORK", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_KEYS_FILE",
      "NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL", "NIMFACTORY_LOCAL_ONLY",
      "NIMFACTORY_PROVIDER_CATALOG", "NIMFACTORY_REASONING_EFFORT", "NIMFACTORY_PRIVATE_TRACE_DIR",
      "NIMFACTORY_GENERATION_OPTIONS", "OPENAI_API_BASE"]
    for key in ProviderKeyEnvNames: names.add(key)
    for definition in providerDefinitions():
      names.add(definition["base_url_env"].getStr)
      names.add(definition["model_env"].getStr)
    for key in names:
      if before.hasKey(key): continue
      before[key] = (existsEnv(key), getEnv(key))
      delEnv(key)
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    for key in ["OPENAI_API_KEY", "GEMINI_API_KEY", "ANTHROPIC_API_KEY"]:
      putEnv(key, "synthetic-wire-witness")
    try: body
    finally:
      for key, old in before:
        if old.present: putEnv(key, old.value)
        else: delEnv(key)

proc request(provider, base: string; prompt = "wire-usage-complete"): BrokerRequest =
  BrokerRequest(binding: ModelBinding(provider: provider, baseUrl: base,
    model: "synthetic-model", maxTokens: 256),
    messages: @[BrokerMessage(role: "user", content: prompt)],
    options: BrokerRequestOptions(maxRetries: 0, timeoutMs: 2000))

proc pricedEntry(provider, base: string): JsonNode =
  let observed = (now().utc - initDuration(hours = 1)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let expires = (now().utc + initDuration(hours = 1)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  %*{"provider": provider, "id": "synthetic-model", "name": "synthetic-model", "base_url": base,
    "source_url": "https://example.test/offline-prices", "observed_at": observed, "expires_at": expires,
    "pricing": {"status": "known", "currency": "USD", "unit": ProviderPriceUnit,
      "input": "2000000", "output": "6000000", "source_url": "https://example.test/offline-prices",
      "observed_at": observed, "expires_at": expires, "method": "verified_snapshot",
      "verification_ref": "synthetic-wire-fixture"}}

suite "provider execution admission, wire fidelity and accounting":
  test "explicit zero temperature reaches each protocol unchanged":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      for family in Families:
        checkpoint family.protocol
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        var req = request(family.provider, base)
        req.options.temperature = 0.0
        let response = broker.invoke(req)
        check response.ok
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          let value = case family.protocol
            of "gemini": wire{"generationConfig", "temperature"}
            of "ollama": wire{"options", "temperature"}
            else: wire{"temperature"}
          check not value.isNil
          if not value.isNil:
            check value.kind in {JInt, JFloat}
            check value.getFloat == 0.0

  test "missing required usage counters never become reported zero through pricing":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let directory = createTempDir("nf-wire-pricing-", "")
      defer: removeDir(directory)
      let path = directory / "catalog.json"
      putEnv("NIMFACTORY_PROVIDER_CATALOG", path)
      var entries = newJArray()
      for family in Families:
        entries.add(pricedEntry(family.provider, "http://127.0.0.1:" & $server.port & family.suffix))
      writeFile(path, $(%*{"schema": ProviderCatalogSchema,
        "generated_at": now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'"), "models": entries}))
      let broker = newNimAgentBrokerAdapter()
      for family in Families:
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        for mode in ["complete", "input", "output", "total", "absent", "zero"]:
          checkpoint family.protocol & " / " & mode
          let response = broker.invoke(request(family.provider, base, "wire-usage-" & mode))
          check response.ok
          check server.drain().len == 1
          check response.usageReceipt{"schema"}.getStr == "nimfactory.provider-usage/0.1"
          check response.usageReceipt{"complete_for_token_quote"}.getBool == (mode in ["complete", "zero"])
          let counters = response.usageReceipt{"counters"}
          if mode in ["complete", "input", "zero"]:
            check counters{"input_tokens"}.getInt(-1) == (if mode == "zero": 0 else: 100)
          else:
            check counters{"input_tokens"}.isNil
          if mode in ["complete", "output", "zero"]:
            check counters{"output_tokens"}.getInt(-1) == (if mode == "zero": 0 else: 50)
          else:
            check counters{"output_tokens"}.isNil
          if mode in ["complete", "zero"]:
            check response.usageReported
            check response.costKnown
            check response.costMicroUsd == (if mode == "zero": "0" else: "500")
          else:
            check not response.costKnown
            check response.costMicroUsd == "unknown"
            check response.accountingKind == "unknown"

  test "an observed send followed by transport loss remains one unknown attempt":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      for family in Families:
        checkpoint family.protocol
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        let response = broker.invoke(request(family.provider, base, "wire-drop-after-send"))
        check not response.ok
        check not response.costKnown
        check response.costMicroUsd == "unknown"
        check response.accountingKind == "unknown"
        check server.drain().len == 1

  test "explicit generation options are both receipted and emitted on four protocols":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      for family in Families:
        checkpoint family.protocol
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        var req = request(family.provider, base)
        req.options.generation.temperature = some(0.0)
        req.options.generation.topP = some(0.25)
        req.options.generation.stop = some(@["END", "HALT"])
        req.options.generation.maxOutputTokens = some(73)
        req.options.generation.maxRetries = some(0)
        req.options.generation.forceJson = some(false)
        if family.protocol == "openai":
          req.options.generation.useMaxCompletionTokens = some(true)
        if family.protocol == "ollama":
          req.options.generation.contextWindow = some(2048)
        let response = broker.invoke(req)
        check response.ok
        let captured = server.drain()
        check captured.len == 1
        let receipt = response.executionReceipt
        check receipt{"schema"}.getStr == "nimfactory.provider-execution/0.1"
        check receipt{"admitted"}.getBool
        check receipt{"requested", "selection", "provider"}.getStr == family.provider
        check receipt{"requested", "selection", "base_url"}.getStr == base
        check receipt{"effective", "protocol"}.getStr == family.protocol
        check receipt{"effective", "selection", "provider"}.getStr == family.provider
        check receipt{"effective", "selection", "base_url"}.getStr == base
        check receipt{"effective", "selection", "model"}.getStr == "synthetic-model"
        check receipt{"effective", "output_mode"}.getStr == "text"
        check receipt{"fingerprint"}.getStr.len == 64
        check "synthetic-wire-witness" notin $receipt
        for layer in ["requested", "effective"]:
          let selected = receipt{layer, "options"}
          check selected{"temperature"}.getFloat(-1) == 0.0
          check selected{"top_p"}.getFloat(-1) == 0.25
          check selected{"stop"} == %*["END", "HALT"]
          check selected{"max_output_tokens"}.getInt(-1) == 73
          check selected{"max_retries"}.getInt(-1) == 0
          check selected{"force_json"} == %false
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          case family.protocol
          of "gemini":
            check wire{"generationConfig", "temperature"}.getFloat(-1) == 0.0
            check wire{"generationConfig", "topP"}.getFloat(-1) == 0.25
            check wire{"generationConfig", "stopSequences"} == %*["END", "HALT"]
            check wire{"generationConfig", "maxOutputTokens"}.getInt(-1) == 73
            check wire{"generationConfig", "responseMimeType"}.isNil
            check receipt{"effective", "output_token_parameter"}.getStr == "maxOutputTokens"
          of "ollama":
            check wire{"options", "temperature"}.getFloat(-1) == 0.0
            check wire{"options", "top_p"}.getFloat(-1) == 0.25
            check wire{"options", "stop"} == %*["END", "HALT"]
            check wire{"options", "num_predict"}.getInt(-1) == 73
            check wire{"options", "num_ctx"}.getInt(-1) == 2048
            check wire{"format"}.isNil
            check receipt{"effective", "output_token_parameter"}.getStr == "num_predict"
          of "anthropic":
            check wire{"temperature"}.getFloat(-1) == 0.0
            check wire{"top_p"}.getFloat(-1) == 0.25
            check wire{"stop_sequences"} == %*["END", "HALT"]
            check wire{"max_tokens"}.getInt(-1) == 73
            check receipt{"effective", "output_token_parameter"}.getStr == "max_tokens"
          else:
            check wire{"temperature"}.getFloat(-1) == 0.0
            check wire{"top_p"}.getFloat(-1) == 0.25
            check wire{"stop"} == %*["END", "HALT"]
            check wire{"max_completion_tokens"}.getInt(-1) == 73
            check wire{"max_tokens"}.isNil
            check wire{"response_format"}.isNil
            check receipt{"effective", "output_token_parameter"}.getStr == "max_completion_tokens"
        # A broker must snapshot options, not rewrite the caller's next attempt.
        check req.binding.maxTokens == 256
        check req.options.generation.maxOutputTokens.get == 73
        check req.options.generation.stop.get == @["END", "HALT"]
        check req.options.generation.temperature.get == 0.0

  test "non-applicable reasoning and oversized output fail before any POST":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      for family in Families:
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        checkpoint family.protocol & " output envelope"
        var excessive = request(family.provider, base)
        excessive.options.generation.maxOutputTokens = some(257)
        let refused = broker.invoke(excessive)
        check not refused.ok
        check refused.code in BrokerPreSendRejectionCodes
        check not refused.executionReceipt{"admitted"}.getBool(true)
        check refused.executionReceipt{"reason"}.getStr.len > 0
        check refused.executionReceipt{"requested", "options", "max_output_tokens"}.getInt == 257
        check server.drain().len == 0
        if family.protocol in ["gemini", "anthropic", "ollama"]:
          checkpoint family.protocol & " reasoning"
          var unsupported = request(family.provider, base)
          unsupported.options.generation.reasoningEffort = some("high")
          let rejected = broker.invoke(unsupported)
          check not rejected.ok
          check rejected.code in BrokerPreSendRejectionCodes
          check not rejected.executionReceipt{"admitted"}.getBool(true)
          check rejected.executionReceipt{"reason"}.getStr.len > 0
          check rejected.executionReceipt{"requested", "options", "reasoning_effort"}.getStr == "high"
          check server.drain().len == 0

  test "selection receipt retains the request before canonical resolution":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let base = "http://127.0.0.1:" & $server.port & "/v1"
      var req = request("OPENAI", base & "/")
      req.binding.model = " synthetic-model "
      let response = newNimAgentBrokerAdapter().invoke(req)
      check response.ok
      let receipt = response.executionReceipt
      check receipt{"requested", "selection", "provider"}.getStr == "OPENAI"
      check receipt{"requested", "selection", "base_url"}.getStr == base & "/"
      check receipt{"requested", "selection", "model"}.getStr == " synthetic-model "
      check receipt{"effective", "selection", "provider"}.getStr == "openai"
      check receipt{"effective", "selection", "base_url"}.getStr == base
      check receipt{"effective", "selection", "model"}.getStr == "synthetic-model"
      let captured = server.drain()
      check captured.len == 1
      if captured.len == 1:
        check parseJson(captured[0]["body"].getStr){"model"}.getStr == "synthetic-model"
        check captured[0]["target"].getStr == "POST /v1/chat/completions HTTP/1.1"
      check req.binding.provider == "OPENAI"
      check req.binding.baseUrl == base & "/"
      check req.binding.model == " synthetic-model "

  test "schema output distinguishes native wire format from consumer JSON":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      let schema = %*{"type": "object", "properties": {"result": {"type": "string"}},
        "required": ["result"], "additionalProperties": false}
      let originalSchema = $schema
      for family in Families:
        checkpoint family.protocol
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        var req = request(family.provider, base, "wire-json-plain")
        req.options.forceJson = true
        req.options.generation.responseSchema = schema
        if family.protocol == "openai": req.options.generation.schemaName = some("wire_contract")
        let response = broker.invoke(req)
        check response.ok
        let expectedMode = if family.protocol == "anthropic": "consumer_json" else: "native_json"
        check response.structuredOutputMode == expectedMode
        check response.executionReceipt{"effective", "output_mode"}.getStr == expectedMode
        check response.executionReceipt{"requested", "options", "response_schema"} == schema
        check response.executionReceipt{"effective", "options", "response_schema"} == schema
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          case family.protocol
          of "openai":
            check wire{"response_format", "type"}.getStr == "json_schema"
            check wire{"response_format", "json_schema", "name"}.getStr == "wire_contract"
            check wire{"response_format", "json_schema", "strict"}.getBool
            check wire{"response_format", "json_schema", "schema"} == schema
          of "gemini":
            check wire{"generationConfig", "responseMimeType"}.getStr == "application/json"
            check wire{"generationConfig", "responseSchema"} == schema
          of "ollama":
            check wire{"format"} == schema
          else:
            check wire{"response_format"}.isNil
            check originalSchema in wire{"system"}.getStr
        check $schema == originalSchema
        check $req.options.generation.responseSchema == originalSchema
        # A schema keyword ignored by the pinned validator cannot be advertised
        # as checked, even if a remote model might support it natively.
        var unsupported = req
        unsupported.options.generation.responseSchema = schema.copy()
        unsupported.options.generation.responseSchema["properties"]["result"]["pattern"] = %"^a$"
        let denied = broker.invoke(unsupported)
        check not denied.ok
        check denied.code == "generation_option_unsupported"
        check not denied.executionReceipt{"admitted"}.getBool(true)
        check denied.costKnown
        check denied.costMicroUsd == "0"
        check server.drain().len == 0

  test "empty, false and phase-specific options override inherited settings explicitly":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      putEnv("NIMFACTORY_REASONING_EFFORT", "high")
      for family in Families:
        checkpoint family.protocol & " clear inherited reasoning"
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        var req = request(family.provider, base)
        req.options.generation.reasoningEffort = some("")
        let response = broker.invoke(req)
        check response.ok
        check response.executionReceipt{"requested", "options", "reasoning_effort"} == %""
        check response.executionReceipt{"effective", "options", "reasoning_effort"} == %""
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          check wire{"reasoning_effort"}.isNil
          check wire{"think"}.isNil
      delEnv("NIMFACTORY_REASONING_EFFORT")
      let base = "http://127.0.0.1:" & $server.port & "/v1"
      for withTools in [false, true]:
        checkpoint "OpenAI tools=" & $withTools
        var req = request("openai", base)
        req.options.generation.reasoningEffort = some("high")
        req.options.generation.toolReasoningEffort = some("low")
        if withTools:
          req.toolsSchema = %*[{"type": "function", "function": {"name": "inspect_note",
            "description": "Read-only synthetic schema; no tool is invoked by this test.",
            "parameters": {"type": "object", "properties": {}, "additionalProperties": false}}}]
        let response = broker.invoke(req)
        check response.ok
        let expected = if withTools: "low" else: "high"
        check response.executionReceipt{"requested", "options", "reasoning_effort"}.getStr == "high"
        check response.executionReceipt{"requested", "options", "tool_reasoning_effort"}.getStr == "low"
        check response.executionReceipt{"effective", "options", "reasoning_effort"}.getStr == expected
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          check parseJson(captured[0]["body"].getStr){"reasoning_effort"}.getStr == expected
      var legacyToken = request("openai", base)
      legacyToken.binding.model = "gpt-5-synthetic-wire-model"
      legacyToken.options.generation.useMaxCompletionTokens = some(false)
      let overridden = broker.invoke(legacyToken)
      check overridden.ok
      check overridden.executionReceipt{"requested", "options", "use_max_completion_tokens"} == %false
      check overridden.executionReceipt{"effective", "options", "use_max_completion_tokens"} == %false
      check overridden.executionReceipt{"effective", "output_token_parameter"}.getStr == "max_tokens"
      let captured = server.drain()
      check captured.len == 1
      if captured.len == 1:
        let wire = parseJson(captured[0]["body"].getStr)
        check wire{"max_tokens"}.getInt(-1) == 256
        check wire{"max_completion_tokens"}.isNil
      # An explicit null schema cancels its inherited name as one option family.
      let inheritedSchema = %*{"type": "object", "properties": {"result": {"type": "string"}}}
      putEnv("NIMFACTORY_GENERATION_OPTIONS", $(%*{"response_schema": inheritedSchema,
        "schema_name": "inherited_schema"}))
      for family in Families:
        checkpoint family.protocol & " clear inherited schema and name"
        let familyBase = "http://127.0.0.1:" & $server.port & family.suffix
        var clearSchema = request(family.provider, familyBase)
        clearSchema.options.generation.responseSchema = newJNull()
        let cleared = broker.invoke(clearSchema)
        check cleared.ok
        check cleared.executionReceipt{"requested", "options", "response_schema"} == newJNull()
        check cleared.executionReceipt{"requested", "options", "schema_name"}.isNil
        check cleared.executionReceipt{"effective", "options", "response_schema"} == newJNull()
        check cleared.executionReceipt{"effective", "options", "schema_name"}.isNil
        check cleared.executionReceipt{"effective", "output_mode"}.getStr == "text"
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          check wire{"response_format"}.isNil
          check wire{"format"}.isNil
          check wire{"generationConfig", "responseSchema"}.isNil
          check wire{"system"}.isNil
      # Clearing a host policy must work on protocols that cannot express it.
      putEnv("NIMFACTORY_GENERATION_OPTIONS", "{\"tool_reasoning_effort\":\"high\"}")
      for family in Families:
        checkpoint family.protocol & " clear inherited tool reasoning"
        let familyBase = "http://127.0.0.1:" & $server.port & family.suffix
        var clearEffort = request(family.provider, familyBase)
        clearEffort.options.generation.toolReasoningEffort = some("")
        clearEffort.toolsSchema = %*[{"type": "function", "function": {"name": "inspect_note",
          "description": "Synthetic read-only tool declaration.",
          "parameters": {"type": "object", "properties": {}, "additionalProperties": false}}}]
        let cleared = broker.invoke(clearEffort)
        check cleared.ok
        check cleared.executionReceipt{"requested", "options", "tool_reasoning_effort"} == %""
        check cleared.executionReceipt{"effective", "options", "tool_reasoning_effort"} == %""
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          check wire{"reasoning_effort"}.isNil
          check wire{"think"}.isNil

  test "named and local compatibility providers inherit the same generation contract":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      for id in ["openrouter", "groq", "mistral", "deepseek", "together", "fireworks", "xai",
          "openai-compatible", "lmstudio", "llamacpp", "ollama-cloud"]:
        checkpoint id
        let protocol = if id == "ollama-cloud": "ollama" else: "openai"
        let base = "http://127.0.0.1:" & $server.port & (if protocol == "openai": "/v1" else: "")
        let key = providerDefinition(id){"key_env"}.getStr
        if key.len > 0: putEnv(key, "synthetic-wire-witness")
        var req = request(id, base)
        req.options.generation.temperature = some(0.0)
        req.options.generation.maxOutputTokens = some(73)
        let response = broker.invoke(req)
        check response.ok
        check response.providerKind == id
        check response.providerProtocol == protocol
        check response.executionReceipt{"effective", "selection", "provider"}.getStr == id
        check response.executionReceipt{"effective", "options", "temperature"}.getFloat(-1) == 0.0
        check response.executionReceipt{"effective", "options", "max_output_tokens"}.getInt(-1) == 73
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          let wire = parseJson(captured[0]["body"].getStr)
          if protocol == "ollama":
            check wire{"options", "temperature"}.getFloat(-1) == 0.0
            check wire{"options", "num_predict"}.getInt(-1) == 73
          else:
            check wire{"temperature"}.getFloat(-1) == 0.0
            let tokenKey = if id in ["groq", "xai"]: "max_completion_tokens" else: "max_tokens"
            check wire{tokenKey}.getInt(-1) == 73
        if key.len > 0: delEnv(key)

  test "generation overrides cannot disable an admitted planner result contract":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let base = "http://127.0.0.1:" & $server.port & "/v1"
      var req = BrokerRequest(binding: request("openai", base).binding,
        userPrompt: "wire-json-plain", attemptId: "wire-profile-conflict", budgetScope: "offline")
      check prepareDirectRequestV1(req, "planner", "wire-profile-contract").ok
      check req.options.forceJson
      let broker = newNimAgentBrokerAdapter()
      let admitted = broker.invoke(req)
      check admitted.ok
      check server.drain().len == 1
      for conflict in ["force_json", "max_retries", "timeout_ms", "max_output_tokens"]:
        checkpoint conflict
        var tampered = req
        case conflict
        of "force_json": tampered.options.generation.forceJson = some(false)
        of "max_retries": tampered.options.generation.maxRetries = some(1)
        of "timeout_ms": tampered.options.generation.timeoutMs = some(req.options.timeoutMs + 1)
        else: tampered.options.generation.maxOutputTokens = some(req.binding.maxTokens + 1)
        let response = broker.invoke(tampered)
        check not response.ok
        check response.code in BrokerPreSendRejectionCodes or response.code == "profile_admission_denied"
        check server.drain().len == 0

  test "strict profile admission refuses an unqualified final transformation":
    check finalNormalizationAdmissionError("off", strictProfileLock = false) == ""
    check finalNormalizationAdmissionError("off", strictProfileLock = true) == ""
    check finalNormalizationAdmissionError("json.fence/1", strictProfileLock = false) == ""
    check finalNormalizationAdmissionError("json.fence/1", strictProfileLock = true) ==
      "normalization_profile_unqualified"
    for strict in [false, true]:
      check finalNormalizationAdmissionError("unknown-profile", strictProfileLock = strict) ==
        "normalization_profile_unsupported"

  test "explicit final normalization keeps raw text, usage and one physical send":
    hermetic:
      var server: WireServer
      server.start()
      defer: server.stop()
      let directory = createTempDir("nf-wire-normalization-", "")
      defer: removeDir(directory)
      let path = directory / "catalog.json"
      putEnv("NIMFACTORY_PROVIDER_CATALOG", path)
      var entries = newJArray()
      for family in Families:
        entries.add(pricedEntry(family.provider, "http://127.0.0.1:" & $server.port & family.suffix))
      writeFile(path, $(%*{"schema": ProviderCatalogSchema,
        "generated_at": now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'"), "models": entries}))
      let broker = newNimAgentBrokerAdapter()
      for family in Families:
        checkpoint family.protocol
        let base = "http://127.0.0.1:" & $server.port & family.suffix
        var req = request(family.provider, base, "wire-json-fence")
        req.options.forceJson = true
        req.options.generation.finalNormalizationProfile = some("json.fence/1")
        let response = broker.invoke(req)
        check response.ok
        check response.rawText == "```json\n{\"result\":\"ok\"}\n```"
        check response.normalizedText == "{\"result\":\"ok\"}"
        check response.normalizationReceipt{"profile"}.getStr == "json.fence/1"
        check response.normalizationReceipt{"changed"}.getBool
        let rules = response.normalizationReceipt{"rules"}
        check not rules.isNil
        if not rules.isNil:
          check rules.kind == JArray
          check rules.len == 2
          if rules.len == 2:
            check rules[0]{"rule"}.getStr == "json.fence"
            check rules[0]{"version"}.getStr == "1"
            check rules[0]{"validator"}.getStr == "exact_capture+strict_json_object"
            check rules[0]{"schema_scope"}.getStr == "root_object_only"
            check rules[1]{"rule"}.getStr == "factory.schema"
            check rules[1]{"version"}.getStr == "1"
            check rules[1]{"validator"}.getStr == "admitted_subset+value_safety+sdk_json_schema"
            check rules[1]{"schema_scope"}.getStr == "admitted_factory_subset"
            check rules[1]{"status"}.getStr == "validated"
        check response.promptTokens == 100
        check response.completionTokens == 50
        check response.usageReported
        check response.costKnown
        check response.costMicroUsd == "500"
        let captured = server.drain()
        check captured.len == 1
        if family.protocol == "anthropic":
          check response.structuredOutputMode == "consumer_json"
          check response.executionReceipt{"requested", "options", "force_json"} == %true
          check response.executionReceipt{"requested", "options", "response_schema"}.isNil
          check response.executionReceipt{"effective", "options", "force_json"} == %false
          check response.executionReceipt{"effective", "options", "response_schema"} == %*{"type": "object"}
          if captured.len == 1:
            let wire = parseJson(captured[0]["body"].getStr)
            check "JSON" in wire{"system"}.getStr
            check "{\"type\":\"object\"}" in wire{"system"}.getStr
        # A second ordinary request cannot inherit the prior adaptation.
        var plain = request(family.provider, base, "wire-json-plain")
        plain.options.forceJson = true
        let unchanged = broker.invoke(plain)
        check unchanged.ok
        check unchanged.rawText == "{\"result\":\"ok\"}"
        check unchanged.normalizedText == unchanged.rawText
        check not unchanged.normalizationReceipt{"changed"}.getBool(true)
        check server.drain().len == 1
        for item in [
            (prompt: "wire-json-prose", raw: "Outside text.\n```json\n{\"result\":\"ok\"}\n```"),
            (prompt: "wire-json-invalid", raw: "```json\n{\"result\":\n```")]:
          checkpoint item.prompt
          var unsuitable = request(family.provider, base, item.prompt)
          unsuitable.options.forceJson = true
          unsuitable.options.generation.finalNormalizationProfile = some("json.fence/1")
          let refusedCleanup = broker.invoke(unsuitable)
          check not refusedCleanup.ok
          check refusedCleanup.code == "structured_output_invalid"
          check not refusedCleanup.normalizationReceipt{"accepted"}.getBool(true)
          check refusedCleanup.rawText == item.raw
          check refusedCleanup.normalizedText == refusedCleanup.rawText
          check not refusedCleanup.normalizationReceipt{"changed"}.getBool(true)
          check refusedCleanup.costKnown
          check refusedCleanup.costMicroUsd == "500"
          check server.drain().len == 1
      let base = "http://127.0.0.1:" & $server.port & "/v1"
      var large = request("openai", base, "wire-json-oversize")
      large.options.forceJson = true
      large.options.generation.finalNormalizationProfile = some("json.fence/1")
      let bounded = broker.invoke(large)
      check not bounded.ok
      check bounded.code == "structured_output_invalid"
      check not bounded.normalizationReceipt{"accepted"}.getBool(true)
      check bounded.rawText.len > 65536
      check bounded.normalizedText == bounded.rawText
      check not bounded.normalizationReceipt{"changed"}.getBool(true)
      check bounded.costKnown
      check bounded.costMicroUsd == "500"
      check server.drain().len == 1
