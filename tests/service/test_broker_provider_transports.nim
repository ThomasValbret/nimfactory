## Only loopback mock HTTP. No credentials, catalogue fetch or paid inference.
import std/[os, json, strutils, tables, net, nativesockets, tempfiles, atomics, times, unittest]
import nimfactory/contracts/[ports, pricing, provider_catalog]
import nimfactory/configuration/providers
import nimfactory/agents/direct_profile
import nimfactory/adapters/nimagent/broker_adapter

type
  ServerArgs = object
    stop: ptr Atomic[bool]
    ports: ptr Channel[int]
    captures: ptr Channel[string]
  MockServer = object
    stop: Atomic[bool]
    ports: Channel[int]
    captures: Channel[string]
    worker: Thread[ServerArgs]
    port: int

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
        args.captures[].send($(%*{"target": target, "headers": headers, "body": body}))
        if "unknown-outcome-witness" in body:
          client.close()
          continue
        let content = if "invalid-json-witness" in body: "not-json" else: "{\"result\":\"ok\"}"
        let response = if "/api/chat" in target:
          %*{"model": "synthetic", "message": {"role": "assistant", "content": content},
            "done": true, "done_reason": "stop", "prompt_eval_count": 100, "eval_count": 50}
          else:
            %*{"id": "synthetic", "object": "chat.completion", "choices": [
              {"index": 0, "message": {"role": "assistant", "content": content}, "finish_reason": "stop"}],
              "usage": {"prompt_tokens": 100, "completion_tokens": 50, "total_tokens": 150}}
        let payload = $response
        client.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " &
          $payload.len & "\r\nConnection: close\r\n\r\n" & payload)
      except CatchableError: discard
      finally:
        if not client.isNil: client.close()

proc start(server: var MockServer) =
  server.stop.store(false)
  server.ports.open()
  server.captures.open()
  createThread(server.worker, serve, ServerArgs(stop: addr server.stop,
    ports: addr server.ports, captures: addr server.captures))
  server.port = server.ports.recv()

proc stop(server: var MockServer) =
  server.stop.store(true)
  joinThread(server.worker)
  server.ports.close()
  server.captures.close()

proc drain(server: var MockServer): seq[JsonNode] =
  while true:
    let captured = server.captures.tryRecv()
    if not captured.dataAvailable: break
    result.add(parseJson(captured.msg))

proc binding(provider, base: string; model = "gpt-5-shaped-test-model"): ModelBinding =
  ModelBinding(provider: provider, baseUrl: base, model: model, maxTokens: 256)

proc request(b: ModelBinding; text = "Return JSON."): BrokerRequest =
  BrokerRequest(binding: b, messages: @[BrokerMessage(role: "user", content: text)],
    options: BrokerRequestOptions(maxRetries: 0, timeoutMs: 2000))

