## Comprehensive std/unittest suite for the NimFactory pure-Nim E2E test harness.

import std/[algorithm, json, math, nativesockets, net, options, os, osproc, posix, sets, streams, strutils, sysrand, tables, unittest]
import ../lib/e2e_lib except TestStatus
import ../run_e2e

proc e2eDir(): string =
  parentDir(currentSourcePath().parentDir())

proc repoRootDir(): string =
  parentDir(parentDir(e2eDir()))

proc makeTempDir(prefix: string): string =
  let rnd = urandom(6)
  var hexPart = newStringOfCap(12)
  for b in rnd:
    hexPart.add(toHex(b, 2).toLowerAscii())
  result = getTempDir() / (prefix & $getCurrentProcessId() & "_" & hexPart)
  createDir(result)

proc runGitCmd(cwd: string; args: openArray[string]) =
  let p = startProcess("git", args = @["-C", cwd] & @args, options = {poUsePath, poStdErrToStdOut})
  let outStr = p.outputStream.readAll()
  let rc = p.waitForExit()
  p.close()
  if rc != 0:
    raise newException(IOError, "git failed (" & $rc & "): " & outStr)

proc initGitRepo(repo: string) =
  let p = startProcess("git", args = ["init", repo], options = {poUsePath, poStdErrToStdOut})
  let outStr = p.outputStream.readAll()
  let rc = p.waitForExit()
  p.close()
  if rc != 0:
    raise newException(IOError, "git init failed (" & $rc & "): " & outStr)
  runGitCmd(repo, ["config", "user.email", "e2e@example.local"])
  runGitCmd(repo, ["config", "user.name", "E2E Tester"])

proc compileNimStub(srcCode: string; tmpDir: string; outBin: string) =
  let safeModName = extractFilename(outBin).replace('-', '_')
  let srcPath = tmpDir / (safeModName & ".nim")
  createDir(parentDir(outBin))
  writeFile(srcPath, srcCode)
  let nimExe = findExe("nim")
  doAssert nimExe.len > 0, "nim executable required on PATH"
  let nc = tmpDir / ("nc_" & safeModName)
  let res = runCli(
    args = ["c", "--hints:off", "--warnings:off", "--threads:on", "--nimcache:" & nc, "-o:" & outBin, srcPath],
    cwd = some(tmpDir),
    timeoutS = 60.0,
    binary = some(nimExe),
  )
  if res.returncode != 0:
    raise newException(IOError, "Stub compilation failed: " & res.stderrRaw & "\n" & res.stdoutRaw)

proc httpReq(
    url: string;
    httpMethod: string = "GET";
    body: Option[JsonNode] = none(JsonNode);
    headers: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 5.0;
): tuple[status: int, body: string] =
  let sess = StudioSession.attach(url)
  var hdrs = initTable[string, string]()
  hdrs["Content-Type"] = "application/json"
  for k, v in headers.pairs:
    hdrs[k] = v
  let bodyOpt = if body.isSome: some($body.get()) else: none(string)
  let res = sess.probeRaw(httpMethod, url[url.find('/', 8) .. ^1], body = bodyOpt, headers = hdrs, timeoutS = timeoutS)
  (res.status, res.bodyText)

# --- Lightweight In-Process Fake Studio Server (for TestStudioDriver) ---

type
  FakeStudioArg = object
    listenFd: cint
    wakeupReadFd: cint

  FakeStudioServer = ref object
    port: int
    listenSock: Socket
    wakeupReadFd: cint
    wakeupWriteFd: cint
    thr: Thread[FakeStudioArg]
    running: bool

proc fakeSendHttp(fd: cint; code: int; ctype: string; body: string; extra: openArray[(string, string)] = []) {.gcsafe.} =
  var resp = "HTTP/1.1 " & $code & " OK\r\n" &
    "Content-Type: " & ctype & "\r\n" &
    "Content-Length: " & $body.len & "\r\n" &
    "Connection: close\r\n"
  for (k, v) in extra:
    resp.add(k & ": " & v & "\r\n")
  resp.add("\r\n" & body)
  var sent = 0
  while sent < resp.len:
    let n = posix.send(SocketHandle(fd), unsafeAddr resp[sent], resp.len - sent, MSG_NOSIGNAL)
    if n <= 0: break
    sent += n

proc fakeRecvLine(fd: cint): string {.gcsafe.} =
  result = ""
  var ch: char
  while true:
    let n = posix.recv(SocketHandle(fd), addr ch, 1, 0)
    if n <= 0: break
    result.add(ch)
    if ch == '\n' or result.len > 65536: break

proc fakeRecvExact(fd: cint; total: int): string {.gcsafe.} =
  result = newString(total)
  var got = 0
  while got < total:
    let n = posix.recv(SocketHandle(fd), addr result[got], total - got, 0)
    if n <= 0:
      result.setLen(got)
      break
    got += n

proc fakeStudioThread(arg: FakeStudioArg) {.thread, gcsafe.} =
  while true:
    var fds: array[2, TPollfd]
    fds[0] = TPollfd(fd: arg.listenFd, events: POLLIN, revents: 0)
    fds[1] = TPollfd(fd: arg.wakeupReadFd, events: POLLIN, revents: 0)
    let pr = posix.poll(addr fds[0], 2, 100)
    if pr < 0:
      if errno == EINTR: continue
      break
    if (fds[1].revents and POLLIN) != 0:
      break
    if (fds[0].revents and POLLIN) != 0:
      var ca: SockAddr
      var cl: SockLen = SockLen(sizeof(ca))
      let cfd = cint(posix.accept(SocketHandle(arg.listenFd), addr ca, addr cl))
      if cfd < 0: continue
      try:
        let reqLine = fakeRecvLine(cfd).strip(leading = false, trailing = true, chars = {'\r', '\n'})
        let parts = reqLine.split(' ')
        if parts.len < 2: continue
        let meth = parts[0].toUpperAscii()
        let path = parts[1]
        var hostHdr = ""
        var contentLen = 0
        while true:
          let hl = fakeRecvLine(cfd)
          if hl.len == 0 or hl == "\r\n" or hl == "\n": break
          let st = hl.strip(leading = false, trailing = true, chars = {'\r', '\n'})
          let c = st.find(':')
          if c > 0:
            let hk = st[0 ..< c].strip().toLowerAscii()
            let hv = st[c + 1 .. ^1].strip()
            if hk == "host": hostHdr = hv
            elif hk == "content-length":
              try: contentLen = parseInt(hv)
              except ValueError: discard
        let bodyRaw = if contentLen > 0: fakeRecvExact(cfd, contentLen) else: ""
        let hostOnly = hostHdr.split(':')[0].toLowerAscii()
        if hostOnly notin ["127.0.0.1", "localhost"]:
          fakeSendHttp(cfd, 403, "text/plain", "Local requests only")
          continue
        let sec = [
          ("X-Content-Type-Options", "nosniff"),
          ("Cache-Control", "no-store"),
          ("Content-Security-Policy", "default-src 'self'"),
          ("Referrer-Policy", "no-referrer"),
        ]
        if meth == "GET":
          if path == "/":
            let html =
              "<html><body><div id=\"modes\"></div><div id=\"connection\"></div>" &
              "<div id=\"project-name\"></div><div id=\"sidebar\"></div>" &
              "<div id=\"session-foot\"></div><div id=\"app\"></div></body></html>"
            fakeSendHttp(cfd, 200, "text/html; charset=utf-8", html, sec)
          elif path == "/studio.css":
            fakeSendHttp(cfd, 200, "text/css", "body{}", sec)
          elif path == "/studio.js":
            fakeSendHttp(cfd, 200, "text/javascript", "console.log('ok');", sec)
          elif path == "/api/snapshot":
            let snap = $(%*{
              "schema": "nimfactory.studio/v1",
              "project_id": "demo",
              "last_verdict": "ok",
              "current_plan_version": 1,
              "steps": [],
              "events": [],
            })
            fakeSendHttp(
              cfd,
              200,
              "application/json",
              snap,
              @sec & @[("X-Studio-Sources", "1"), ("X-Studio-Writes", "1")],
            )
          elif path.startsWith("/api/command"):
            fakeSendHttp(
              cfd,
              200,
              "application/json",
              $(%*{"ok": true, "status": "done", "command_id": "cmd1"}),
              sec,
            )
          elif path.startsWith("/api/source"):
            fakeSendHttp(
              cfd,
              200,
              "application/json",
              $(%*{"file": "main.py", "text": "print(1)"}),
              sec,
            )
          elif path == "/truncated_chunked":
            let truncResp = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n5\r\nhello\r\n"
            var sent = 0
            while sent < truncResp.len:
              let n = posix.send(SocketHandle(cfd), unsafeAddr truncResp[sent], truncResp.len - sent, MSG_NOSIGNAL)
              if n <= 0: break
              sent += n
          else:
            fakeSendHttp(cfd, 404, "text/plain", "Not found", sec)
        elif meth == "POST" and path == "/api/command":
          let payload = parseJson(bodyRaw)
          fakeSendHttp(
            cfd,
            202,
            "application/json",
            $(%*{"accepted": true, "status": "active", "command_id": payload["command_id"].getStr()}),
          )
        else:
          fakeSendHttp(cfd, 404, "text/plain", "Not found")
      finally:
        discard posix.close(cfd)

proc startFakeStudio(): FakeStudioServer =
  var fds: array[2, cint]
  doAssert posix.pipe(fds) == 0
  let sock = newSocket()
  sock.setSockOpt(OptReuseAddr, true)
  sock.bindAddr(Port(0), "127.0.0.1")
  sock.listen()
  let (_, boundPort) = sock.getLocalAddr()
  result = FakeStudioServer(
    port: int(boundPort),
    listenSock: sock,
    wakeupReadFd: fds[0],
    wakeupWriteFd: fds[1],
    running: true,
  )
  createThread(
    result.thr,
    fakeStudioThread,
    FakeStudioArg(listenFd: cint(sock.getFd()), wakeupReadFd: fds[0]),
  )

proc stopFakeStudio(srv: FakeStudioServer) =
  if not srv.running: return
  var b = 'x'
  discard posix.write(srv.wakeupWriteFd, addr b, 1)
  joinThread(srv.thr)
  srv.listenSock.close()
  discard posix.close(srv.wakeupReadFd)
  discard posix.close(srv.wakeupWriteFd)
  srv.running = false

# --- Pure-Nim Stub Sources ---

const CliStubSource = """
import std/[json, os, posix, strutils]

let mode = paramStr(1)
case mode
of "ok":
  echo $(%*{"command": "validate", "status": "rsOk", "usage": {"prompt_tokens": 12, "completion_tokens": 8}, "cost_microusd": "20"})
  quit(0)
of "secret":
  echo $(%*{"msg": "sk-real-secret-token-999999"})
  stderr.writeLine("Bearer secret_tok_abc")
  quit(2)
of "interrupt":
  quit(5)
of "segfault":
  discard posix.kill(posix.getpid(), SIGSEGV)
of "sleep":
  sleep(2000)
of "grandchild_fd":
  let pid = posix.fork()
  if pid == 0:
    discard posix.sleep(3)
    quit(0)
  elif pid > 0:
    echo "parent_exiting"
    quit(0)
  else:
    quit(1)
of "exit_arg":
  let rc = parseInt(paramStr(2))
  echo $(%*{"rc": rc, "ok": rc == 0})
  quit(rc)
else:
  quit(1)
"""

const StudioCrashStartupStubSource = """
import std/posix
discard posix.kill(posix.getpid(), SIGSEGV)
"""

const StudioMidCrashStubSource = """
import std/[json, nativesockets, net, os, posix, strutils]

var port = 0
for i in 1 ..< paramCount():
  if paramStr(i) == "--port":
    port = parseInt(paramStr(i + 1))

let sock = newSocket()
sock.setSockOpt(OptReuseAddr, true)
sock.bindAddr(Port(port), "127.0.0.1")
sock.listen()

while true:
  var client = new(Socket)
  sock.accept(client)
  let reqLine = client.recvLine()
  while true:
    let h = client.recvLine()
    if h.len == 0 or h == "\r\n": break
  if reqLine.startsWith("GET /api/snapshot"):
    let body = $(%*{"schema": "nimfactory.studio/v1", "project_id": "p1", "last_verdict": "ok", "current_plan_version": 1})
    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body
    client.send(resp)
    client.close()
  elif reqLine.startsWith("POST "):
    stderr.writeLine("FATAL: simulated studio segfault")
    stderr.flushFile()
    client.close()
    sleep(80)
    discard posix.kill(posix.getpid(), SIGSEGV)
  else:
    client.close()
"""

const StudioMidBodyCrashStubSource = """
import std/[json, nativesockets, net, os, posix, strutils]

var port = 0
for i in 1 ..< paramCount():
  if paramStr(i) == "--port":
    port = parseInt(paramStr(i + 1))

let sock = newSocket()
sock.setSockOpt(OptReuseAddr, true)
sock.bindAddr(Port(port), "127.0.0.1")
sock.listen()

while true:
  var client = new(Socket)
  sock.accept(client)
  let reqLine = client.recvLine()
  while true:
    let h = client.recvLine()
    if h.len == 0 or h == "\r\n": break
  if reqLine.startsWith("GET /api/snapshot"):
    stdout.writeLine("studio stdout banner")
    stdout.flushFile()
    let body = $(%*{"schema": "nimfactory.studio/v1", "project_id": "p1", "last_verdict": "ok", "current_plan_version": 1})
    let resp = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body
    client.send(resp)
    client.close()
  elif reqLine.startsWith("GET /mid_body_crash"):
    stderr.writeLine("FATAL: simulated mid-body segfault")
    stderr.flushFile()
    let partial = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 500\r\nConnection: close\r\n\r\n{\"partial"
    client.send(partial)
    client.close()
    sleep(40)
    discard posix.kill(posix.getpid(), SIGSEGV)
  else:
    client.close()
"""

const StudioFullStubSource = """
import std/[json, nativesockets, net, os, strutils]

var port = 0
var brokenAssets = false
for i in 1 ..< paramCount():
  if paramStr(i) == "--port":
    port = parseInt(paramStr(i + 1))
if getEnv("E2E_BROKEN_ASSETS", "") == "1":
  brokenAssets = true

let sock = newSocket()
sock.setSockOpt(OptReuseAddr, true)
sock.bindAddr(Port(port), "127.0.0.1")
sock.listen()

proc reply(c: Socket; code: int; ctype: string; body: string) =
  let resp = "HTTP/1.1 " & $code & " OK\r\nContent-Type: " & ctype & "\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body
  c.send(resp)

while true:
  var client = new(Socket)
  sock.accept(client)
  try:
    let reqLine = client.recvLine().strip(leading = false, trailing = true, chars = {'\r', '\n'})
    let parts = reqLine.split(' ')
    if parts.len < 2: continue
    let meth = parts[0].toUpperAscii()
    let path = parts[1]
    var hostHdr = ""
    var contentLen = 0
    while true:
      let hl = client.recvLine()
      if hl.len == 0 or hl == "\r\n": break
      let st = hl.strip(leading = false, trailing = true, chars = {'\r', '\n'})
      let col = st.find(':')
      if col > 0:
        let hk = st[0 ..< col].strip().toLowerAscii()
        let hv = st[col + 1 .. ^1].strip()
        if hk == "host": hostHdr = hv
        elif hk == "content-length":
          try: contentLen = parseInt(hv)
          except ValueError: discard
    if contentLen > 0:
      discard client.recv(contentLen)
    let hostOnly = hostHdr.split(':')[0].toLowerAscii()
    if hostOnly notin ["127.0.0.1", "localhost"]:
      reply(client, 403, "text/plain", "Local requests only")
      continue
    if meth == "GET":
      if path == "/":
        let html = "<html><body><div id=\"modes\"></div><div id=\"connection\"></div><div id=\"project-name\"></div><div id=\"sidebar\"></div><div id=\"session-foot\"></div><div id=\"app\"></div></body></html>"
        reply(client, 200, "text/html", html)
      elif path == "/studio.css":
        if brokenAssets: reply(client, 500, "text/plain", "css broken")
        else: reply(client, 200, "text/css", "body{}")
      elif path == "/studio.js":
        if brokenAssets: reply(client, 500, "text/plain", "js broken")
        else: reply(client, 200, "text/javascript", "console.log(1)")
      elif path == "/api/snapshot":
        reply(client, 200, "application/json", $(%*{"schema": "nimfactory.studio/v1", "project_id": "s1", "last_verdict": "ok", "current_plan_version": 2}))
      elif path.startsWith("/api/command"):
        reply(client, 200, "application/json", $(%*{"status": "done", "command_id": "cmd_s1"}))
      elif path.startsWith("/api/source"):
        reply(client, 200, "application/json", $(%*{"file": "app.py", "text": "ok"}))
      else:
        reply(client, 404, "text/plain", "not found")
    elif meth == "POST":
      reply(client, 202, "application/json", $(%*{"accepted": true, "status": "active", "command_id": "cmd_s1"}))
  finally:
    client.close()
"""

# --- Unit Test Suites (25 Ported + 3 E2E-M1 Caveat Tests) ---

