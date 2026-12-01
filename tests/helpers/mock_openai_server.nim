## Reusable offline loopback OpenAI-compatible mock server for tests (0.00 EUR spend).
## Avoids external network calls, never reads .keys, and routes requests via
## FIFO queue and/or deterministic prompt-substring rules.

import std/[os, json, strutils, net, nativesockets, atomics, sequtils]

type
  MockRule* = object
    roleFilter*: string
    promptContains*: seq[string]
    responseContent*: string
    httpStatus*: string
    rawBody*: string
    maxUses*: int
    promptTokens*: int
    completionTokens*: int
    finishReason*: string ## default stop; use "length" for output_truncated tests

  ServerThreadArgs = object
    stopPtr: ptr Atomic[bool]
    portChan: ptr Channel[int]
    cmdChan: ptr Channel[string]
    ackChan: ptr Channel[bool]
    capChan: ptr Channel[string]

  MockOpenAiServer* = ref object
    port*: Port
    stopFlag: Atomic[bool]
    portChan: Channel[int]
    cmdChan: Channel[string]
    ackChan: Channel[bool]
    capChan: Channel[string]
    thr: Thread[ServerThreadArgs]
    captured: seq[JsonNode]
    running: bool

proc ruleToJson(r: MockRule): JsonNode =
  %*{
    "role_filter": r.roleFilter,
    "prompt_contains": r.promptContains,
    "response_content": r.responseContent,
    "http_status": r.httpStatus,
    "raw_body": r.rawBody,
    "max_uses": r.maxUses,
    "prompt_tokens": r.promptTokens,
    "completion_tokens": r.completionTokens,
    "finish_reason": r.finishReason
  }

proc ruleFromJson(n: JsonNode): MockRule =
  result.roleFilter = n{"role_filter"}.getStr("")
  if n{"prompt_contains"}.kind == JArray:
    for it in n["prompt_contains"]:
      if it.kind == JString:
        result.promptContains.add(it.getStr())
  result.responseContent = n{"response_content"}.getStr("")
  result.httpStatus = n{"http_status"}.getStr("200 OK")
  if result.httpStatus.len == 0:
    result.httpStatus = "200 OK"
  result.rawBody = n{"raw_body"}.getStr("")
  result.maxUses = n{"max_uses"}.getInt(0)
  result.promptTokens = n{"prompt_tokens"}.getInt(120)
  result.completionTokens = n{"completion_tokens"}.getInt(48)
  result.finishReason = n{"finish_reason"}.getStr("")

proc ruleMatch*(contains: openArray[string]; content: string;
                maxUses = 0; roleFilter = "";
                promptTokens = 120; completionTokens = 48;
                finishReason = ""): MockRule =
  MockRule(
    roleFilter: roleFilter,
    promptContains: @contains,
    responseContent: content,
    httpStatus: "200 OK",
    maxUses: maxUses,
    promptTokens: promptTokens,
    completionTokens: completionTokens,
    finishReason: finishReason
  )

proc ruleFile*(contains: openArray[string]; path: string;
               maxUses = 0; roleFilter = "";
               promptTokens = 120; completionTokens = 48;
               finishReason = ""): MockRule =
  ruleMatch(
    contains, readFile(path),
    maxUses = maxUses,
    roleFilter = roleFilter,
    promptTokens = promptTokens,
    completionTokens = completionTokens,
    finishReason = finishReason
  )

proc ruleRaw*(contains: openArray[string]; httpStatus, rawBody: string;
              maxUses = 0): MockRule =
  MockRule(
    promptContains: @contains,
    httpStatus: httpStatus,
    rawBody: rawBody,
    maxUses: maxUses
  )

proc readHttpRequest(client: Socket): tuple[reqLine, headersRaw, body: string] =
  var headerBuf = ""
  while true:
    var line = ""
    try:
      client.readLine(line, timeout = 3000)
    except CatchableError:
      break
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

proc buildHttpResp(status, payload: string): string =
  "HTTP/1.1 " & status & "\r\n" &
    "Content-Type: application/json\r\n" &
    "Content-Length: " & $payload.len & "\r\n" &
    "Connection: close\r\n\r\n" & payload

proc extractMessageTexts(body: string): tuple[systemText, userText, combinedText: string] =
  try:
    let node = parseJson(body)
    if node{"messages"}.kind == JArray:
      for m in node["messages"]:
        let role = m{"role"}.getStr("").toLowerAscii()
        var text = ""
        if m{"content"}.kind == JString:
          text = m["content"].getStr()
        elif m{"content"}.kind == JArray:
          for part in m["content"]:
            if part{"text"}.kind == JString:
              if text.len > 0: text.add("\n")
              text.add(part["text"].getStr())
        if text.len > 0:
          if result.combinedText.len > 0:
            result.combinedText.add("\n")
          result.combinedText.add(text)
          if role == "system":
            if result.systemText.len > 0: result.systemText.add("\n")
            result.systemText.add(text)
          elif role == "user":
            if result.userText.len > 0: result.userText.add("\n")
            result.userText.add(text)
    elif node{"prompt"}.kind == JString:
      result.userText = node["prompt"].getStr()
      result.combinedText = result.userText
  except CatchableError:
    result.combinedText = body

