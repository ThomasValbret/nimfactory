import std/[net, os, sets, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA3-006",
  "tier": 2,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Static shell.html SPA DOM ID audit and StudioSession rejection of invalid snapshot schema",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

type
  SrvArg = object
    listenSock: Socket

proc serveOnceThread(arg: SrvArg) {.thread.} =
  var client: Socket
  arg.listenSock.accept(client)
  try:
    while true:
      let line = client.recvLine()
      if line.len == 0 or line == "\r\n" or line == "\n":
        break
    let body = "{\"schema\":\"wrong.schema/v0\",\"project_id\":\"x\"}"
    client.send("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " & $body.len & "\r\nConnection: close\r\n\r\n" & body)
  finally:
    client.close()
    arg.listenSock.close()

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let shellPath = ctx.repoRoot / "src" / "nimfactory" / "studio" / "shell.html"
  t.check(fileExists(shellPath), "shell.html missing")
  if fileExists(shellPath):
    let html = readFile(shellPath)
    let ids = extractHtmlIds(html)
    for eid in ExpectedSpaIds:
      t.check(eid in ids, "shell.html missing SPA id: " & eid)
    t.check("/studio.css" in html, "shell.html missing /studio.css")
    t.check("/studio.js" in html, "shell.html missing /studio.js")

  let sock = newSocket()
  sock.setSockOpt(OptReuseAddr, true)
  sock.bindAddr(Port(0), "127.0.0.1")
  let (_, port) = sock.getLocalAddr()
  sock.listen()

  var thr: Thread[SrvArg]
  createThread(thr, serveOnceThread, SrvArg(listenSock: sock))
  let sess = StudioSession.attach("http://127.0.0.1:" & $int(port))
  var rejected = false
  try:
    discard sess.getSnapshot()
  except ValueError:
    rejected = true
  joinThread(thr)
  t.check(rejected, "StudioSession.getSnapshot did not reject invalid schema")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