suite "TestTypesAndTelemetry":
  test "1. status helpers and telemetry validation":
    check tsSkipBinaryMissing.isSkip()
    check not tsPass.isSkip()
    check tsFail.isFailure()
    check tsError.isFailure()
    check not tsSkipRealApiDisabled.isFailure()

    expect ValueError:
      discard initTelemetryRecord(costMicroUsd = "1.23")
    expect ValueError:
      discard initTelemetryRecord(costMicroUsd = "-5")
    expect ValueError:
      discard initTelemetryRecord(accountingKind = "bad_kind")

  test "2. parseMicroUsd and Stopwatch":
    check parseMicroUsd("0") == 0'i64
    check parseMicroUsd("123456") == 123456'i64
    check parseMicroUsd(42) == 42'i64
    for bad in [%(-1), %(1.5), %(true), %"12.5", %"-9", %"", %"abc"]:
      expect ValueError:
        discard parseMicroUsd(bad)

    var sw = initStopwatch()
    sw.start()
    sleep(10)
    discard sw.stop()
    check sw.elapsedMs() >= 0

  test "3. extract and aggregate telemetry and sorted write":
    let events = @[
      %*{
        "usage_by_role": {
          "plan": {"input_tokens": 100, "output_tokens": 40, "cost_microusd": "39"},
          "impl": {"prompt_tokens": 200, "completion_tokens": 60, "cost_microusd": "66"},
        }
      },
      %*{
        "status": "unknown",
        "accounting_kind": "unknown",
        "usage": {"prompt_tokens": 10, "completion_tokens": 5},
      },
    ]
    let rec = extractTelemetryFromNdjson(events, wallClockMs = 250)
    check rec.wallClockMs == 250
    check rec.promptTokens == 310
    check rec.completionTokens == 105
    check rec.totalTokens == 415
    check rec.costMicroUsd == "105"
    check rec.accountingKind == "unknown"

    let legacy = extractTelemetryFromNdjson(@[%*{"cost": {"estimated_usd": 0.002}}], wallClockMs = 10)
    check legacy.costMicroUsd == "2000"
    check legacy.accountingKind == "estimated"

    let agg = aggregateTelemetry(@[rec, legacy])
    check agg.wallClockMs == 260
    check agg.costMicroUsd == "2105"
    check agg.accountingKind == "unknown"

    let tmp = makeTempDir("nf_t_tel_")
    try:
      let outPath = tmp / "summary.json"
      let summary = initSuiteSummary(
        runId = "r1",
        timestampUtc = "2026-11-28T00:00:00Z",
        repoHead = "abc123",
        mode = "offline",
        realApiEnabled = false,
        strictBinaries = false,
        telemetryTotals = agg,
      )
      discard writeSummaryReport(summary, outPath)
      let raw = readFile(outPath)
      let parsed = parseJson(raw)
      check parsed["schema"].getStr() == "nimfactory.e2e-summary/0.1"
      var keys: seq[string] = @[]
      for k in parsed.keys:
        keys.add(k)
      var sortedKeys = keys
      sortedKeys.sort()
      check keys == sortedKeys
    finally:
      removeDir(tmp)

  test "4. extract telemetry unknown cost strings and nonfinite floats":
    let recUnk = extractTelemetryFromNdjson(@[%*{"accounting_kind": "unknown", "cost_microusd": "unknown"}])
    check recUnk.costMicroUsd == "0"
    check recUnk.accountingKind == "unknown"

    let recNoneStr = extractTelemetryFromNdjson(@[%*{"provider_cost_microusd": "NONE"}])
    check recNoneStr.costMicroUsd == "0"
    check recNoneStr.accountingKind == "unknown"

    let recRoleUnk = extractTelemetryFromNdjson(@[%*{"usage_by_role": {"plan": {"cost_microusd": "unknown", "prompt_tokens": 5}}}])
    check recRoleUnk.promptTokens == 5
    check recRoleUnk.costMicroUsd == "0"
    check recRoleUnk.accountingKind == "unknown"

    let recInf = extractTelemetryFromNdjson(@[%*{"cost": {"estimated_usd": Inf}}])
    check recInf.costMicroUsd == "0"
    check recInf.accountingKind == "unknown"

    let recNanRole = extractTelemetryFromNdjson(@[%*{"usage_by_role": {"impl": {"estimated_usd": NaN}}}])
    check recNanRole.costMicroUsd == "0"
    check recNanRole.accountingKind == "unknown"

    let recNeg = extractTelemetryFromNdjson(@[%*{"estimated_usd": -0.5}])
    check recNeg.costMicroUsd == "0"
    check recNeg.accountingKind == "unknown"

    let recOverflowF = extractTelemetryFromNdjson(@[%*{"cost": {"estimated_usd": 1e306}}])
    check recOverflowF.costMicroUsd == "0"
    check recOverflowF.accountingKind == "unknown"

    let recOverflowJsonInt = extractTelemetryFromNdjson(@[parseJson("{\"cost\":{\"estimated_usd\":" & ("1" & repeat('0', 400)) & "}}")])
    check recOverflowJsonInt.costMicroUsd == "0"
    check recOverflowJsonInt.accountingKind == "unknown"

    let recRoleOverflow = extractTelemetryFromNdjson(@[%*{"usage_by_role": {"impl": {"estimated_usd": 1e306}}}])
    check recRoleOverflow.costMicroUsd == "0"
    check recRoleOverflow.accountingKind == "unknown"

    let recBadStr = extractTelemetryFromNdjson(@[%*{"cost_microusd": "bad_value"}])
    check recBadStr.costMicroUsd == "0"
    check recBadStr.accountingKind == "unknown"

    let recBadRoleStr = extractTelemetryFromNdjson(@[%*{"usage_by_role": {"plan": {"cost_microusd": "not_digits"}}}])
    check recBadRoleStr.costMicroUsd == "0"
    check recBadRoleStr.accountingKind == "unknown"

  test "4b. usage_by_role _total is never double-counted and verifyUsageByRoleTotal checks consistency":
    # 1. Matching _total with integer micro-USD must NOT double-count
    let matchingRoleUsage = %*{
      "planner": {"calls": 1, "prompt_tokens": 100, "completion_tokens": 40, "total_tokens": 140, "cost_microusd": "155", "accounting_kind": "reported"},
      "implementer": {"calls": 2, "prompt_tokens": 200, "completion_tokens": 60, "total_tokens": 260, "cost_microusd": "210", "accounting_kind": "reported"},
      "_total": {"calls": 3, "prompt_tokens": 300, "completion_tokens": 100, "total_tokens": 400, "cost_microusd": "365", "accounting_kind": "reported"},
    }
    let chkMatch = verifyUsageByRoleTotal(matchingRoleUsage)
    check chkMatch.present
    check chkMatch.ok
    check chkMatch.mismatches.len == 0
    let recMatch = extractTelemetryFromNdjson(@[%*{"usage_by_role": matchingRoleUsage}])
    check recMatch.promptTokens == 300
    check recMatch.completionTokens == 100
    check recMatch.totalTokens == 400
    check recMatch.costMicroUsd == "365"
    check recMatch.accountingKind == "reported"
    check "mismatch" notin recMatch.notes

    # 2. Legacy project_view.nim _total (estimated_usd + calls) alongside integer role costs does not double-count or pollute accountingKind
    let legacyTotalRoles = %*{
      "planner": {"calls": 1, "prompt_tokens": 100, "completion_tokens": 50, "cost_microusd": "200", "accounting_kind": "reported"},
      "_total": {"calls": 1, "estimated_usd": 0.0002},
    }
    let chkLegacy = verifyUsageByRoleTotal(legacyTotalRoles)
    check chkLegacy.ok
    let recLegacy = extractTelemetryFromNdjson(@[%*{"usage_by_role": legacyTotalRoles}])
    check recLegacy.promptTokens == 100
    check recLegacy.completionTokens == 50
    check recLegacy.costMicroUsd == "200"
    check recLegacy.accountingKind == "reported"
    check "converted estimated_usd for role _total" notin recLegacy.notes

    # 3. Mismatched _total flags failure in verifyUsageByRoleTotal and appends note without raising or double-counting
    let badTotalRoles = %*{
      "planner": {"calls": 1, "prompt_tokens": 100, "completion_tokens": 40, "total_tokens": 140, "cost_microusd": "155", "accounting_kind": "reported"},
      "implementer": {"calls": 1, "prompt_tokens": 50, "completion_tokens": 20, "total_tokens": 70, "cost_microusd": "65", "accounting_kind": "reported"},
      "_total": {"calls": 9, "prompt_tokens": 999, "completion_tokens": 60, "total_tokens": 210, "cost_microusd": "500", "accounting_kind": "estimated"},
    }
    let chkBad = verifyUsageByRoleTotal(badTotalRoles)
    check chkBad.present
    check not chkBad.ok
    check chkBad.mismatches.len >= 4
    let recBad = extractTelemetryFromNdjson(@[%*{"usage_by_role": badTotalRoles}])
    check recBad.promptTokens == 150
    check recBad.completionTokens == 60
    check recBad.costMicroUsd == "220"
    check "usage_by_role _total mismatch:" in recBad.notes

    # 4. bootstrapProjectView-shaped event (only _total in usage_by_role + top-level cost)
    let bootstrapEv = %*{
      "usage_by_role": {"_total": {"estimated_usd": 0.0, "calls": 0}},
      "cost": {"estimated_usd": 0.0, "calls": 0},
    }
    check verifyUsageByRoleTotal(bootstrapEv["usage_by_role"]).ok
    let recBoot = extractTelemetryFromNdjson(@[bootstrapEv])
    check recBoot.totalTokens == 0
    check recBoot.costMicroUsd == "0"

    # 5. _total-only summary fallback when no per-role rows and no top-level usage/cost exist
    let totalOnlyEv = %*{
      "usage_by_role": {
        "_total": {"prompt_tokens": 50, "completion_tokens": 20, "cost_microusd": "70", "accounting_kind": "reported"}
      }
    }
    let recTotOnly = extractTelemetryFromNdjson(@[totalOnlyEv])
    check recTotOnly.promptTokens == 50
    check recTotOnly.completionTokens == 20
    check recTotOnly.totalTokens == 70
    check recTotOnly.costMicroUsd == "70"
    check recTotOnly.accountingKind == "reported"

suite "TestDiscoveryAndCoverage":
  proc validCaseDict(cid: string = "E2E-T1-FA1-001"; tier: int = 1; fa: string = "E2E-FA1"): JsonNode =
    %*{
      "schema": CaseSchema,
      "id": cid,
      "tier": tier,
      "feature_area": fa,
      "covered_features": ["F-09"],
      "title": "Sample test case",
      "mode": "offline",
      "requires_toolchains": ["nim"],
      "runner_kind": "security_audit",
      "timeout_sec": 30,
      "steps": [],
      "expected": {"checks": ["keys"]},
    }

  test "5. empty and missing suites dir returns empty":
    let tmp = makeTempDir("nf_t_disc_")
    try:
      check discoverCases(tmp / "nonexistent").len == 0
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      createDir(suites / "tier2")
      check discoverCases(suites).len == 0
    finally:
      removeDir(tmp)

  test "6. validation errors and duplicate ids":
    let tmp = makeTempDir("nf_t_val_")
    try:
      let suites = tmp / "suites"
      let t1 = suites / "tier1"
      let t2 = suites / "tier2"
      createDir(t1)
      createDir(t2)

      var bad = validCaseDict()
      bad["unexpected_field"] = %true
      expect CaseValidationError:
        discard validateCaseDict(bad, t1 / "bad.json", expectedTierFromDir = some(1))

      expect CaseValidationError:
        discard validateCaseDict(validCaseDict(tier = 2), t1 / "mismatch.json", expectedTierFromDir = some(1))

      expect CaseValidationError:
        discard parseJsonStrict("{\"a\":1,\"a\":2}", t1 / "dupkey.json")

      writeFile(t1 / "a.json", $validCaseDict("DUP-1", tier = 1))
      writeFile(t2 / "b.json", $validCaseDict("DUP-1", tier = 2))
      expect CaseValidationError:
        discard discoverCases(suites)
    finally:
      removeDir(tmp)

  test "7. nim_case and json discovery and coverage math":
    let tmp = makeTempDir("nf_t_cov_")
    try:
      let suites = tmp / "suites"
      for t in [1, 2, 3, 4]:
        createDir(suites / ("tier" & $t))

      for tier in [1, 2]:
        for fa in FeatureAreas:
          for idx in 0 ..< 5:
            let cid = "E2E-T" & $tier & "-" & fa & "-" & align($idx, 3, '0')
            writeFile(suites / ("tier" & $tier) / (cid & ".json"), $validCaseDict(cid, tier = tier, fa = fa))

      for idx, fa in FeatureAreas:
        let cid = "E2E-T3-" & fa & "-" & align($idx, 3, '0')
        writeFile(suites / "tier3" / (cid & ".json"), $validCaseDict(cid, tier = 3, fa = fa))

      # Put a nim_case in tier4
      let nimCaseCode = """
import lib/e2e_lib

const CaseSpecJson* = """ & "\"\"\"" & $(%*{
        "schema": CaseSchema,
        "id": "E2E-T4-FA1-000",
        "tier": 4,
        "feature_area": "E2E-FA1",
        "covered_features": ["F-10"],
        "title": "Nim workload case",
        "mode": "offline",
        "runner_kind": "nim_case",
      }) & "\"\"\"" & """

proc runCase(ctx: CaseContext): TestOutcome =
  initTestOutcome(caseId = ctx.caseSpec.id, tier = 4, featureArea = "E2E-FA1", status = tsPass, message = "ok")

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
"""
      writeFile(suites / "tier4" / "E2E-T4-FA1-000.nim", nimCaseCode)

      for idx in 1 ..< 5:
        let cid = "E2E-T4-FA1-" & align($idx, 3, '0')
        writeFile(suites / "tier4" / (cid & ".json"), $validCaseDict(cid, tier = 4, fa = "E2E-FA1"))

      let cases = discoverCases(suites)
      check cases.len == 82
      let covOk = checkCoverage(cases)
      check covOk.passed

      let t1Only = discoverCases(suites, tiers = some([1].toHashSet()), features = some(["E2E-FA1"].toHashSet()))
      check t1Only.len == 5
      let covFail = checkCoverage(t1Only)
      check not covFail.passed
      check covFail.violations.len > 0
    finally:
      removeDir(tmp)

suite "TestMockLlmServer":
  test "8. openai and ollama endpoints and role routing":
    let srv = newMockLlmServer().start()
    try:
      let env = srv.envOverrides()
      check env["OPENAI_BASE_URL"].endsWith("/v1")
      check env["OPENAI_API_BASE"] == env["OPENAI_BASE_URL"]
      check env["OLLAMA_HOST"] == srv.baseUrl

      let (st1, body1) = httpReq(srv.openaiBaseUrl & "/models")
      check st1 == 200
      check parseJson(body1)["data"][0]["id"].getStr() == "gpt-4o-mini"

      let (st2, body2) = httpReq(srv.ollamaHost & "/api/tags")
      check st2 == 200
      check "qwen2.5-coder:7b" in body2

      var hdrs = initTable[string, string]()
      hdrs["Authorization"] = "Bearer sk-secret-should-be-redacted"
      let (st3, body3) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        headers = hdrs,
        body = some(%*{
          "model": "gpt-4o-mini",
          "messages": [{"role": "system", "content": "Tu es le planificateur"}],
        }),
      )
      check st3 == 200
      let data3 = parseJson(body3)
      let contentObj = parseJson(data3["choices"][0]["message"]["content"].getStr())
      check contentObj.hasKey("steps")
      check data3["usage"]["prompt_tokens"].getInt() == 140

      srv.enqueue(initMockResponse(content = "queued-response", promptTokens = 11, completionTokens = 7))
      let (st4, body4) = httpReq(
        srv.openaiBaseUrl & "/responses",
        httpMethod = "POST",
        body = some(%*{"model": "gpt-4o-mini", "input": "hello"}),
      )
      check st4 == 200
      check parseJson(body4)["output_text"].getStr() == "queued-response"

      let (st5, body5) = httpReq(
        srv.ollamaHost & "/api/generate",
        httpMethod = "POST",
        body = some(%*{"model": "qwen2.5-coder:7b", "prompt": "réalisation edit"}),
      )
      check st5 == 200
      check "edits" in parseJson(body5)["response"].getStr()

      let reqs = srv.requests()
      check srv.callCount() == 5
      var foundAuthRedacted = false
      for r in reqs:
        if r.path == "/v1/chat/completions":
          check r.headers.getOrDefault("Authorization", "") == "[REDACTED]"
          foundAuthRedacted = true
      check foundAuthRedacted
    finally:
      srv.destroy()

  test "9. fault modes":
    let srv = newMockLlmServer().start()
    try:
      for (fault, code) in [("http_401", 401), ("http_429", 429), ("http_500", 500)]:
        srv.setFaultMode(fault)
        let (st, _) = httpReq(
          srv.openaiBaseUrl & "/chat/completions",
          httpMethod = "POST",
          body = some(%*{"messages": [{"role": "user", "content": "hi"}]}),
        )
        check st == code

      srv.setFaultMode("malformed_json")
      let (stMal, bodyMal) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        body = some(%*{"messages": [{"role": "user", "content": "hi"}]}),
      )
      check stMal == 200
      expect JsonParsingError:
        discard parseJson(bodyMal)

      srv.setFaultMode("empty_content")
      let (stEmpty, bodyEmpty) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        body = some(%*{"messages": [{"role": "user", "content": "hi"}]}),
      )
      check stEmpty == 200
      check parseJson(bodyEmpty)["choices"][0]["message"]["content"].getStr() == ""

      srv.setFaultMode("drop_connection")
      expect CatchableError:
        discard httpReq(
          srv.openaiBaseUrl & "/chat/completions",
          httpMethod = "POST",
          body = some(%*{"messages": [{"role": "user", "content": "hi"}]}),
        )

      srv.setFaultMode("slow_timeout")
      srv.setSlowDelay(0.4)
      expect CatchableError:
        discard httpReq(
          srv.openaiBaseUrl & "/chat/completions",
          httpMethod = "POST",
          body = some(%*{"messages": [{"role": "user", "content": "hi"}]}),
          timeoutS = 0.1,
        )
    finally:
      srv.destroy()

  test "10. role map invalid regex metacharacters fallback":
    let srv = newMockLlmServer().start()
    try:
      srv.setRoleMap({"foo[bar": "literal-match"}.toTable)
      let (stMiss, bodyMiss) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        body = some(%*{"messages": [{"role": "user", "content": "unrelated prompt"}]}),
      )
      check stMiss == 200
      check "default mock response" in bodyMiss

      let (stHit, bodyHit) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        body = some(%*{"messages": [{"role": "user", "content": "trigger FOO[BAR now"}]}),
      )
      check stHit == 200
      check parseJson(bodyHit)["choices"][0]["message"]["content"].getStr() == "literal-match"
    finally:
      srv.destroy()

  test "10b. mock_llm envOverrides isolates offline runs and sanitizeHeaders redacts x-goog-api-key":
    let srv = newMockLlmServer().start()
    try:
      let env = srv.envOverrides()
      check env.getOrDefault("NIMFACTORY_PROVIDER", "") == "openai"
      check env.hasKey("GEMINI_API_KEY") and env["GEMINI_API_KEY"] == ""
      check env.getOrDefault("NIMFACTORY_DISABLE_KEYS_FILE", "") == "1"
      check env.getOrDefault("OPENAI_API_KEY", "") == "sk-mock-e2e-000000000000"

      var hdrs = initTable[string, string]()
      hdrs["x-goog-api-key"] = "custom-goog-header-secret-123"
      let (st, _) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        headers = hdrs,
        body = some(%*{"messages": [{"role": "user", "content": "hello"}]}),
      )
      check st == 200
      let reqs = srv.requests()
      check reqs.len == 1
      var sawRedacted = false
      for k, v in reqs[0].headers.pairs:
        if k.toLowerAscii() == "x-goog-api-key":
          check v == "[REDACTED]"
          sawRedacted = true
      check sawRedacted
    finally:
      srv.destroy()

