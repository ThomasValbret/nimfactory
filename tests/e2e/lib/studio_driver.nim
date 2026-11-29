## Opaque-box Studio HTTP/SPA driver with crash detection and optional browser check.

import std/[algorithm, json, monotimes, nativesockets, net, options, os, osproc, parseutils, posix, sets, strtabs, strutils, tables, times, uri]
import ./budget_guard
import ./cli_driver

const
  StudioSchema* = "nimfactory.studio/v1"
  ExpectedSpaIds* = @["modes", "connection", "project-name", "sidebar", "session-foot", "app"]

type
  StudioCrashError* = object of CatchableError
    returncode*: int
    stderr*: string
    isSegfault*: bool

  HttpResult* = object
    status*: int
    headers*: seq[(string, string)]
    bodyBytes*: string
    bodyText*: string
    jsonData*: Option[JsonNode]

  StudioSnapshot* = object
    raw*: JsonNode
    schema*: string
    projectId*: string
    lastVerdict*: string
    currentPlanVersion*: int
    xStudioSources*: bool
    xStudioWrites*: bool
    steps*: seq[JsonNode]
    events*: seq[JsonNode]
    paused*: bool
    aborted*: bool
    capabilities*: JsonNode
    usageByRole*: JsonNode
    cost*: JsonNode
    pendingConfirmations*: seq[JsonNode]
    projects*: seq[JsonNode]

  StudioSession* = ref object
    baseUrl*: string
    binary*: Option[string]
    repoRoot*: Option[string]
    crashed*: bool
    lastReturncode*: Option[int]
    lastStdout*: string
    lastStderr*: string
    host: string
    port: int
    procHandle: Process
    hasProc: bool
    outFd: cint
    errFd: cint
    stdoutBuf: string
    stderrBuf: string

proc header*(r: HttpResult; name: string; default: string = ""): string =
  let target = name.toLowerAscii()
  for (k, v) in r.headers:
    if k.toLowerAscii() == target:
      return v
  default

proc newStudioCrashError(rc: int; stderr: string = ""; message: string = ""): ref StudioCrashError =
  let isSegv = rc in [-11, 139]
  let detail =
    if message.len > 0: message
    else:
      "nimfactory-studio crashed with exit code " & $rc & (if isSegv: " (SIGSEGV)" else: "")
  result = newException(StudioCrashError, detail)
  result.returncode = rc
  result.stderr = stderr
  result.isSegfault = isSegv

proc resolveStudioBinary*(repoRoot: string; strict: bool = false): Option[string] =
  let envBin = getEnv("NIMFACTORY_STUDIO_BIN", "").strip()
  if envBin.len > 0:
    if isExecutableFile(envBin):
      return some(envBin)
    if strict:
      raise newException(BinaryMissingError, "NIMFACTORY_STUDIO_BIN is not an executable file: " & envBin)
    return none(string)

  let relCandidates = @[
    repoRoot / "build" / "nimfactory-studio",
    repoRoot / "build" / "nimfactory_studio",
    repoRoot / "bin" / "nimfactory-studio",
    repoRoot / "bin" / "nimfactory_studio",
  ]
  for candidate in relCandidates:
    if isExecutableFile(candidate):
      return some(candidate)

  for name in ["nimfactory-studio", "nimfactory_studio"]:
    let found = findExe(name)
    if found.len > 0 and isExecutableFile(found):
      return some(found)

  if strict:
    raise newException(BinaryMissingError, "nimfactory-studio binary not found")
  none(string)

proc hasHeadlessBrowser*(): bool =
  for exe in ["playwright", "chromium", "chromium-browser", "google-chrome", "firefox"]:
    if findExe(exe).len > 0:
      return true
  false

proc allocateFreePort*(host: string = "127.0.0.1"): int =
  let sock = newSocket()
  try:
    sock.setSockOpt(OptReuseAddr, true)
    sock.bindAddr(Port(0), host)
    let (_, boundPort) = sock.getLocalAddr()
    result = int(boundPort)
  finally:
    sock.close()

