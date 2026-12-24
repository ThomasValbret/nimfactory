## Independent acceptance witnesses at BrokerPort -> loopback HTTP.
## No real provider, real credential, price fetch or catalogue discovery is used.
import std/[os, json, strutils, tables, net, nativesockets, tempfiles, atomics, times, unittest]
import nimfactory/contracts/[ports, pricing, provider_catalog]
import nimfactory/configuration/providers
import nimfactory/adapters/nimagent/broker_adapter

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

proc wireResponse(protocol, mode: string): JsonNode =
  let content = "wire-witness-ok"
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
        let payload = $wireResponse(protocol, mode)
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
      "OPENAI_API_BASE"]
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
