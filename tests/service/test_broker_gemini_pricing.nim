## Offline unit tests for R3: .keys parsing, secret redaction, micro-USD pricing,
## resolvePlannedBinding precedence, UsageRollup, and multi-provider BrokerPort adapter
## using synthetic keys and a local ephemeral HTTP mock server (0.00 EUR spend).

import std/[os, json, strutils, tables, net, nativesockets, tempfiles, atomics, sequtils, times]
import nimfactory/contracts/[ports, pricing, provider_catalog]
import nimfactory/agents/direct_profile
import ../qualification/profile_witness
import nimfactory/mission/[context, provider]
import nimfactory/adapters/nimagent/broker_adapter
import nimfactory/project/types

type
  CapturedRequest = object
    reqLine: string
    headersRaw: string
    body: string

  ServerArgs = object
    stopPtr: ptr Atomic[bool]
    portChan: ptr Channel[int]
    capChan: ptr Channel[string]
    secretLeak: cstring

  MockHttpServer = object
    port: Port
    stopFlag: Atomic[bool]
    portChan: Channel[int]
    capChan: Channel[string]
    thr: Thread[ServerArgs]
    captured: seq[string]

proc readHttpRequest(client: Socket): CapturedRequest =
  var headerBuf = ""
  while true:
    var line = ""
    client.readLine(line, timeout = 3000)
    if line == "\r\n" or line == "":
      break
    if result.reqLine.len == 0:
      result.reqLine = line.strip()
    else:
      headerBuf.add(line.strip() & "\n")
  result.headersRaw = headerBuf
  var contentLen = 0
  for hl in headerBuf.splitLines():
    let idx = hl.find(':')
    if idx > 0:
      let name = hl[0 ..< idx].strip().toLowerAscii()
      if name == "content-length":
        try:
          contentLen = parseInt(hl[idx + 1 .. ^1].strip())
        except ValueError:
          contentLen = 0
  if contentLen > 0:
    result.body = newString(contentLen)
    var got = 0
    while got < contentLen:
      let n = client.recv(addr result.body[got], contentLen - got)
      if n <= 0:
        break
      got += n

proc buildJsonHttpResp(status: string; bodyJson: JsonNode): string =
  let payload = $bodyJson
  "HTTP/1.1 " & status & "\r\n" &
    "Content-Type: application/json\r\n" &
    "Content-Length: " & $payload.len & "\r\n" &
    "Connection: close\r\n\r\n" & payload

proc serverWorker(args: ServerArgs) {.thread, gcsafe.} =
  {.cast(gcsafe).}:
    let srvSocket = newSocket()
    srvSocket.setSockOpt(OptReuseAddr, true)
    srvSocket.bindAddr(Port(0), "127.0.0.1")
    srvSocket.listen()
    let (_, p) = srvSocket.getLocalAddr()
    args.portChan[].send(int(p))
    let leakStr = $args.secretLeak
    defer: srvSocket.close()

    while not args.stopPtr[].load():
      var readSocks = @[srvSocket.getFd()]
      if selectRead(readSocks, 50) <= 0:
        continue
      var client: Socket
      try:
        srvSocket.accept(client)
      except CatchableError:
        continue
      try:
        let req = readHttpRequest(client)
        args.capChan[].send(req.reqLine & "\n" & req.headersRaw & "\nNF_BODY\n" & req.body)
        let parts = req.reqLine.split(' ')
        let target = if parts.len >= 2: parts[1] else: "/"

        var resp = ""
        if "profile-rate-limit-witness" in req.body:
          resp = buildJsonHttpResp("429 Too Many Requests", %*{
            "error": {"message": "rate limit", "type": "rate_limit_error"}
          })
        elif "/err-secret" in target or "secret-leak-trigger" in req.body:
          resp = buildJsonHttpResp("401 Unauthorized", %*{
            "error": {"message": "bad x-goog-api-key: " & leakStr & " GEMINI_API_KEY=" & leakStr}
          })
        elif ":generateContent" in target:
          resp = buildJsonHttpResp("200 OK", %*{
            "candidates": [{
              "content": {"role": "model", "parts": [{"text": "gemini-mock-ok"}]},
              "finishReason": "STOP"
            }],
            "usageMetadata": {
              "promptTokenCount": 120,
              "candidatesTokenCount": 30,
              "totalTokenCount": 150
            }
          })
        elif "/v1/messages" in target:
          resp = buildJsonHttpResp("200 OK", %*{
            "id": "msg_mock_1",
            "type": "message",
            "role": "assistant",
            "content": [{"type": "text", "text": "anthropic-mock-ok"}],
            "stop_reason": "end_turn",
            "usage": {
              "input_tokens": 90,
              "output_tokens": 25
            }
          })
        elif "/api/chat" in target:
          resp = buildJsonHttpResp("200 OK", %*{
            "model": "llama3.2",
            "message": {"role": "assistant", "content": "ollama-mock-ok"},
            "done": true,
            "done_reason": "stop",
            "prompt_eval_count": 40,
            "eval_count": 12
          })
        elif "/v1/chat/completions" in target or "/chat/completions" in target:
          # A successful structured transport witness must actually return JSON.
          # Plain-text profiles retain the exact historical response below.
          let structured = parseJson(req.body){"response_format", "type"}.getStr in ["json_object", "json_schema"]
          let content = if structured: "{\"text\":\"openai-compat-mock-ok\"}"
            else: "openai-compat-mock-ok"
          resp = buildJsonHttpResp("200 OK", %*{
            "id": "chatcmpl-mock-1",
            "object": "chat.completion",
            "choices": [{
              "index": 0,
              "message": {"role": "assistant", "content": content},
              "finish_reason": "stop"
            }],
            "usage": {
              "prompt_tokens": 100,
              "completion_tokens": 50,
              "total_tokens": 150
            }
          })
        else:
          resp = buildJsonHttpResp("404 Not Found", %*{"error": "unknown route: " & target})
        client.send(resp)
      except CatchableError:
        discard
      finally:
        client.close()

