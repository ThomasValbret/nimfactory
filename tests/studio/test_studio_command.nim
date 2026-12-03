## Pure-Nim Studio & multi-threaded compose.executeCommand tests:
## 1. Multi-threaded compose.executeCommand stress with artifactDir set (0 SIGSEGVs)
## 2. Live loopback HTTP nimfactory-studio (/api/snapshot, /api/command GET & POST,
##    400 strict JSON/duplicate-key, 200 ask/revise/step, 202 run + cpActive replay,
##    concurrent snapshot + step while workerThread active, 409 conflict & stale version)

import std/[os, osproc, json, strutils, strtabs, net, httpclient, tempfiles, times, atomics]
import nimfactory/contracts/[ids, ports, events]
import nimfactory/artifacts/store
import nimfactory/application/compose
import nimfactory/project/pipeline
import ../helpers/mock_openai_server

let root = currentSourcePath().parentDir.parentDir.parentDir
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

type
  StressArg = object
    cwd: string
    storePath: string
    artDir: string
    worktree: string
    pid: string
    cid: string
    okFlag: ptr Atomic[int]
    errMsg: ptr string

proc stressWorker(arg: StressArg) {.thread, gcsafe.} =
  {.cast(gcsafe).}:
    try:
      var req = defaultProjectRequest()
      req.storePath = arg.storePath
      req.projectId = arg.pid
      req.cwd = arg.cwd
      req.route = "api"
      req.artifactDir = arg.artDir
      req.worktree = arg.worktree
      let res = executeCommand(arg.storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: arg.cid,
        kind: "run",
        projectId: arg.pid,
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{
          "cwd": arg.cwd,
          "objective": "Export tasks to CSV.",
          "refinement": "CSV sur stdout.",
          "artifact_dir": arg.artDir
        }
      ), req)
      if res.ok and res.verdict == "done" and res.report{"delivered_hash"}.getStr("").len == 64:
        discard arg.okFlag[].fetchAdd(1)
      else:
        arg.errMsg[] = "unexpected verdict=" & res.verdict & " msg=" & res.message & " report=" & $res.report
    except CatchableError as e:
      arg.errMsg[] = e.msg

