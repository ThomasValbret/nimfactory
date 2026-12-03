## Pure-Nim M2a acceptance tests for F-07 atomic step attribution & epoch fencing.
## Zero Python/shell helpers; offline loopback mock OpenAI server only (0.00 EUR).

import std/[os, osproc, json, strutils, strtabs, streams, tempfiles, times]
import nimfactory/contracts/[ports, errors]
import nimfactory/application/[compose, project_command]
import nimfactory/project/[pipeline, store, types]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc ensureCliBinary(): string =
  result = root / "build" / "nimfactory_cli"
  if not fileExists(result):
    createDir(root / "build")
    let cmd =
      "nim c --hints:off --warnings:off --threads:on --path:src " &
      "--path:vendor/NimAgentLibrary/src -o:" & quoteShell(result) &
      " src/nimfactory_cli.nim"
    let (outp, ec) = execCmdEx(cmd)
    doAssert ec == 0, "failed to build nimfactory_cli: " & outp

proc childEnv(srv: MockOpenAiServer; pairs: openArray[(string, string)]): StringTableRef =
  result = newStringTable()
  for k, v in envPairs():
    result[k] = v
  for (k, v) in srv.envOverrides():
    result[k] = v
  for (k, v) in pairs:
    result[k] = v

proc seedV2(storePath, artDir, pid: string) =
  var ask = defaultProjectRequest()
  ask.storePath = storePath
  ask.projectId = pid
  ask.cwd = fix
  ask.objective = "Je veux pouvoir exporter mes tâches."
  ask.route = "api"
  ask.artifactDir = artDir
  let asked = projectAsk(ask)
  doAssert asked.ok, asked.message

  var rev = ask
  rev.refinement = "CSV sur stdout; garder list par défaut."
  let revised = projectRevise(rev)
  doAssert revised.ok, revised.message

proc waitForRunningStep(storePath, pid: string; timeoutMs = 10_000): ProjectDoc =
  let deadline = epochTime() + timeoutMs.float / 1000.0
  while epochTime() < deadline:
    try:
      let s = openProjectStore(storePath)
      defer: closeProjectStore(s)
      let loaded = loadProject(s, pid)
      if loaded.ok:
        for st in loaded.doc.steps:
          if st.status == ssRunning:
            return loaded.doc
    except CatchableError:
      discard
    sleep(50)
  doAssert false, "timed out waiting for step to enter ssRunning"