proc startMockServer(s: var MockHttpServer; secretToLeak: string) =
  s.stopFlag.store(false)
  s.portChan.open()
  s.capChan.open()
  s.captured = @[]
  createThread(s.thr, serverWorker, ServerArgs(
    stopPtr: addr s.stopFlag,
    portChan: addr s.portChan,
    capChan: addr s.capChan,
    secretLeak: cstring(secretToLeak)
  ))
  s.port = Port(s.portChan.recv())

proc drainCaptured(s: var MockHttpServer): seq[string] =
  while true:
    let got = s.capChan.tryRecv()
    if not got.dataAvailable:
      break
    s.captured.add(got.msg)
  s.captured

proc stopMockServer(s: var MockHttpServer) =
  s.stopFlag.store(true)
  joinThread(s.thr)
  s.portChan.close()
  s.capChan.close()

proc saveAndClearEnv(keys: openArray[string]): Table[string, string] =
  result = initTable[string, string]()
  for k in keys:
    result[k] = getEnv(k)
    delEnv(k)

proc restoreEnv(saved: Table[string, string]) =
  for k, v in saved:
    if v.len > 0:
      putEnv(k, v)
    else:
      delEnv(k)

block testKeysParsingRedactionAndPricing:
  let parsed = parseKeysContent("""
# synthetic keys file
export GEMINI_API_KEY="AIzaSySyntheticGeminiTestKey0001" # comment
GOOGLE_API_KEY=AIzaSyShouldNotOverrideGemini0002
OPENAI_API_KEY='sk-proj-SyntheticOpenAITestKey0003'
ANTHROPIC_API_KEY = sk-ant-SyntheticAnthropicTestKey0004
""")
  doAssert parsed["GEMINI_API_KEY"] == "AIzaSySyntheticGeminiTestKey0001"
  doAssert parsed["OPENAI_API_KEY"] == "sk-proj-SyntheticOpenAITestKey0003"
  doAssert parsed["ANTHROPIC_API_KEY"] == "sk-ant-SyntheticAnthropicTestKey0004"

  let rawGoogle = parseKeysContent("GOOGLE_API_KEY=AIzaSyGoogleFallbackKey0005\n")
  doAssert rawGoogle["GEMINI_API_KEY"] == "AIzaSyGoogleFallbackKey0005"

  let rawTokens = parseKeysContent("sk-ant-RawTokenLine0006\nsk-RawOpenAIToken0007\n")
  doAssert rawTokens["ANTHROPIC_API_KEY"] == "sk-ant-RawTokenLine0006"
  doAssert rawTokens["OPENAI_API_KEY"] == "sk-RawOpenAIToken0007"

  let red = redactSecrets(
    "x-goog-api-key: AIzaSyLeakTest123456 x-api-key: sk-ant-LeakTest123456 Authorization: Bearer tok12345 OPENAI_API_KEY=sk-abc1234567890",
    ["custom-secret-val"]
  )
  doAssert "AIzaSyLeakTest123456" notin red
  doAssert "sk-ant-LeakTest123456" notin red
  doAssert "tok12345" notin red
  doAssert "sk-abc1234567890" notin red

  # Pricing table checks (ceiling micro-USD)
  let e1 = estimateCostMicroUsd("gemini", "gemini-2.5-flash", 1000, 500)
  doAssert e1.known and e1.microUsd == 1550'i64 and e1.accountingKind == "estimated"
  let e2 = estimateCostMicroUsd("gemini", "gemini-2.5-flash-lite", 1000, 1000)
  doAssert e2.known and e2.microUsd == 500'i64
  let e3 = estimateCostMicroUsd("gemini", "gemini-2.5-pro", 1000, 1000)
  doAssert e3.known and e3.microUsd == 11_250'i64
  let e4 = estimateCostMicroUsd("gemini", "gemini-2.5-pro", 250_000, 1000)
  doAssert e4.known and e4.microUsd == 640_000'i64
  let e5 = estimateCostMicroUsd("gemini", "models/gemini-2.0-flash", 1000, 1000)
  doAssert e5.known and e5.microUsd == 500'i64
  let e6 = estimateCostMicroUsd("openai", "gpt-4o-mini", 1000, 1000)
  doAssert e6.known and e6.microUsd == 750'i64
  let e7 = estimateCostMicroUsd("anthropic", "claude-3-5-haiku-latest", 1000, 1000)
  doAssert e7.known and e7.microUsd == 4_800'i64
  let e8 = estimateCostMicroUsd("ollama", "llama3.2", 1000, 1000)
  doAssert not e8.known and e8.accountingKind == "unknown"
  let e9 = estimateCostMicroUsd("lmstudio", "local-model", 1000, 1000)
  doAssert not e9.known and e9.accountingKind == "unknown"
  let e10 = estimateCostMicroUsd("llamacpp", "local-model", 1000, 1000)
  doAssert not e10.known and e10.accountingKind == "unknown"
  for localProvider in ["ollama", "lmstudio", "llamacpp"]:
    let explicit = estimateCostMicroUsd(localProvider, "local-model", 1000, 1000, localOnly = true)
    doAssert explicit.known and explicit.microUsd == 0'i64 and explicit.accountingKind == "reported"
  doAssert not estimateCostMicroUsd("ollama", "test:cloud", 1000, 1000, localOnly = true).known
  let eUnknown = estimateCostMicroUsd("gemini", "gemini-unlisted-99", 1000, 1000)
  doAssert not eUnknown.known and eUnknown.accountingKind == "unknown"

