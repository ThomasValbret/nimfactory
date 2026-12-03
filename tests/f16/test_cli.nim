## F16 / F-08 CLI tests: NDJSON stdout purity, stderr diagnostics,
## exit codes (0/2/3/4/5/130), --envelope-json replay, events pagination,
## and project subcommands (create/ask/revise/step/pause/resume/abort/reassign/confirm/snapshot).

import std/[os, osproc, json, strutils, strtabs, streams, tempfiles, times]
import nimfactory/cli
import nimfactory/contracts/events
import nimfactory/application/compose
import nimfactory/project/[store, types]
import ../helpers/mock_openai_server

when defined(posix):
  import std/posix

proc tmpStore(): string =
  let p = getCurrentDir() / "build" / "f16-tmp" / "cli.sqlite"
  createDir(p.parentDir)
  if fileExists(p): removeFile(p)
  p

proc ensureCliBinary(): string =
  result = getCurrentDir() / "build" / "nimfactory_cli"
  ## Rebuild when CLI entry OR prompt/pipeline sources that shape ask_plan change.
  let stale =
    not fileExists(result) or
    fileNewer("src/nimfactory/cli/cli.nim", result) or
    fileNewer("src/nimfactory_cli.nim", result) or
    fileNewer("src/nimfactory/project/plan_context.nim", result) or
    fileNewer("src/nimfactory/project/pipeline.nim", result) or
    fileNewer("src/nimfactory/project/coder_step.nim", result)
  if stale:
    createDir(getCurrentDir() / "build")
    let cmd =
      "nim c --hints:off --warnings:off --threads:on --path:src " &
      "--path:vendor/NimAgentLibrary/src -o:" & quoteShell(result) &
      " src/nimfactory_cli.nim"
    let (outp, ec) = execCmdEx(cmd)
    doAssert ec == 0, "failed to build nimfactory_cli: " & outp

proc runSub(binPath: string; args: seq[string]; extraEnv: openArray[(string, string)] = @[]): tuple[
    ec: int; stdoutText: string; stderrText: string] =
  var envMap = newStringTable()
  for k, v in envPairs():
    envMap[k] = v
  for (k, v) in extraEnv:
    envMap[k] = v
  let p = startProcess(binPath, args = args, env = envMap, options = {poUsePath})
  result.stdoutText = p.outputStream.readAll()
  result.stderrText = p.errorStream.readAll()
  result.ec = p.waitForExit()

proc assertStdoutNdjson(stdoutText: string) =
  for rawLine in stdoutText.splitLines():
    let line = rawLine.strip()
    if line.len > 0:
      try:
        discard parseJson(line)
      except CatchableError as e:
        doAssert false, "non-JSON stdout line: " & line & " (" & e.msg & ")"

block validateOk:
  let code = runCli(@["validate", "--graph", "recipes/m1_diamond.json"])
  doAssert code == ExitOk

block runAndInspect:
  let store = tmpStore()
  let code = runCli(@[
    "run",
    "--graph", "recipes/m1_diamond.json",
    "--store", store,
    "--run-id", "cli-run-1",
    "--mode", "sequential",
    "--input", "tests/fixtures/m1/input.json"
  ])
  doAssert code == ExitOk, $code
  let code2 = runCli(@["inspect", "--store", store, "--run-id", "cli-run-1"])
  doAssert code2 == ExitOk
  let code3 = runCli(@["events", "--store", store, "--run-id", "cli-run-1"])
  doAssert code3 == ExitOk

block missingArgsInvalid:
  let code = runCli(@["run"])
  doAssert code == ExitInvalid