proc extractHtmlIds*(html: string): HashSet[string] =
  ## Pure-Nim HTML tag attribute scanner collecting all `id="..."` / `id='...'` / `id=...` values.
  result = initHashSet[string]()
  let n = html.len
  var i = 0
  while i < n:
    if html[i] != '<':
      inc i
      continue
    # Skip HTML comment <!-- ... -->
    if i + 3 < n and html[i ..< i + 4] == "<!--":
      let endC = html.find("-->", i + 4)
      i = if endC >= 0: endC + 3 else: n
      continue
    inc i # skip '<'
    if i < n and (html[i] == '/' or html[i] == '!'):
      let endT = html.find('>', i)
      i = if endT >= 0: endT + 1 else: n
      continue
    # Read tag name
    let tagStart = i
    while i < n and html[i] notin {' ', '\t', '\r', '\n', '>', '/'}:
      inc i
    let tagName = html[tagStart ..< i].toLowerAscii()
    # Scan attributes until '>'
    while i < n and html[i] != '>':
      while i < n and html[i] in {' ', '\t', '\r', '\n', '/'}:
        inc i
      if i >= n or html[i] == '>':
        break
      let attrStart = i
      while i < n and html[i] notin {'=', ' ', '\t', '\r', '\n', '>', '/'}:
        inc i
      let attrName = html[attrStart ..< i].toLowerAscii()
      while i < n and html[i] in {' ', '\t', '\r', '\n'}:
        inc i
      var attrVal = ""
      if i < n and html[i] == '=':
        inc i
        while i < n and html[i] in {' ', '\t', '\r', '\n'}:
          inc i
        if i < n and html[i] in {'"', '\''}:
          let q = html[i]
          inc i
          let vStart = i
          while i < n and html[i] != q:
            inc i
          attrVal = html[vStart ..< i]
          if i < n and html[i] == q:
            inc i
        else:
          let vStart = i
          while i < n and html[i] notin {' ', '\t', '\r', '\n', '>'}:
            inc i
          attrVal = html[vStart ..< i]
      if attrName == "id" and attrVal.len > 0:
        result.incl(attrVal)
    if i < n and html[i] == '>':
      inc i
    if tagName in ["script", "style"]:
      let closeTag = "</" & tagName
      let lowerHtml = html.toLowerAscii()
      let endIdx = lowerHtml.find(closeTag, i)
      if endIdx >= 0:
        let gt = html.find('>', endIdx)
        i = if gt >= 0: gt + 1 else: n

proc initStudioSession*(
    baseUrl: string = "";
    binary: Option[string] = none(string);
    repoRoot: Option[string] = none(string);
): StudioSession =
  let cleanUrl = baseUrl.strip(leading = false, trailing = true, chars = {'/'})
  var host = "127.0.0.1"
  var port = 0
  if cleanUrl.len > 0:
    let parsed = parseUri(cleanUrl)
    if parsed.hostname.len > 0:
      host = parsed.hostname
    if parsed.port.len > 0:
      try:
        port = parseInt(parsed.port)
      except ValueError:
        port = 80
    else:
      port = 80
  StudioSession(
    baseUrl: cleanUrl,
    binary: binary,
    repoRoot: repoRoot,
    crashed: false,
    lastReturncode: none(int),
    lastStdout: "",
    lastStderr: "",
    host: host,
    port: port,
    hasProc: false,
    outFd: -1,
    errFd: -1,
    stdoutBuf: "",
    stderrBuf: "",
  )

proc attach*(typ: typedesc[StudioSession]; baseUrl: string): StudioSession =
  initStudioSession(baseUrl = baseUrl)

proc drainPipes(s: StudioSession) =
  if s.outFd >= 0:
    discard drainNonBlocking(s.outFd, s.stdoutBuf)
  if s.errFd >= 0:
    discard drainNonBlocking(s.errFd, s.stderrBuf)

proc checkAlive*(s: StudioSession) =
  if not s.hasProc:
    return
  s.drainPipes()
  let pid = Pid(processID(s.procHandle))
  var status: cint = 0
  let wp = posix.waitpid(pid, status, WNOHANG)
  if wp == pid:
    s.drainPipes()
    let rc =
      if WIFSIGNALED(status): 128 + int(WTERMSIG(status))
      else: int(WEXITSTATUS(status))
    s.lastReturncode = some(rc)
    s.lastStdout = redactSecrets(s.stdoutBuf)
    s.lastStderr = redactSecrets(s.stderrBuf)
    s.crashed = (rc < 0) or (rc >= 128 and rc != 130) or (rc != 0)
    s.procHandle.close()
    s.hasProc = false
    s.outFd = -1
    s.errFd = -1
    raise newStudioCrashError(rc, s.lastStderr)