proc matchesRule(r: MockRule; systemText, combinedText: string): bool =
  if r.roleFilter.len > 0:
    if r.roleFilter.toLowerAscii() notin systemText.toLowerAscii():
      return false
  for sub in r.promptContains:
    if sub.len > 0 and sub notin combinedText:
      return false
  true

proc chatCompletionPayload(content: string; promptTokens, completionTokens: int;
                           seqNum: int; finishReason = "stop"): string =
  let pTok = if promptTokens > 0: promptTokens else: 120
  let cTok = if completionTokens > 0: completionTokens else: 48
  let fr = if finishReason.len > 0: finishReason else: "stop"
  let j = %*{
    "id": "chatcmpl-mock-" & $seqNum,
    "object": "chat.completion",
    "created": 1732800000 + seqNum,
    "model": "mock-openai",
    "choices": [
      {
        "index": 0,
        "message": {
          "role": "assistant",
          "content": content
        },
        "finish_reason": fr
      }
    ],
    "usage": {
      "prompt_tokens": pTok,
      "completion_tokens": cTok,
      "total_tokens": pTok + cTok
    }
  }
  $j

proc serverWorker(args: ServerThreadArgs) {.thread, gcsafe.} =
  {.cast(gcsafe).}:
    let srvSocket = newSocket()
    srvSocket.setSockOpt(OptReuseAddr, true)
    srvSocket.bindAddr(Port(0), "127.0.0.1")
    srvSocket.listen()
    let (_, p) = srvSocket.getLocalAddr()
    args.portChan[].send(int(p))
    defer: srvSocket.close()

    var rules: seq[MockRule] = @[]
    var usedCounts: seq[int] = @[]
    var queue: seq[MockRule] = @[]
    var failStatus = ""
    var failBody = ""
    var reqSeq = 0

    proc drainCommands() =
      while true:
        let msg = args.cmdChan[].tryRecv()
        if not msg.dataAvailable:
          break
        try:
          let cmd = parseJson(msg.msg)
          case cmd{"op"}.getStr("")
          of "set_rules":
            rules.setLen(0)
            usedCounts.setLen(0)
            if cmd{"rules"}.kind == JArray:
              for it in cmd["rules"]:
                rules.add(ruleFromJson(it))
                usedCounts.add(0)
          of "enqueue":
            if cmd{"rule"}.kind == JObject:
              queue.add(ruleFromJson(cmd["rule"]))
          of "clear_queue":
            queue.setLen(0)
          of "set_fail":
            failStatus = cmd{"status"}.getStr("")
            failBody = cmd{"body"}.getStr("")
          else:
            discard
        except CatchableError:
          discard
        args.ackChan[].send(true)

    while not args.stopPtr[].load():
      drainCommands()
      var readSocks = @[srvSocket.getFd()]
      if selectRead(readSocks, 20) <= 0:
        continue
      drainCommands()
      var client: Socket
      try:
        srvSocket.accept(client)
      except CatchableError:
        continue
      try:
        let req = readHttpRequest(client)
        inc reqSeq
        let parts = req.reqLine.split(' ')
        let target = if parts.len >= 2: parts[1] else: "/"
        let texts = extractMessageTexts(req.body)
        args.capChan[].send($(%*{
          "seq": reqSeq,
          "req_line": req.reqLine,
          "target": target,
          "body": req.body,
          "system": texts.systemText,
          "user": texts.userText
        }))

        var status = "200 OK"
        var payload = ""
        if failStatus.len > 0:
          status = failStatus
          payload =
            if failBody.len > 0: failBody
            else: "{\"error\":{\"message\":\"mock failure\"}}"
        elif target in ["/v1/chat/completions", "/chat/completions"]:
          var chosenIdx = -1
          var matched = false
          var picked: MockRule
          if queue.len > 0:
            for i in 0 ..< queue.len:
              if matchesRule(queue[i], texts.systemText, texts.combinedText):
                picked = queue[i]
                queue.delete(i)
                matched = true
                break
          if not matched:
            for i in 0 ..< rules.len:
              if rules[i].maxUses > 0 and usedCounts[i] >= rules[i].maxUses:
                continue
              if matchesRule(rules[i], texts.systemText, texts.combinedText):
                picked = rules[i]
                chosenIdx = i
                matched = true
                break
            if chosenIdx >= 0:
              inc usedCounts[chosenIdx]
          if matched:
            status = if picked.httpStatus.len > 0: picked.httpStatus else: "200 OK"
            payload =
              if picked.rawBody.len > 0: picked.rawBody
              else: chatCompletionPayload(
                picked.responseContent, picked.promptTokens, picked.completionTokens, reqSeq,
                finishReason = (if picked.finishReason.len > 0: picked.finishReason else: "stop")
              )
          else:
            status = "500 Internal Server Error"
            payload = $(%*{
              "error": {
                "message": "mock_openai_server: no rule matched request",
                "target": target,
                "prompt_preview": texts.combinedText[0 ..< min(texts.combinedText.len, 200)]
              }
            })
        else:
          status = "404 Not Found"
          payload = "{\"error\":{\"message\":\"unknown mock endpoint: " & target & "\"}}"

        client.send(buildHttpResp(status, payload))
      except CatchableError:
        discard
      finally:
        try:
          client.close()
        except CatchableError:
          discard