block testUsageRollupMicroUsd:
  var u = emptyUsage()
  u.addUsage(1000, 500, "gemini-2.5-flash", "gemini")
  doAssert u.costKnown and u.costMicroUsd == 1550'i64 and u.accountingKind == "estimated"
  let j = usageToJson(u)
  doAssert j{"cost_microusd"}.getStr == "1550"
  doAssert j{"accounting_kind"}.getStr == "estimated"
  let uBack = usageFromJson(j)
  doAssert uBack.costKnown and uBack.costMicroUsd == 1550'i64

  var uUnk = emptyUsage()
  uUnk.addUsage(100, 50, "unlisted-model-x", "gemini")
  doAssert not uUnk.costKnown and uUnk.accountingKind == "unknown"
  let jUnk = usageToJson(uUnk)
  doAssert jUnk{"cost_microusd"}.getStr == "unknown"
  doAssert jUnk{"accounting_kind"}.getStr == "unknown"

  # Missing provider and local forwarding are unknown, never inherited prices.
  var uMixed = emptyUsage()
  uMixed.addUsage(100, 50, "llama3.2", "ollama")
  doAssert not uMixed.costKnown and uMixed.accountingKind == "unknown"
  uMixed.addUsage(1000, 500, "gemini-2.5-flash", "")
  doAssert not uMixed.costKnown and uMixed.accountingKind == "unknown"
  var uMissing = emptyUsage()
  uMissing.addUsage(1000, 500, "gemini-2.5-flash", "")
  doAssert not uMissing.costKnown and uMissing.accountingKind == "unknown"

  # Explicit billable supplier identities retain exact positive cost assertions.
  var uExplicitMixed = emptyUsage()
  uExplicitMixed.addUsage(1000, 1000, "gpt-4o-mini", "openai")
  uExplicitMixed.addUsage(1000, 500, "gemini-2.5-flash", "gemini")
  doAssert uExplicitMixed.provider == "mixed"
  doAssert uExplicitMixed.costKnown and uExplicitMixed.costMicroUsd == 2300'i64
  doAssert uExplicitMixed.accountingKind == "estimated"
  uExplicitMixed.addUsage(100, 50, "unlisted-model-x", "gemini")
  doAssert not uExplicitMixed.costKnown and uExplicitMixed.accountingKind == "unknown"