proc catalogEntry(provider, model, base: string; expired = false): JsonNode =
  let observed = (now().utc - initDuration(hours = 1)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let expires = (now().utc + initDuration(hours = (if expired: -1 else: 1), minutes = 30)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  %*{"provider": provider, "id": model, "name": model, "base_url": base,
    "source_url": "https://example.test/verified-pricing", "observed_at": observed, "expires_at": expires,
    "pricing": {"status": "known", "currency": "USD", "unit": ProviderPriceUnit,
      "input": "2000000", "output": "6000000", "cached_input": "500000",
      "source_url": "https://example.test/verified-pricing", "observed_at": observed,
      "expires_at": expires, "method": "verified_snapshot", "verification_ref": "offline-fixture"}}

proc writeCatalog(path: string; entries: JsonNode) =
  let generated = (now().utc - initDuration(hours = 1)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  writeFile(path, $(%*{"schema": ProviderCatalogSchema, "generated_at": generated, "models": entries}))

template hermetic(body: untyped) =
  block:
    var before = initTable[string, tuple[present: bool, value: string]]()
    var keys = @["NIMFACTORY_ALLOW_NETWORK", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_KEYS_FILE",
      "NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL", "NIMFACTORY_LOCAL_ONLY",
      "NIMFACTORY_PROVIDER_CATALOG", "NIMFACTORY_REASONING_EFFORT", "NIMFACTORY_PRIVATE_TRACE_DIR"]
    for key in ProviderKeyEnvNames: keys.add(key)
    for definition in providerDefinitions():
      keys.add(definition["base_url_env"].getStr)
      keys.add(definition["model_env"].getStr)
    for key in keys:
      if before.hasKey(key): continue
      before[key] = (existsEnv(key), getEnv(key))
      delEnv(key)
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    try: body
    finally:
      for key, old in before:
        if old.present: putEnv(key, old.value)
        else: delEnv(key)

suite "broker provider transport and endpoint-bound accounting":
  test "generic compatible endpoint can be explicitly used without authentication":
    hermetic:
      var server: MockServer
      server.start()
      defer: server.stop()
      # An unrelated service key must never be reused at the custom endpoint.
      putEnv("OPENAI_API_KEY", "synthetic-unrelated-key")
      let broker = newNimAgentBrokerAdapter()
      let base = "http://127.0.0.1:" & $server.port & "/v1"
      let response = broker.invoke(request(binding("openai-compatible", base)))
      check response.ok
      check not response.costKnown
      let captured = server.drain()
      check captured.len == 1
      if captured.len == 1:
        check "authorization:" notin captured[0]["headers"].getStr.toLowerAscii
        check "synthetic-unrelated-key" notin $captured[0]

  test "named compatibility providers keep identity, key and token parameter":
    hermetic:
      var server: MockServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      let base = "http://127.0.0.1:" & $server.port & "/custom/v1"
      for id in ["openrouter", "groq", "mistral", "deepseek", "together", "fireworks", "xai", "openai-compatible"]:
        let key = providerDefinition(id)["key_env"].getStr
        putEnv(key, "synthetic-" & id & "-credential")
        let response = broker.invoke(request(binding(id, base)))
        check response.ok
        check response.providerKind == id
        check response.providerProtocol == "openai"
        check not response.costKnown
        let captured = server.drain()
        check captured.len == 1
        if captured.len == 1:
          check captured[0]["target"].getStr == "POST /custom/v1/chat/completions HTTP/1.1"
          check "Bearer synthetic-" & id & "-credential" in captured[0]["headers"].getStr
          let wire = parseJson(captured[0]["body"].getStr)
          check wire.hasKey(if id in ["groq", "xai"]: "max_completion_tokens" else: "max_tokens")
          check not wire.hasKey(if id in ["groq", "xai"]: "max_tokens" else: "max_completion_tokens")
        delEnv(key)

  test "cloud structured profiles use explicit consumer JSON, never native format":
    hermetic:
      var server: MockServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      let base = "http://127.0.0.1:" & $server.port
      let traceRoot = createTempDir("nf-cloud-trace-", "")
      defer: removeDir(traceRoot)
      when defined(posix):
        setFilePermissions(traceRoot, {fpUserRead, fpUserWrite, fpUserExec})
      putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", traceRoot)
      putEnv("OLLAMA_API_KEY", "synthetic-cloud-credential")
      var req = BrokerRequest(binding: binding("ollama-cloud", base, "test:cloud"),
        userPrompt: "Return one JSON object.", attemptId: "cloud-planner-1", budgetScope: "offline")
      check prepareDirectRequestV1(req, "planner", "offline-cloud-planner").ok
      check req.options.forceJson
      let response = broker.invoke(req)
      check response.ok
      check response.providerKind == "ollama-cloud"
      check response.providerProtocol == "ollama"
      check response.structuredOutputMode == "consumer_json"
      check not response.costKnown
      check response.promptTokens == 100
      let captured = server.drain()
      check captured.len == 1
      if captured.len == 1:
        check captured[0]["target"].getStr == "POST /api/chat HTTP/1.1"
        check "Bearer synthetic-cloud-credential" in captured[0]["headers"].getStr
        let wire = parseJson(captured[0]["body"].getStr)
        check not wire.hasKey("format")
        check not wire.hasKey("response_format")
      var traceCount = 0
      for kind, path in walkDir(traceRoot):
        if kind != pcDir: continue
        inc traceCount
        let intent = parseJson(readFile(path / "intent.json"))
        let completed = parseJson(readFile(path / "completion.json"))
        check intent["options"]["force_json"].getBool
        check intent["provider_protocol"].getStr == "ollama"
        check intent["structured_output_mode"].getStr == "consumer_json"
        check completed["structured_output_mode"].getStr == "consumer_json"
        check completed["captured_exchanges"].getInt == 1
      check traceCount == 1
      var lowlevel = request(binding("ollama-cloud", base, "test:cloud"))
      lowlevel.options.forceJson = true
      let denied = broker.invoke(lowlevel)
      check not denied.ok
      check denied.code == "structured_output_unsupported"
      check server.drain().len == 0

  test "invalid consumer JSON and transport interruption each remain single attempts":
    hermetic:
      var server: MockServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      let base = "http://127.0.0.1:" & $server.port
      var req = BrokerRequest(binding: binding("ollama-cloud", base, "test:cloud"),
        userPrompt: "invalid-json-witness", attemptId: "cloud-planner-2", budgetScope: "offline")
      check prepareDirectRequestV1(req, "planner", "offline-cloud-planner").ok
      let response = broker.invoke(req)
      check not response.ok
      check response.code == "structured_output_invalid"
      check response.usageReported
      check response.promptTokens == 100
      check server.drain().len == 1
      let interrupted = broker.invoke(request(binding("ollama", base), "unknown-outcome-witness"))
      check not interrupted.ok
      check not interrupted.costKnown
      check interrupted.costMicroUsd == "unknown"
      check server.drain().len == 1

  test "fresh exact catalog governs quotes and actual receipts including invalid JSON":
    hermetic:
      var server: MockServer
      server.start()
      defer: server.stop()
      let temp = createTempDir("nf-provider-catalog-", "")
      defer: removeDir(temp)
      let path = temp / "catalog.json"
      putEnv("NIMFACTORY_PROVIDER_CATALOG", path)
      let base = "http://127.0.0.1:" & $server.port
      let broker = newNimAgentBrokerAdapter()
      let b = binding("ollama-cloud", base, "test:cloud")
      writeCatalog(path, %*[catalogEntry(b.provider, b.model, b.baseUrl)])
      let quote = broker.quoteCost(b, 100, 50)
      check quote.costKnown
      check quote.costMicroUsd == "500"
      check quote.accountingKind == "estimated"
      check not broker.quoteCost(binding("ollama", base, b.model), 100, 50).costKnown
      check not broker.quoteCost(binding(b.provider, base, b.model & "-suffix"), 100, 50).costKnown
      check not broker.quoteCost(binding(b.provider, base & "/other", b.model), 100, 50).costKnown
      var req = BrokerRequest(binding: b, userPrompt: "invalid-json-witness",
        attemptId: "cloud-priced-1", budgetScope: "offline")
      check prepareDirectRequestV1(req, "planner", "offline-cloud-planner").ok
      let response = broker.invoke(req)
      check not response.ok
      check response.code == "structured_output_invalid"
      check response.costKnown
      check response.costMicroUsd == quote.costMicroUsd
      check server.drain().len == 1
      writeCatalog(path, %*[catalogEntry(b.provider, b.model, b.baseUrl, expired = true)])
      check not broker.quoteCost(b, 100, 50).costKnown
      writeFile(path, "{\"schema\":\"broken\"}")
      check not broker.quoteCost(b, 100, 50).costKnown

  test "local zero requires explicit compatible configuration and success":
    hermetic:
      var server: MockServer
      server.start()
      defer: server.stop()
      let broker = newNimAgentBrokerAdapter()
      let base = "http://127.0.0.1:" & $server.port
      let b = binding("ollama", base, "local-test")
      check not broker.invoke(request(b)).costKnown
      check server.drain().len == 1
      putEnv("NIMFACTORY_LOCAL_ONLY", "1")
      let local = broker.invoke(request(b))
      check local.ok and local.costKnown
      check local.costMicroUsd == "0"
      check broker.quoteCost(b, 100, 50).costKnown
      check server.drain().len == 1
      let cloud = broker.invoke(request(binding("ollama", base, "test:cloud")))
      check not cloud.ok
      check cloud.code == "local_only_conflict"
      check server.drain().len == 0
      let interrupted = broker.invoke(request(b, "unknown-outcome-witness"))
      check not interrupted.ok and not interrupted.costKnown
      check server.drain().len == 1

  test "offline gate rejects every remote preset before transport":
    hermetic:
      let broker = newNimAgentBrokerAdapter()
      for id in ["ollama", "ollama-cloud", "lmstudio", "llamacpp", "openrouter", "groq",
          "mistral", "deepseek", "together", "fireworks", "xai", "openai-compatible"]:
        let response = broker.invoke(request(binding(id, "https://example.invalid/v1")))
        check not response.ok
        check response.code == "provider_unavailable"
        check "network disabled" in response.message

  test "remote custom endpoint cannot inherit the public OpenAI price":
    hermetic:
      let broker = newNimAgentBrokerAdapter()
      let quote = broker.quoteCost(binding("openai", "https://example.invalid/v1", "gpt-4o-mini"), 100, 50)
      check not quote.costKnown
      check quote.costMicroUsd == "unknown"

  test "an explicitly missing catalogue does not fall back to legacy prices":
    hermetic:
      let temp = createTempDir("nf-missing-provider-catalog-", "")
      defer: removeDir(temp)
      putEnv("NIMFACTORY_PROVIDER_CATALOG", temp / "missing.json")
      let broker = newNimAgentBrokerAdapter()
      let quote = broker.quoteCost(binding("openai", "https://api.openai.com/v1", "gpt-4o-mini"), 100, 50)
      check not quote.costKnown
      check quote.costMicroUsd == "unknown"