proc ensureStudioBinary(): string =
  result = root / "build" / "nimfactory-studio"
  let stale =
    not fileExists(result) or
    fileNewer(root / "src/nimfactory_studio.nim", result) or
    fileNewer(root / "src/nimfactory/application/compose.nim", result) or
    fileNewer(root / "src/nimfactory/application/project_command.nim", result) or
    fileNewer(root / "src/nimfactory/project/pipeline.nim", result) or
    fileNewer(root / "src/nimfactory/project/verify.nim", result)
  if stale:
    let (outp, ec) = execCmdEx("nim e " & quoteShell(root / "scripts/build_studio.nims"), workingDir = root)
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
  let tmp = createTempDir("nf-studio-cmd-", "")
  defer:
    try: removeDir(tmp)
    except CatchableError: discard
  let fixCopy = tmp / "demo_tasks_cli"
  copyDir(fix, fixCopy)

  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json"),
    ruleFile(["Étape: Câbler export-csv dans demo_tasks.nim"], inj / "step_export.json"),
    ruleFile(["Étape: Ajouter csvQuote/formatCsv dans tasks.nim"], inj / "step_helpers.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    # 1. Multi-threaded compose.executeCommand & DirectoryArtifactStore stress
    block multithreadedComposeStress:
      const ThreadsPerRound = 4
      const Rounds = 4
      for round in 1 .. Rounds:
        var okCount: Atomic[int]
        okCount.store(0)
        var threads: array[ThreadsPerRound, Thread[StressArg]]
        var errors: array[ThreadsPerRound, string]
        for i in 0 ..< ThreadsPerRound:
          # Mix per-project artifactDir and empty artifactDir (shared check_artifacts store)
          let art =
            if i mod 2 == 0: ""
            else: tmp / ("art_" & $round & "_" & $i)
          if art.len > 0: createDir(art)
          let wtParent = tmp / ("wt_wrap_" & $round & "_" & $i)
          createDir(wtParent)
          let arg = StressArg(
            cwd: fixCopy,
            storePath: tmp / ("stress_" & $round & "_" & $i & ".sqlite"),
            artDir: art,
            worktree: wtParent / "wt",
            pid: "stress_p_" & $round & "_" & $i,
            cid: "stress_cid_" & $round & "_" & $i,
            okFlag: addr okCount,
            errMsg: addr errors[i]
          )
          createThread(threads[i], stressWorker, arg)
        joinThreads(threads)
        for i in 0 ..< ThreadsPerRound:
          doAssert errors[i].len == 0, "round " & $round & " thread " & $i & " failed: " & errors[i]
        doAssert okCount.load() == ThreadsPerRound,
          "round " & $round & " expected " & $ThreadsPerRound & " ok, got " & $okCount.load()

      # Concurrent identical-blob puts on DirectoryArtifactStore (exercises unique stagingPath)
      type ArtArg = object
        rootDir: string
        okFlag: ptr Atomic[int]
        errMsg: ptr string
      proc artWorker(a: ArtArg) {.thread, gcsafe.} =
        {.cast(gcsafe).}:
          try:
            let st = newDirectoryArtifactStore(a.rootDir)
            for k in 1 .. 5:
              let pr = st.put("{\"shared_blob\":true,\"v\":1}", "application/json", "stress")
              if ($pr.id).startsWith("art-sha256-"):
                discard a.okFlag[].fetchAdd(1)
          except CatchableError as e:
            a.errMsg[] = e.msg
      let sharedArtRoot = tmp / "shared_art_store"
      discard newDirectoryArtifactStore(sharedArtRoot)
      var artOk: Atomic[int]
      artOk.store(0)
      var artThreads: array[4, Thread[ArtArg]]
      var artErrs: array[4, string]
      for i in 0 ..< 4:
        createThread(artThreads[i], artWorker, ArtArg(
          rootDir: sharedArtRoot,
          okFlag: addr artOk,
          errMsg: addr artErrs[i]
        ))
      joinThreads(artThreads)
      for i in 0 ..< 4:
        doAssert artErrs[i].len == 0, "art thread " & $i & " failed: " & artErrs[i]
      doAssert artOk.load() == 20
      echo "[OK] multi-threaded compose.executeCommand stress (" & $(ThreadsPerRound * Rounds) & " runs, 0 crashes)"

    # 2. Live loopback HTTP nimfactory-studio test
    block liveLoopbackStudio:
      let binPath = ensureStudioBinary()
      let port = allocateFreePort()
      let baseUrl = "http://127.0.0.1:" & $port
      let storePath = tmp / "studio_live.sqlite"
      let artDir = tmp / "studio_art"
      let worktreeDir = tmp / "studio_wt"
      createDir(artDir)
      let pid = "studio_live_proj"

      var envMap = newStringTable(modeCaseSensitive)
      for k, v in envPairs():
        envMap[k] = v
      for (k, v) in srv.envOverrides():
        envMap[k] = v
      envMap["NIMFACTORY_STUDIO_BIND"] = "127.0.0.1"
      envMap["NIMFACTORY_STUDIO_ALLOW_HOSTS"] = "127.0.0.1,localhost"
      envMap["NIMFACTORY_STUDIO_DEMO_DELAY_MS"] = "250"

      let procHandle = startProcess(binPath, args = @[
        "--store", storePath,
        "--project-id", pid,
        "--port", $port,
        "--cwd", fixCopy,
        "--route", "api",
        "--artifact-dir", artDir,
        "--objective", "Export tasks to CSV."
      ], env = envMap, options = {poStdErrToStdOut})
      defer:
        if procHandle.running():
          procHandle.terminate()
          discard procHandle.waitForExit(3000)
          if procHandle.running():
            procHandle.kill()
            discard procHandle.waitForExit(1000)
        procHandle.close()

      let client = newHttpClient(timeout = 5000)
      defer: client.close()

      # Wait for loopback server readiness
      var ready = false
      let deadline = epochTime() + 10.0
      while epochTime() < deadline:
        doAssert procHandle.running(), "nimfactory-studio exited prematurely"
        try:
          let snapRes = httpReq(client, baseUrl & "/api/snapshot", HttpGet)
          if snapRes.code == 200:
            let snapJson = parseJson(snapRes.body)
            doAssert snapJson{"project_id"}.getStr == pid
            ready = true
            break
        except CatchableError:
          discard
        sleep(50)
      doAssert ready, "nimfactory-studio failed to listen on " & baseUrl

      # Malformed & duplicate-key JSON -> 400
      let rBad = httpReq(client, baseUrl & "/api/command", HttpPost, "{bad")
      doAssert rBad.code == 400, $rBad
      let rDup = httpReq(client, baseUrl & "/api/command", HttpPost,
        """{"command":"pause","command":"abort","command_id":"dup-1"}""")
      doAssert rDup.code == 400, $rDup

      # ask_plan (200)
      let askBody = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-ask-1",
        "kind": "ask_plan",
        "project_id": pid,
        "expected_plan_version": 0,
        "payload": {
          "objective": "Export tasks to CSV."
        }
      })
      let rAsk = httpReq(client, baseUrl & "/api/command", HttpPost, askBody)
      doAssert rAsk.code == 200, $rAsk
      let jAsk = parseJson(rAsk.body)
      doAssert jAsk{"ok"}.getBool and jAsk{"verdict"}.getStr == "plan_ready"

      # revise_plan (200)
      let revBody = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-rev-1",
        "kind": "revise_plan",
        "project_id": pid,
        "expected_plan_version": 1,
        "payload": {
          "refinement": "CSV sur stdout."
        }
      })
      let rRev = httpReq(client, baseUrl & "/api/command", HttpPost, revBody)
      doAssert rRev.code == 200, $rRev
      let jRev = parseJson(rRev.body)
      doAssert jRev{"ok"}.getBool and jRev{"to_version"}.getInt == 2

      # command_conflict on reused command_id (409)
      let confBody = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-ask-1",
        "kind": "ask_plan",
        "project_id": pid,
        "expected_plan_version": 0,
        "payload": {
          "objective": "Different objective"
        }
      })
      let rConf = httpReq(client, baseUrl & "/api/command", HttpPost, confBody)
      doAssert rConf.code == 409, $rConf
      doAssert parseJson(rConf.body){"verdict"}.getStr == "command_conflict"

      # stale_plan_version (409)
      let staleBody = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-rev-stale",
        "kind": "revise_plan",
        "project_id": pid,
        "expected_plan_version": 0,
        "payload": {
          "refinement": "stale"
        }
      })
      let rStale = httpReq(client, baseUrl & "/api/command", HttpPost, staleBody)
      doAssert rStale.code == 409, $rStale
      doAssert parseJson(rStale.body){"verdict"}.getStr == "stale_plan_version"

      # GET /api/command?id=... unknown -> 404
      let rCmd404 = httpReq(client, baseUrl & "/api/command?id=does-not-exist", HttpGet)
      doAssert rCmd404.code == 404, $rCmd404

      # Synchronous step with artifact_dir set (200) -> exercises main-thread compose.executeCommand
      let step1Body = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-step-1",
        "kind": "step",
        "project_id": pid,
        "expected_plan_version": 2,
        "payload": {
          "worktree": worktreeDir,
          "artifact_dir": artDir / "step1_art"
        }
      })
      createDir(artDir / "step1_art")
      let rStep1 = httpReq(client, baseUrl & "/api/command", HttpPost, step1Body)
      doAssert rStep1.code == 200, $rStep1
      doAssert parseJson(rStep1.body){"verdict"}.getStr == "pass", rStep1.body

      # Long-running run -> 202 + cpActive replay -> 202
      let runBody = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-run-1",
        "kind": "run",
        "project_id": pid,
        "expected_plan_version": 2,
        "payload": {
          "worktree": worktreeDir,
          "artifact_dir": artDir
        }
      })
      let rRun1 = httpReq(client, baseUrl & "/api/command", HttpPost, runBody)
      doAssert rRun1.code == 202, $rRun1
      doAssert parseJson(rRun1.body){"status"}.getStr == "active"

      let rRunReplay = httpReq(client, baseUrl & "/api/command", HttpPost, runBody)
      doAssert rRunReplay.code == 202, $rRunReplay
      doAssert parseJson(rRunReplay.body){"status"}.getStr == "active"

      # While workerThread is active: GET /api/snapshot (200)
      let rLiveSnap = httpReq(client, baseUrl & "/api/snapshot", HttpGet)
      doAssert rLiveSnap.code == 200, $rLiveSnap

      # Poll GET /api/command?id=st-run-1 until done
      var runDone = false
      let runDeadline = epochTime() + 20.0
      while epochTime() < runDeadline:
        let rPoll = httpReq(client, baseUrl & "/api/command?id=st-run-1", HttpGet)
        doAssert rPoll.code == 200, $rPoll
        let jPoll = parseJson(rPoll.body)
        if jPoll{"status"}.getStr == "done":
          doAssert jPoll{"ok"}.getBool, $jPoll
          doAssert jPoll{"verdict"}.getStr == "done", $jPoll
          runDone = true
          break
        sleep(80)
      doAssert runDone, "timed out waiting for st-run-1 to reach done"

      # Exercise second worker spawn + concurrent POST step with artifact_dir while workerThread active
      let runBody2 = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-run-2",
        "kind": "run",
        "project_id": pid,
        "expected_plan_version": 2,
        "payload": {
          "worktree": worktreeDir,
          "artifact_dir": artDir
        }
      })
      let rRun2 = httpReq(client, baseUrl & "/api/command", HttpPost, runBody2)
      doAssert rRun2.code in [200, 202], $rRun2
      let stepLiveBody = $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-step-live",
        "kind": "step",
        "project_id": pid,
        "payload": {
          "worktree": tmp / "step_live_wt",
          "artifact_dir": artDir / "step_live_art"
        }
      })
      createDir(artDir / "step_live_art")
      let rStepLive = httpReq(client, baseUrl & "/api/command", HttpPost, stepLiveBody)
      doAssert rStepLive.code in [200, 409, 422], $rStepLive
      doAssert procHandle.running(), "studio crashed during concurrent step + workerThread"
      if rRun2.code == 202:
        let d2 = epochTime() + 15.0
        var done2 = false
        while epochTime() < d2:
          let rP2 = httpReq(client, baseUrl & "/api/command?id=st-run-2", HttpGet)
          if rP2.code == 200 and parseJson(rP2.body){"status"}.getStr == "done":
            done2 = true
            break
          sleep(80)
        doAssert done2, "st-run-2 did not finish"

      # Multi-project workflow isolation: create_project -> ask_plan -> /api/projects -> ?project_id= -> abort -> 409
      let pid2 = "studio_second_proj"
      let rCreate2 = httpReq(client, baseUrl & "/api/command", HttpPost, $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-create-2",
        "kind": "create_project",
        "project_id": pid2,
        "payload": {"objective": "Second isolated workflow"}
      }))
      doAssert rCreate2.code == 200, $rCreate2
      let rAsk2 = httpReq(client, baseUrl & "/api/command", HttpPost, $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-ask-2",
        "kind": "ask_plan",
        "project_id": pid2,
        "payload": {"objective": "Export tasks to CSV."}
      }))
      doAssert rAsk2.code == 200, $rAsk2
      let rProjs = httpReq(client, baseUrl & "/api/projects", HttpGet)
      doAssert rProjs.code == 200, $rProjs
      let jProjs = parseJson(rProjs.body)
      var listedIds: seq[string] = @[]
      for item in jProjs{"projects"}.getElems:
        listedIds.add(item{"project_id"}.getStr)
      doAssert pid in listedIds and pid2 in listedIds, $jProjs
      let rSnap2 = httpReq(client, baseUrl & "/api/snapshot?project_id=" & pid2, HttpGet)
      doAssert rSnap2.code == 200, $rSnap2
      doAssert parseJson(rSnap2.body){"project_id"}.getStr == pid2
      let rAbort2 = httpReq(client, baseUrl & "/api/command", HttpPost, $(%*{
        "schema": CommandEnvelopeSchema,
        "command_id": "st-abort-2",
        "kind": "abort",
        "project_id": pid2,
        "payload": {"reason": "test abort"}
      }))
      doAssert rAbort2.code == 200, $rAbort2

      doAssert procHandle.running(), "studio exited unexpectedly"
      echo "[OK] live loopback nimfactory-studio HTTP + workerThread concurrency"

  echo "test_studio_command: ok"

main()