block testResolvePlannedBindingAndMemoryOnlyKeys:
  let tracked = [
    "NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL",
    "NIMFACTORY_KEYS_FILE", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_ALLOW_NETWORK",
    "NIMFACTORY_LOCAL_ONLY", "NIMFACTORY_PROVIDER_CATALOG",
    "GEMINI_API_KEY", "GOOGLE_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY",
    "OPENAI_BASE_URL", "OPENAI_API_BASE", "OLLAMA_HOST", "LMSTUDIO_HOST", "LLAMACPP_HOST"
  ]
  let saved = saveAndClearEnv(tracked)
  defer: restoreEnv(saved)

  let tmpDir = createTempDir("nf-keys-test-", "")
  defer: removeDir(tmpDir)
  let synKeysPath = tmpDir / "synthetic.keys"
  let synGeminiKey = "AIzaSySyntheticMemOnlyKey123456"
  writeFile(synKeysPath, "GEMINI_API_KEY=" & synGeminiKey & "\n")

  putEnv("NIMFACTORY_KEYS_FILE", synKeysPath)
  let bMem = resolvePlannedBinding()
  doAssert bMem.provider == "gemini" and bMem.model == DefaultGeminiModel
  # Memory-only invariant: must NEVER mutate process env via putEnv!
  doAssert getEnv("GEMINI_API_KEY") == ""
  doAssert resolveApiKeyInMemory("gemini") == synGeminiKey

  # NIMFACTORY_DISABLE_KEYS_FILE=1 blocks reading .keys
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
  doAssert resolveApiKeyInMemory("gemini") == ""
  delEnv("NIMFACTORY_DISABLE_KEYS_FILE")

  # NIMFACTORY_ALLOW_NETWORK=0 blocks reading .keys
  putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
  doAssert resolveApiKeyInMemory("gemini") == ""
  delEnv("NIMFACTORY_ALLOW_NETWORK")

  # OPENAI_BASE_URL + OPENAI_API_KEY overrides .keys Gemini fallback (MockLlmServer compat)
  putEnv("OPENAI_API_KEY", "sk-mock-e2e-000000000000")
  putEnv("OPENAI_BASE_URL", "http://127.0.0.1:19999/v1")
  let bMock = resolvePlannedBinding()
  doAssert bMock.provider == "openai" and bMock.baseUrl == "http://127.0.0.1:19999/v1"

  # NIMFACTORY_PROVIDER takes top precedence
  putEnv("NIMFACTORY_PROVIDER", "anthropic")
  let bAnth = resolvePlannedBinding()
  doAssert bAnth.provider == "anthropic" and bAnth.model == "claude-3-5-haiku-latest"