proc stop*(s: StudioSession): Option[int] =
  if not s.hasProc:
    return none(int)
  let pid = Pid(processID(s.procHandle))
  let parentPgid = posix.getpgrp()
  let childPgid = posix.getpgid(pid)
  let canSignalGroup = (pid > 0) and (pid != parentPgid) and (childPgid <= 0 or childPgid != parentPgid)
  let signalGroupId = if childPgid > 0 and childPgid != parentPgid: childPgid else: pid
  var status: cint = 0
  var rc = 0
  var wp = posix.waitpid(pid, status, WNOHANG)
  var sentTerm = false
  var sentKill = false
  if wp == 0:
    discard posix.kill(pid, SIGTERM)
    sentTerm = true
    let deadline = getMonoTime() + initDuration(milliseconds = 3000)
    while getMonoTime() < deadline:
      s.drainPipes()
      wp = posix.waitpid(pid, status, WNOHANG)
      if wp == pid:
        break
      sleep(20)
    if wp == 0:
      if canSignalGroup:
        discard posix.kill(-signalGroupId, SIGKILL)
      discard posix.kill(pid, SIGKILL)
      sentKill = true
      wp = posix.waitpid(pid, status, 0)
  s.drainPipes()
  if wp == pid:
    rc =
      if WIFSIGNALED(status): 128 + int(WTERMSIG(status))
      else: int(WEXITSTATUS(status))
  s.lastReturncode = some(rc)
  if s.stdoutBuf.len > 0:
    s.lastStdout = redactSecrets(s.stdoutBuf)
  if s.stderrBuf.len > 0:
    s.lastStderr = redactSecrets(s.stderrBuf)
  let expectedShutdown =
    (sentTerm and rc == 128 + int(SIGTERM)) or
    (sentKill and rc == 128 + int(SIGKILL))
  if not expectedShutdown and (rc < 0 or (rc >= 128 and rc != 130) or rc != 0):
    s.crashed = true
  s.procHandle.close()
  s.hasProc = false
  s.outFd = -1
  s.errFd = -1
  some(rc)

proc recvExactTimeout(sock: Socket; n: int; timeoutMs: int): string =
  result = ""
  while result.len < n:
    let chunk = sock.recv(n - result.len, timeout = timeoutMs)
    if chunk.len == 0:
      raise newException(
        IOError,
        "truncated HTTP body before Content-Length (" & $result.len & "/" & $n & " bytes)",
      )
    result.add(chunk)

proc recvLineTimeout(sock: Socket; timeoutMs: int): string =
  var buf = ""
  while true:
    let ch = sock.recv(1, timeout = timeoutMs)
    if ch.len == 0:
      break
    buf.add(ch)
    if ch == "\n":
      break
  buf

proc decodeChunked(sock: Socket; timeoutMs: int): string =
  result = ""
  while true:
    let rawSizeLine = recvLineTimeout(sock, timeoutMs)
    if rawSizeLine.len == 0:
      raise newException(IOError, "truncated chunked HTTP body before terminating 0 chunk")
    let sizeLine = rawSizeLine.strip()
    if sizeLine.len == 0:
      raise newException(IOError, "truncated chunked HTTP body: empty chunk size line")
    let semiPos = sizeLine.find(';')
    let hexPart = if semiPos >= 0: sizeLine[0 ..< semiPos].strip() else: sizeLine
    var chunkSize = 0
    if hexPart.len == 0 or parseHex(hexPart, chunkSize) != hexPart.len or chunkSize < 0:
      raise newException(IOError, "malformed chunked HTTP size: " & sizeLine)
    if chunkSize == 0:
      # Consume optional trailers and terminating CRLF
      while true:
        let trailer = recvLineTimeout(sock, timeoutMs)
        if trailer.len == 0 or trailer == "\r\n" or trailer == "\n":
          break
      break
    result.add(recvExactTimeout(sock, chunkSize, timeoutMs))
    let chunkTrailer = recvLineTimeout(sock, timeoutMs)
    if chunkTrailer.len == 0:
      raise newException(IOError, "truncated chunked HTTP body after chunk data")