proc main() =
  let cliBin = ensureCliBinary()
  let tmp = createTempDir("nf-m2a-atomic-", "")
  defer: removeDir(tmp)

  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Refine plan to v3"], inj / "plan_v3_after_revise.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json"),
    ruleFile(["add_csv_helpers"], inj / "step_helpers.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    # 1. Two concurrent `project step` OS processes -> 0 SQLITE_BUSY, exactly 1 provider call
    block concurrentProjectStepProcesses:
      let storePath = tmp / "conc.sqlite"
      let artDir = tmp / "conc_art"
      createDir(artDir)
      let pid = "m2a_conc"
      seedV2(storePath, artDir, pid)

      let envA = childEnv(srv, [("NF_PROJECT_STEP_PAUSE_MS", "1200"), ("NF_STEP_LEASE_TTL_MS", "15000")])
      let envB = childEnv(srv, [("NF_PROJECT_STEP_PAUSE_MS", "1200"), ("NF_STEP_LEASE_TTL_MS", "15000")])
      let pA = startProcess(cliBin, args = @[
        "project", "step", "--store", storePath, "--project-id", pid,
        "--cwd", fix, "--artifact-dir", artDir, "--route", "api",
        "--worktree", tmp / "conc_wt_a"
      ], env = envA, options = {poUsePath})
      let pB = startProcess(cliBin, args = @[
        "project", "step", "--store", storePath, "--project-id", pid,
        "--cwd", fix, "--artifact-dir", artDir, "--route", "api",
        "--worktree", tmp / "conc_wt_b"
      ], env = envB, options = {poUsePath})

      let outA = pA.outputStream.readAll()
      let errA = pA.errorStream.readAll()
      let ecA = pA.waitForExit()
      let outB = pB.outputStream.readAll()
      let errB = pB.errorStream.readAll()
      let ecB = pB.waitForExit()

      doAssert "SQLITE_BUSY" notin errA and "database is locked" notin errA, errA
      doAssert "SQLITE_BUSY" notin errB and "database is locked" notin errB, errB

      let jA = parseJson(outA.strip())
      let jB = parseJson(outB.strip())
      var passCount = 0
      var busyCount = 0
      for item in [(ecA, jA), (ecB, jB)]:
        let (ec, j) = item
        if j{"ok"}.getBool(false):
          inc passCount
          doAssert ec == 0
          doAssert j{"verdict"}.getStr == "pass", $j
          doAssert j{"provider_calls_this_command"}.getInt == 1, $j
        else:
          inc busyCount
          doAssert ec != 0
          doAssert j{"verdict"}.getStr == "already_running", $j
          doAssert j{"provider_calls_this_command"}.getInt == 0, $j
      doAssert passCount == 1 and busyCount == 1, "A=" & $jA & " B=" & $jB

      let s = openProjectStore(storePath)
      defer: closeProjectStore(s)
      let evs = s.readEvents(projectRunId(pid), 0, 200)
      var acqCount = 0
      for ev in evs:
        if ev{"kind"}.getStr == "lease.acquired" and ev{"step_id"}.getStr == "add_csv_helpers":
          inc acqCount
      doAssert acqCount == 1, "expected 1 lease.acquired for add_csv_helpers, got " & $acqCount
      echo "test_atomic_1_concurrent_step: ok"

    # 2. Expired lease recovery (epoch=2 completes ssDone) + stale epoch=1 rejected & logged
    block expiredLeaseRecoveryAndStaleReject:
      let storePath = tmp / "stale.sqlite"
      let artDir = tmp / "stale_art"
      createDir(artDir)
      let pid = "m2a_stale"
      seedV2(storePath, artDir, pid)

      let envA = childEnv(srv, [
        ("NF_STEP_LEASE_TTL_MS", "500"),
        ("NF_PROJECT_STEP_POST_PROVIDER_PAUSE_MS", "2000")
      ])
      let pA = startProcess(cliBin, args = @[
        "project", "step", "--store", storePath, "--project-id", pid,
        "--cwd", fix, "--artifact-dir", artDir, "--route", "api",
        "--worktree", tmp / "stale_wt_a"
      ], env = envA, options = {poUsePath})

      let runDoc = waitForRunningStep(storePath, pid)
      doAssert runDoc.steps[0].result{"provider_attempt"}{"epoch"}.getInt == 1

      # Wait past 500ms TTL while Process A is paused post-provider
      sleep(650)

      let envB = childEnv(srv, [("NF_STEP_LEASE_TTL_MS", "15000")])
      let pB = startProcess(cliBin, args = @[
        "project", "step", "--store", storePath, "--project-id", pid,
        "--cwd", fix, "--artifact-dir", artDir, "--route", "api",
        "--worktree", tmp / "stale_wt_b"
      ], env = envB, options = {poUsePath})
      let outB = pB.outputStream.readAll()
      let ecB = pB.waitForExit()
      doAssert ecB == 0, outB
      let jB = parseJson(outB.strip())
      doAssert jB{"ok"}.getBool(false) and jB{"verdict"}.getStr == "pass", $jB

      # Wait for stale Process A to wake and attempt commit
      let outA = pA.outputStream.readAll()
      let errA = pA.errorStream.readAll()
      let ecA = pA.waitForExit()
      doAssert ecA != 0, "stale epoch=1 process must exit non-zero"
      let jA = parseJson(outA.strip())
      doAssert not jA{"ok"}.getBool(true), $jA
      doAssert jA{"verdict"}.getStr == "lease_conflict", $jA & " stderr=" & errA

      let s = openProjectStore(storePath)
      defer: closeProjectStore(s)
      let afterDoc = loadProject(s, pid)
      doAssert afterDoc.ok
      doAssert afterDoc.doc.steps[0].status == ssDone
      doAssert afterDoc.doc.steps[0].result{"provider_attempt"}{"epoch"}.getInt == 2

      let evs = s.readEvents(projectRunId(pid), 0, 200)
      var sawRecovered = false
      var sawStaleRejected = false
      for ev in evs:
        if ev{"kind"}.getStr == "lease.recovered" and ev{"epoch"}.getInt == 2:
          sawRecovered = true
        if ev{"kind"}.getStr == "lease.stale_rejected" and ev{"epoch"}.getInt == 1:
          sawStaleRejected = true
      doAssert sawRecovered, "missing lease.recovered event"
      doAssert sawStaleRejected, "missing lease.stale_rejected event"
      echo "test_atomic_2_stale_epoch_rejected: ok"

    # 3. SIGKILL crash recovery via TTL without kill(pid, 0)
    block sigkillRecoveryViaTtl:
      let storePath = tmp / "sigkill.sqlite"
      let artDir = tmp / "sigkill_art"
      createDir(artDir)
      let pid = "m2a_kill"
      seedV2(storePath, artDir, pid)

      let envA = childEnv(srv, [
        ("NF_PROJECT_STEP_PAUSE_MS", "20000"),
        ("NF_STEP_LEASE_TTL_MS", "700")
      ])
      let pA = startProcess(cliBin, args = @[
        "project", "step", "--store", storePath, "--project-id", pid,
        "--cwd", fix, "--artifact-dir", artDir, "--route", "api",
        "--worktree", tmp / "kill_wt_a"
      ], env = envA, options = {poUsePath})

      discard waitForRunningStep(storePath, pid)
      pA.kill()
      discard pA.waitForExit()

      # Immediately after SIGKILL (< 700ms TTL): resume reports active because kill(pid, 0) is gone!
      var resReq = defaultProjectRequest()
      resReq.storePath = storePath
      resReq.projectId = pid
      let resBeforeTtl = projectResume(resReq)
      doAssert resBeforeTtl.verdict == "active", resBeforeTtl.verdict
      doAssert resBeforeTtl.report{"resume"}{"active_step"}.getStr == "add_csv_helpers"
      doAssert resBeforeTtl.report{"resume"}{"action"}.getStr == "wait"
      doAssert resBeforeTtl.providerCallsThisCommand == 0

      # After TTL expiry: resume marks step interrupted + provider_attempt_unknown
      sleep(850)
      let resAfterTtl = projectResume(resReq)
      doAssert resAfterTtl.verdict == "interrupted", resAfterTtl.verdict
      doAssert resAfterTtl.report{"resume"}{"interrupted_step"}.getStr == "add_csv_helpers"
      doAssert resAfterTtl.report{"resume"}{"provider_attempt_unknown"}.getBool
      doAssert resAfterTtl.report{"resume"}{"action"}.getStr == "retry_step"

      # Explicit retry completes the step
      var stepReq = defaultProjectRequest()
      stepReq.storePath = storePath
      stepReq.projectId = pid
      stepReq.cwd = fix
      stepReq.artifactDir = artDir
      stepReq.route = "api"
      stepReq.worktree = tmp / "kill_wt_b"
      let retried = projectStep(stepReq)
      doAssert retried.ok and retried.verdict == "pass", retried.verdict & " " & retried.message
      doAssert retried.doc.steps[0].status == ssDone
      echo "test_atomic_3_sigkill_ttl_recovery: ok"

    # 4. expected_plan_version conflict rejection in executeRevisePlan & commitProjectState
    block expectedPlanVersionRejection:
      let storePath = tmp / "planver.sqlite"
      let artDir = tmp / "planver_art"
      createDir(artDir)
      let pid = "m2a_planver"
      seedV2(storePath, artDir, pid)

      var rev1 = defaultProjectRequest()
      rev1.storePath = storePath
      rev1.projectId = pid
      rev1.cwd = fix
      rev1.route = "api"
      rev1.artifactDir = artDir
      rev1.refinement = "Refine plan to v3"
      rev1.commandId = "rev-1"
      rev1.expectedPlanVersion = 2
      rev1.expectPlanVersion = true
      let r1 = executeRevisePlan(rev1)
      doAssert r1.ok, r1.message
      doAssert r1.report{"to_version"}.getInt == 3

      var rev2 = rev1
      rev2.commandId = "rev-2"
      rev2.expectedPlanVersion = 2
      let r2 = executeRevisePlan(rev2)
      doAssert not r2.ok
      doAssert r2.verdict == "stale_plan_version", r2.verdict
      doAssert r2.providerCallsThisCommand == 0

      # Direct commitProjectState check
      let s = openProjectStore(storePath)
      defer: closeProjectStore(s)
      let rk = reviseActivationKey(pid, 3)
      let acq = s.acquire(rk, 5000, "direct-ver-check")
      doAssert acq.kind == aqAcquired
      defer: s.release(rk, acq.lease, aoReleased)
      var raisedPlanConflict = false
      try:
        s.commitProjectState(projectRunId(pid), rk, acq.lease,
          %*{"kind": "project_mission", "project_id": pid, "current_plan_version": 4},
          expectedPlanVersion = 2)
      except FactoryError as e:
        raisedPlanConflict = true
        doAssert e.code == fecPlanVersionConflict
      doAssert raisedPlanConflict
      echo "test_atomic_4_plan_version_fencing: ok"

  echo "ALL atomic step attribution tests passed"

main()