block testBrokerAdapterAllSixProvidersAndRedaction:
  let tracked = [
    "NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL",
    "NIMFACTORY_KEYS_FILE", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_ALLOW_NETWORK",
    "NIMFACTORY_LOCAL_ONLY", "NIMFACTORY_PROVIDER_CATALOG",
    "GEMINI_API_KEY", "GOOGLE_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY",
    "OPENAI_BASE_URL", "OPENAI_API_BASE", "OLLAMA_HOST", "LMSTUDIO_HOST", "LLAMACPP_HOST"
  ]
  let saved = saveAndClearEnv(tracked)
  defer: restoreEnv(saved)

  let synSecret = "AIzaSyMockServerSecretKey998877"
  var srv: MockHttpServer
  startMockServer(srv, synSecret)
  defer: stopMockServer(srv)
  let baseHttp = "http://127.0.0.1:" & $int(srv.port)

  # Loopback URLs are not a public provider price identity. An explicit fresh
  # synthetic catalogue preserves the monetary assertions on these mock sends.
  let priceDir = createTempDir("nf-mock-price-", "")
  defer: removeDir(priceDir)
  let observed = (now().utc - initDuration(hours = 1)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let expires = (now().utc + initDuration(hours = 1)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  var prices = newJArray()
  for item in [("gemini", "gemini-2.5-flash", "/v1beta", "300000", "2500000", "30000"),
               ("anthropic", "claude-3-5-haiku-latest", "/v1", "800000", "4000000", "80000"),
               ("openai", "gpt-4o-mini", "/v1", "150000", "600000", "75000")]:
    prices.add(%*{"provider": item[0], "id": item[1], "name": item[1], "base_url": baseHttp & item[2],
      "source_url": "https://example.test/offline-prices", "observed_at": observed, "expires_at": expires,
      "pricing": {"status": "known", "currency": "USD", "unit": ProviderPriceUnit,
        "input": item[3], "output": item[4], "cached_input": item[5],
        "source_url": "https://example.test/offline-prices", "observed_at": observed, "expires_at": expires,
        "method": "verified_snapshot", "verification_ref": "offline-test-only"}})
  let pricePath = priceDir / "catalog.json"
  writeFile(pricePath, $(%*{"schema": ProviderCatalogSchema, "generated_at": observed, "models": prices}))
  putEnv("NIMFACTORY_PROVIDER_CATALOG", pricePath)

  let broker = newNimAgentBrokerAdapter()
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")

  # 1. Gemini via local mock server (verifies x-goog-api-key & usageReported inference!)
  putEnv("GEMINI_API_KEY", synSecret)
  let rGemini = broker.invoke(BrokerRequest(
    binding: ModelBinding(
      provider: "gemini",
      model: "gemini-2.5-flash",
      baseUrl: baseHttp & "/v1beta"
    ),
    systemPrompt: "sys",
    userPrompt: "hello gemini"
  ))
  doAssert rGemini.ok, rGemini.message
  doAssert rGemini.rawText == "gemini-mock-ok"
  doAssert rGemini.usageReported, "gemini usageReported must be inferred true when tokens > 0"
  doAssert rGemini.promptTokens == 120 and rGemini.completionTokens == 30
  doAssert rGemini.costKnown and rGemini.accountingKind == "estimated"
  doAssert rGemini.costMicroUsd == "111" # ceil((120*300_000 + 30*2_500_000)/1e6) = 111
  doAssert "x-goog-api-key: " & synSecret in srv.drainCaptured()[^1]

  # 2. Anthropic via local mock server (verifies x-api-key & usageReported inference!)
  putEnv("ANTHROPIC_API_KEY", "sk-ant-MockAnthropicKey001122")
  let rAnth = broker.invoke(BrokerRequest(
    binding: ModelBinding(
      provider: "anthropic",
      model: "claude-3-5-haiku-latest",
      baseUrl: baseHttp
    ),
    systemPrompt: "sys",
    userPrompt: "hello claude"
  ))
  doAssert rAnth.ok, rAnth.message
  doAssert rAnth.rawText == "anthropic-mock-ok"
  doAssert rAnth.usageReported
  doAssert rAnth.promptTokens == 90 and rAnth.completionTokens == 25
  doAssert rAnth.costKnown
  doAssert "x-api-key: sk-ant-MockAnthropicKey001122" in srv.drainCaptured()[^1]

  # 3. OpenAI honoring OPENAI_BASE_URL (when binding.baseUrl is empty)
  putEnv("OPENAI_API_KEY", "sk-mock-openai-0011223344")
  putEnv("OPENAI_BASE_URL", baseHttp & "/v1")
  let rOpenai = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "openai", model: "gpt-4o-mini"),
    systemPrompt: "sys",
    userPrompt: "hello openai"
  ))
  doAssert rOpenai.ok, rOpenai.message
  doAssert rOpenai.rawText == "openai-compat-mock-ok"
  doAssert rOpenai.usageReported and rOpenai.promptTokens == 100 and rOpenai.completionTokens == 50

  # Physical transport witness: one profiled direct inference is one POST,
  # including on a retryable 429. No paid provider or network outside loopback.
  let binding = ModelBinding(provider: "openai", model: "gpt-4o-mini",
    baseUrl: baseHttp & "/v1", maxTokens: 4096)
  let before = srv.drainCaptured().len
  let directCtx = MissionContext(route: "api", systemPrompt: "Return JSON.",
    userPrompt: "profile-rate-limit-witness", ok: true)
  let failedProfile = callPlannedApi(directCtx, broker, role = "planner",
    bindingOverride = binding, attemptId = "http-429-profile", budgetScope = "test/budget")
  doAssert not failedProfile.ok
  doAssert failedProfile.directProfileReceipt{"broker_invoked"}.getBool
  doAssert srv.drainCaptured().len == before + 1, "profiled 429 must not retry"
  var blocked = BrokerRequest(binding: binding, systemPrompt: "Return JSON.",
    userPrompt: "must not send", attemptId: "blocked", budgetScope: "test/budget")
  doAssert prepareDirectRequestV1(blocked, "planner", "test/plan").ok
  blocked.options.maxRetries = 1
  let invalid = broker.invoke(blocked)
  doAssert not invalid.ok and invalid.code == "profile_admission_denied"
  doAssert srv.drainCaptured().len == before + 1, "adapter must reject before POST"
  let validProfile = callPlannedApi(MissionContext(route: "api", systemPrompt: "Return JSON.",
    userPrompt: "valid transport witness", ok: true), broker, role = "planner",
    bindingOverride = binding, attemptId = "http-ok-profile", budgetScope = "test/budget")
  doAssert validProfile.ok, validProfile.message
  doAssert validProfile.rawText == "{\"text\":\"openai-compat-mock-ok\"}"
  doAssert validProfile.normalizationReceipt{"accepted"}.getBool
  doAssert validProfile.costKnown and validProfile.promptTokens == 100
  doAssert srv.drainCaptured().len == before + 2
  echo "direct_profile_http_single_post: ok"

  # Exact per-profile offline transport witnesses, not a proof of model quality.
  for profile in ["direct", "planner", "reviser"]:
    let startCount = srv.drainCaptured().len
    let good = callPlannedApi(MissionContext(route: "api", systemPrompt: "Qualification.",
      userPrompt: "valid transport witness", ok: true), broker, role = profile,
      bindingOverride = binding, attemptId = "qual-ok-" & profile, budgetScope = "test/budget")
    doAssert good.ok and good.costKnown, good.message
    doAssert good.rawText == (if profile == "direct": "openai-compat-mock-ok"
      else: "{\"text\":\"openai-compat-mock-ok\"}")
    let captured = srv.drainCaptured()
    doAssert captured.len == startCount + 1
    let bodyParts = captured[^1].split("\nNF_BODY\n", maxsplit = 1)
    doAssert bodyParts.len == 2
    let wire = parseJson(bodyParts[1])
    doAssert wire{"max_tokens"}.getInt(wire{"max_completion_tokens"}.getInt) == 4096
    doAssert wire{"tools"}.isNil or wire{"tools"}.kind == JNull or wire{"tools"}.len == 0
    doAssert wire{"messages"}.kind == JArray and wire{"messages"}.len == 2
    doAssert wire{"messages"}[0]{"role"}.getStr == "system"
    doAssert wire{"messages"}[1]{"content"}.getStr == "valid transport witness"
    let structured = wire{"response_format", "type"}.getStr == "json_object"
    doAssert structured == (profile != "direct"), $wire
    let fault = callPlannedApi(directCtx, broker, role = profile,
      bindingOverride = binding, attemptId = "qual-429-" & profile, budgetScope = "test/budget")
    doAssert not fault.ok and fault.directProfileReceipt{"broker_invoked"}.getBool
    doAssert fault.directProfileReceipt{"profile_id"}.getStr == profile
    doAssert srv.drainCaptured().len == startCount + 2
    var tamper = BrokerRequest(binding: binding, systemPrompt: "Qualification.",
      userPrompt: "blocked", attemptId: "qual-block-" & profile, budgetScope: "test/budget")
    doAssert prepareDirectRequestV1(tamper, profile, "test/qualification").ok
    tamper.options.maxRetries = 1
    doAssert broker.invoke(tamper).code == "profile_admission_denied"
    doAssert srv.drainCaptured().len == startCount + 2
    emitProfileWitness(profile, "1.1.0", good.directProfileReceipt, %*{
      "scope": "openai_compatible_loopback_transport", "success_posts": 1,
      "rate_limited_posts": 1, "tampered_posts": 0,
      "cost_known": good.costKnown, "prompt_tokens": good.promptTokens,
      "completion_tokens": good.completionTokens,
      "structured_mode_requested": structured, "output_cap_observed": 4096,
      "tool_free_wire_observed": true})

  # 4. Ollama honoring OLLAMA_HOST; local provider name alone proves no zero.
  putEnv("OLLAMA_HOST", baseHttp)
  let uncertainLocal = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "ollama", model: "llama3.2"), userPrompt: "hello local unknown"))
  doAssert uncertainLocal.ok and not uncertainLocal.costKnown
  doAssert uncertainLocal.costMicroUsd == "unknown"
  putEnv("NIMFACTORY_LOCAL_ONLY", "1")
  let rOllama = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "ollama", model: "llama3.2"),
    systemPrompt: "sys",
    userPrompt: "hello ollama"
  ))
  doAssert rOllama.ok, rOllama.message
  doAssert rOllama.rawText == "ollama-mock-ok"
  doAssert rOllama.costKnown and rOllama.costMicroUsd == "0"
  doAssert "host-attested local-only" in rOllama.costNote

  # 5. LM Studio honoring LMSTUDIO_HOST
  putEnv("LMSTUDIO_HOST", baseHttp & "/v1")
  let rLm = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "lmstudio", model: "local-model"),
    systemPrompt: "sys",
    userPrompt: "hello lmstudio"
  ))
  doAssert rLm.ok, rLm.message
  doAssert rLm.rawText == "openai-compat-mock-ok"
  doAssert rLm.costKnown and rLm.costMicroUsd == "0"

  # 6. llama.cpp honoring LLAMACPP_HOST
  putEnv("LLAMACPP_HOST", baseHttp)
  let rLlama = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "llamacpp", model: "local-model"),
    systemPrompt: "sys",
    userPrompt: "hello llamacpp"
  ))
  doAssert rLlama.ok, rLlama.message
  doAssert rLlama.rawText == "openai-compat-mock-ok"
  doAssert rLlama.costKnown and rLlama.costMicroUsd == "0"

  delEnv("NIMFACTORY_LOCAL_ONLY")

  # 7. Error response secret redaction
  let rErr = broker.invoke(BrokerRequest(
    binding: ModelBinding(
      provider: "gemini",
      model: "gemini-2.5-flash",
      baseUrl: baseHttp & "/v1beta"
    ),
    systemPrompt: "sys",
    userPrompt: "secret-leak-trigger"
  ))
  doAssert not rErr.ok
  doAssert synSecret notin rErr.message
  doAssert "[REDACTED]" in rErr.message

  # Private capture is opt-in. The same real HTTP fixture witnesses wire
  # equality, scope correlation, failure response capture and zero extra POSTs.
  block privateExchangeCapture:
    let traceRoot = createTempDir("nf-private-http-", "")
    defer: removeDir(traceRoot)
    when defined(posix):
      setFilePermissions(traceRoot, {fpUserRead, fpUserWrite, fpUserExec})
    let previousTraceRoot = getEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
    defer:
      if previousTraceRoot.len > 0: putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", previousTraceRoot)
      else: delEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
    delEnv("NIMFACTORY_PRIVATE_TRACE_DIR")
    var req = BrokerRequest(binding: binding, systemPrompt: "Private trace system",
      userPrompt: "Private trace user", attemptId: "private-off", budgetScope: "test/private")
    doAssert prepareDirectRequestV1(req, "planner", "test/private-mandate").ok
    let before = srv.drainCaptured().len
    doAssert broker.invoke(req).ok
    doAssert srv.drainCaptured().len == before + 1
    doAssert toSeq(walkDir(traceRoot)).len == 0
    putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", traceRoot)
    req.attemptId = "private-on"
    # The profile composition is bound to the exact attempt id.
    doAssert prepareDirectRequestV1(req, "planner", "test/private-mandate").ok
    let good = broker.invoke(req)
    doAssert good.ok and good.costKnown, good.message
    let observed = srv.drainCaptured()
    doAssert observed.len == before + 2
    var dirs: seq[string]
    for kind, path in walkDir(traceRoot):
      if kind == pcDir: dirs.add(path)
    doAssert dirs.len == 1
    let first = dirs[0]
    let intent = parseJson(readFile(first / "intent.json"))
    doAssert intent{"factory_attempt_id"}.getStr == "private-on"
    doAssert intent{"budget_scope"}.getStr == "test/private"
    doAssert intent{"direct_composition", "profile_id"}.getStr == "planner"
    let exchanges = readFile(first / "exchanges.jsonl").strip().splitLines()
    doAssert exchanges.len == 1
    let exchange = parseJson(exchanges[0])
    doAssert exchange{"requestBody"}.getStr == observed[^1].split("\nNF_BODY\n", maxsplit = 1)[1]
    doAssert "Private trace system" in exchange{"requestBody"}.getStr
    doAssert "Private trace user" in exchange{"requestBody"}.getStr
    doAssert "openai-compat-mock-ok" in exchange{"responseBody"}.getStr
    doAssert exchange{"httpCode"}.getInt == 200 and exchange{"outcome"}.getStr == "sent"
    doAssert exchange{"runId"}.getStr == "private-on"
    let completed = parseJson(readFile(first / "completion.json"))
    doAssert completed{"captured_exchanges"}.getInt == 1 and completed{"capture_status"}.getStr == "captured"
    doAssert completed{"cost_microusd"}.getStr == good.costMicroUsd
    when defined(posix):
      doAssert getFilePermissions(first / "exchanges.jsonl") == {fpUserRead, fpUserWrite}
    # Rejection before the provider path produces no exchange or extra POST.
    req.options.maxRetries = 1
    doAssert broker.invoke(req).code == "profile_admission_denied"
    doAssert srv.drainCaptured().len == before + 2
    doAssert toSeq(walkDir(traceRoot)).len == 1
    let limited = callPlannedApi(MissionContext(route: "api", systemPrompt: "Return JSON.",
      userPrompt: "profile-rate-limit-witness", ok: true), broker, role = "planner",
      bindingOverride = binding, attemptId = "private-rate", budgetScope = "test/private")
    doAssert not limited.ok
    doAssert srv.drainCaptured().len == before + 3
    let leaked = broker.invoke(BrokerRequest(binding: ModelBinding(provider: "gemini",
      model: "gemini-2.5-flash", baseUrl: baseHttp & "/v1beta"),
      systemPrompt: "sys", userPrompt: "secret-leak-trigger",
      budgetScope: "test/other", attemptId: "private-secret"))
    doAssert not leaked.ok
    doAssert srv.drainCaptured().len == before + 4
    var rateSeen, secretSeen: bool
    for kind, path in walkDir(traceRoot):
      if kind != pcDir: continue
      let info = parseJson(readFile(path / "intent.json"))
      let raw = readFile(path / "exchanges.jsonl")
      doAssert synSecret notin raw and "sk-mock-openai-0011223344" notin raw
      if info{"factory_attempt_id"}.getStr == "private-rate":
        let item = parseJson(raw.strip())
        rateSeen = item{"httpCode"}.getInt == 429 and "rate limit" in item{"responseBody"}.getStr
      elif info{"factory_attempt_id"}.getStr == "private-secret":
        let item = parseJson(raw.strip())
        secretSeen = item{"httpCode"}.getInt == 401 and "[REDACTED]" in item{"responseBody"}.getStr
        doAssert info{"budget_scope"}.getStr == "test/other"
    doAssert rateSeen and secretSeen
    # Invalid configuration must stop before any paid operation.
    putEnv("NIMFACTORY_PRIVATE_TRACE_DIR", traceRoot / "missing")
    req.options.maxRetries = 0
    let deniedTrace = broker.invoke(req)
    doAssert not deniedTrace.ok and deniedTrace.code == "trace_unavailable"
    doAssert srv.drainCaptured().len == before + 4
    echo "NF_PRIVATE_HTTP_TRACE_OK"
 
  # 8. Missing key & NIMFACTORY_ALLOW_NETWORK=0 network guard
  delEnv("GEMINI_API_KEY")
  let rNoKey = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "gemini", model: "gemini-2.5-flash"),
    systemPrompt: "sys",
    userPrompt: "hi"
  ))
  doAssert not rNoKey.ok and not rNoKey.available and rNoKey.code == "provider_unavailable"

  putEnv("GEMINI_API_KEY", synSecret)
  putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
  let rNetDisabled = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "gemini", model: "gemini-2.5-flash"),
    systemPrompt: "sys",
    userPrompt: "hi"
  ))
  doAssert not rNetDisabled.ok and not rNetDisabled.available and
           rNetDisabled.code == "provider_unavailable"

  # 9. Empty-string env vars fallback cleanly & generalized openai unset message
  delEnv("NIMFACTORY_ALLOW_NETWORK")
  putEnv("NIMFACTORY_MODEL", "")
  let rEmptyModelGem = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "gemini", model: "", baseUrl: baseHttp & "/v1beta"),
    systemPrompt: "sys",
    userPrompt: "hi"
  ))
  doAssert rEmptyModelGem.ok and rEmptyModelGem.model == DefaultGeminiModel, rEmptyModelGem.message

  let rEmptyModelOai = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "openai", model: ""),
    systemPrompt: "sys",
    userPrompt: "hi"
  ))
  doAssert rEmptyModelOai.ok and rEmptyModelOai.model == "gpt-4o-mini", rEmptyModelOai.message

  delEnv("OPENAI_API_KEY")
  let rNoOaiKey = broker.invoke(BrokerRequest(
    binding: ModelBinding(provider: "openai", model: "gpt-4o-mini"),
    systemPrompt: "sys",
    userPrompt: "hi"
  ))
  doAssert not rNoOaiKey.ok and rNoOaiKey.code == "provider_unavailable"
  doAssert rNoOaiKey.message == "OPENAI_API_KEY unset (env or .keys); openai API cannot be called"

  # 10. Gemini (`AQ.`) key parsing, baseUrl selection, redaction, and Gemini 3.8/3 pricing
  let aqParsed = parseKeysContent("AQ.MockVertexExpressKey1234567890abcdef\n")
  doAssert aqParsed.getOrDefault("GEMINI_API_KEY", "") == "AQ.MockVertexExpressKey1234567890abcdef"
  doAssert redactSecrets("err AQ.MockVertexExpressKey1234567890abcdef") == "err [REDACTED]"
  doAssert defaultGeminiBaseUrlForKey("AQ.MockVertexExpressKey1234567890abcdef") ==
    "https://generativelanguage.googleapis.com/v1beta"
  doAssert defaultGeminiBaseUrlForKey("AIzaSyMockKey1234567890abcdef") ==
    "https://generativelanguage.googleapis.com/v1beta"
  let e38 = estimateCostMicroUsd("gemini", "gemini-3.8-flash", 1000, 500)
  doAssert e38.known and e38.microUsd == 2625'i64 and e38.accountingKind == "estimated"
  let e3f = estimateCostMicroUsd("gemini", "gemini-3-flash", 1000, 1000)
  doAssert e3f.known and e3f.microUsd == 3500'i64 and e3f.accountingKind == "estimated"

echo "test_broker_gemini_pricing: ok"