proc probeRaw*(
    s: StudioSession;
    httpMethod: string;
    path: string;
    body: Option[string] = none(string);
    headers: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 10.0;
): HttpResult =
  s.checkAlive()
  let timeoutMs = max(100, int(timeoutS * 1000.0))
  let sock = newSocket()
  var rawStatus = 0
  var respHeaders: seq[(string, string)] = @[]
  var rawBody = ""

  try:
    try:
      sock.connect(s.host, Port(s.port), timeout = timeoutMs)
      var req = httpMethod.toUpperAscii() & " " & path & " HTTP/1.1\r\n"
      var hasHost = false
      var hasConn = false
      var hasContentLen = false
      for k, v in headers.pairs:
        let kl = k.toLowerAscii()
        if kl == "host": hasHost = true
        elif kl == "connection": hasConn = true
        elif kl == "content-length": hasContentLen = true
      if not hasHost:
        req.add("Host: " & s.host & ":" & $s.port & "\r\n")
      for k, v in headers.pairs:
        req.add(k & ": " & v & "\r\n")
      if body.isSome and not hasContentLen:
        req.add("Content-Length: " & $body.get().len & "\r\n")
      if not hasConn:
        req.add("Connection: close\r\n")
      req.add("\r\n")
      if body.isSome and body.get().len > 0:
        req.add(body.get())

      sock.send(req)

      let statusLine = recvLineTimeout(sock, timeoutMs)
      if statusLine.len == 0:
        raise newException(IOError, "Empty HTTP status line from Studio server")
      let parts = statusLine.strip().split(' ', maxsplit = 2)
      if parts.len < 2:
        raise newException(IOError, "Malformed HTTP status line: " & statusLine)
      rawStatus = parseInt(parts[1])

      var contentLen = -1
      var isChunked = false
      while true:
        let hLine = recvLineTimeout(sock, timeoutMs)
        if hLine.len == 0 or hLine == "\r\n" or hLine == "\n":
          break
        let stripped = hLine.strip(leading = false, trailing = true, chars = {'\r', '\n'})
        let colon = stripped.find(':')
        if colon > 0:
          let hk = stripped[0 ..< colon].strip()
          let hv = stripped[colon + 1 .. ^1].strip()
          respHeaders.add((hk, hv))
          let hkl = hk.toLowerAscii()
          if hkl == "content-length":
            try:
              contentLen = parseInt(hv)
            except ValueError:
              discard
          elif hkl == "transfer-encoding" and "chunked" in hv.toLowerAscii():
            isChunked = true

      if isChunked:
        rawBody = decodeChunked(sock, timeoutMs)
      elif contentLen >= 0:
        if contentLen > 0:
          rawBody = recvExactTimeout(sock, contentLen, timeoutMs)
      elif httpMethod.toUpperAscii() != "HEAD":
        while true:
          let chunk = sock.recv(4096, timeout = timeoutMs)
          if chunk.len == 0:
            break
          rawBody.add(chunk)
    except StudioCrashError:
      raise
    except CatchableError:
      if s.hasProc:
        s.checkAlive()
        for _ in 0 ..< 16:
          sleep(15)
          s.checkAlive()
      raise
  finally:
    sock.close()

  var ctype = ""
  for (k, v) in respHeaders:
    if k.toLowerAscii() == "content-type":
      ctype = v.toLowerAscii()
      break
  var jsonData = none(JsonNode)
  let trimmed = rawBody.strip(leading = true, trailing = false)
  if "json" in ctype or trimmed.startsWith("{") or trimmed.startsWith("["):
    try:
      let parsed = parseJson(rawBody)
      if parsed.kind in {JObject, JArray}:
        jsonData = some(parsed)
    except CatchableError:
      jsonData = none(JsonNode)

  HttpResult(
    status: rawStatus,
    headers: respHeaders,
    bodyBytes: rawBody,
    bodyText: rawBody,
    jsonData: jsonData,
  )