proc sendCmd(srv: MockOpenAiServer; cmd: JsonNode) =
  srv.cmdChan.send($cmd)
  discard srv.ackChan.recv()

proc setRules*(srv: MockOpenAiServer; rules: openArray[MockRule]) =
  var arr = newJArray()
  for r in rules:
    arr.add(ruleToJson(r))
  srv.sendCmd(%*{"op": "set_rules", "rules": arr})

proc enqueue*(srv: MockOpenAiServer; r: MockRule) =
  srv.sendCmd(%*{"op": "enqueue", "rule": ruleToJson(r)})

proc enqueueContent*(srv: MockOpenAiServer; content: string;
                     contains: openArray[string] = @[]) =
  srv.enqueue(ruleMatch(contains, content))

proc clearQueue*(srv: MockOpenAiServer) =
  srv.sendCmd(%*{"op": "clear_queue"})

proc setFailure*(srv: MockOpenAiServer; status = "503 Service Unavailable";
                 body = "{\"error\":{\"message\":\"mock outage\"}}") =
  srv.sendCmd(%*{"op": "set_fail", "status": status, "body": body})

proc clearFailure*(srv: MockOpenAiServer) =
  srv.sendCmd(%*{"op": "set_fail", "status": "", "body": ""})

proc startMockOpenAiServer*(rules: openArray[MockRule] = @[];
                            queue: openArray[MockRule] = @[]): MockOpenAiServer =
  new(result)
  result.stopFlag.store(false)
  result.portChan.open()
  result.cmdChan.open()
  result.ackChan.open()
  result.capChan.open()
  result.running = true
  let args = ServerThreadArgs(
    stopPtr: addr result.stopFlag,
    portChan: addr result.portChan,
    cmdChan: addr result.cmdChan,
    ackChan: addr result.ackChan,
    capChan: addr result.capChan
  )
  createThread(result.thr, serverWorker, args)
  result.port = Port(result.portChan.recv())
  if rules.len > 0:
    result.setRules(rules)
  for q in queue:
    result.enqueue(q)

proc stop*(srv: MockOpenAiServer) =
  if srv.isNil or not srv.running:
    return
  srv.running = false
  srv.stopFlag.store(true)
  joinThread(srv.thr)
  while true:
    let m = srv.capChan.tryRecv()
    if not m.dataAvailable:
      break
    try:
      srv.captured.add(parseJson(m.msg))
    except CatchableError:
      discard
  srv.portChan.close()
  srv.cmdChan.close()
  srv.ackChan.close()
  srv.capChan.close()

proc baseUrl*(srv: MockOpenAiServer): string =
  "http://127.0.0.1:" & $int(srv.port) & "/v1"

proc drainCaptured(srv: MockOpenAiServer) =
  if not srv.running:
    return
  while true:
    let m = srv.capChan.tryRecv()
    if not m.dataAvailable:
      break
    try:
      srv.captured.add(parseJson(m.msg))
    except CatchableError:
      discard

proc capturedRequests*(srv: MockOpenAiServer): seq[JsonNode] =
  srv.drainCaptured()
  srv.captured

proc requestCount*(srv: MockOpenAiServer): int =
  srv.drainCaptured()
  srv.captured.len

proc envOverrides*(srv: MockOpenAiServer): seq[(string, string)] =
  @[
    ("OPENAI_BASE_URL", srv.baseUrl()),
    ("OPENAI_API_KEY", "sk-mock-local-000000"),
    ("NIMFACTORY_PROVIDER", "openai"),
    ("NIMFACTORY_MODEL", "gpt-4o-mini"),
    ("NIMFACTORY_DISABLE_KEYS_FILE", "1"),
    ("NIMFACTORY_ALLOW_NETWORK", "0")
  ]

template withMockOpenAiEnv*(srv: MockOpenAiServer; body: untyped) =
  block:
    let keys = [
      "OPENAI_BASE_URL",
      "OPENAI_API_BASE",
      "OPENAI_API_KEY",
      "NIMFACTORY_PROVIDER",
      "NIMFACTORY_MODEL",
      "NIMFACTORY_DISABLE_KEYS_FILE",
      "NIMFACTORY_ALLOW_NETWORK"
    ]
    var prevExists: seq[bool] = @[]
    var prevVals: seq[string] = @[]
    for k in keys:
      prevExists.add(existsEnv(k))
      prevVals.add(getEnv(k))
    putEnv("OPENAI_BASE_URL", srv.baseUrl())
    delEnv("OPENAI_API_BASE")
    putEnv("OPENAI_API_KEY", "sk-mock-local-000000")
    putEnv("NIMFACTORY_PROVIDER", "openai")
    putEnv("NIMFACTORY_MODEL", "gpt-4o-mini")
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    try:
      body
    finally:
      for i, k in keys:
        if prevExists[i]:
          putEnv(k, prevVals[i])
        else:
          delEnv(k)