block subprocessM2bCliContracts:
  let binPath = ensureCliBinary()
  let tmp = createTempDir("nf-f16-m2b-", "")
  defer: removeDir(tmp)
  let root = getCurrentDir()
  let fix = root / "fixtures" / "demo_tasks_cli"
  let fixCopy = tmp / "demo_tasks_cli"
  copyDir(fix, fixCopy)
  let inj = fix / "inject"
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json"),
    ruleFile(["add_csv_helpers"], inj / "step_helpers.json")
  ])
  defer: srv.stop()
  let mockEnv = srv.envOverrides()

  # 1. Exit 2 on invalid integer flags, unknown options, bad JSON, missing snapshot store
  let rBadInt = runSub(binPath, @["project", "revise", "--expected-plan-version", "abc"])
  doAssert rBadInt.ec == 2, $rBadInt
  doAssert rBadInt.stdoutText.strip().len == 0
  doAssert rBadInt.stderrText.strip().len > 0

  let rBadSteps = runSub(binPath, @["project", "run", "--max-steps", "notanint"])
  doAssert rBadSteps.ec == 2, $rBadSteps

  let rBadSeq = runSub(binPath, @["events", "--store", tmp / "x.sqlite", "--run-id", "r1", "--after-seq", "xyz"])
  doAssert rBadSeq.ec == 2, $rBadSeq

  # Negative integer flag bounds -> ExitInvalid (2), empty stdout, non-empty stderr
  for negArgs in [
    @["project", "revise", "--expected-plan-version=-1"],
    @["project", "revise", "--expected-plan-version", "-1"],
    @["events", "--store", tmp / "x.sqlite", "--run-id", "r1", "--after-seq=-1"],
    @["events", "--store", tmp / "x.sqlite", "--run-id", "r1", "--limit=-1"],
    @["project", "run", "--max-steps=-1"],
    @["run", "--max-concurrency", "0"],
    @["run", "--pipe-capacity", "0"],
    @["run", "--checkpoint-after=-1"],
    @["run", "--deadline-ms=-1"]
  ]:
    let rNeg = runSub(binPath, negArgs)
    doAssert rNeg.ec == 2, "expected exit 2 for " & $negArgs & " got " & $rNeg
    doAssert rNeg.stdoutText.strip().len == 0, "expected empty stdout for " & $negArgs
    doAssert rNeg.stderrText.strip().len > 0, "expected stderr for " & $negArgs

  let badInput = tmp / "bad.json"
  writeFile(badInput, """{"a": 1, "a": 2}""")
  let rDupJson = runSub(binPath, @["run", "--graph", "recipes/m1_diamond.json",
    "--store", tmp / "dup.sqlite", "--run-id", "rdup", "--input", badInput])
  doAssert rDupJson.ec == 2, $rDupJson
  assertStdoutNdjson(rDupJson.stdoutText)

  let absentSnap = tmp / "absent_snap.sqlite"
  let rSnapMissing = runSub(binPath, @["project", "snapshot", "--store", absentSnap, "--project-id", "p1"])
  doAssert rSnapMissing.ec == 2, $rSnapMissing
  doAssert not fileExists(absentSnap)
  assertStdoutNdjson(rSnapMissing.stdoutText)

  let absentEv = tmp / "absent_ev.sqlite"
  let rEvMissing = runSub(binPath, @["events", "--store", absentEv, "--run-id", "project:p1"])
  doAssert rEvMissing.ec == 2, $rEvMissing
  doAssert not fileExists(absentEv)

  # 2. Exit 5 on --checkpoint-after (Wave B M1 compat)
  let rCkpt = runSub(binPath, @[
    "run", "--graph", "recipes/m1_diamond.json", "--store", tmp / "ckpt.sqlite",
    "--run-id", "r-ckpt", "--mode", "sequential", "--checkpoint-after", "1",
    "--input", "tests/fixtures/m1/input.json"
  ])
  doAssert rCkpt.ec == 5, $rCkpt
  assertStdoutNdjson(rCkpt.stdoutText)

  # 3. Project commands + --envelope-json replay + exit 2 conflict + exit 3 stale_plan_version/aborted
  let store = tmp / "cli_proj.sqlite"
  let art = tmp / "cli_art"
  createDir(art)
  let pid = "cli_p1"

  let rCreate = runSub(binPath, @[
    "project", "create", "--store", store, "--project-id", pid,
    "--cwd", fixCopy, "--objective", "Export tasks"
  ])
  doAssert rCreate.ec == 0, $rCreate
  assertStdoutNdjson(rCreate.stdoutText)

  let askEnvJson = $(%*{
    "schema": "nimfactory.command-envelope/0.2",
    "command_id": "cli-env-ask-1",
    "kind": "ask_plan",
    "project_id": pid,
    "expected_plan_version": 0,
    "payload": {"objective": "Export tasks", "route": "api", "artifact_dir": art}
  })
  let rAsk1 = runSub(binPath, @["project", "--store", store, "--envelope-json", askEnvJson], extraEnv = mockEnv)
  doAssert rAsk1.ec == 0, $rAsk1
  assertStdoutNdjson(rAsk1.stdoutText)
  let jAsk1 = parseJson(rAsk1.stdoutText.strip())
  doAssert jAsk1{"provider_calls"}.getInt == 1

  # Replay same command_id via --envelope-json -> 0 new provider calls
  let rAskReplay = runSub(binPath, @["project", "--store", store, "--envelope-json", askEnvJson], extraEnv = mockEnv)
  doAssert rAskReplay.ec == 0, $rAskReplay
  let jAskRep = parseJson(rAskReplay.stdoutText.strip())
  doAssert jAskRep{"replayed"}.getBool
  doAssert jAskRep{"new_provider_calls"}.getInt == 0

  # Conflicting command_id -> exit 2 (command_conflict)
  let conflictEnvJson = $(%*{
    "schema": "nimfactory.command-envelope/0.2",
    "command_id": "cli-env-ask-1",
    "kind": "ask_plan",
    "project_id": pid,
    "expected_plan_version": 0,
    "payload": {"objective": "Different", "route": "api"}
  })
  let rConflict = runSub(binPath, @["project", "--store", store, "--envelope-json", conflictEnvJson], extraEnv = mockEnv)
  doAssert rConflict.ec == 2, $rConflict
  assertStdoutNdjson(rConflict.stdoutText)
  doAssert parseJson(rConflict.stdoutText.strip()){"verdict"}.getStr == "command_conflict"

  # Stale expected_plan_version -> exit 3
  let rStale = runSub(binPath, @[
    "project", "revise", "--store", store, "--project-id", pid,
    "--cwd", fixCopy, "--route", "api",
    "--refinement", "CSV", "--expected-plan-version", "0"
  ], extraEnv = mockEnv)
  doAssert rStale.ec == 3, $rStale
  assertStdoutNdjson(rStale.stdoutText)
  doAssert parseJson(rStale.stdoutText.strip()){"verdict"}.getStr == "stale_plan_version"

  # Revise v1 -> v2, pause, resume (rehydrate-only default vs --execute), reassign, confirm, abort
  let rRev = runSub(binPath, @[
    "project", "revise", "--store", store, "--project-id", pid,
    "--cwd", fixCopy, "--route", "api",
    "--refinement", "CSV", "--expected-plan-version", "1"
  ], extraEnv = mockEnv)
  doAssert rRev.ec == 0, $rRev

  let rPause = runSub(binPath, @["project", "pause", "--store", store, "--project-id", pid])
  doAssert rPause.ec == 0, $rPause

  let rResRehydrate = runSub(binPath, @["project", "resume", "--store", store, "--project-id", pid])
  doAssert rResRehydrate.ec == 0, $rResRehydrate
  let jResReh = parseJson(rResRehydrate.stdoutText.strip())
  doAssert jResReh{"verdict"}.getStr == "resumed"
  doAssert jResReh{"provider_calls"}.getInt == 0

  let rReassign = runSub(binPath, @[
    "project", "reassign", "--store", store, "--project-id", pid,
    "--step-id", "add_csv_helpers", "--role", "nim_dev", "--assignee", "agent-1"
  ])
  doAssert rReassign.ec == 0, $rReassign

  let rReassignAlias = runSub(binPath, @[
    "project", "reassign-step", "--store", store, "--project-id", pid,
    "--step-id", "add_csv_helpers", "--role", "nim_dev", "--assignee", "agent-2"
  ])
  doAssert rReassignAlias.ec == 0, $rReassignAlias

  let rConfirm = runSub(binPath, @[
    "project", "confirm", "--store", store, "--project-id", pid,
    "--step-id", "add_csv_helpers", "--approved", "--tool-name", "write_file",
    "--reason", "safe"
  ])
  doAssert rConfirm.ec == 0, $rConfirm

  let rSnap = runSub(binPath, @["project", "snapshot", "--store", store, "--project-id", pid])
  doAssert rSnap.ec == 0, $rSnap
  assertStdoutNdjson(rSnap.stdoutText)

  # events --after-seq --limit emits strict nimfactory.event/0.2 NDJSON lines on stdout
  let rEvAll = runSub(binPath, @["events", "--store", store, "--run-id", "project:" & pid, "--after-seq", "0", "--limit", "50"])
  doAssert rEvAll.ec == 0, $rEvAll
  assertStdoutNdjson(rEvAll.stdoutText)
  var evLines: seq[JsonNode] = @[]
  for line in rEvAll.stdoutText.splitLines():
    if line.strip().len > 0:
      let node = parseJson(line)
      discard runEventFromJson(node)
      evLines.add(node)
  doAssert evLines.len >= 5
  let rEvPage = runSub(binPath, @["events", "--store", store, "--run-id", "project:" & pid, "--after-seq", "1", "--limit", "2"])
  doAssert rEvPage.ec == 0
  var pageNodes: seq[JsonNode] = @[]
  for line in rEvPage.stdoutText.splitLines():
    if line.strip().len > 0:
      pageNodes.add(parseJson(line))
  doAssert pageNodes.len == 2 and pageNodes[0]{"seq"}.getInt == 2 and pageNodes[1]{"seq"}.getInt == 3

  # abort -> exit 0, subsequent step -> exit 3 (aborted)
  let rAbort = runSub(binPath, @["project", "abort", "--store", store, "--project-id", pid, "--reason", "stop"])
  doAssert rAbort.ec == 0, $rAbort
  let rAfterAbort = runSub(binPath, @[
    "project", "step", "--store", store, "--project-id", pid,
    "--cwd", fixCopy, "--route", "api"
  ], extraEnv = mockEnv)
  doAssert rAfterAbort.ec == 3, $rAfterAbort

  # 4. Exit 4 on api_unavailable (offline: empty OPENAI_API_KEY, no network spend)
  let rApiUnavail = runSub(binPath, @[
    "project", "ask", "--store", tmp / "api_unavail.sqlite", "--project-id", "p_unavail",
    "--cwd", fixCopy, "--objective", "Test", "--route", "api"
  ], extraEnv = [
    ("OPENAI_API_KEY", ""),
    ("GEMINI_API_KEY", ""),
    ("GOOGLE_API_KEY", ""),
    ("ANTHROPIC_API_KEY", ""),
    ("NIMFACTORY_PROVIDER", ""),
    ("NIMFACTORY_DISABLE_KEYS_FILE", "1"),
    ("NIMFACTORY_ALLOW_NETWORK", "0")
  ])
  doAssert rApiUnavail.ec == 4, $rApiUnavail
  assertStdoutNdjson(rApiUnavail.stdoutText)

  # 5. Exit 130 on POSIX SIGINT
  when defined(posix):
    let sigStore = tmp / "sigint.sqlite"
    let sigPid = "p_sigint"
    let rSigAsk = runSub(binPath, @[
      "project", "ask", "--store", sigStore, "--project-id", sigPid,
      "--cwd", fixCopy, "--objective", "Export", "--route", "api"
    ], extraEnv = mockEnv)
    doAssert rSigAsk.ec == 0, $rSigAsk
    let rSigRev = runSub(binPath, @[
      "project", "revise", "--store", sigStore, "--project-id", sigPid,
      "--cwd", fixCopy, "--refinement", "CSV", "--route", "api"
    ], extraEnv = mockEnv)
    doAssert rSigRev.ec == 0, $rSigRev
    var envSig = newStringTable()
    for k, v in envPairs(): envSig[k] = v
    for (k, v) in mockEnv: envSig[k] = v
    envSig["NF_PROJECT_STEP_PAUSE_MS"] = "15000"
    let pSig = startProcess(binPath, args = @[
      "project", "step", "--store", sigStore, "--project-id", sigPid,
      "--cwd", fixCopy, "--route", "api",
      "--worktree", tmp / "sig_wt"
    ], env = envSig, options = {poUsePath})
    # Wait until step enters ssRunning so process is definitely inside pause
    let deadline = epochTime() + 10.0
    var runningSeen = false
    while epochTime() < deadline:
      try:
        let st = openProjectStore(sigStore)
        defer: closeProjectStore(st)
        let ld = loadProject(st, sigPid)
        if ld.ok and ld.doc.steps.len > 0 and ld.doc.steps[0].status == ssRunning:
          runningSeen = true
          break
      except CatchableError:
        discard
      sleep(50)
    doAssert runningSeen, "timed out waiting for child step to start before SIGINT"
    discard posix.kill(Pid(pSig.processID), SIGINT)
    let sigEc = pSig.waitForExit()
    doAssert sigEc == 130, "expected SIGINT exit code 130, got " & $sigEc

echo "test_cli: ok"