proc start*(
    s: StudioSession;
    store: string;
    projectId: string;
    port: int = 0;
    trees: Option[string] = none(string);
    cwd: Option[string] = none(string);
    route: string = "inject";
    inject: Option[string] = none(string);
    injectDir: Option[string] = none(string);
    artifactDir: Option[string] = none(string);
    objective: string = "";
    refinement: string = "";
    extraEnv: Table[string, string] = initTable[string, string]();
    startupTimeoutS: float64 = 10.0;
): StudioSession =
  if s.binary.isNone:
    if s.repoRoot.isNone:
      raise newException(BinaryMissingError, "Studio binary not provided")
    s.binary = resolveStudioBinary(s.repoRoot.get(), strict = true)

  let binPath = absolutePath(s.binary.get())
  let chosenPort = if port > 0: port else: allocateFreePort("127.0.0.1")
  s.host = "127.0.0.1"
  s.port = chosenPort
  s.baseUrl = "http://127.0.0.1:" & $chosenPort

  var args = @[
    "--store", store,
    "--project-id", projectId,
    "--port", $chosenPort,
    "--route", route,
  ]
  if trees.isSome: args.add(["--trees", trees.get()])
  if cwd.isSome: args.add(["--cwd", cwd.get()])
  if inject.isSome: args.add(["--inject", inject.get()])
  if injectDir.isSome: args.add(["--inject-dir", injectDir.get()])
  if artifactDir.isSome: args.add(["--artifact-dir", artifactDir.get()])
  if objective.len > 0: args.add(["--objective", objective])
  if refinement.len > 0: args.add(["--refinement", refinement])

  var env = newStringTable(modeCaseSensitive)
  for k, v in envPairs():
    env[k] = v
  if not env.hasKey("NIMFACTORY_DISABLE_KEYS_FILE"):
    env["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"
  env["NIMFACTORY_STUDIO_BIND"] = "127.0.0.1"
  env["NIMFACTORY_STUDIO_ALLOW_HOSTS"] = "127.0.0.1,localhost"
  for k, v in extraEnv.pairs:
    env[k] = v

  s.crashed = false
  s.lastReturncode = none(int)
  s.lastStdout = ""
  s.lastStderr = ""
  s.stdoutBuf = ""
  s.stderrBuf = ""

  let nullIn = posix.open("/dev/null", O_RDONLY)
  s.procHandle = startProcess(binPath, args = args, env = env, options = {poDaemon})
  s.hasProc = true
  if nullIn >= 0:
    discard posix.dup2(nullIn, cint(s.procHandle.inputHandle))
    discard posix.close(nullIn)
  s.outFd = cint(s.procHandle.outputHandle)
  setNonBlocking(s.outFd)
  s.errFd = cint(s.procHandle.errorHandle)
  setNonBlocking(s.errFd)

  let deadline = getMonoTime() + initDuration(milliseconds = max(100'i64, int64(startupTimeoutS * 1000.0)))
  var lastErrMsg = ""
  while getMonoTime() < deadline:
    s.checkAlive()
    s.drainPipes()
    try:
      let res = s.probeRaw("GET", "/api/snapshot", timeoutS = 1.0)
      if res.status == 200:
        return s
    except StudioCrashError:
      raise
    except CatchableError as exc:
      lastErrMsg = exc.msg
    sleep(100)

  s.checkAlive()
  discard s.stop()
  raise newException(
    CatchableError,
    "nimfactory-studio failed to become ready within " & $startupTimeoutS & "s: " & lastErrMsg,
  )

proc getRoot*(s: StudioSession): HttpResult =
  s.probeRaw("GET", "/")

proc getCss*(s: StudioSession): HttpResult =
  s.probeRaw("GET", "/studio.css")

proc getJs*(s: StudioSession): HttpResult =
  s.probeRaw("GET", "/studio.js")

proc getProjects*(s: StudioSession): HttpResult =
  s.probeRaw("GET", "/api/projects")

proc getSnapshot*(s: StudioSession; projectId: Option[string] = none(string)): StudioSnapshot =
  let path =
    if projectId.isSome and projectId.get().len > 0:
      "/api/snapshot?" & encodeQuery({"project_id": projectId.get()})
    else:
      "/api/snapshot"
  let res = s.probeRaw("GET", path)
  if res.status != 200 or res.jsonData.isNone or res.jsonData.get().kind != JObject:
    raise newException(ValueError, "GET " & path & " returned status=" & $res.status & ": " & res.bodyText)
  let data = res.jsonData.get()
  let schema = data.getOrDefault("schema").getStr("")
  if schema != StudioSchema:
    raise newException(ValueError, "Unexpected Studio snapshot schema: " & schema)
  var steps: seq[JsonNode] = @[]
  if data.hasKey("steps") and data["steps"].kind == JArray:
    steps = data["steps"].elems
  var events: seq[JsonNode] = @[]
  if data.hasKey("events") and data["events"].kind == JArray:
    events = data["events"].elems
  var pendingConfs: seq[JsonNode] = @[]
  if data.hasKey("pending_confirmations") and data["pending_confirmations"].kind == JArray:
    pendingConfs = data["pending_confirmations"].elems
  var projectsList: seq[JsonNode] = @[]
  if data.hasKey("projects") and data["projects"].kind == JArray:
    projectsList = data["projects"].elems
  let caps = if data.hasKey("capabilities"): data["capabilities"] else: newJNull()
  let usageRole = if data.hasKey("usage_by_role"): data["usage_by_role"] else: newJNull()
  let costNode = if data.hasKey("cost"): data["cost"] else: newJNull()
  StudioSnapshot(
    raw: data,
    schema: schema,
    projectId: data.getOrDefault("project_id").getStr(""),
    lastVerdict: data.getOrDefault("last_verdict").getStr(""),
    currentPlanVersion: data.getOrDefault("current_plan_version").getInt(0),
    xStudioSources: res.header("X-Studio-Sources") == "1",
    xStudioWrites: res.header("X-Studio-Writes") == "1",
    steps: steps,
    events: events,
    paused: data.getOrDefault("paused").getBool(false),
    aborted: data.getOrDefault("aborted").getBool(false),
    capabilities: caps,
    usageByRole: usageRole,
    cost: costNode,
    pendingConfirmations: pendingConfs,
    projects: projectsList,
  )

proc getCommand*(s: StudioSession; commandId: string; projectId: Option[string] = none(string)): HttpResult =
  var q = @[("id", commandId)]
  if projectId.isSome and projectId.get().len > 0:
    q.add(("project_id", projectId.get()))
  s.probeRaw("GET", "/api/command?" & encodeQuery(q))

proc getSource*(s: StudioSession; stepId, treeHash: string; projectId: Option[string] = none(string)): HttpResult =
  var q = @[("step", stepId), ("tree", treeHash)]
  if projectId.isSome and projectId.get().len > 0:
    q.add(("project_id", projectId.get()))
  s.probeRaw("GET", "/api/source?" & encodeQuery(q))

proc postCommand*(
    s: StudioSession;
    command: string;
    commandId: string;
    projectId: Option[string] = none(string);
    expectedPlanVersion: Option[int] = none(int);
    objective: Option[string] = none(string);
    refinement: Option[string] = none(string);
    pauseAfterStep: bool = false;
    maxSteps: Option[int] = none(int);
    hostHeader: Option[string] = none(string);
    originHeader: Option[string] = none(string);
    stepId: Option[string] = none(string);
    assignee: Option[string] = none(string);
    role: Option[string] = none(string);
    mandateKey: Option[string] = none(string);
    resetStatus: Option[bool] = none(bool);
    reason: Option[string] = none(string);
    requestId: Option[string] = none(string);
    toolName: Option[string] = none(string);
    approved: Option[bool] = none(bool);
    execute: Option[bool] = none(bool);
    extraPayload: Option[JsonNode] = none(JsonNode);
): HttpResult =
  var payload = newJObject()
  payload["command"] = %command
  payload["command_id"] = %commandId
  if projectId.isSome: payload["project_id"] = %projectId.get()
  if expectedPlanVersion.isSome: payload["expected_plan_version"] = %expectedPlanVersion.get()
  if objective.isSome: payload["objective"] = %objective.get()
  if refinement.isSome: payload["refinement"] = %refinement.get()
  if pauseAfterStep: payload["pause_after_step"] = %true
  if maxSteps.isSome: payload["max_steps"] = %maxSteps.get()
  if stepId.isSome: payload["step_id"] = %stepId.get()
  if assignee.isSome: payload["assignee"] = %assignee.get()
  if role.isSome: payload["role"] = %role.get()
  if mandateKey.isSome: payload["mandate_key"] = %mandateKey.get()
  if resetStatus.isSome: payload["reset_status"] = %resetStatus.get()
  if reason.isSome: payload["reason"] = %reason.get()
  if requestId.isSome: payload["request_id"] = %requestId.get()
  if toolName.isSome: payload["tool_name"] = %toolName.get()
  if approved.isSome: payload["approved"] = %approved.get()
  if execute.isSome: payload["execute"] = %execute.get()
  if extraPayload.isSome and extraPayload.get().kind == JObject:
    for k, v in extraPayload.get().pairs:
      payload[k] = v

  var hdrs = initTable[string, string]()
  hdrs["Content-Type"] = "application/json"
  if hostHeader.isSome: hdrs["Host"] = hostHeader.get()
  if originHeader.isSome: hdrs["Origin"] = originHeader.get()

  s.probeRaw("POST", "/api/command", body = some($payload), headers = hdrs)

proc waitCommandDone*(
    s: StudioSession;
    commandId: string;
    timeoutS: float64 = 30.0;
    pollIntervalS: float64 = 0.2;
    projectId: Option[string] = none(string);
): JsonNode =
  let deadline = getMonoTime() + initDuration(milliseconds = max(50'i64, int64(timeoutS * 1000.0)))
  let sleepMs = max(10, int(pollIntervalS * 1000.0))
  while getMonoTime() < deadline:
    let res = s.getCommand(commandId, projectId = projectId)
    if res.status == 200 and res.jsonData.isSome and res.jsonData.get().kind == JObject:
      let data = res.jsonData.get()
      let st = data.getOrDefault("status").getStr("")
      if st != "active":
        return data
    elif res.status notin [200, 202, 404]:
      raise newException(
        CatchableError,
        "Unexpected status " & $res.status & " polling /api/command?id=" & commandId & ": " & res.bodyText,
      )
    sleep(sleepMs)
  raise newException(CatchableError, "Command " & commandId & " did not finish within " & $timeoutS & "s")

proc isPrintableOrUtf8Bytes(bytes: seq[char]): bool =
  if bytes.len < 2:
    return false
  for b in bytes:
    let code = ord(b)
    if not (b in {'\t', '\n', '\r'} or (code >= 32 and code <= 126) or code >= 0x80):
      return false
  true

proc escapeJsQuoted(bytes: seq[char]): string =
  result = newStringOfCap(bytes.len + 2)
  result.add('"')
  for b in bytes:
    case b
    of '\\': result.add("\\\\")
    of '"': result.add("\\\"")
    of '\n': result.add("\\n")
    of '\r': result.add("\\r")
    of '\t': result.add("\\t")
    else: result.add(b)
  result.add('"')

proc parseNimJsByteArray(jsText: string; startIdx: int; endIdx: var int; bytes: var seq[char]): bool =
  let n = jsText.len
  var j = startIdx + 1
  var curNum = 0
  var hasDigits = false
  bytes.setLen(0)
  while j < n and jsText[j] != ']':
    let ch = jsText[j]
    if ch in {'0'..'9'}:
      hasDigits = true
      curNum = curNum * 10 + (ord(ch) - ord('0'))
      if curNum > 255:
        return false
    elif ch == ',':
      if not hasDigits:
        return false
      bytes.add(char(curNum))
      curNum = 0
      hasDigits = false
    elif ch in {' ', '\t', '\r', '\n'}:
      discard
    else:
      return false
    inc j
  if j < n and jsText[j] == ']' and hasDigits:
    bytes.add(char(curNum))
    endIdx = j
    return true
  false

proc decodeNimJsStringsInline*(jsText: string): string =
  ## Replaces Nim-JS `[b1,b2,...]` UTF-8 byte-array string literals (>= 2 bytes)
  ## in-place with escaped JS double-quoted strings, preserving syntax and line numbers.
  result = newStringOfCap(jsText.len)
  let n = jsText.len
  var i = 0
  var bytes: seq[char] = @[]
  while i < n:
    if jsText[i] == '[':
      var endIdx = 0
      if parseNimJsByteArray(jsText, i, endIdx, bytes) and isPrintableOrUtf8Bytes(bytes):
        result.add(escapeJsQuoted(bytes))
        i = endIdx + 1
        continue
    result.add(jsText[i])
    inc i

proc decodeNimJsStrings*(jsText: string): string =
  ## Returns inline-decoded JS text plus extracted Nim-JS `[b1,b2,...]` UTF-8 string lines.
  let inlineDecoded = decodeNimJsStringsInline(jsText)
  result = inlineDecoded & "\n"
  let n = jsText.len
  var i = 0
  var bytes: seq[char] = @[]
  while i < n:
    if jsText[i] == '[':
      var endIdx = 0
      if parseNimJsByteArray(jsText, i, endIdx, bytes) and isPrintableOrUtf8Bytes(bytes):
        for b in bytes:
          result.add(b)
        result.add('\n')
        i = endIdx + 1
        continue
    inc i

proc isJsIdentChar(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_', '$'}

proc findStandaloneElse(line: string; startPos: int; inBlockComment: var bool): int =
  ## Finds standalone `else` token at index >= startPos, ignoring JS strings and comments.
  let n = line.len
  var k = 0
  var inSingle = false
  var inDouble = false
  var inBacktick = false
  var escaped = false
  while k < n:
    let ch = line[k]
    if inBlockComment:
      if ch == '*' and k + 1 < n and line[k + 1] == '/':
        inBlockComment = false
        k += 2
      else:
        inc k
      continue
    if inSingle:
      if escaped: escaped = false
      elif ch == '\\': escaped = true
      elif ch == '\'': inSingle = false
      inc k
      continue
    if inDouble:
      if escaped: escaped = false
      elif ch == '\\': escaped = true
      elif ch == '"': inDouble = false
      inc k
      continue
    if inBacktick:
      if escaped: escaped = false
      elif ch == '\\': escaped = true
      elif ch == '`': inBacktick = false
      inc k
      continue
    if ch == '/' and k + 1 < n:
      if line[k + 1] == '/':
        break
      elif line[k + 1] == '*':
        inBlockComment = true
        k += 2
        continue
    if ch == '\'':
      inSingle = true
      inc k
      continue
    if ch == '"':
      inDouble = true
      inc k
      continue
    if ch == '`':
      inBacktick = true
      inc k
      continue
    if k >= startPos and k + 4 <= n and line[k ..< k + 4] == "else":
      let prevOk = (k == 0) or (not isJsIdentChar(line[k - 1]))
      let nextOk = (k + 4 == n) or (not isJsIdentChar(line[k + 4]))
      if prevOk and nextOk:
        return k
    inc k
  -1

proc verifyClientNoVerdictLogic*(jsText: string): seq[string] =
  ## Pure-Nim static guard inspecting /studio.js for forbidden client-side verdict synthesis.
  result = @[]
  if jsText.strip().len == 0:
    result.add("studio.js body is empty")
    return

  let combined = decodeNimJsStrings(jsText)
  var compact = newStringOfCap(combined.len)
  for ch in combined:
    if ch notin {' ', '\t', '\r', '\n'}:
      compact.add(toLowerAscii(ch))

  for key in ["last_verdict", "engine_verdict", "verdict"]:
    for val in ["done", "passed"]:
      for pat in [
        key & "=\"" & val & "\"",
        key & "='" & val & "'",
        "[\"" & key & "\"]=\"" & val & "\"",
        "['" & key & "']=\"" & val & "\"",
        "[\"" & key & "\"]='" & val & "'",
        "['" & key & "']='" & val & "'",
        "\"" & key & "\":\"" & val & "\"",
        "'" & key & "':'" & val & "'",
        "\"" & key & "\":'" & val & "'",
        "'" & key & "':\"" & val & "\"",
        "{" & key & ":\"" & val & "\"",
        "," & key & ":\"" & val & "\"",
        "{" & key & ":'" & val & "'",
        "," & key & ":'" & val & "'",
        ",\"" & key & "\",\"" & val & "\"",
        ",'" & key & "','" & val & "'",
        ",\"" & key & "\",'" & val & "'",
        ",'" & key & "',\"" & val & "\"",
      ]:
        if pat in compact:
          result.add("Forbidden client verdict logic pattern in studio.js: " & pat)

  for fn in ["computeverdict", "synthesizeverdict", "trymarkdone", "markverdictdone"]:
    for pat in [fn & "(", fn & "="]:
      if pat in compact:
        result.add("Forbidden client verdict helper in studio.js: " & pat)

  for arrowPat in ["=>\"done\"", "=>'done'", "=>\"passed\"", "=>'passed'"]:
    if arrowPat in compact:
      result.add("Forbidden client verdict arrow-function return in studio.js: " & arrowPat)

  let lines = combined.splitLines()
  for i, line in lines:
    let lowerLine = line.toLowerAscii()
    var matchEnd = -1
    for tok in ["\"not_run\"", "'not_run'", "\"unexecuted\"", "'unexecuted'"]:
      let pos = lowerLine.find(tok)
      if pos >= 0:
        let endPos = pos + tok.len
        if matchEnd < 0 or endPos < matchEnd:
          matchEnd = endPos
    if matchEnd >= 0:
      var winText = ""
      var inBlockComment = false
      let maxIdx = min(lines.high, i + 12)
      for k in i .. maxIdx:
        let startPos = if k == i: matchEnd else: 0
        let elsePos = findStandaloneElse(lines[k], startPos, inBlockComment)
        if elsePos >= 0:
          if elsePos > 0:
            winText.add(lines[k][0 ..< elsePos])
            winText.add('\n')
          break
        winText.add(lines[k])
        winText.add('\n')

      var compactWin = newStringOfCap(winText.len)
      for ch in winText:
        if ch notin {' ', '\t', '\r', '\n'}:
          compactWin.add(toLowerAscii(ch))

      for pat in [
        "ok=true", "ok:true", "\"ok\":true", "'ok':true",
        "\"ok\",true", "'ok',true", "[\"ok\"]=true", "['ok']=true",
        "[\"ok\"]=1", "['ok']=1", "\"passed\"", "'passed'",
      ]:
        if pat in compactWin:
          result.add("Client-side coercion of not_run/unexecuted control near line " & $(i + 1) & ": " & line.strip())
          break

proc verifySpaShellAndAssets*(s: StudioSession): JsonNode =
  let rootRes = s.getRoot()
  let cssRes = s.getCss()
  let jsRes = s.getJs()

  let ids = extractHtmlIds(rootRes.bodyText)
  var missingIds: seq[string] = @[]
  for expectedId in ExpectedSpaIds:
    if expectedId notin ids:
      missingIds.add(expectedId)
  var foundIds: seq[string] = @[]
  for id in ids:
    foundIds.add(id)
  foundIds.sort()

  var secHeaders = newJObject()
  secHeaders["x_content_type_options"] = %rootRes.header("X-Content-Type-Options")
  secHeaders["cache_control"] = %rootRes.header("Cache-Control")
  secHeaders["content_security_policy"] = %rootRes.header("Content-Security-Policy")
  secHeaders["referrer_policy"] = %rootRes.header("Referrer-Policy")

  result = newJObject()
  result["css_len"] = %cssRes.bodyBytes.len
  result["css_status"] = %cssRes.status
  result["found_ids"] = %foundIds
  result["js_len"] = %jsRes.bodyBytes.len
  result["js_status"] = %jsRes.status
  result["missing_ids"] = %missingIds
  result["root_status"] = %rootRes.status
  result["security_headers"] = secHeaders
