## Studio projection: pending_human_gates + approve_step via POST /api/command.

import std/[os, osproc, json, strutils, strtabs, httpclient, tempfiles, net]
import nimfactory/contracts/ports
import ../helpers/mock_openai_server

let root = currentSourcePath().parentDir.parentDir.parentDir
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc ensureStudioBinary(): string =
  result = root / "build" / "nimfactory-studio"
  let stale =
    not fileExists(result) or
    fileNewer(root / "src/nimfactory_studio.nim", result) or
    fileNewer(root / "src/nimfactory/studio/client.nim", result) or
    fileNewer(root / "src/nimfactory/application/project_command.nim", result) or
    fileNewer(root / "src/nimfactory/project/pipeline.nim", result)
  if stale:
    let (outp, ec) = execCmdEx("nim e " & quoteShell(root / "scripts/build_studio.nims"),
      workingDir = root)
    doAssert ec == 0, "failed to build nimfactory-studio: " & outp

proc allocateFreePort(): int =
  let sock = newSocket()
  defer: sock.close()
  sock.bindAddr(Port(0), "127.0.0.1")
  let (_, p) = sock.getLocalAddr()
  int(p)

proc httpReq(client: HttpClient; url: string; meth: HttpMethod;
             body = ""): tuple[code: int; body: string] =
  if meth == HttpPost:
    client.headers = newHttpHeaders({"Content-Type": "application/json"})
  else:
    client.headers = newHttpHeaders()
  let resp = client.request(url, httpMethod = meth, body = body)
  (int(resp.code), resp.body)

proc main() =
  let tmp = createTempDir("nf-studio-hg-", "")
  defer:
    try: removeDir(tmp)
    except CatchableError: discard
  let cwd = tmp / "demo"
  copyDir(fix, cwd)
  let storePath = tmp / "studio.sqlite"
  let artDir = tmp / "art"
  createDir(artDir)
  let pid = "studio_hg"

  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json")
  ])
  defer: srv.stop()

  withMockOpenAiEnv(srv):
    let bin = ensureStudioBinary()
    let port = allocateFreePort()
    var envMap = newStringTable(modeCaseSensitive)
    for k, v in envPairs():
      envMap[k] = v
    for (k, v) in srv.envOverrides():
      envMap[k] = v
    envMap["NIMFACTORY_STUDIO_BIND"] = "127.0.0.1"
    envMap["NIMFACTORY_STUDIO_ALLOW_HOSTS"] = "127.0.0.1,localhost"

    let procHandle = startProcess(bin, args = @[
      "--store", storePath,
      "--project-id", pid,
      "--port", $port,
      "--cwd", cwd,
      "--route", "api",
      "--artifact-dir", artDir,
      "--objective", "Export tasks to CSV."
    ], env = envMap, options = {poUsePath, poDaemon, poStdErrToStdOut})
    defer:
      try: terminate(procHandle)
      except CatchableError: discard
      discard waitForExit(procHandle, 3_000)

    var ready = false
    for i in 0 .. 50:
      sleep(100)
      try:
        let c = newHttpClient(timeout = 500)
        defer: c.close()
        discard c.getContent("http://127.0.0.1:" & $port & "/api/projects")
        ready = true
        break
      except CatchableError:
        discard
    doAssert ready, "studio did not become ready"

    let client = newHttpClient(timeout = 30_000)
    defer: client.close()
    let base = "http://127.0.0.1:" & $port

    let (askCode, askBody) = httpReq(client, base & "/api/command", HttpPost, $(%*{
      "schema": CommandEnvelopeSchema,
      "command_id": "st-ask",
      "kind": "ask_plan",
      "project_id": pid,
      "payload": {"objective": "Export tasks to CSV.", "cwd": cwd}
    }))
    doAssert askCode == 200, askBody

    let (revCode, revBody) = httpReq(client, base & "/api/command", HttpPost, $(%*{
      "schema": CommandEnvelopeSchema,
      "command_id": "st-rev",
      "kind": "revise_plan",
      "project_id": pid,
      "expected_plan_version": 1,
      "payload": {"refinement": "CSV sur stdout."}
    }))
    doAssert revCode == 200, revBody

    let (pauseCode, pauseBody) = httpReq(client, base & "/api/command", HttpPost, $(%*{
      "schema": CommandEnvelopeSchema,
      "command_id": "st-pause",
      "kind": "pause",
      "project_id": pid,
      "expected_plan_version": 2,
      "payload": {}
    }))
    doAssert pauseCode == 200, pauseBody

    let (snapCode, snapBody) = httpReq(client, base & "/api/snapshot?project_id=" & pid, HttpGet)
    doAssert snapCode == 200, snapBody
    let snap = parseJson(snapBody)
    doAssert snap{"pending_human_gates"}.len >= 1, $snap{"pending_human_gates"}
    let stepId = snap{"pending_human_gates"}[0]{"step_id"}.getStr
    doAssert stepId.len > 0
    var cmds: seq[string] = @[]
    for c in snap{"capabilities","commands"}.getElems: cmds.add(c.getStr)
    doAssert "approve_step" in cmds, $cmds
    doAssert "reject_step" in cmds, $cmds

    let (apprCode, apprBody) = httpReq(client, base & "/api/command", HttpPost, $(%*{
      "schema": CommandEnvelopeSchema,
      "command_id": "st-appr",
      "kind": "approve_step",
      "project_id": pid,
      "expected_plan_version": 2,
      "payload": {"step_id": stepId, "reason": "Studio approve"}
    }))
    doAssert apprCode == 200, apprBody
    let appr = parseJson(apprBody)
    doAssert appr{"ok"}.getBool and appr{"verdict"}.getStr == "step_approved", apprBody

    let (snap2Code, snap2Body) = httpReq(client, base & "/api/snapshot?project_id=" & pid, HttpGet)
    doAssert snap2Code == 200
    let snap2 = parseJson(snap2Body)
    doAssert snap2{"pending_human_gates"}.len == 0
    doAssert snap2{"human_gates"}.len >= 1
    var sawAppr = false
    for ev in snap2{"events"}.getElems:
      if ev{"kind"}.getStr == "human.step_approved":
        sawAppr = true
        break
    doAssert sawAppr, $snap2{"events"}

  echo "test_human_gate studio: ok"

main()
