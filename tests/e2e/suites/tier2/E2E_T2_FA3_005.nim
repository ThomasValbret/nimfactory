import std/[options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA3-005",
  "tier": 2,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Studio rejects invalid CLI options (rc=1) and StudioSession detects mid-request SIGSEGV cleanly",
  "mode": "requires_studio",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

const StubStudioSource = """
import std/[net, os, posix, strutils]

var portNum = 0
for idx in 1 ..< paramCount():
  if paramStr(idx) == "--port":
    portNum = parseInt(paramStr(idx + 1))

let srv = newSocket()
srv.setSockOpt(OptReuseAddr, true)
srv.bindAddr(Port(portNum), "127.0.0.1")
srv.listen()

while true:
  var client: Socket
  srv.accept(client)
  try:
    let reqLine = client.recvLine()
    var contentLen = 0
    while true:
      let hdr = client.recvLine()
      if hdr.len == 0 or hdr == "\r\n" or hdr == "\n":
        break
      let lower = hdr.toLowerAscii()
      if lower.startsWith("content-length:"):
        contentLen = parseInt(hdr.split(':', 1)[1].strip())
    if contentLen > 0:
      discard client.recv(contentLen)
    if reqLine.startsWith("GET /api/snapshot"):
      let body = "{\"schema\":\"nimfactory.studio/v1\",\"project_id\":\"stub\",\"last_verdict\":\"\",\"current_plan_version\":0,\"steps\":[],\"events\":[]}"
      client.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)
    elif reqLine.startsWith("POST /api/command"):
      stderr.writeLine("simulated mid-request segfault")
      flushFile(stderr)
      discard posix.raise(SIGSEGV)
    else:
      client.send("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
  finally:
    client.close()
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let badPort = runCli(
    ["--port", "99999", "--store", ctx.workdir / "s.db", "--project-id", "p"],
    cwd = some(ctx.workdir),
    binary = studioOpt,
  )
  t.check(badPort.returncode == 1 and not badPort.crashed, "invalid --port expected rc=1 no crash, got rc=" & $badPort.returncode)

  let badTrees = runCli(
    ["--trees", ctx.workdir / "nonexistent_dir", "--store", ctx.workdir / "s.db", "--project-id", "p"],
    cwd = some(ctx.workdir),
    binary = studioOpt,
  )
  t.check(badTrees.returncode == 1 and not badTrees.crashed, "invalid --trees expected rc=1 no crash, got rc=" & $badTrees.returncode)

  # Compile ephemeral pure-Nim stub nimfactory-studio that SIGSEGVs mid-request
  let stubSrc = ctx.workdir / "stub_studio.nim"
  let stubBin = ctx.workdir / "stub_studio"
  let stubNc = ctx.workdir / "nc_stub_studio"
  writeFile(stubSrc, StubStudioSource)
  let nimExe = findExe("nim")
  let compRes = runCli(
    ["c", "--hints:off", "--warnings:off", "--nimcache:" & stubNc, "-o:" & stubBin, stubSrc],
    cwd = some(ctx.workdir),
    binary = some(nimExe),
  )
  t.check(compRes.returncode == 0, "failed compiling stub_studio: " & compRes.stderrRaw)
  if compRes.returncode == 0:
    let sess = initStudioSession(binary = some(stubBin), repoRoot = some(ctx.repoRoot))
    try:
      discard sess.start(store = ctx.workdir / "stub.db", projectId = "stub", startupTimeoutS = 10.0)
      var sawSegfault = false
      try:
        discard sess.postCommand("run", "crash-1")
      except StudioCrashError as exc:
        sawSegfault = exc.isSegfault
        t.check("simulated mid-request segfault" in sess.lastStderr or "simulated mid-request segfault" in exc.stderr, "lastStderr missing expected crash message: " & sess.lastStderr)
      t.check(sawSegfault, "StudioCrashError.isSegfault was not true")
    except CatchableError as exc:
      t.check(false, "unexpected error in stub Studio test: " & exc.msg)
    finally:
      discard sess.stop()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