suite "TestBudgetGuard":
  test "11. double lock and key loading without leak":
    check not isRealApiAllowed(false, {"NIMFACTORY_E2E_REAL_API": "1"}.toTable).allowed
    check not isRealApiAllowed(true, initTable[string, string]()).allowed
    check not isRealApiAllowed(true, {"NIMFACTORY_E2E_REAL_API": "0"}.toTable).allowed
    check isRealApiAllowed(true, {"NIMFACTORY_E2E_REAL_API": "1"}.toTable) == (true, "enabled")

    let tmp = makeTempDir("nf_t_bg1_")
    try:
      let secret = "sk-test-super-secret-value-123456"
      writeFile(tmp / ".keys", "OPENAI_API_KEY=" & secret & "\n")
      check findKeyFile(tmp) == some(tmp / ".keys")
      var env = initTable[string, string]()
      let (ok, source) = loadOpenaiKeySafely(tmp, env)
      check ok
      check secret notin source
      check env["OPENAI_API_KEY"] == secret

      let redacted = redactSecrets("Authorization: Bearer " & secret & " OPENAI_API_KEY=" & secret)
      check secret notin redacted
      check "[REDACTED]" in redacted
    finally:
      removeDir(tmp)

  test "12. micro usd budget cap settle and unknown":
    check estimateGpt4oMiniMicroUsd(1000, 500) == 450'i64

    let tmp = makeTempDir("nf_t_bg2_")
    try:
      let ledgerPath = tmp / "ledger.json"
      let guard = initBudgetGuard(ledgerPath, maxEur = 10.0, usdToEur = 1.0)
      let r1 = guard.reserve("run1", 6_000_000'i64, note = "step1")
      expect BudgetExceededError:
        discard guard.reserve("run1", 4_500_000'i64, note = "too_big")

      discard guard.markUnknown(r1, "timeout")
      let st = guard.status()
      check st["unknown_micro_usd"].getStr() == "6000000"
      check st["reserved_micro_usd"].getStr() == "0"
      expect BudgetExceededError:
        discard guard.reserve("run2", 4_100_000'i64, note = "still_blocked")

      let r2 = guard.reserve("run2", 3_000_000'i64, note = "ok")
      discard guard.settle(r2, actualMicroUsd = some(500_000'i64))

      let guard2 = initBudgetGuard(ledgerPath, maxEur = 10.0, usdToEur = 1.0)
      let st2 = guard2.status()
      check st2["committed_micro_usd"].getStr() == "6500000"
      check st2["spent_micro_usd"].getStr() == "500000"
      check st2["unknown_micro_usd"].getStr() == "6000000"
    finally:
      removeDir(tmp)

  test "13. key file comment stripping and redaction":
    let tmp = makeTempDir("nf_t_bg3_")
    try:
      let rawSecret = "my-custom-raw-key-xyz987"
      writeFile(tmp / ".keys", "# leading comment\n\n# second comment\n" & rawSecret & "\n")
      var env = initTable[string, string]()
      let (ok, source) = loadOpenaiKeySafely(tmp, env)
      check ok
      check rawSecret notin source
      check env["OPENAI_API_KEY"] == rawSecret
      let redacted = redactSecrets("token leak: " & rawSecret)
      check rawSecret notin redacted
      check "[REDACTED]" in redacted

      let quotedSecret = "sk-quoted-secret-key-654321"
      writeFile(tmp / ".keys", "# header\nOPENAI_API_KEY=\"" & quotedSecret & "\"\n")
      var env2 = initTable[string, string]()
      let (ok2, _) = loadOpenaiKeySafely(tmp, env2)
      check ok2
      check env2["OPENAI_API_KEY"] == quotedSecret
      check quotedSecret notin redactSecrets("val=" & quotedSecret)

      writeFile(tmp / ".keys", "# only comment\n\n")
      var env3 = initTable[string, string]()
      let (ok3, reason3) = loadOpenaiKeySafely(tmp, env3)
      check not ok3
      check reason3.startsWith("empty_key_file:")
    finally:
      removeDir(tmp)

  test "14. budget guard rejects nan inf and invalid rates":
    let tmp = makeTempDir("nf_t_bg4_")
    try:
      let lp = tmp / "ledger.json"
      for badMax in [NaN, Inf, -Inf, 0.0, -1.0, 10.01]:
        expect ValueError:
          discard initBudgetGuard(lp, maxEur = badMax)
      for badRate in [NaN, Inf, -Inf, 0.0, -0.5]:
        expect ValueError:
          discard initBudgetGuard(lp, usdToEur = some(badRate))

      let hadOld = existsEnv("NIMFACTORY_E2E_USD_TO_EUR")
      let oldRate = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "")
      putEnv("NIMFACTORY_E2E_USD_TO_EUR", "NaN")
      try:
        expect ValueError:
          discard initBudgetGuard(lp)
      finally:
        if hadOld: putEnv("NIMFACTORY_E2E_USD_TO_EUR", oldRate)
        else: delEnv("NIMFACTORY_E2E_USD_TO_EUR")
    finally:
      removeDir(tmp)

  test "14b. gemini .keys loading, AIza/x-goog-api-key redaction, and gemini pricing/cap":
    let tmp = makeTempDir("nf_t_gem_bg_")
    let hadGem = existsEnv("GEMINI_API_KEY")
    let oldGem = getEnv("GEMINI_API_KEY", "")
    let hadOai = existsEnv("OPENAI_API_KEY")
    let oldOai = getEnv("OPENAI_API_KEY", "")
    let hadProv = existsEnv("NIMFACTORY_PROVIDER")
    let oldProv = getEnv("NIMFACTORY_PROVIDER", "")
    delEnv("GEMINI_API_KEY")
    delEnv("OPENAI_API_KEY")
    delEnv("NIMFACTORY_PROVIDER")
    try:
      # 1. .keys formats: GEMINI_API_KEY=..., export, bare AIza..., dual keys
      let gemKey1 = "AIzaSyFakeGeminiKeyUnitTest001"
      writeFile(tmp / ".keys", "# comment\nGEMINI_API_KEY=" & gemKey1 & " # inline\n")
      var env1 = initTable[string, string]()
      let (ok1, src1) = loadApiKeysSafely(tmp, env1)
      check ok1
      check gemKey1 notin src1
      check env1.getOrDefault("GEMINI_API_KEY", "") == gemKey1
      check not env1.hasKey("OPENAI_API_KEY")

      # loadOpenaiKeySafely isolation: must NOT load GEMINI_API_KEY into OPENAI_API_KEY
      var envIso = initTable[string, string]()
      let (okIso, srcIso) = loadOpenaiKeySafely(tmp, envIso)
      check not okIso
      check srcIso.startsWith("empty_key_file:")
      check not envIso.hasKey("OPENAI_API_KEY")

      let gemKey2 = "AIzaSyFakeGeminiKeyUnitTest002"
      writeFile(tmp / ".keys", "export\tGEMINI_API_KEY=\"" & gemKey2 & "\"\n")
      var env2 = initTable[string, string]()
      let (ok2, _) = loadApiKeysSafely(tmp, env2)
      check ok2
      check env2.getOrDefault("GEMINI_API_KEY", "") == gemKey2

      let gemKey3 = "AIzaSyFakeGeminiKeyUnitTest003"
      writeFile(tmp / ".keys", gemKey3 & "\n")
      var env3 = initTable[string, string]()
      let (ok3, _) = loadApiKeysSafely(tmp, env3)
      check ok3
      check env3.getOrDefault("GEMINI_API_KEY", "") == gemKey3

      let oaiKey4 = "sk-fake-dual-openai-key-444444"
      writeFile(tmp / ".keys", "GEMINI_API_KEY=" & gemKey1 & "\nOPENAI_API_KEY=" & oaiKey4 & "\n")
      var env4 = initTable[string, string]()
      let (ok4, _) = loadApiKeysSafely(tmp, env4)
      check ok4
      check env4.getOrDefault("GEMINI_API_KEY", "") == gemKey1
      check env4.getOrDefault("OPENAI_API_KEY", "") == oaiKey4

      # Env precedence over .keys
      let envGemOverride = "AIzaSyEnvOverrideKey99999999"
      var env5 = {"GEMINI_API_KEY": envGemOverride}.toTable
      let (ok5, src5) = loadApiKeysSafely(tmp, env5)
      check ok5
      check src5 == "env:GEMINI_API_KEY"
      check env5["GEMINI_API_KEY"] == envGemOverride

      # 2. Pure-Nim redaction coverage
      let red1 = redactSecrets("hdr x-goog-api-key: custom-goog-raw-1 GEMINI_API_KEY=unregGemVal99 ANTHROPIC_API_KEY=\"antVal88\" AIzaSyUnregisteredToken123456 sk-unreg-openai-1234567890 Bearer bearer_tok_xyz")
      check "custom-goog-raw-1" notin red1
      check "unregGemVal99" notin red1
      check "antVal88" notin red1
      check "AIzaSyUnregisteredToken123456" notin red1
      check "sk-unreg-openai-1234567890" notin red1
      check "bearer_tok_xyz" notin red1
      check "[REDACTED]" in red1

      let redJson = redactSecrets("{\"x-goog-api-key\": \"json-goog-secret\", \"X-Goog-Api-Key\":\"another\"}")
      check "json-goog-secret" notin redJson
      check "another" notin redJson
      let redEq = redactSecrets("x-goog-api-key=eq-goog-secret")
      check "eq-goog-secret" notin redEq

      # 3. Gemini & multi-model micro-USD pricing and 10.00 EUR cap
      check estimateModelMicroUsd("gemini-2.5-flash-lite", 1000, 1000) == 500'i64
      check estimateModelMicroUsd("gemini-2.5-flash", 1000, 500) == 1550'i64
      check estimateGeminiMicroUsd(1000, 500) == 1550'i64
      check estimateModelMicroUsd("models/gemini-2.5-flash-001", 1000, 500) == 1550'i64
      check estimateModelMicroUsd("gemini-2.5-pro", 1000, 100) == 2250'i64
      check estimateModelMicroUsd("gemini-2.0-flash-lite", 1000, 1000) == 375'i64
      check estimateModelMicroUsd("gemini-2.0-flash", 1000, 1000) == 500'i64
      check estimateModelMicroUsd("gemini-1.5-flash", 1000, 1000) == 375'i64
      check estimateModelMicroUsd("gemini-1.5-pro", 1000, 1000) == 6250'i64
      check estimateModelMicroUsd("gpt-4o-mini", 1000, 500) == 450'i64
      check estimateModelMicroUsd("gpt-4o", 1000, 500) == 7500'i64
      check tryEstimateModelMicroUsd("unknown-future-model", 100, 100).isNone
      expect ValueError:
        discard estimateModelMicroUsd("unknown-future-model", 100, 100)

      let lp = tmp / "gem_ledger.json"
      let guard = initBudgetGuard(lp, maxEur = 10.0, usdToEur = 0.95)
      let rg = guard.reserve("gem_run", 10_526_315'i64, note = "max_within_10eur")
      expect BudgetExceededError:
        discard guard.reserve("gem_run_over", 1'i64, note = "one_micro_over")
      let stSettle = guard.settle(rg, promptTokens = 1000, completionTokens = 500, model = "gemini-2.5-flash")
      check stSettle["actual_micro_usd"].getStr() == "1550"
      check stSettle["model"].getStr() == "gemini-2.5-flash"
    finally:
      if hadGem: putEnv("GEMINI_API_KEY", oldGem) else: delEnv("GEMINI_API_KEY")
      if hadOai: putEnv("OPENAI_API_KEY", oldOai) else: delEnv("OPENAI_API_KEY")
      if hadProv: putEnv("NIMFACTORY_PROVIDER", oldProv) else: delEnv("NIMFACTORY_PROVIDER")
      removeDir(tmp)

suite "TestSecurityChecks":
  test "15. synthetic git repo pass and fail":
    let tmp = makeTempDir("nf_t_sec1_")
    try:
      let repo = tmp / "repo"
      createDir(repo)
      initGitRepo(repo)
      writeFile(repo / ".gitignore", ".keys\n")
      writeFile(repo / ".keys", "sk-fake-never-read\n")
      writeFile(repo / "nimfactory.nimble", "version = \"0.1.0\"\nlicense = \"Apache-2.0\"\n")
      createDir(repo / "src")
      writeFile(repo / "src" / "main.nim", "echo \"clean\"\n")
      runGitCmd(repo, ["add", ".gitignore", "nimfactory.nimble", "src/main.nim"])
      runGitCmd(repo, ["commit", "-m", "init"])

      check checkKeysSecurity(repo).ok
      check checkOssLicense(repo).ok
      check checkNoInjectInProduction(repo, scanSourceRefs = true).ok

      let sdk = tmp / "NimAgentLibrary"
      createDir(sdk)
      initGitRepo(sdk)
      writeFile(sdk / "a.nim", "echo 1\n")
      runGitCmd(sdk, ["add", "a.nim"])
      runGitCmd(sdk, ["commit", "-m", "sdk"])
      check checkSdkReadonly(repo, sdkDirs = @[sdk]).ok
      writeFile(sdk / "a.nim", "echo 2\n")
      check not checkSdkReadonly(repo, sdkDirs = @[sdk]).ok

      writeFile(repo / "src" / "bad.nim", "let r = \"inject\"\nlet route = \"inject\"\n")
      check not checkNoInjectInProduction(repo, scanSourceRefs = true).ok
      createDir(repo / "src" / "inject")
      writeFile(repo / "src" / "inject" / "stub.json", "{}")
      check not checkNoInjectInProduction(repo, scanSourceRefs = false).ok

      writeFile(repo / "nimfactory.nimble", "version = \"0.1.0\"\nlicense = \"Proprietary\"\n")
      check not checkOssLicense(repo).ok

      runGitCmd(repo, ["add", "-f", ".keys"])
      runGitCmd(repo, ["commit", "-m", "bad key commit"])
      check not checkKeysSecurity(repo).ok
    finally:
      removeDir(tmp)

  test "16. live repo keys and oss baseline":
    let root = repoRootDir()
    check checkKeysSecurity(root).ok
    check checkOssLicense(root).ok
    check checkNoInjectInProduction(root, scanSourceRefs = false).ok

  test "17. dual license skip tree names bypass and keys slash":
    let tmp = makeTempDir("nf_t_sec3_")
    try:
      let repo = tmp / "repo"
      createDir(repo)
      initGitRepo(repo)
      writeFile(repo / ".gitignore", ".keys/\n")
      writeFile(repo / "nimfactory.nimble", "version = \"0.1.0\"\nlicense = \"Apache-2.0\"\nlicense = \"Proprietary\"\n")
      createDir(repo / "src" / "nimfactory" / "project")
      writeFile(repo / "src" / "nimfactory" / "project" / "tree_id.nim", "const SkipTreeNames = [\"nimcache\", \"inject\"]\n")
      writeFile(repo / "src" / "sneaky.nim", "let route = \"inject\" # SkipTreeNames\n")
      runGitCmd(repo, ["add", ".gitignore", "nimfactory.nimble"])
      runGitCmd(repo, ["commit", "-m", "init"])

      check checkKeysSecurity(repo).ok
      check not checkOssLicense(repo).ok
      let injRes = checkNoInjectInProduction(repo, scanSourceRefs = true)
      check not injRes.ok
      check injRes.details["source_ref_hits"] == %["src/sneaky.nim:1"]

      removeFile(repo / "src" / "sneaky.nim")
      writeFile(
        repo / "src" / "nimfactory" / "project" / "tree_id.nim",
        "const SkipTreeNames = [\"nimcache\", \"inject\"]; let route = \"inject\"\n",
      )
      let injSemi = checkNoInjectInProduction(repo, scanSourceRefs = true)
      check not injSemi.ok
      check injSemi.details["source_ref_hits"] == %["src/nimfactory/project/tree_id.nim:1"]
    finally:
      removeDir(tmp)

suite "TestCliDriver":
  test "18. exit classification and ndjson parsing":
    check classifyExit(0) == ("ok", false, none(int), false)
    check classifyExit(2) == ("invalid", false, none(int), false)
    check classifyExit(3) == ("blocked", false, none(int), false)
    check classifyExit(4) == ("failed", false, none(int), false)
    check classifyExit(5) == ("interrupted", false, none(int), true)
    check classifyExit(130) == ("interrupted", false, some(2), true)
    check classifyExit(-11) == ("crash", true, some(11), false)
    check classifyExit(139) == ("crash", true, some(11), false)
    check classifyExit(-1, timedOut = true) == ("timeout", false, none(int), false)

    let (recs, errs) = parseNdjsonLines("{\"a\":1}\nnot-json\n[1,2]\n{\"b\":2}\n")
    check recs.len == 2
    check recs[0]["a"].getInt() == 1
    check recs[1]["b"].getInt() == 2
    check errs.len == 2

  test "19. stub cli execution crash timeout and missing":
    let tmp = makeTempDir("nf_t_cli_")
    try:
      check resolveCliBinary(tmp, strict = false).isNone
      expect BinaryMissingError:
        discard resolveCliBinary(tmp, strict = true)

      let stub = tmp / "build" / "nimfactory_cli"
      compileNimStub(CliStubSource, tmp, stub)

      let driver = initCliDriver(tmp, strict = true)
      let resOk = driver.run(["ok"])
      check resOk.returncode == 0
      check resOk.exitKind == "ok"
      check resOk.lastJson.isSome
      check resOk.lastJson.get()["status"].getStr() == "rsOk"

      let resSec = driver.run(["secret"])
      check resSec.exitKind == "invalid"
      check "sk-real-secret-token-999999" notin resSec.stdoutRaw
      check "secret_tok_abc" notin resSec.stderrRaw

      let resInt = driver.run(["interrupt"])
      check resInt.interrupted
      check not resInt.crashed

      let resCrash = driver.run(["segfault"])
      check resCrash.crashed
      check resCrash.signalNum == some(11)
      check resCrash.exitKind == "crash"

      let resTo = runCli(["sleep"], binary = some(stub), timeoutS = 0.1)
      check resTo.timedOut
      check not resTo.crashed
      check resTo.exitKind == "timeout"
    finally:
      removeDir(tmp)

  test "19b. cli_driver redacts GEMINI_API_KEY/ANTHROPIC_API_KEY and sets NIMFACTORY_DISABLE_KEYS_FILE=1 by default":
    let tmp = makeTempDir("nf_t_cli_gem_")
    let hadDisable = existsEnv("NIMFACTORY_DISABLE_KEYS_FILE")
    let oldDisable = getEnv("NIMFACTORY_DISABLE_KEYS_FILE", "")
    delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
    try:
      let stubSrc = """
import std/os
echo "DISABLE=" & getEnv("NIMFACTORY_DISABLE_KEYS_FILE", "UNSET")
echo "OUT_GEM=" & getEnv("GEMINI_API_KEY", "")
stderr.writeLine("ERR_ANT=" & getEnv("ANTHROPIC_API_KEY", ""))
"""
      let stub = tmp / "cli_gem_stub"
      compileNimStub(stubSrc, tmp, stub)

      let rDef = runCli(
        [],
        binary = some(stub),
        env = {"GEMINI_API_KEY": "custom-gemini-env-secret-777", "ANTHROPIC_API_KEY": "custom-ant-env-secret-888"}.toTable,
      )
      check rDef.returncode == 0
      check "DISABLE=1" in rDef.stdoutRaw
      check "custom-gemini-env-secret-777" notin rDef.stdoutRaw
      check "custom-ant-env-secret-888" notin rDef.stderrRaw
      check "[REDACTED]" in rDef.stdoutRaw
      check "[REDACTED]" in rDef.stderrRaw

      let rReal = runCli([], binary = some(stub), env = {"NIMFACTORY_DISABLE_KEYS_FILE": ""}.toTable)
      check rReal.returncode == 0
      check "DISABLE=\n" in rReal.stdoutRaw
    finally:
      if hadDisable: putEnv("NIMFACTORY_DISABLE_KEYS_FILE", oldDisable) else: delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
      removeDir(tmp)

suite "TestStudioDriver":
  test "20. studio http contract and segfault detection":
    discard hasHeadlessBrowser()
    let srv = startFakeStudio()
    try:
      let url = "http://127.0.0.1:" & $srv.port
      let sess = StudioSession.attach(url)
      let spa = sess.verifySpaShellAndAssets()
      check spa["root_status"].getInt() == 200
      check spa["missing_ids"].len == 0
      let snap = sess.getSnapshot()
      check snap.projectId == "demo"
      check snap.xStudioWrites
      let postRes = sess.postCommand("run", "cmd1")
      check postRes.status == 202
      let doneReceipt = sess.waitCommandDone("cmd1", timeoutS = 2.0, pollIntervalS = 0.05)
      check doneReceipt["status"].getStr() == "done"
      let srcRes = sess.getSource("step_1", "abc")
      check srcRes.status == 200
      let badHost = sess.probeRaw("GET", "/api/snapshot", headers = {"Host": "evil.test:8085"}.toTable)
      check badHost.status == 403
    finally:
      stopFakeStudio(srv)

    let tmp = makeTempDir("nf_t_st1_")
    try:
      check resolveStudioBinary(tmp, strict = false).isNone
      let stub = tmp / "build" / "nimfactory-studio"
      compileNimStub(StudioCrashStartupStubSource, tmp, stub)
      var sawCrash = false
      var sawSegfault = false
      let sess = initStudioSession(repoRoot = some(tmp))
      try:
        discard sess.start(tmp / "store.db", "p1", startupTimeoutS = 2.0)
      except StudioCrashError as exc:
        sawCrash = true
        sawSegfault = exc.isSegfault
      finally:
        discard sess.stop()
      check sawCrash
      check sawSegfault
    finally:
      removeDir(tmp)

  test "21. mid request segfault raises studio crash error":
    let tmp = makeTempDir("nf_t_st2_")
    try:
      let stub = tmp / "build" / "nimfactory-studio"
      compileNimStub(StudioMidCrashStubSource, tmp, stub)
      let sess = initStudioSession(repoRoot = some(tmp))
      var sawCrash = false
      var sawSegfault = false
      try:
        discard sess.start(tmp / "store.db", "p1", startupTimeoutS = 3.0)
        discard sess.postCommand("run", "c_segv")
      except StudioCrashError as exc:
        sawCrash = true
        sawSegfault = exc.isSegfault
      finally:
        discard sess.stop()
      check sawCrash
      check sawSegfault
      check "FATAL: simulated studio segfault" in sess.lastStderr
    finally:
      removeDir(tmp)

suite "TestRunE2ECli":
  test "22. runner cli flags and synthetic cases":
    let tmp = makeTempDir("nf_t_e2e1_")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      let ledger = tmp / "ledger.json"
      let jsonOut = tmp / "summary.json"
      var outSink = ""
      var errSink = ""

      let rcEmpty = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledger, "--json-out", jsonOut, "--json"],
        addr outSink,
        addr errSink,
      )
      check rcEmpty == 0
      let summaryData = parseJson(readFile(jsonOut))
      check summaryData["ok"].getBool()
      check summaryData["outcomes"].len == 0

      let rcCov = runE2eMain(@["--repo-root", tmp, "--suites-dir", suites, "--verify-coverage"], addr outSink, addr errSink)
      check rcCov == 2

      let hadOld = existsEnv("NIMFACTORY_E2E_REAL_API")
      let oldEnv = getEnv("NIMFACTORY_E2E_REAL_API", "")
      delEnv("NIMFACTORY_E2E_REAL_API")
      try:
        let rcReal = runE2eMain(@["--repo-root", tmp, "--suites-dir", suites, "--real-api"], addr outSink, addr errSink)
        check rcReal == 2
      finally:
        if hadOld: putEnv("NIMFACTORY_E2E_REAL_API", oldEnv)

      let cliCase = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA2-001",
        "tier": 1,
        "feature_area": "E2E-FA2",
        "covered_features": ["F-08"],
        "title": "CLI mock test",
        "mode": "requires_binary",
        "runner_kind": "declarative_cli",
        "steps": [{"kind": "cli", "args": ["validate"], "use_mock_llm": true}],
        "expected": {
          "exit_code": 0,
          "stdout_ndjson": true,
          "json_assertions": [{"path": "status", "equals": "rsOk"}],
          "telemetry_present": true,
        },
      }
      let realCase = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-001",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Real API test",
        "mode": "real_api",
        "runner_kind": "declarative_cli",
        "steps": [{"kind": "cli", "args": ["validate"]}],
        "expected": {"exit_code": 0},
      }
      writeFile(suites / "tier1" / "cli_case.json", $cliCase)
      writeFile(suites / "tier1" / "real_case.json", $realCase)

      let rcStrict = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--strict-binaries", "--id", "E2E-T1-FA2-001"],
        addr outSink,
        addr errSink,
      )
      check rcStrict == 3

      # Pure-Nim CLI stub querying MockLlmServer /models
      let stubCode = """
import std/[httpclient, json, os]
let client = newHttpClient()
try:
  discard client.getContent(getEnv("OPENAI_BASE_URL") & "/models")
finally:
  client.close()
echo $(%*{"status": "rsOk", "usage": {"prompt_tokens": 10, "completion_tokens": 5}, "cost_microusd": "15"})
"""
      compileNimStub(stubCode, tmp, tmp / "build" / "nimfactory_cli")
      let out2 = tmp / "summary2.json"
      let rcRun = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--json-out", out2],
        addr outSink,
        addr errSink,
      )
      check rcRun == 0
      let s2 = parseJson(readFile(out2))
      check s2["ok"].getBool()
      check s2["counts_by_status"]["PASS"].getInt() == 1
      check s2["counts_by_status"]["SKIP_REAL_API_DISABLED"].getInt() == 1
      check s2["telemetry_totals"]["cost_micro_usd"].getStr() == "15"
    finally:
      removeDir(tmp)

  test "23. real api end to end env settle unknown release and exhaustion":
    let tmp = makeTempDir("nf_t_e2e2_")
    let hadReal = existsEnv("NIMFACTORY_E2E_REAL_API")
    let oldReal = getEnv("NIMFACTORY_E2E_REAL_API", "")
    let hadKey = existsEnv("OPENAI_API_KEY")
    let oldKey = getEnv("OPENAI_API_KEY", "")
    let hadRate = existsEnv("NIMFACTORY_E2E_USD_TO_EUR")
    let oldRate = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "")

    putEnv("NIMFACTORY_E2E_REAL_API", "1")
    putEnv("OPENAI_API_KEY", "sk-fake-env-test-key-0001")
    putEnv("NIMFACTORY_E2E_USD_TO_EUR", "1.0")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      var outSink = ""
      var errSink = ""

      # 1. SKIP_BINARY_MISSING calls release_before_send (0 committed)
      let ledgerSkip = tmp / "ledger_skip.json"
      let skipCliCase = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-SKIP",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Real API declarative CLI skips when binary missing",
        "mode": "real_api",
        "runner_kind": "declarative_cli",
        "steps": [{"kind": "cli", "args": ["validate"]}],
        "expected": {"exit_code": 0, "estimated_max_micro_usd": 2000000},
      }
      writeFile(suites / "tier1" / "skip_cli.json", $skipCliCase)
      let rcSkip = runE2eMain(
        @[
          "--repo-root", tmp,
          "--suites-dir", suites,
          "--ledger-path", ledgerSkip,
          "--mode", "real_api",
          "--real-api",
          "--json",
        ],
        addr outSink,
        addr errSink,
      )
      check rcSkip == 0
      check "sk-fake-env-test-key-0001" notin outSink
      check "sk-fake-env-test-key-0001" notin errSink
      let stSkip = initBudgetGuard(ledgerSkip).status()
      check stSkip["committed_micro_usd"].getStr() == "0"
      check stSkip["reserved_micro_usd"].getStr() == "0"
      check stSkip["unknown_micro_usd"].getStr() == "0"
      let ledgerSkipData = parseJson(readFile(ledgerSkip))
      check ledgerSkipData["entries"][^1]["action"].getStr() == "release"

      # 2. nim_case: reported settle, reported 0/0 settle, unknown retention, none-0 retention
      removeFile(suites / "tier1" / "skip_cli.json")

      proc writeNimCase(filename, id, title, estMicro, bodyNim: string) =
        let specJson = $(%*{
          "schema": CaseSchema,
          "id": id,
          "tier": 1,
          "feature_area": "E2E-FA5",
          "covered_features": ["F-13"],
          "title": title,
          "mode": "real_api",
          "runner_kind": "nim_case",
          "expected": {"estimated_max_micro_usd": estMicro},
        })
        let code =
          "import std/[options, tables]\n" &
          "import lib/e2e_lib\n" &
          "const CaseSpecJson* = \"\"\"" & specJson & "\"\"\"\n" &
          "proc runCase(ctx: CaseContext): TestOutcome =\n" &
          bodyNim & "\n" &
          "when isMainModule:\n" &
          "  e2eCaseMain(CaseSpecJson, runCase)\n"
        writeFile(suites / "tier1" / filename, code)

      writeNimCase(
        "real_reported.nim",
        "E2E-T1-FA5-REP",
        "Reported usage settles",
        "1000000",
        "  doAssert ctx.realApiEnv.getOrDefault(\"OPENAI_API_KEY\", \"\") == \"sk-fake-env-test-key-0001\"\n" &
          "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsPass,\n" &
          "    telemetry = initTelemetryRecord(wallClockMs = 10, promptTokens = 100, completionTokens = 50, totalTokens = 150, costMicroUsd = \"125\", accountingKind = \"reported\"))",
      )
      writeNimCase(
        "real_reported_zero.nim",
        "E2E-T1-FA5-REP0",
        "Reported zero cost settles 0 explicitly",
        "1000000",
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsPass,\n" &
          "    telemetry = initTelemetryRecord(wallClockMs = 5, costMicroUsd = \"0\", accountingKind = \"reported\"))",
      )
      writeNimCase(
        "real_unknown.nim",
        "E2E-T1-FA5-UNK",
        "PASS with unknown accounting retains reserve",
        "2000000",
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsPass,\n" &
          "    telemetry = initTelemetryRecord(wallClockMs = 10, costMicroUsd = \"0\", accountingKind = \"unknown\"))",
      )
      writeNimCase(
        "real_none_zero.nim",
        "E2E-T1-FA5-NONE0",
        "PASS with none accounting and 0 tokens retains reserve",
        "1500000",
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsPass,\n" &
          "    telemetry = initTelemetryRecord(wallClockMs = 10, costMicroUsd = \"0\", accountingKind = \"none\"))",
      )

      let ledgerReal = tmp / "ledger_real.json"
      let rcReal = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledgerReal, "--mode", "real_api", "--real-api"],
        addr outSink,
        addr errSink,
      )
      check rcReal == 0
      let stReal = initBudgetGuard(ledgerReal).status()
      check stReal["spent_micro_usd"].getStr() == "125"
      check stReal["unknown_micro_usd"].getStr() == "3500000"
      check stReal["reserved_micro_usd"].getStr() == "0"
      check stReal["committed_micro_usd"].getStr() == "3500125"

      # 3. Budget exhaustion returns exit 3
      writeNimCase(
        "real_big.nim",
        "E2E-T1-FA5-ZBIG",
        "Exceeds remaining budget",
        "7000000",
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsPass)",
      )
      let rcExh = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledgerReal,
          "--mode", "real_api", "--real-api", "--id", "E2E-T1-FA5-ZBIG",
        ],
        addr outSink,
        addr errSink,
      )
      check rcExh == 3

      let ledgerFull = tmp / "ledger_full.json"
      let gFull = initBudgetGuard(ledgerFull, maxEur = 10.0, usdToEur = 1.0)
      let rFull = gFull.reserve("prev", 10_000_000'i64, note = "full")
      discard gFull.settle(rFull, actualMicroUsd = some(10_000_000'i64))
      let rcPreExh = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledgerFull, "--mode", "real_api", "--real-api"],
        addr outSink,
        addr errSink,
      )
      check rcPreExh == 3

      # 4. Rejects use_mock_llm=True in real_api case and invalid estimated_max_micro_usd
      let badMockCase = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-BADMOCK",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Real API with mock forbidden",
        "mode": "real_api",
        "runner_kind": "declarative_cli",
        "steps": [{"kind": "cli", "args": ["validate"], "use_mock_llm": true}],
        "expected": {"exit_code": 0},
      }
      let badEstCase = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-BADEST",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Invalid estimated_max_micro_usd",
        "mode": "real_api",
        "runner_kind": "declarative_cli",
        "steps": [{"kind": "cli", "args": ["validate"]}],
        "expected": {"estimated_max_micro_usd": "bad_int"},
      }
      writeFile(suites / "tier1" / "bad_mock.json", $badMockCase)
      writeFile(suites / "tier1" / "bad_est.json", $badEstCase)
      let outBad = tmp / "bad_summary.json"
      let rcBad = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suites, "--ledger-path", tmp / "ledger_bad.json",
          "--mode", "real_api", "--real-api", "--id", "E2E-T1-FA5-BADMOCK", "--id", "E2E-T1-FA5-BADEST",
          "--json-out", outBad,
        ],
        addr outSink,
        addr errSink,
      )
      check rcBad == 1
      let sBad = parseJson(readFile(outBad))
      check sBad["counts_by_status"]["ERROR"].getInt() == 2
      check initBudgetGuard(tmp / "ledger_bad.json").status()["committed_micro_usd"].getStr() == "0"
    finally:
      if hadReal: putEnv("NIMFACTORY_E2E_REAL_API", oldReal) else: delEnv("NIMFACTORY_E2E_REAL_API")
      if hadKey: putEnv("OPENAI_API_KEY", oldKey) else: delEnv("OPENAI_API_KEY")
      if hadRate: putEnv("NIMFACTORY_E2E_USD_TO_EUR", oldRate) else: delEnv("NIMFACTORY_E2E_USD_TO_EUR")
      removeDir(tmp)

  test "24. multistep declarative cli nim_case strict binaries and studio steps":
    let tmp = makeTempDir("nf_t_e2e3_")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      var outSink = ""
      var errSink = ""

      compileNimStub(CliStubSource, tmp, tmp / "build" / "nimfactory_cli")

      let msFail = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA2-MSFAIL",
        "tier": 1,
        "feature_area": "E2E-FA2",
        "covered_features": ["F-08"],
        "title": "Intermediate nonzero step fails",
        "mode": "requires_binary",
        "runner_kind": "declarative_cli",
        "steps": [
          {"kind": "cli", "args": ["exit_arg", "2"]},
          {"kind": "cli", "args": ["exit_arg", "0"]},
        ],
        "expected": {"exit_code": 0},
      }
      let msPass = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA2-MSPASS",
        "tier": 1,
        "feature_area": "E2E-FA2",
        "covered_features": ["F-08"],
        "title": "Intermediate expected passes",
        "mode": "requires_binary",
        "runner_kind": "declarative_cli",
        "steps": [
          {"kind": "cli", "args": ["exit_arg", "2"], "expected": {"exit_code": 2}},
          {"kind": "cli", "args": ["exit_arg", "0"]},
        ],
        "expected": {"exit_code": 0, "json_assertions": [{"path": "ok", "equals": true}]},
      }
      writeFile(suites / "tier1" / "ms_fail.json", $msFail)
      writeFile(suites / "tier1" / "ms_pass.json", $msPass)

      let outMs = tmp / "ms.json"
      let rcMs = runE2eMain(@["--repo-root", tmp, "--suites-dir", suites, "--json-out", outMs], addr outSink, addr errSink)
      check rcMs == 1
      let sMs = parseJson(readFile(outMs))
      var byId = initTable[string, string]()
      for o in sMs["outcomes"].elems:
        byId[o["case_id"].getStr()] = o["status"].getStr()
      check byId["E2E-T1-FA2-MSFAIL"] == "FAIL"
      check byId["E2E-T1-FA2-MSPASS"] == "PASS"

      let nimBinSkipSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA2-NIMBIN",
        "tier": 1,
        "feature_area": "E2E-FA2",
        "covered_features": ["F-08"],
        "title": "Nim case missing binary under strict",
        "mode": "requires_binary",
        "runner_kind": "nim_case",
      })
      writeFile(
        suites / "tier1" / "nim_bin_skip.nim",
        "import lib/e2e_lib\nconst CaseSpecJson* = \"\"\"" & nimBinSkipSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA2\", status = tsSkipBinaryMissing, message = \"missing\")\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      let rcNimStrict = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--strict-binaries", "--id", "E2E-T1-FA2-NIMBIN"],
        addr outSink,
        addr errSink,
      )
      check rcNimStrict == 3

      compileNimStub(StudioFullStubSource, tmp, tmp / "build" / "nimfactory-studio")
      let studioCase = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA3-STEPS",
        "tier": 1,
        "feature_area": "E2E-FA3",
        "covered_features": ["F-17"],
        "title": "Studio steps case",
        "mode": "requires_studio",
        "runner_kind": "studio_e2e",
        "steps": [
          {"kind": "spa_shell", "expected_status": 200},
          {"kind": "get_snapshot", "json_assertions": [{"path": "current_plan_version", "equals": 2}]},
          {"kind": "command", "command": "run", "command_id": "cmd_s1", "wait_done": true, "expected_command_status": "done"},
          {"kind": "get_source", "step_id": "step_1", "tree_hash": "abc", "json_assertions": [{"path": "file", "equals": "app.py"}]},
          {"kind": "probe_raw", "method": "GET", "path": "/api/snapshot", "headers": {"Host": "evil.test:8085"}, "expected_status": 403},
        ],
        "expected": {"project_id": "s1", "snapshot_schema": "nimfactory.studio/v1"},
      }
      writeFile(suites / "tier1" / "studio_steps.json", $studioCase)
      let rcSt = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suites, "--id", "E2E-T1-FA3-STEPS"],
        addr outSink,
        addr errSink,
      )
      check rcSt == 0
    finally:
      removeDir(tmp)

  test "25. gate2 regressions c2_1 through c2_4":
    let tmp = makeTempDir("nf_t_e2e4_")
    let hadReal = existsEnv("NIMFACTORY_E2E_REAL_API")
    let oldReal = getEnv("NIMFACTORY_E2E_REAL_API", "")
    let hadKey = existsEnv("OPENAI_API_KEY")
    let oldKey = getEnv("OPENAI_API_KEY", "")
    let hadRate = existsEnv("NIMFACTORY_E2E_USD_TO_EUR")
    let oldRate = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "")

    putEnv("NIMFACTORY_E2E_REAL_API", "1")
    putEnv("OPENAI_API_KEY", "sk-fake-gate2-test-key-0001")
    putEnv("NIMFACTORY_E2E_USD_TO_EUR", "1.0")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      var outSink = ""
      var errSink = ""

      # C2-1: real_api FAIL with estimated/0/0 must mark_unknown
      let festSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-FEST0",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Failed real_api with estimated 0/0 marks unknown",
        "mode": "real_api",
        "runner_kind": "nim_case",
        "expected": {"estimated_max_micro_usd": 1200000},
      })
      writeFile(
        suites / "tier1" / "fail_est_zero.nim",
        "import lib/e2e_lib\nconst CaseSpecJson* = \"\"\"" & festSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsFail, message = \"failed attempt\",\n" &
        "    telemetry = initTelemetryRecord(wallClockMs = 10, costMicroUsd = \"0\", accountingKind = \"estimated\"))\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      let ledgerC21 = tmp / "ledger_c2_1.json"
      let rcC21 = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledgerC21,
          "--mode", "real_api", "--real-api", "--id", "E2E-T1-FA5-FEST0",
        ],
        addr outSink,
        addr errSink,
      )
      check rcC21 == 1
      let stC21 = initBudgetGuard(ledgerC21).status()
      check stC21["unknown_micro_usd"].getStr() == "1200000"
      check stC21["spent_micro_usd"].getStr() == "0"
      check stC21["committed_micro_usd"].getStr() == "1200000"

      # C2-2: real_api nim_case & declarative_cli under --strict-binaries -> exit 3 + release_before_send
      let pyMissSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-NIMMISS",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Real API nim_case missing binary",
        "mode": "real_api",
        "runner_kind": "nim_case",
        "expected": {"estimated_max_micro_usd": 900000},
      })
      writeFile(
        suites / "tier1" / "real_nim_missing.nim",
        "import lib/e2e_lib\nconst CaseSpecJson* = \"\"\"" & pyMissSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsSkipBinaryMissing, message = \"no bin\")\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      let realCliMissing = %*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-CLIMISS",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Real API declarative CLI missing binary",
        "mode": "real_api",
        "runner_kind": "declarative_cli",
        "steps": [{"kind": "cli", "args": ["validate"]}],
        "expected": {"estimated_max_micro_usd": 800000},
      }
      writeFile(suites / "tier1" / "real_cli_missing.json", $realCliMissing)
      let ledgerC22 = tmp / "ledger_c2_2.json"
      let outC22 = tmp / "out_c2_2.json"
      let rcC22 = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledgerC22,
          "--mode", "real_api", "--real-api", "--strict-binaries",
          "--id", "E2E-T1-FA5-NIMMISS", "--id", "E2E-T1-FA5-CLIMISS", "--json-out", outC22,
        ],
        addr outSink,
        addr errSink,
      )
      check rcC22 == 3
      let stC22 = initBudgetGuard(ledgerC22).status()
      check stC22["committed_micro_usd"].getStr() == "0"
      check stC22["unknown_micro_usd"].getStr() == "0"
      check stC22["reserved_micro_usd"].getStr() == "0"
      let ledgerC22Data = parseJson(readFile(ledgerC22))
      var relCount = 0
      for e in ledgerC22Data["entries"].elems:
        if e["action"].getStr() == "release":
          inc relCount
      check relCount == 2
      let sC22 = parseJson(readFile(outC22))
      check sC22["counts_by_status"]["FAIL"].getInt() == 2

      # C2-3 & C2-4: studio_e2e invalid http_status -> ERROR, and /studio.css or /studio.js 500 -> FAIL
      compileNimStub(StudioFullStubSource, tmp, tmp / "build" / "nimfactory-studio")
      putEnv("E2E_BROKEN_ASSETS", "1")
      try:
        let badHttpCase = %*{
          "schema": CaseSchema,
          "id": "E2E-T1-FA3-BADHTTP",
          "tier": 1,
          "feature_area": "E2E-FA3",
          "covered_features": ["F-17"],
          "title": "Invalid expected.http_status returns ERROR",
          "mode": "requires_studio",
          "runner_kind": "studio_e2e",
          "steps": [],
          "expected": {"http_status": "not_an_int"},
        }
        let brokenAssetsStepCase = %*{
          "schema": CaseSchema,
          "id": "E2E-T1-FA3-BADASSETS-STEP",
          "tier": 1,
          "feature_area": "E2E-FA3",
          "covered_features": ["F-17"],
          "title": "spa_shell fails when /studio.css and /studio.js return 500",
          "mode": "requires_studio",
          "runner_kind": "studio_e2e",
          "steps": [{"kind": "spa_shell", "expected_status": 200}],
          "expected": {},
        }
        let brokenAssetsDefCase = %*{
          "schema": CaseSchema,
          "id": "E2E-T1-FA3-BADASSETS-DEF",
          "tier": 1,
          "feature_area": "E2E-FA3",
          "covered_features": ["F-17"],
          "title": "default studio check fails when /studio.css and /studio.js return 500",
          "mode": "requires_studio",
          "runner_kind": "studio_e2e",
          "steps": [],
          "expected": {},
        }
        writeFile(suites / "tier1" / "bad_http.json", $badHttpCase)
        writeFile(suites / "tier1" / "bad_assets_step.json", $brokenAssetsStepCase)
        writeFile(suites / "tier1" / "bad_assets_def.json", $brokenAssetsDefCase)

        let outStudio = tmp / "out_studio.json"
        let rcStudio = runE2eMain(
          @[
            "--repo-root", tmp, "--suites-dir", suites,
            "--id", "E2E-T1-FA3-BADHTTP", "--id", "E2E-T1-FA3-BADASSETS-STEP", "--id", "E2E-T1-FA3-BADASSETS-DEF",
            "--json-out", outStudio,
          ],
          addr outSink,
          addr errSink,
        )
        check rcStudio == 1
        let sStudio = parseJson(readFile(outStudio))
        var byIdSt = initTable[string, JsonNode]()
        for o in sStudio["outcomes"].elems:
          byIdSt[o["case_id"].getStr()] = o
        check byIdSt["E2E-T1-FA3-BADHTTP"]["status"].getStr() == "ERROR"
        check byIdSt["E2E-T1-FA3-BADASSETS-STEP"]["status"].getStr() == "FAIL"
        check "/studio.css" in byIdSt["E2E-T1-FA3-BADASSETS-STEP"]["message"].getStr()
        check byIdSt["E2E-T1-FA3-BADASSETS-DEF"]["status"].getStr() == "FAIL"
        check "/studio.js" in byIdSt["E2E-T1-FA3-BADASSETS-DEF"]["message"].getStr()
      finally:
        delEnv("E2E_BROKEN_ASSETS")
    finally:
      if hadReal: putEnv("NIMFACTORY_E2E_REAL_API", oldReal) else: delEnv("NIMFACTORY_E2E_REAL_API")
      if hadKey: putEnv("OPENAI_API_KEY", oldKey) else: delEnv("OPENAI_API_KEY")
      if hadRate: putEnv("NIMFACTORY_E2E_USD_TO_EUR", oldRate) else: delEnv("NIMFACTORY_E2E_USD_TO_EUR")
      removeDir(tmp)

  test "26. caveat 1 fix: cfgFloat rejects non-finite and non-positive numbers as ERROR":
    let tmp = makeTempDir("nf_t_cav1_")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      compileNimStub(CliStubSource, tmp, tmp / "build" / "nimfactory_cli")
      compileNimStub(StudioFullStubSource, tmp, tmp / "build" / "nimfactory-studio")

      for idx, badTimeout in ["1e500", "NaN", "Inf", "-Inf", "0", "-1.5"]:
        let cidCli = "E2E-T1-FA2-CAV1-" & $idx
        writeFile(
          suites / "tier1" / ("cav1_cli_" & $idx & ".json"),
          $(%*{
            "schema": CaseSchema,
            "id": cidCli,
            "tier": 1,
            "feature_area": "E2E-FA2",
            "covered_features": ["F-08"],
            "title": "Bad step timeout_sec " & badTimeout,
            "mode": "requires_binary",
            "runner_kind": "declarative_cli",
            "steps": [{"kind": "cli", "args": ["ok"], "timeout_sec": badTimeout}],
            "expected": {"exit_code": 0},
          }),
        )
        let cidSt = "E2E-T1-FA3-CAV1-" & $idx
        writeFile(
          suites / "tier1" / ("cav1_st_" & $idx & ".json"),
          $(%*{
            "schema": CaseSchema,
            "id": cidSt,
            "tier": 1,
            "feature_area": "E2E-FA3",
            "covered_features": ["F-17"],
            "title": "Bad studio step timeout_sec " & badTimeout,
            "mode": "requires_studio",
            "runner_kind": "studio_e2e",
            "steps": [{"kind": "probe_raw", "method": "GET", "path": "/api/snapshot", "timeout_sec": badTimeout}],
            "expected": {},
          }),
        )

      let outPath = tmp / "cav1.json"
      var outSink = ""
      var errSink = ""
      let rc = runE2eMain(@["--repo-root", tmp, "--suites-dir", suites, "--json-out", outPath], addr outSink, addr errSink)
      check rc == 1
      let summary = parseJson(readFile(outPath))
      check summary["counts_by_status"]["ERROR"].getInt() == 12
    finally:
      removeDir(tmp)

  test "27. caveat 2 fix: declarative_cli validates step.timeout_sec and expected.exit_code/exit_codes strictly as ERROR":
    let tmp = makeTempDir("nf_t_cav2_")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      compileNimStub(CliStubSource, tmp, tmp / "build" / "nimfactory_cli")

      writeFile(
        suites / "tier1" / "bad_exit_code.json",
        $(%*{
          "schema": CaseSchema,
          "id": "E2E-T1-FA2-CAV2-EC",
          "tier": 1,
          "feature_area": "E2E-FA2",
          "covered_features": ["F-08"],
          "title": "Invalid expected.exit_code returns ERROR",
          "mode": "requires_binary",
          "runner_kind": "declarative_cli",
          "steps": [{"kind": "cli", "args": ["ok"]}],
          "expected": {"exit_code": "not_int"},
        }),
      )
      writeFile(
        suites / "tier1" / "bad_exit_codes.json",
        $(%*{
          "schema": CaseSchema,
          "id": "E2E-T1-FA2-CAV2-ECS",
          "tier": 1,
          "feature_area": "E2E-FA2",
          "covered_features": ["F-08"],
          "title": "Invalid expected.exit_codes returns ERROR",
          "mode": "requires_binary",
          "runner_kind": "declarative_cli",
          "steps": [{"kind": "cli", "args": ["ok"]}],
          "expected": {"exit_codes": [0, true]},
        }),
      )
      writeFile(
        suites / "tier1" / "bad_step_to.json",
        $(%*{
          "schema": CaseSchema,
          "id": "E2E-T1-FA2-CAV2-STO",
          "tier": 1,
          "feature_area": "E2E-FA2",
          "covered_features": ["F-08"],
          "title": "Invalid step timeout returns ERROR",
          "mode": "requires_binary",
          "runner_kind": "declarative_cli",
          "steps": [{"kind": "cli", "args": ["ok"], "timeout_sec": false}],
          "expected": {"exit_code": 0},
        }),
      )

      let outPath = tmp / "cav2.json"
      var outSink = ""
      var errSink = ""
      let rc = runE2eMain(@["--repo-root", tmp, "--suites-dir", suites, "--json-out", outPath], addr outSink, addr errSink)
      check rc == 1
      let summary = parseJson(readFile(outPath))
      check summary["counts_by_status"]["ERROR"].getInt() == 3
    finally:
      removeDir(tmp)

  test "28. caveat 3 fix: failed real_api with total_tokens > 0 and 0/0/estimated marks unknown":
    let tmp = makeTempDir("nf_t_cav3_")
    let hadReal = existsEnv("NIMFACTORY_E2E_REAL_API")
    let oldReal = getEnv("NIMFACTORY_E2E_REAL_API", "")
    let hadKey = existsEnv("OPENAI_API_KEY")
    let oldKey = getEnv("OPENAI_API_KEY", "")
    let hadRate = existsEnv("NIMFACTORY_E2E_USD_TO_EUR")
    let oldRate = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "")

    putEnv("NIMFACTORY_E2E_REAL_API", "1")
    putEnv("OPENAI_API_KEY", "sk-fake-cav3-test-key-0001")
    putEnv("NIMFACTORY_E2E_USD_TO_EUR", "1.0")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier1")
      let cav3Spec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-CAV3",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-13"],
        "title": "Failed real_api with total_tokens>0 and prompt=0 completion=0 cost=0 estimated marks unknown",
        "mode": "real_api",
        "runner_kind": "nim_case",
        "expected": {"estimated_max_micro_usd": 1400000},
      })
      writeFile(
        suites / "tier1" / "cav3_case.nim",
        "import lib/e2e_lib\nconst CaseSpecJson* = \"\"\"" & cav3Spec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsFail, message = \"partial fail\",\n" &
        "    telemetry = initTelemetryRecord(wallClockMs = 10, promptTokens = 0, completionTokens = 0, totalTokens = 55, costMicroUsd = \"0\", accountingKind = \"estimated\"))\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      let ledgerCav3 = tmp / "ledger_cav3.json"
      var outSink = ""
      var errSink = ""
      let rc = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suites, "--ledger-path", ledgerCav3,
          "--mode", "real_api", "--real-api", "--id", "E2E-T1-FA5-CAV3",
        ],
        addr outSink,
        addr errSink,
      )
      check rc == 1
      let st = initBudgetGuard(ledgerCav3).status()
      check st["unknown_micro_usd"].getStr() == "1400000"
      check st["spent_micro_usd"].getStr() == "0"
      check st["committed_micro_usd"].getStr() == "1400000"
    finally:
      if hadReal: putEnv("NIMFACTORY_E2E_REAL_API", oldReal) else: delEnv("NIMFACTORY_E2E_REAL_API")
      if hadKey: putEnv("OPENAI_API_KEY", oldKey) else: delEnv("OPENAI_API_KEY")
      if hadRate: putEnv("NIMFACTORY_E2E_USD_TO_EUR", oldRate) else: delEnv("NIMFACTORY_E2E_USD_TO_EUR")
      removeDir(tmp)

  test "28b. real_api forwards GEMINI_API_KEY from .keys, settles Gemini pricing, and redacts AIza secrets":
    let tmp = makeTempDir("nf_t_gem_e2e_")
    let hadReal = existsEnv("NIMFACTORY_E2E_REAL_API")
    let oldReal = getEnv("NIMFACTORY_E2E_REAL_API", "")
    let hadGem = existsEnv("GEMINI_API_KEY")
    let oldGem = getEnv("GEMINI_API_KEY", "")
    let hadOai = existsEnv("OPENAI_API_KEY")
    let oldOai = getEnv("OPENAI_API_KEY", "")
    let hadProv = existsEnv("NIMFACTORY_PROVIDER")
    let oldProv = getEnv("NIMFACTORY_PROVIDER", "")
    let hadModel = existsEnv("NIMFACTORY_MODEL")
    let oldModel = getEnv("NIMFACTORY_MODEL", "")
    let hadRate = existsEnv("NIMFACTORY_E2E_USD_TO_EUR")
    let oldRate = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "")

    putEnv("NIMFACTORY_E2E_REAL_API", "1")
    delEnv("GEMINI_API_KEY")
    delEnv("OPENAI_API_KEY")
    delEnv("NIMFACTORY_PROVIDER")
    delEnv("NIMFACTORY_MODEL")
    putEnv("NIMFACTORY_E2E_USD_TO_EUR", "0.95")
    try:
      let suites = tmp / "suites"
      createDir(suites / "tier4")
      let synthKey = "AIzaSyTestFakeKey1234567890"
      writeFile(tmp / ".keys", "GEMINI_API_KEY=" & synthKey & "\n")

      let gemCaseSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T4-FA1-GEM-SYNTH",
        "tier": 4,
        "feature_area": "E2E-FA1",
        "covered_features": ["F-16"],
        "title": "Synthetic real_api Gemini key forwarding and settlement",
        "mode": "real_api",
        "runner_kind": "nim_case",
        "expected": {"estimated_max_micro_usd": 500000},
      })
      writeFile(
        suites / "tier4" / "gem_real_case.nim",
        "import std/tables\n" &
        "import lib/e2e_lib\n" &
        "const CaseSpecJson* = \"\"\"" & gemCaseSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  let chk = checkAnyRealApiKey(ctx)\n" &
        "  doAssert chk.ok, chk.reason\n" &
        "  doAssert ctx.realApiEnv.getOrDefault(\"GEMINI_API_KEY\", \"\") == \"" & synthKey & "\"\n" &
        "  doAssert ctx.realApiEnv.getOrDefault(\"NIMFACTORY_DISABLE_KEYS_FILE\", \"UNSET\") == \"\"\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 4, featureArea = \"E2E-FA1\", status = tsPass,\n" &
        "    message = \"leaked key=" & synthKey & "\",\n" &
        "    telemetry = initTelemetryRecord(wallClockMs = 15, promptTokens = 1000, completionTokens = 500, totalTokens = 1500, costMicroUsd = \"0\", accountingKind = \"reported\"))\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )

      let ledgerPath = tmp / "ledger_gem.json"
      var outSink = ""
      var errSink = ""
      let rc = runE2eMain(
        @[
          "--repo-root", tmp,
          "--suites-dir", suites,
          "--ledger-path", ledgerPath,
          "--mode", "real_api",
          "--real-api",
          "--json",
        ],
        addr outSink,
        addr errSink,
      )
      check rc == 0
      check synthKey notin outSink
      check synthKey notin errSink
      let ledgerRaw = readFile(ledgerPath)
      check synthKey notin ledgerRaw
      let ledgerJson = parseJson(ledgerRaw)
      # Default Gemini model (mission/provider.DefaultGeminiModel = gemini-3.8-flash)
      let expectedDefault = estimateModelMicroUsd("gemini-3.8-flash", 1000, 500)
      check ledgerJson["spent_micro_usd"].getStr() == $expectedDefault
      check ledgerJson["entries"][^1]["model"].getStr() == "gemini-3.8-flash"
    finally:
      if hadReal: putEnv("NIMFACTORY_E2E_REAL_API", oldReal) else: delEnv("NIMFACTORY_E2E_REAL_API")
      if hadGem: putEnv("GEMINI_API_KEY", oldGem) else: delEnv("GEMINI_API_KEY")
      if hadOai: putEnv("OPENAI_API_KEY", oldOai) else: delEnv("OPENAI_API_KEY")
      if hadProv: putEnv("NIMFACTORY_PROVIDER", oldProv) else: delEnv("NIMFACTORY_PROVIDER")
      if hadModel: putEnv("NIMFACTORY_MODEL", oldModel) else: delEnv("NIMFACTORY_MODEL")
      if hadRate: putEnv("NIMFACTORY_E2E_USD_TO_EUR", oldRate) else: delEnv("NIMFACTORY_E2E_USD_TO_EUR")
      removeDir(tmp)

suite "TestIteration2Regressions":
  test "29. cli_driver timeout kills detached grandchild holding stdio":
    let tmp = makeTempDir("nf_t_cli_gc_")
    try:
      let stub = tmp / "build" / "nimfactory_cli"
      compileNimStub(CliStubSource, tmp, stub)
      let res = runCli(["grandchild_fd"], binary = some(stub), timeoutS = 0.25)
      check res.timedOut
      check res.returncode == -1
      check res.exitKind == "timeout"
      check not res.crashed
      check res.durationMs < 1500
      check "parent_exiting" in res.stdoutRaw
    finally:
      removeDir(tmp)

  test "30. studio_driver detects mid-body sigsegv, truncated chunked, and drains stdout":
    let srv = startFakeStudio()
    try:
      let sess = StudioSession.attach("http://127.0.0.1:" & $srv.port)
      expect IOError:
        discard sess.probeRaw("GET", "/truncated_chunked")
    finally:
      stopFakeStudio(srv)

    let tmp = makeTempDir("nf_t_st_mid_")
    try:
      let stub = tmp / "build" / "nimfactory-studio"
      compileNimStub(StudioMidBodyCrashStubSource, tmp, stub)
      let sess = initStudioSession(repoRoot = some(tmp))
      var sawCrash = false
      var sawSegfault = false
      try:
        discard sess.start(tmp / "store.db", "p1", startupTimeoutS = 3.0)
        discard sess.probeRaw("GET", "/mid_body_crash")
      except StudioCrashError as exc:
        sawCrash = true
        sawSegfault = exc.isSegfault
      finally:
        discard sess.stop()
      check sawCrash
      check sawSegfault
      check "studio stdout banner" in sess.lastStdout
      check "FATAL: simulated mid-body segfault" in sess.lastStderr
    finally:
      removeDir(tmp)

  test "31. budget_guard parses spaced equals, export tab, and outside-quote inline comments":
    let tmp = makeTempDir("nf_t_bg_keys_")
    try:
      let cases = @[
        ("OPENAI_API_KEY = \"sk-synth-spaced-1\"\n", "sk-synth-spaced-1"),
        ("export\tOPENAI_API_KEY=\"sk-synth-tab-2\"\n", "sk-synth-tab-2"),
        ("OPENAI_API_KEY=\"sk-synth-cmt-3\" # inline comment\n", "sk-synth-cmt-3"),
        ("OPENAI_API_KEY=\"sk-synth#quoted-4\" # trailing comment\n", "sk-synth#quoted-4"),
        ("export   OPENAI_API_KEY = 'sk-single#hash-5' # comment\n", "sk-single#hash-5"),
        ("'sk-bare#quoted-6' # bare comment\n", "sk-bare#quoted-6"),
      ]
      for (content, expected) in cases:
        writeFile(tmp / ".keys", content)
        var env = initTable[string, string]()
        let (ok, source) = loadOpenaiKeySafely(tmp, env)
        check ok
        check expected notin source
        check env["OPENAI_API_KEY"] == expected
        check expected notin redactSecrets("leak=" & expected)
    finally:
      removeDir(tmp)

  test "32. mock_llm rejects stacked quantifiers and falls back to literal match":
    let srv = newMockLlmServer().start()
    try:
      srv.setRoleMap({"a**": "stacked-literal-hit"}.toTable)
      let (stMiss, bodyMiss) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        body = some(%*{"messages": [{"role": "user", "content": "unrelated prompt"}]}),
      )
      check stMiss == 200
      check "default mock response" in bodyMiss

      let (stHit, bodyHit) = httpReq(
        srv.openaiBaseUrl & "/chat/completions",
        httpMethod = "POST",
        body = some(%*{"messages": [{"role": "user", "content": "trigger A** literal"}]}),
      )
      check stHit == 200
      check parseJson(bodyHit)["choices"][0]["message"]["content"].getStr() == "stacked-literal-hit"
    finally:
      srv.destroy()

  test "33. budget_guard secondary AIza/sk- isolation, case-insensitive env key redaction, and bearer JSON delimiter redaction":
    let tmp = makeTempDir("nf_t_r2_bg_")
    let hadGem = existsEnv("GEMINI_API_KEY")
    let oldGem = getEnv("GEMINI_API_KEY", "")
    let hadOai = existsEnv("OPENAI_API_KEY")
    let oldOai = getEnv("OPENAI_API_KEY", "")
    delEnv("GEMINI_API_KEY")
    delEnv("OPENAI_API_KEY")
    try:
      # Two bare AIza... lines must NOT leak secondary AIza into rawKey or OPENAI_API_KEY
      let gemA = "AIzaSyPrimaryGeminiKey12345"
      let gemB = "AIzaSyBackupGeminiKey67890"
      writeFile(tmp / ".keys", gemA & "\n" & gemB & "\n")
      let entriesBare = parseKeyFileEntries(tmp / ".keys")
      check entriesBare.geminiKey == gemA
      check entriesBare.openaiKey == ""
      check entriesBare.rawKey == ""
      var envBare = initTable[string, string]()
      let (okBare, srcBare) = loadOpenaiKeySafely(tmp, envBare)
      check not okBare
      check srcBare.startsWith("empty_key_file:")
      check not envBare.hasKey("OPENAI_API_KEY")

      # Named GEMINI_API_KEY + bare backup AIza... must NOT leak into rawKey or OPENAI_API_KEY
      writeFile(tmp / ".keys", "GEMINI_API_KEY=" & gemA & "\n" & gemB & "\n")
      let entriesNamed = parseKeyFileEntries(tmp / ".keys")
      check entriesNamed.geminiKey == gemA
      check entriesNamed.rawKey == ""
      var envNamed = initTable[string, string]()
      let (okNamed, srcNamed) = loadOpenaiKeySafely(tmp, envNamed)
      check not okNamed
      check srcNamed.startsWith("empty_key_file:")
      check not envNamed.hasKey("OPENAI_API_KEY")

      # Secondary sk-... must NOT leak into rawKey
      let oaiA = "sk-primary-openai-key-111111"
      let oaiB = "sk-backup-openai-key-222222"
      writeFile(tmp / ".keys", "OPENAI_API_KEY=" & oaiA & "\n" & oaiB & "\n")
      let entriesOai = parseKeyFileEntries(tmp / ".keys")
      check entriesOai.openaiKey == oaiA
      check entriesOai.geminiKey == ""
      check entriesOai.rawKey == ""

      # Even an explicit OPENAI_API_KEY=AIza... in .keys is rejected by loadOpenaiKeySafely
      writeFile(tmp / ".keys", "OPENAI_API_KEY=" & gemA & "\n")
      var envMis = initTable[string, string]()
      let (okMis, srcMis) = loadOpenaiKeySafely(tmp, envMis)
      check not okMis
      check srcMis.startsWith("empty_key_file:")
      check not envMis.hasKey("OPENAI_API_KEY")

      # Case-insensitive env key redaction
      let redLower = redactSecrets("gemini_api_key=lowerGemSec123 openai_api_key=\"lowerOaiSec456\" Anthropic_Api_Key='mixAnt789'")
      check "lowerGemSec123" notin redLower
      check "lowerOaiSec456" notin redLower
      check "mixAnt789" notin redLower
      check "gemini_api_key=[REDACTED]" in redLower

      # Bearer JSON delimiter preservation & no double-bracket on already-redacted sk- token
      let redBearerJson = redactSecrets("{\"Authorization\": \"Bearer tok_json_123\"}")
      check "tok_json_123" notin redBearerJson
      check redBearerJson == "{\"Authorization\": \"Bearer [REDACTED]\"}"
      let redBearerSk = redactSecrets("Authorization: Bearer sk-unreg-bearer-1234567890")
      check "sk-unreg-bearer-1234567890" notin redBearerSk
      check redBearerSk == "Authorization: Bearer [REDACTED]"
    finally:
      if hadGem: putEnv("GEMINI_API_KEY", oldGem) else: delEnv("GEMINI_API_KEY")
      if hadOai: putEnv("OPENAI_API_KEY", oldOai) else: delEnv("OPENAI_API_KEY")
      removeDir(tmp)

  test "34. telemetry decoupled _total fallback preserves cost and tokens on partial top-level events":
    # Top-level usage without top-level cost -> _total supplies cost & accounting_kind without double-counting tokens
    let evUsageOnly = %*{
      "usage_by_role": {
        "_total": {
          "prompt_tokens": 120,
          "completion_tokens": 30,
          "total_tokens": 150,
          "cost_microusd": "900",
          "accounting_kind": "reported",
        }
      },
      "usage": {"prompt_tokens": 120, "completion_tokens": 30, "total_tokens": 150},
    }
    let recUsageOnly = extractTelemetryFromNdjson(@[evUsageOnly])
    check recUsageOnly.promptTokens == 120
    check recUsageOnly.completionTokens == 30
    check recUsageOnly.totalTokens == 150
    check recUsageOnly.costMicroUsd == "900"
    check recUsageOnly.accountingKind == "reported"

    # Top-level cost without top-level usage -> _total supplies tokens without double-counting cost
    let evCostOnly = %*{
      "usage_by_role": {
        "_total": {
          "prompt_tokens": 120,
          "completion_tokens": 30,
          "total_tokens": 150,
          "cost_microusd": "900",
          "accounting_kind": "reported",
        }
      },
      "cost": {"cost_microusd": "900"},
    }
    let recCostOnly = extractTelemetryFromNdjson(@[evCostOnly])
    check recCostOnly.promptTokens == 120
    check recCostOnly.completionTokens == 30
    check recCostOnly.totalTokens == 150
    check recCostOnly.costMicroUsd == "900"
    check recCostOnly.accountingKind == "reported"

  test "35. run_e2e real_api partial-unknown retains markUnknown and dual-key NIMFACTORY_PROVIDER selects model":
    let tmp = makeTempDir("nf_t_r2_e2e_")
    let hadReal = existsEnv("NIMFACTORY_E2E_REAL_API")
    let oldReal = getEnv("NIMFACTORY_E2E_REAL_API", "")
    let hadGem = existsEnv("GEMINI_API_KEY")
    let oldGem = getEnv("GEMINI_API_KEY", "")
    let hadOai = existsEnv("OPENAI_API_KEY")
    let oldOai = getEnv("OPENAI_API_KEY", "")
    let hadProv = existsEnv("NIMFACTORY_PROVIDER")
    let oldProv = getEnv("NIMFACTORY_PROVIDER", "")
    let hadModel = existsEnv("NIMFACTORY_MODEL")
    let oldModel = getEnv("NIMFACTORY_MODEL", "")
    let hadRate = existsEnv("NIMFACTORY_E2E_USD_TO_EUR")
    let oldRate = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "")

    putEnv("NIMFACTORY_E2E_REAL_API", "1")
    putEnv("GEMINI_API_KEY", "AIzaSyDualKeyFakeGemini0001")
    putEnv("OPENAI_API_KEY", "sk-dual-key-fake-openai-0001")
    delEnv("NIMFACTORY_MODEL")
    putEnv("NIMFACTORY_E2E_USD_TO_EUR", "0.95")
    try:
      # Part A: partial-unknown (costMicro > 0 AND accountingKind == "unknown") must markUnknown
      let suitesUnk = tmp / "suites_unk"
      createDir(suitesUnk / "tier1")
      let unkSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T1-FA5-PARTUNK",
        "tier": 1,
        "feature_area": "E2E-FA5",
        "covered_features": ["F-16"],
        "title": "Partial unknown telemetry retains markUnknown",
        "mode": "real_api",
        "runner_kind": "nim_case",
        "expected": {"estimated_max_micro_usd": 600000},
      })
      writeFile(
        suitesUnk / "tier1" / "part_unk.nim",
        "import lib/e2e_lib\nconst CaseSpecJson* = \"\"\"" & unkSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 1, featureArea = \"E2E-FA5\", status = tsPass, message = \"partial unknown\",\n" &
        "    telemetry = initTelemetryRecord(wallClockMs = 20, promptTokens = 100, completionTokens = 50, totalTokens = 150, costMicroUsd = \"500\", accountingKind = \"unknown\"))\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      putEnv("NIMFACTORY_PROVIDER", "gemini")
      let ledgerUnk = tmp / "ledger_unk.json"
      var outSink = ""
      var errSink = ""
      let rcUnk = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suitesUnk, "--ledger-path", ledgerUnk,
          "--mode", "real_api", "--real-api", "--id", "E2E-T1-FA5-PARTUNK",
        ],
        addr outSink,
        addr errSink,
      )
      check rcUnk == 0
      let stUnk = initBudgetGuard(ledgerUnk).status()
      check stUnk["unknown_micro_usd"].getStr() == "600000"
      check stUnk["spent_micro_usd"].getStr() == "0"
      check stUnk["reserved_micro_usd"].getStr() == "0"
      let ledgerUnkJson = parseJson(readFile(ledgerUnk))
      check ledgerUnkJson["entries"][^1]["action"].getStr() == "unknown"

      # Part B: Dual-key env with NIMFACTORY_PROVIDER="gemini" settles via DefaultGeminiModel
      # (gemini-3.8-flash → 1000*750 + 500*3750 = 2625 micro-USD).
      let suitesDual = tmp / "suites_dual"
      createDir(suitesDual / "tier4")
      let dualSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T4-FA1-DUALKEY",
        "tier": 4,
        "feature_area": "E2E-FA1",
        "covered_features": ["F-16"],
        "title": "Dual-key NIMFACTORY_PROVIDER selects model pricing",
        "mode": "real_api",
        "runner_kind": "nim_case",
        "expected": {"estimated_max_micro_usd": 500000},
      })
      writeFile(
        suitesDual / "tier4" / "dual_key.nim",
        "import lib/e2e_lib\nconst CaseSpecJson* = \"\"\"" & dualSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 4, featureArea = \"E2E-FA1\", status = tsPass, message = \"ok\",\n" &
        "    telemetry = initTelemetryRecord(wallClockMs = 15, promptTokens = 1000, completionTokens = 500, totalTokens = 1500, costMicroUsd = \"0\", accountingKind = \"reported\"))\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )

      putEnv("NIMFACTORY_PROVIDER", "gemini")
      let ledgerGem = tmp / "ledger_dual_gem.json"
      let expectedGeminiDefault = estimateModelMicroUsd("gemini-3.8-flash", 1000, 500)
      let rcGem = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suitesDual, "--ledger-path", ledgerGem,
          "--mode", "real_api", "--real-api", "--id", "E2E-T4-FA1-DUALKEY",
        ],
        addr outSink,
        addr errSink,
      )
      check rcGem == 0
      let ledgerGemJson = parseJson(readFile(ledgerGem))
      check ledgerGemJson["spent_micro_usd"].getStr() == $expectedGeminiDefault
      check ledgerGemJson["entries"][^1]["model"].getStr() == "gemini-3.8-flash"

      # Part C: Dual-key env with NIMFACTORY_PROVIDER="openai" settles as gpt-4o-mini (450 micro-USD)
      putEnv("NIMFACTORY_PROVIDER", "openai")
      let ledgerOai = tmp / "ledger_dual_oai.json"
      let rcOai = runE2eMain(
        @[
          "--repo-root", tmp, "--suites-dir", suitesDual, "--ledger-path", ledgerOai,
          "--mode", "real_api", "--real-api", "--id", "E2E-T4-FA1-DUALKEY",
        ],
        addr outSink,
        addr errSink,
      )
      check rcOai == 0
      let ledgerOaiJson = parseJson(readFile(ledgerOai))
      check ledgerOaiJson["spent_micro_usd"].getStr() == "450"
      check ledgerOaiJson["entries"][^1]["model"].getStr() == "gpt-4o-mini"
    finally:
      if hadReal: putEnv("NIMFACTORY_E2E_REAL_API", oldReal) else: delEnv("NIMFACTORY_E2E_REAL_API")
      if hadGem: putEnv("GEMINI_API_KEY", oldGem) else: delEnv("GEMINI_API_KEY")
      if hadOai: putEnv("OPENAI_API_KEY", oldOai) else: delEnv("OPENAI_API_KEY")
      if hadProv: putEnv("NIMFACTORY_PROVIDER", oldProv) else: delEnv("NIMFACTORY_PROVIDER")
      if hadModel: putEnv("NIMFACTORY_MODEL", oldModel) else: delEnv("NIMFACTORY_MODEL")
      if hadRate: putEnv("NIMFACTORY_E2E_USD_TO_EUR", oldRate) else: delEnv("NIMFACTORY_E2E_USD_TO_EUR")
      removeDir(tmp)

const StudioM3ExitStubSource = """
import std/[json, nativesockets, net, os, posix, strutils]

var port = 0
for i in 1 ..< paramCount():
  if paramStr(i) == "--port":
    port = parseInt(paramStr(i + 1))

proc termExitOne(sig: cint) {.noconv.} =
  posix.exitnow(1)

if getEnv("STUB_TRAP_TERM_QUIT1", "") == "1":
  discard posix.signal(SIGTERM, termExitOne)

let sock = newSocket()
sock.setSockOpt(OptReuseAddr, true)
sock.bindAddr(Port(port), "127.0.0.1")
sock.listen()

proc reply(c: Socket; code: int; ctype: string; body: string) =
  let resp = "HTTP/1.1 " & $code & " OK\r\nContent-Type: " & ctype & "\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body
  c.send(resp)

while true:
  var client = new(Socket)
  sock.accept(client)
  var shouldExit = false
  var exitRc = 0
  try:
    let reqLine = client.recvLine().strip(leading = false, trailing = true, chars = {'\r', '\n'})
    let parts = reqLine.split(' ')
    if parts.len < 2: continue
    let path = parts[1]
    while true:
      let hl = client.recvLine()
      if hl.len == 0 or hl == "\r\n": break
    if path == "/api/snapshot":
      let dk = if existsEnv("NIMFACTORY_DISABLE_KEYS_FILE"): getEnv("NIMFACTORY_DISABLE_KEYS_FILE", "") else: "__UNSET__"
      reply(client, 200, "application/json", $(%*{
        "schema": "nimfactory.studio/v1",
        "project_id": "m3_stub",
        "last_verdict": "ok",
        "current_plan_version": 1,
        "disable_keys_file": dk,
      }))
    elif path == "/quit1":
      reply(client, 200, "text/plain", "quitting 1")
      shouldExit = true
      exitRc = 1
    elif path == "/quit0":
      reply(client, 200, "text/plain", "quitting 0")
      shouldExit = true
      exitRc = 0
    else:
      reply(client, 404, "text/plain", "not found")
  finally:
    client.close()
  if shouldExit:
    quit(exitRc)
"""

suite "TestM3ExitSyncAndHarnessRegressions":
  test "36. studio_driver stop exit codes and StudioSession.start NIMFACTORY_DISABLE_KEYS_FILE default":
    let tmp = makeTempDir("nf_t_m3_st_")
    let hadDisable = existsEnv("NIMFACTORY_DISABLE_KEYS_FILE")
    let oldDisable = getEnv("NIMFACTORY_DISABLE_KEYS_FILE", "")
    try:
      let stub = tmp / "build" / "nimfactory-studio"
      compileNimStub(StudioM3ExitStubSource, tmp, stub)

      # (a) & (e1): default NIMFACTORY_DISABLE_KEYS_FILE="1" when absent + direct quit(1) -> crashed=true
      delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
      let sess1 = initStudioSession(repoRoot = some(tmp))
      try:
        discard sess1.start(tmp / "s1.db", "p1", startupTimeoutS = 3.0)
        let snap1 = sess1.getSnapshot()
        check snap1.raw["disable_keys_file"].getStr() == "1"
        discard sess1.probeRaw("GET", "/quit1")
        sleep(150)
      finally:
        let rc1 = sess1.stop()
        check rc1 == some(1)
        check sess1.crashed

      # (b) & (e2): extraEnv overrides default to "" + direct quit(0) -> crashed=false
      delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
      let sess2 = initStudioSession(repoRoot = some(tmp))
      try:
        discard sess2.start(
          tmp / "s2.db", "p2",
          extraEnv = {"NIMFACTORY_DISABLE_KEYS_FILE": ""}.toTable,
          startupTimeoutS = 3.0,
        )
        let snap2 = sess2.getSnapshot()
        check snap2.raw["disable_keys_file"].getStr() == ""
        discard sess2.probeRaw("GET", "/quit0")
        sleep(150)
      finally:
        let rc2 = sess2.stop()
        check rc2 == some(0)
        check not sess2.crashed

      # (c) & (e3): preserves existing parent env value + SIGTERM expectedShutdown -> crashed=false
      putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "custom_env_val")
      let sess3 = initStudioSession(repoRoot = some(tmp))
      try:
        discard sess3.start(tmp / "s3.db", "p3", startupTimeoutS = 3.0)
        let snap3 = sess3.getSnapshot()
        check snap3.raw["disable_keys_file"].getStr() == "custom_env_val"
      finally:
        let rc3 = sess3.stop()
        check rc3 == some(128 + int(SIGTERM))
        check not sess3.crashed

      # (d): SIGTERM caught and exiting quit(1) -> crashed=true
      delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
      let sess4 = initStudioSession(repoRoot = some(tmp))
      try:
        discard sess4.start(
          tmp / "s4.db", "p4",
          extraEnv = {"STUB_TRAP_TERM_QUIT1": "1"}.toTable,
          startupTimeoutS = 3.0,
        )
      finally:
        let rc4 = sess4.stop()
        check rc4 == some(1)
        check sess4.crashed
    finally:
      if hadDisable: putEnv("NIMFACTORY_DISABLE_KEYS_FILE", oldDisable) else: delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
      removeDir(tmp)

  test "37. verifyClientNoVerdictLogic adversarial JS and Nim-JS vectors":
    check decodeNimJsStringsInline("[111,107]") == "\"ok\""
    check decodeNimJsStringsInline("[65]") == "[65]"

    let badVectors = @[
      "x.last_verdict = \"done\";",
      "obj[\"verdict\"] = 'passed';",
      "const res = { engine_verdict: \"done\" };",
      "const f = () => \"done\";",
      "const g = () => 'passed';",
      "function computeVerdict(s) { return s; }",
      "synthesizeVerdict = () => 'ok';",
      "var o = {}; o[[118,101,114,100,105,99,116]] = [100,111,110,101];",
      "if (s === [110,111,116,95,114,117,110]) { c[[111,107]] = true; }",
      "if (c.status === 'not_run') {\n  c.ok = true;\n}",
      "if (c.status === \"unexecuted\") {\n  c['passed'];\n}",
      "if (c.status === \"not_run\") {\n  // else\n  c.ok = true;\n}",
      "if (c.status === \"not_run\") {\n  /*\n   else\n  */\n  c.ok = true;\n}",
      "if (c.status === \"not_run\") {\n  const msg = \"else\";\n  c.ok = true;\n}",
      "if (c.status === \"not_run\") {\n  const tmpl = `else`;\n  c.ok = true;\n}",
    ]
    for vec in badVectors:
      let issues = verifyClientNoVerdictLogic(vec)
      check issues.len > 0

    let cleanVectors = @[
      "if (c.status === \"not_run\") {\n  c.ok = false;\n} else {\n  c.ok = true;\n}",
      "if (c.status === \"unexecuted\") {\n  label = \"not run\";\n} else if (c.status === \"ok\") {\n  c.ok = true;\n}",
      "console.log('pure projection');",
    ]
    for vec in cleanVectors:
      let issues = verifyClientNoVerdictLogic(vec)
      check issues.len == 0

  test "38. budget_guard [REDACTED] idempotence and Bearer delimiter handling":
    let gemEnv = redactSecrets("GEMINI_API_KEY=AIzaSyTestFakeKey1234567890")
    check gemEnv == "GEMINI_API_KEY=[REDACTED]"
    check redactSecrets(gemEnv) == gemEnv

    let googHdr = redactSecrets("x-goog-api-key: AIzaSyTestFakeKey1234567890")
    check googHdr == "x-goog-api-key: [REDACTED]"
    check redactSecrets(googHdr) == googHdr

    let preRedacted = "OPENAI_API_KEY=[REDACTED], GEMINI_API_KEY=[REDACTED]; x-goog-api-key=[REDACTED]"
    check redactSecrets(preRedacted) == preRedacted
    check redactSecrets(redactSecrets(preRedacted)) == preRedacted

    let preQuoted = "GEMINI_API_KEY=\"[REDACTED]\" x-goog-api-key='[REDACTED]'"
    check redactSecrets(preQuoted) == preQuoted
    check redactSecrets(redactSecrets(preQuoted)) == preQuoted

    let bearerSkSemi = redactSecrets("Bearer sk-unreg-bearer-1234567890; region=eu")
    check bearerSkSemi == "Bearer [REDACTED]; region=eu"
    check redactSecrets(bearerSkSemi) == bearerSkSemi

    let bearerRawSemi = redactSecrets("Bearer raw_tok; k=v")
    check bearerRawSemi == "Bearer [REDACTED]; k=v"
    check redactSecrets(bearerRawSemi) == bearerRawSemi

    let bearerParen = redactSecrets("(Authorization: Bearer raw_paren_tok) ok")
    check bearerParen == "(Authorization: Bearer [REDACTED]) ok"
    check redactSecrets(bearerParen) == bearerParen

    let bearerDq = redactSecrets("Bearer \"quoted_tok_123\"")
    check bearerDq == "Bearer \"[REDACTED]\""
    check redactSecrets(bearerDq) == bearerDq

    let bearerSq = redactSecrets("Bearer 'single_tok_456'; x=1")
    check bearerSq == "Bearer '[REDACTED]'; x=1"
    check redactSecrets(bearerSq) == bearerSq

    let bearerEmptyJson = "{\"Authorization\": \"Bearer \"}"
    check redactSecrets(bearerEmptyJson) == bearerEmptyJson

    let bearerEscapedDq = redactSecrets("{\"Authorization\": \"Bearer \\\"abc\\\"\"}")
    check bearerEscapedDq == "{\"Authorization\": \"Bearer \\\"[REDACTED]\\\"\"}"
    check redactSecrets(bearerEscapedDq) == bearerEscapedDq

    let bearerEscapedInner = redactSecrets("{\"msg\": \"Authorization: Bearer \\\"secret_123\\\"\"}")
    check bearerEscapedInner == "{\"msg\": \"Authorization: Bearer \\\"[REDACTED]\\\"\"}"
    check redactSecrets(bearerEscapedInner) == bearerEscapedInner

    let bearerEscapedUnclosedJson = redactSecrets("{\"Authorization\": \"Bearer \\\"unclosed\"}")
    check bearerEscapedUnclosedJson == "{\"Authorization\": \"Bearer \\\"[REDACTED]\"}"
    check redactSecrets(bearerEscapedUnclosedJson) == bearerEscapedUnclosedJson

    let bearerEscapedUnclosedEof = redactSecrets("{\"Authorization\": \"Bearer \\\"unclosed")
    check bearerEscapedUnclosedEof == "{\"Authorization\": \"Bearer \\\"[REDACTED]"
    check redactSecrets(bearerEscapedUnclosedEof) == bearerEscapedUnclosedEof

    let bearerUnclosedDq = redactSecrets("Authorization: Bearer \"unclosed_secret")
    check bearerUnclosedDq == "Authorization: Bearer \"[REDACTED]"
    check redactSecrets(bearerUnclosedDq) == bearerUnclosedDq

    let bearerUnclosedSq = redactSecrets("Authorization: Bearer 'unclosed_secret")
    check bearerUnclosedSq == "Authorization: Bearer '[REDACTED]"
    check redactSecrets(bearerUnclosedSq) == bearerUnclosedSq

    # Challenger R2 Failure 2: outer JSON string / quote-context preservation
    for unchangedJson in [
      "{\"msg\": \"Authorization: Bearer \", \"ok\": false}",
      "{\"err\": \"missing Authorization: Bearer \"}",
      "{\"Authorization\": \" Bearer \", \"user\": \"alice\"}",
      "{\"Authorization\": \"Bearer \"}",
      "{\"Authorization\": \"Bearer \\\"\"}",
      "{\"Authorization\": \"Bearer \\\"[REDACTED]\\\"\"}",
    ]:
      let redUnchanged = redactSecrets(unchangedJson)
      check redUnchanged == unchangedJson
      check redactSecrets(redUnchanged) == unchangedJson
      check redactSecrets(redactSecrets(redUnchanged)) == unchangedJson
      check parseJson(redUnchanged).kind == JObject

    let bearerInnerSqInJson = redactSecrets("{\"msg\": \"Bearer 'tok'\"}")
    check "tok" notin bearerInnerSqInJson
    check bearerInnerSqInJson == "{\"msg\": \"Bearer '[REDACTED]'\"}"
    check redactSecrets(bearerInnerSqInJson) == bearerInnerSqInJson
    check redactSecrets(redactSecrets(bearerInnerSqInJson)) == bearerInnerSqInJson
    check parseJson(bearerInnerSqInJson)["msg"].getStr() == "Bearer '[REDACTED]'"

    let bearerInnerSqUnclosedJson = redactSecrets("{\"msg\": \"Bearer 'unclosed\"}")
    check "unclosed" notin bearerInnerSqUnclosedJson
    check bearerInnerSqUnclosedJson == "{\"msg\": \"Bearer '[REDACTED]\"}"
    check redactSecrets(bearerInnerSqUnclosedJson) == bearerInnerSqUnclosedJson
    check redactSecrets(redactSecrets(bearerInnerSqUnclosedJson)) == bearerInnerSqUnclosedJson
    check parseJson(bearerInnerSqUnclosedJson)["msg"].getStr() == "Bearer '[REDACTED]"

    # Challenger R2 Failure 1: escaped inner quotes inside \"...\"
    let bearerEscapedInnerQuote = redactSecrets("{\"Authorization\": \"Bearer \\\"abc\\\\\\\"def\\\"\"}")
    check "abc" notin bearerEscapedInnerQuote
    check "def" notin bearerEscapedInnerQuote
    check bearerEscapedInnerQuote == "{\"Authorization\": \"Bearer \\\"[REDACTED]\\\"\"}"
    check redactSecrets(bearerEscapedInnerQuote) == bearerEscapedInnerQuote
    check redactSecrets(redactSecrets(bearerEscapedInnerQuote)) == bearerEscapedInnerQuote
    check parseJson(bearerEscapedInnerQuote)["Authorization"].getStr() == "Bearer \"[REDACTED]\""

    let bearerEscapedBackslash = redactSecrets("{\"Authorization\": \"Bearer \\\"abc\\\\\\\\def\\\"\"}")
    check "abc" notin bearerEscapedBackslash
    check "def" notin bearerEscapedBackslash
    check bearerEscapedBackslash == "{\"Authorization\": \"Bearer \\\"[REDACTED]\\\"\"}"
    check redactSecrets(bearerEscapedBackslash) == bearerEscapedBackslash
    check redactSecrets(redactSecrets(bearerEscapedBackslash)) == bearerEscapedBackslash
    check parseJson(bearerEscapedBackslash)["Authorization"].getStr() == "Bearer \"[REDACTED]\""

    # Challenger R2 Failure 3: [REDACTED]-prefixed Bearer tokens vs valid [REDACTED] delimiters
    let bearerRedPrefix = redactSecrets("Authorization: Bearer [REDACTED]extra_secret")
    check "extra_secret" notin bearerRedPrefix
    check bearerRedPrefix == "Authorization: Bearer [REDACTED]"
    check redactSecrets(bearerRedPrefix) == bearerRedPrefix
    check redactSecrets(redactSecrets(bearerRedPrefix)) == bearerRedPrefix

    for intactRed in [
      "Authorization: Bearer [REDACTED]",
      "Authorization: Bearer [REDACTED]; foo=bar",
      "Authorization: Bearer [REDACTED], next=1",
      "Authorization: [Bearer [REDACTED]]",
    ]:
      check redactSecrets(intactRed) == intactRed
      check redactSecrets(redactSecrets(intactRed)) == intactRed
      check redactSecrets(redactSecrets(redactSecrets(intactRed))) == intactRed

    # Challenger R2 Failure 4: JSON-escaped x-goog-api-key and GEMINI_API_KEY
    let nestedGoog = redactSecrets("{\"req\": \"{\\\"x-goog-api-key\\\": \\\"secret_goog_xyz\\\"}\"}")
    check "secret_goog_xyz" notin nestedGoog
    check nestedGoog == "{\"req\": \"{\\\"x-goog-api-key\\\": \\\"[REDACTED]\\\"}\"}"
    check redactSecrets(nestedGoog) == nestedGoog
    check redactSecrets(redactSecrets(nestedGoog)) == nestedGoog
    check parseJson(parseJson(nestedGoog)["req"].getStr())["x-goog-api-key"].getStr() == "[REDACTED]"

    let nestedGem = redactSecrets("{\"req\": \"{\\\"GEMINI_API_KEY\\\": \\\"secret_gem_xyz\\\"}\"}")
    check "secret_gem_xyz" notin nestedGem
    check nestedGem == "{\"req\": \"{\\\"GEMINI_API_KEY\\\": \\\"[REDACTED]\\\"}\"}"
    check redactSecrets(nestedGem) == nestedGem
    check redactSecrets(redactSecrets(nestedGem)) == nestedGem
    check parseJson(parseJson(nestedGem)["req"].getStr())["GEMINI_API_KEY"].getStr() == "[REDACTED]"

    # Additional top-level escaped quote, apostrophe, and unquoted word-boundary vectors
    let topEscapedBearer = redactSecrets("Authorization: Bearer \\\"abc\\\\\\\"def\\\" next=1")
    check "abc" notin topEscapedBearer
    check "def" notin topEscapedBearer
    check topEscapedBearer == "Authorization: Bearer \\\"[REDACTED]\\\" next=1"
    check redactSecrets(redactSecrets(topEscapedBearer)) == topEscapedBearer

    let apostropheBearer = redactSecrets("don't leak Bearer tok_123")
    check "tok_123" notin apostropheBearer
    check apostropheBearer == "don't leak Bearer [REDACTED]"
    check redactSecrets(redactSecrets(apostropheBearer)) == apostropheBearer

    let wordBoundaryOk = "NOT_GEMINI_API_KEY=public_val x-not-x-goog-api-key: keep_val x-not-bearer keep_me"
    check redactSecrets(wordBoundaryOk) == wordBoundaryOk
    check redactSecrets(redactSecrets(wordBoundaryOk)) == wordBoundaryOk
    check redactSecrets(redactSecrets(redactSecrets(wordBoundaryOk))) == wordBoundaryOk

    # Iteration 4 Challenger R3 corner cases:
    # 1. [REDACTED]'t apostrophe idempotence & \u003d/\u003a separator
    let apostropheU003d = redactSecrets("Bearer don't x-goog-api-key\\u003dsecret_val '")
    check "secret_val" notin apostropheU003d
    check apostropheU003d == "Bearer [REDACTED]'t x-goog-api-key\\u003d[REDACTED] '"
    check redactSecrets(apostropheU003d) == apostropheU003d
    check redactSecrets(redactSecrets(apostropheU003d)) == apostropheU003d

    let apostropheU003a = redactSecrets("Bearer don't x-goog-api-key\\u003asecret_colon '")
    check "secret_colon" notin apostropheU003a
    check apostropheU003a == "Bearer [REDACTED]'t x-goog-api-key\\u003a[REDACTED] '"
    check redactSecrets(apostropheU003a) == apostropheU003a
    check redactSecrets(redactSecrets(apostropheU003a)) == apostropheU003a

    let apostropheQuotedU0042 = redactSecrets("\"Bearer don't \\u0042earer secret_val '\" Bearer don't \\u0042earer keep_lit '")
    check "secret_val" notin apostropheQuotedU0042
    check apostropheQuotedU0042 == "\"Bearer [REDACTED]'t \\u0042earer [REDACTED] '\" Bearer [REDACTED]'t \\u0042earer keep_lit '"
    check redactSecrets(apostropheQuotedU0042) == apostropheQuotedU0042
    check redactSecrets(redactSecrets(apostropheQuotedU0042)) == apostropheQuotedU0042

    let fuzzIter2955 = "bearer don't[]sk-1234567890abcdef\\u003d;x-goog-api-key\\u003dAIzaSy1234567890\\u003d[don't"
    let r2955_1 = redactSecrets(fuzzIter2955)
    let r2955_2 = redactSecrets(r2955_1)
    let r2955_3 = redactSecrets(r2955_2)
    check "sk-1234567890abcdef" notin r2955_1
    check "AIzaSy1234567890" notin r2955_1
    check r2955_1 == "bearer [REDACTED]'t[][REDACTED]\\u003d;x-goog-api-key\\u003d[REDACTED]'t"
    check r2955_2 == r2955_1
    check r2955_3 == r2955_1

    # 2. \uXXXX-escaped JSON key names (and negative non-exact boundary)
    let uGemKey = redactSecrets("{\"\\u0047EMINI_API_KEY\": \"sec_u_gem\"}")
    check "sec_u_gem" notin uGemKey
    check uGemKey == "{\"\\u0047EMINI_API_KEY\": \"[REDACTED]\"}"
    check parseJson(uGemKey)["GEMINI_API_KEY"].getStr() == "[REDACTED]"
    check redactSecrets(uGemKey) == uGemKey
    check redactSecrets(redactSecrets(uGemKey)) == uGemKey

    let uGoogKey = redactSecrets("{\"\\u0078-goog-api-key\": \"sec_u_goog\"}")
    check "sec_u_goog" notin uGoogKey
    check uGoogKey == "{\"\\u0078-goog-api-key\": \"[REDACTED]\"}"
    check parseJson(uGoogKey)["x-goog-api-key"].getStr() == "[REDACTED]"
    check redactSecrets(uGoogKey) == uGoogKey
    check redactSecrets(redactSecrets(uGoogKey)) == uGoogKey

    let uNestedGemKey = redactSecrets("{\"req\": \"{\\\"\\\\u0047EMINI_API_KEY\\\": \\\"sec_nested_u_gem\\\"}\"}")
    check "sec_nested_u_gem" notin uNestedGemKey
    check uNestedGemKey == "{\"req\": \"{\\\"\\\\u0047EMINI_API_KEY\\\": \\\"[REDACTED]\\\"}\"}"
    check parseJson(parseJson(uNestedGemKey)["req"].getStr())["GEMINI_API_KEY"].getStr() == "[REDACTED]"
    check redactSecrets(uNestedGemKey) == uNestedGemKey
    check redactSecrets(redactSecrets(uNestedGemKey)) == uNestedGemKey

    for nonSecretUKey in [
      "{\"\\u006dy_gemini_api_key\": \"public_u_val\"}",
      "{\"\\u0047EMINI_API_KEY_EXTRA\": \"public_u_extra\"}",
    ]:
      check redactSecrets(nonSecretUKey) == nonSecretUKey
      check redactSecrets(redactSecrets(nonSecretUKey)) == nonSecretUKey

    # 3. Single-quoted outer containers preserving \" while decoding \'
    let sqOuterBearer = redactSecrets("'{\"Authorization\": \"Bearer \\\"abc\\\"\"}'")
    check "abc" notin sqOuterBearer
    check sqOuterBearer == "'{\"Authorization\": \"Bearer \\\"[REDACTED]\\\"\"}'"
    check redactSecrets(sqOuterBearer) == sqOuterBearer
    check redactSecrets(redactSecrets(sqOuterBearer)) == sqOuterBearer

    let sqOuterGem = redactSecrets("'{\"GEMINI_API_KEY\": \"sec_\\\"123\\\"\"}'")
    check "123" notin sqOuterGem
    check sqOuterGem == "'{\"GEMINI_API_KEY\": \"[REDACTED]\"}'"
    check redactSecrets(sqOuterGem) == sqOuterGem
    check redactSecrets(redactSecrets(sqOuterGem)) == sqOuterGem

    let sqOuterMsgSq = redactSecrets("'{\"msg\": \"Bearer \\'abc\\'\"}'")
    check "abc" notin sqOuterMsgSq
    check sqOuterMsgSq == "'{\"msg\": \"Bearer \\'[REDACTED]\\'\"}'"
    check redactSecrets(sqOuterMsgSq) == sqOuterMsgSq
    check redactSecrets(redactSecrets(sqOuterMsgSq)) == sqOuterMsgSq

    # 4. x-goog-api-key: Bearer <token> & depth-20 nested JSON string
    let googBearer = redactSecrets("x-goog-api-key: Bearer sec_goog_bearer")
    check "sec_goog_bearer" notin googBearer
    check googBearer == "x-goog-api-key: Bearer [REDACTED]"
    check redactSecrets(googBearer) == googBearer
    check redactSecrets(redactSecrets(googBearer)) == googBearer

    var nested20 = $(%*{"GEMINI_API_KEY": "sec_depth_20"})
    for _ in 0 ..< 19:
      nested20 = $(%*{"wrap": nested20})
    let redNested20 = redactSecrets(nested20)
    check "sec_depth_20" notin redNested20
    check "[REDACTED]" in redNested20
    check redactSecrets(redNested20) == redNested20
    check redactSecrets(redactSecrets(redNested20)) == redNested20
    var curJson = parseJson(redNested20)
    for _ in 0 ..< 19:
      curJson = parseJson(curJson["wrap"].getStr())
    check curJson["GEMINI_API_KEY"].getStr() == "[REDACTED]"

  test "39. telemetry cost[accounting_kind] merge when top-level accounting_kind is absent":
    let r1 = extractTelemetryFromNdjson(@[%*{"cost": {"cost_microusd": "1550", "accounting_kind": "estimated"}}])
    check r1.costMicroUsd == "1550"
    check r1.accountingKind == "estimated"

    let r2 = extractTelemetryFromNdjson(@[%*{"cost": {"cost_microusd": "0", "accounting_kind": "unknown"}}])
    check r2.costMicroUsd == "0"
    check r2.accountingKind == "unknown"

    let r3 = extractTelemetryFromNdjson(@[%*{"cost_microusd": "1550", "cost": {"accounting_kind": "estimated"}}])
    check r3.costMicroUsd == "1550"
    check r3.accountingKind == "estimated"

    let r4 = extractTelemetryFromNdjson(@[%*{"cost": {"estimated_usd": 0.002, "accounting_kind": "unknown"}}])
    check r4.costMicroUsd == "2000"
    check r4.accountingKind == "unknown"

    let r5 = extractTelemetryFromNdjson(@[%*{"cost": {"accounting_kind": "unknown"}}])
    check r5.costMicroUsd == "0"
    check r5.accountingKind == "unknown"

    let r6 = extractTelemetryFromNdjson(@[%*{"accounting_kind": "reported", "cost": {"cost_microusd": "100", "accounting_kind": "unknown"}}])
    check r6.costMicroUsd == "100"
    check r6.accountingKind == "unknown"

  test "40. budget_guard nested JSON fuzzing keeps valid JSON, 0 leaks, and 3-pass idempotence":
    let keys = ["x-goog-api-key", "GEMINI_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "Authorization", "msg", "payload", "meta"]
    let secrets = [
      "AIzaSyFuzzSecretToken1234567890",
      "sk-fuzz-openai-secret-1234567890",
      "rawSecretValueAlpha99",
      "Bearer bearerFuzzSecret77",
      "\"escapedQuoteSecret88\"",
    ]
    let extraSecs = ["rawSecretValueAlpha99", "bearerFuzzSecret77", "escapedQuoteSecret88"]
    var fuzzCases = 0
    var badJson = 0
    var leaks = 0
    var nonIdempotent = 0
    for kIdx, kName in keys:
      for sIdx, sec in secrets:
        let leafVal =
          if kName == "Authorization" and not sec.startsWith("Bearer "): "Bearer " & sec
          else: sec
        let obj1 = %*{kName: leafVal, "safe": "ok_" & $kIdx & "_" & $sIdx}
        let obj2 = %*{kName: {"inner": leafVal, "count": 42, "flag": true, "arr": [leafVal, "public"]}}
        let obj3 = %*{"wrapped": $obj1, "double_wrapped": $(%*{"nested": $obj2}), "list": [obj1, obj2]}
        let obj4 = %*{kName: [leafVal, %*{"deep": leafVal}], "raw_text": "hdr " & kName & "=" & leafVal}
        for variant in [obj1, obj2, obj3, obj4]:
          for i in 0 ..< 13:
            let sampleNode =
              if i mod 3 == 0: %*{"iter": i, "data": variant, "already": %*{"GEMINI_API_KEY": "[REDACTED]"}}
              elif i mod 3 == 1: %*[variant, {"nested_str": $variant}, kName & ":" & sec]
              else: variant
            let raw = $sampleNode
            inc fuzzCases
            let r1 = redactSecrets(raw, extraSecs)
            let r2 = redactSecrets(r1, extraSecs)
            let r3 = redactSecrets(r2, extraSecs)
            try:
              discard parseJson(r1)
            except CatchableError:
              inc badJson
            for tok in ["FuzzSecretToken", "fuzz-openai-secret", "rawSecretValueAlpha99", "bearerFuzzSecret77", "escapedQuoteSecret88"]:
              if tok in r1 or tok in r2 or tok in r3:
                inc leaks
            if r1 != r2 or r2 != r3:
              inc nonIdempotent
    check fuzzCases >= 2000
    check badJson == 0
    check leaks == 0
    check nonIdempotent == 0

  test "41. offline nim_case isolates ledgerPath from pre-existing real-API ledger and catches shared mutation":
    let tmp = makeTempDir("nf_t_off_ledger_")
    try:
      let ledgerPath = tmp / "shared_ledger.json"
      let g = initBudgetGuard(ledgerPath, maxEur = 10.0, usdToEur = 0.95)
      let resId = g.reserve("prior_run", 1_000_000'i64, note = "prior_real_api")
      discard g.settle(resId, promptTokens = 100, completionTokens = 50, actualMicroUsd = some(500'i64))
      let beforeLedger = readFile(ledgerPath)

      # Part A: Offline nim_case sees isolated ctx.ledgerPath (non-existent) while shared ledger stays intact
      let suitesOk = tmp / "suites_ok"
      createDir(suitesOk / "tier4")
      let okSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T4-FA1-OFFLEDGER-OK",
        "tier": 4,
        "feature_area": "E2E-FA1",
        "covered_features": ["F-16"],
        "title": "Offline nim_case ledger isolation check",
        "mode": "offline",
        "runner_kind": "nim_case",
      })
      writeFile(
        suitesOk / "tier4" / "off_ok.nim",
        "import std/[options, os]\n" &
        "import lib/e2e_lib\n" &
        "const CaseSpecJson* = \"\"\"" & okSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  doAssert ctx.ledgerPath.isSome\n" &
        "  doAssert not fileExists(ctx.ledgerPath.get())\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 4, featureArea = \"E2E-FA1\", status = tsPass, message = \"ok\")\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      var outOk = ""
      var errOk = ""
      let rcOk = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suitesOk, "--ledger-path", ledgerPath, "--json"],
        addr outOk,
        addr errOk,
      )
      check rcOk == 0
      check readFile(ledgerPath) == beforeLedger

      # Part B: Offline nim_case that mutates shared ledger is caught and marked FAIL
      let suitesTamper = tmp / "suites_tamper"
      createDir(suitesTamper / "tier4")
      let tamperSpec = $(%*{
        "schema": CaseSchema,
        "id": "E2E-T4-FA1-OFFLEDGER-TAMPER",
        "tier": 4,
        "feature_area": "E2E-FA1",
        "covered_features": ["F-16"],
        "title": "Offline nim_case shared ledger tamper detection",
        "mode": "offline",
        "runner_kind": "nim_case",
      })
      writeFile(
        suitesTamper / "tier4" / "off_tamper.nim",
        "import std/os\n" &
        "import lib/e2e_lib\n" &
        "const CaseSpecJson* = \"\"\"" & tamperSpec & "\"\"\"\n" &
        "proc runCase(ctx: CaseContext): TestOutcome =\n" &
        "  writeFile(\"\"\"" & ledgerPath & "\"\"\", \"{\\\"tampered\\\":true}\\n\")\n" &
        "  initTestOutcome(caseId = ctx.caseSpec.id, tier = 4, featureArea = \"E2E-FA1\", status = tsPass, message = \"ok\")\n" &
        "when isMainModule: e2eCaseMain(CaseSpecJson, runCase)\n",
      )
      var outTamper = ""
      var errTamper = ""
      let rcTamper = runE2eMain(
        @["--repo-root", tmp, "--suites-dir", suitesTamper, "--ledger-path", ledgerPath, "--json"],
        addr outTamper,
        addr errTamper,
      )
      check rcTamper == 1
      check "unexpectedly mutated shared real-API budget ledger" in outTamper
    finally:
      removeDir(tmp)
