## Pure-Nim M2b acceptance tests for F-08:
## Unified CommandEnvelope idempotence, expected_plan_version, all 10+1 commands,
## nimfactory.event/0.2 monotonic stream, and readonly inspectRun/listEvents.

import std/[os, json, strutils, tempfiles, atomics]
import nimfactory/contracts/[ports, errors, events, validate, stubs]
import nimfactory/runtime/journal/run_store
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/[pipeline, store, types]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc baseReq(storePath, artDir, pid: string): ProjectRequest =
  result = defaultProjectRequest()
  result.storePath = storePath
  result.projectId = pid
  result.cwd = fix
  result.route = "api"
  result.artifactDir = artDir

proc main() =
  let tmp = createTempDir("nf-m2b-service-", "")
  defer: removeDir(tmp)

  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json"),
    ruleFile(["Étape: Câbler export-csv dans demo_tasks.nim"], inj / "step_export.json"),
    ruleFile(["Étape: Ajouter csvQuote/formatCsv dans tasks.nim"], inj / "step_helpers.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):

    # 1. Nonexistent store on inspectRun / listEvents / readProjectView must not create DB
    block readonlyNoCreate:
      let absent = tmp / "absent_inspect.sqlite"
      var raisedInspect = false
      try:
        discard inspectRun(absent, "project:nope")
      except FactoryError as e:
        raisedInspect = e.code == fecMissingRequiredInput
      doAssert raisedInspect and not fileExists(absent)

      var raisedEvents = false
      try:
        discard listEvents(absent, "project:nope", 0, 10)
      except FactoryError as e:
        raisedEvents = e.code == fecMissingRequiredInput
      doAssert raisedEvents and not fileExists(absent)

    # 2. Full CommandEnvelope lifecycle: create_project -> ask_plan -> revise_plan ->
    #    pause_after_step -> pause -> resume(false) -> resume(true -> done)
    block fullCommandEnvelopeLifecycle:
      let storePath = tmp / "lifecycle.sqlite"
      let artDir = tmp / "lifecycle_art"
      createDir(artDir)
      let pid = "m2b_life"
      let req = baseReq(storePath, artDir, pid)

      # create_project stale version rejected (0 provider calls)
      let cStale = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-create-stale",
        kind: "create_project",
        projectId: pid,
        expectedPlanVersion: 1,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks to CSV."}
      ), req)
      doAssert not cStale.ok
      doAssert cStale.verdict == "stale_plan_version"
      doAssert cStale.report{"code"}.getStr == $fecPlanVersionConflict
      doAssert cStale.report{"new_provider_calls"}.getInt == 0

      # create_project expected_plan_version=0 succeeds
      let cOk = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-create-1",
        kind: "create_project",
        projectId: pid,
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks to CSV."}
      ), req)
      doAssert cOk.ok and cOk.verdict == "project_created", cOk.message
      doAssert cOk.report{"provider_calls"}.getInt == 0

      # ask_plan with expected_plan_version=0 succeeds (1 provider call)
      let askEnv = CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-ask-1",
        kind: "ask_plan",
        projectId: pid,
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"objective": "Export tasks to CSV."}
      )
      let aOk = executeCommand(storePath, askEnv, req)
      doAssert aOk.ok and aOk.verdict == "plan_ready", aOk.message
      doAssert aOk.doc.currentPlanVersion == 1
      doAssert aOk.report{"provider_calls"}.getInt == 1
      doAssert aOk.report.hasKey("preview")

      # Duplicate command_id replay -> 0 new provider calls
      let aReplay = executeCommand(storePath, askEnv, req)
      doAssert aReplay.ok
      doAssert aReplay.report{"replayed"}.getBool
      doAssert aReplay.report{"new_provider_calls"}.getInt == 0
      doAssert aReplay.report{"provider_calls"}.getInt == 1

      # Conflicting command_id payload -> command_conflict (fecValidationFailed), 0 new calls
      var askConflict = askEnv
      askConflict.payload = %*{"objective": "Mutated objective"}
      let aConf = executeCommand(storePath, askConflict, req)
      doAssert not aConf.ok
      doAssert aConf.verdict == "command_conflict", aConf.verdict
      doAssert aConf.report{"code"}.getStr == $fecValidationFailed
      doAssert aConf.report{"new_provider_calls"}.getInt == 0

      # revise_plan stale version -> fecPlanVersionConflict, 0 calls
      let rStale = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-rev-stale",
        kind: "revise_plan",
        projectId: pid,
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"refinement": "CSV stdout"}
      ), req)
      doAssert not rStale.ok and rStale.verdict == "stale_plan_version"
      doAssert rStale.report{"code"}.getStr == $fecPlanVersionConflict
      doAssert rStale.report{"provider_calls"}.getInt == 0

      # revise_plan v1 -> v2
      let rOk = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-rev-1",
        kind: "revise_plan",
        projectId: pid,
        expectedPlanVersion: 1,
        hasExpectedPlanVersion: true,
        payload: %*{"refinement": "CSV sur stdout; garder list par défaut."}
      ), req)
      doAssert rOk.ok and rOk.doc.currentPlanVersion == 2, rOk.message
      doAssert rOk.report{"provider_calls"}.getInt == 1

      # pause_after_step executes step 1 and pauses
      var step1Req = req
      step1Req.worktree = tmp / "life_wt"
      let pAfter = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-pas-1",
        kind: "pause_after_step",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: %*{"pause_after_step": true}
      ), step1Req)
      doAssert pAfter.ok and pAfter.verdict == "paused_after_step", pAfter.verdict & " " & pAfter.message
      doAssert pAfter.report{"paused_after_step"}.getStr == "add_csv_helpers"

      # pause command (0 provider calls)
      let pPause = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-pause-1",
        kind: "pause",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: newJObject()
      ), req)
      doAssert pPause.ok and pPause.verdict == "paused", pPause.message
      doAssert pPause.doc.paused
      doAssert pPause.report{"provider_calls"}.getInt == 0

      # resume with execute=false clears pause without running step 2
      let pResOnly = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-res-only",
        kind: "resume",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: %*{"execute": false}
      ), req)
      doAssert pResOnly.ok and pResOnly.verdict == "resumed", pResOnly.verdict & " " & pResOnly.message
      doAssert not pResOnly.doc.paused
      doAssert pResOnly.report{"provider_calls"}.getInt == 0

      # resume with default execute=true finishes remaining step & marks done
      var contReq = req
      contReq.worktree = tmp / "life_wt2"
      let pResRun = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "cmd-res-run",
        kind: "resume",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: newJObject()
      ), contReq)
      doAssert pResRun.ok and pResRun.verdict == "done", pResRun.verdict & " " & pResRun.message
      doAssert pResRun.report{"delivered_hash"}.getStr.len == 64

      # Check event stream strict compliance + monotonic seq + pagination
      let allEvs = listEvents(storePath, projectRunId(pid), afterSeq = 0, limit = 500)
      doAssert allEvs.kind == JArray and allEvs.len >= 10
      var prevSeq = 0'i64
      var sawCmdCompleted, sawCmdRejected, sawCreated, sawPaused, sawResumed, sawDone = false
      for ev in allEvs:
        let parsed = runEventFromJson(ev)
        doAssert parsed.seq > prevSeq
        prevSeq = parsed.seq
        case parsed.kind
        of "command.completed": sawCmdCompleted = true
        of "command.rejected": sawCmdRejected = true
        of "project.created": sawCreated = true
        of "project.paused": sawPaused = true
        of "project.resumed": sawResumed = true
        of "run.done": sawDone = true
        else: discard
      doAssert sawCmdCompleted and sawCmdRejected and sawCreated and sawPaused and sawResumed and sawDone
      let page2 = listEvents(storePath, projectRunId(pid), afterSeq = 2, limit = 3)
      doAssert page2.len == 3
      doAssert page2[0]{"seq"}.getInt == 3
      doAssert page2[2]{"seq"}.getInt == 5

      # Studio snapshot projection exposes events & control fields cleanly
      let view = readProjectView(storePath, pid)
      doAssert view.hasKey("paused") and view.hasKey("aborted") and view.hasKey("confirmations")
      doAssert view["events"].len >= 10

    # 3. step, run, reassign_step (incl. active lease guard), confirm_response provenance, abort guard
    block stepReassignConfirmAbort:
      let storePath = tmp / "ops.sqlite"
      let artDir = tmp / "ops_art"
      createDir(artDir)
      let pid = "m2b_ops"
      var req = baseReq(storePath, artDir, pid)

      discard executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-ask",
        kind: "ask_plan",
        projectId: pid,
        payload: %*{"objective": "Export tasks"}
      ), req)
      discard executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-rev",
        kind: "revise_plan",
        projectId: pid,
        expectedPlanVersion: 1,
        hasExpectedPlanVersion: true,
        payload: %*{"refinement": "CSV"}
      ), req)

      # reassign_step on inactive step succeeds & records role/assignee/mandate
      let reOk = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-reassign-1",
        kind: "reassign_step",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: %*{
          "step_id": "add_csv_helpers",
          "role": "senior_nim_impl",
          "assignee": "worker-alpha",
          "mandate_key": "mandate_v2"
        }
      ), req)
      doAssert reOk.ok and reOk.verdict == "step_reassigned", reOk.message
      doAssert reOk.report{"reassigned_step"}{"assigned_role"}.getStr == "senior_nim_impl"
      doAssert reOk.report{"reassigned_step"}{"assigned_to"}.getStr == "worker-alpha"

      # reassign_step on active lease refuses without mutating
      let sHandle = openProjectStore(storePath)
      let activeKey = stepActivationKey(pid, 2, "add_csv_helpers")
      let acq = sHandle.acquire(activeKey, 15_000, "live-worker")
      doAssert acq.kind == aqAcquired
      let reBusy = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-reassign-busy",
        kind: "reassign_step",
        projectId: pid,
        payload: %*{"step_id": "add_csv_helpers", "assignee": "worker-hijack"}
      ), req)
      doAssert not reBusy.ok and reBusy.verdict == "already_running"
      sHandle.release(activeKey, acq.lease, aoReleased)
      closeProjectStore(sHandle)

      # confirm_response provenance + replay idempotence
      let confEnv = CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-conf-1",
        kind: "confirm_response",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: %*{
          "step_id": "add_csv_helpers",
          "request_id": "req-tool-1",
          "tool_name": "write_file",
          "approved": true,
          "reason": "operator verified path"
        }
      )
      let c1 = executeCommand(storePath, confEnv, req)
      doAssert c1.ok and c1.verdict == "confirmed"
      doAssert c1.doc.confirmations.len == 1
      doAssert c1.doc.confirmations[0].commandId == "ops-conf-1"
      doAssert c1.doc.confirmations[0].toolName == "write_file"
      let c1Replay = executeCommand(storePath, confEnv, req)
      doAssert c1Replay.ok and c1Replay.report{"replayed"}.getBool
      let viewAfterConf = readProjectView(storePath, pid)
      doAssert viewAfterConf["confirmations"].len == 1

      # step via executeCommand preserves step/verify/diff/apply/tree receipt fields
      var stepReq = req
      stepReq.worktree = tmp / "ops_wt_1"
      let stRes = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-step-1",
        kind: "step",
        projectId: pid,
        expectedPlanVersion: 2,
        hasExpectedPlanVersion: true,
        payload: newJObject()
      ), stepReq)
      doAssert stRes.ok and stRes.verdict == "pass", stRes.verdict & " " & stRes.message
      doAssert stRes.report{"accepted_tree_ref"}.getStr.len > 0
      doAssert stRes.report{"accepted_tree_hash"}.getStr.len == 64
      doAssert stRes.report{"source_tree"}.getStr.len > 0
      doAssert stRes.report{"readable_diff"}.getStr.len > 0
      doAssert stRes.report{"verify"}{"ok"}.getBool

      # abort refuses subsequent mutations with 0 provider calls
      let abRes = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-abort-1",
        kind: "abort",
        projectId: pid,
        payload: %*{"reason": "cancelled by QA"}
      ), req)
      doAssert abRes.ok and abRes.verdict == "aborted"
      doAssert abRes.doc.aborted

      for blockedKind in ["step", "run", "pause", "revise_plan"]:
        let bRes = executeCommand(storePath, CommandEnvelope(
          schema: CommandEnvelopeSchema,
          commandId: "ops-after-abort-" & blockedKind,
          kind: blockedKind,
          projectId: pid,
          payload: (if blockedKind == "revise_plan": %*{"refinement": "more"} else: newJObject())
        ), req)
        doAssert not bRes.ok and bRes.verdict == "aborted", blockedKind & " -> " & bRes.verdict
        doAssert bRes.report{"provider_calls"}.getInt == 0

      # run on a fresh project reaches done
      let runPid = "m2b_run"
      var runReq = baseReq(storePath, artDir, runPid)
      runReq.worktree = tmp / "ops_wt_run"
      let rFull = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "ops-run-full",
        kind: "run",
        projectId: runPid,
        payload: %*{"cwd": fix, "objective": "Export tasks", "refinement": "CSV"}
      ), runReq)
      doAssert rFull.ok and rFull.verdict == "done", rFull.verdict & " " & rFull.message

    # 4. Studio normalizeToCommandEnvelope dual-shape + parseJsonStrict duplicate check
    block studioNormalization:
      let legacy = parseJsonStrict("""{"command":"revise_plan","project_id":"p1","command_id":"c1","expected_plan_version":1,"refinement":"CSV"}""")
      let envLegacy = normalizeToCommandEnvelope(legacy)
      doAssert envLegacy.schema == CommandEnvelopeSchema
      doAssert envLegacy.kind == "revise_plan"
      doAssert envLegacy.payload{"refinement"}.getStr == "CSV"

      let strictNode = parseJsonStrict("""{"schema":"nimfactory.command-envelope/0.2","command_id":"c2","kind":"pause","project_id":"p1","payload":{}}""")
      let envStrict = normalizeToCommandEnvelope(strictNode)
      doAssert envStrict.kind == "pause" and envStrict.commandId == "c2"

      var dupErr = false
      try:
        discard parseJsonStrict("""{"command":"pause","command":"abort"}""")
      except FactoryError as e:
        dupErr = e.code == fecDuplicateKey
      doAssert dupErr

    # 5. Cross-project_id command_id uniqueness on MemoryRunStore & SqliteRunStore
    block crossProjectCommandIdConflict:
      let mem = newMemoryRunStore()
      let envA = CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "shared-cid-1",
        kind: "create_project",
        projectId: "proj-a",
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks"}
      )
      let envB = CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "shared-cid-1",
        kind: "create_project",
        projectId: "proj-b",
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks"}
      )
      let rA = project_command.executeCommand(mem, envA, baseReq("", tmp / "mem_art", "proj-a"))
      doAssert rA.ok
      let rB = project_command.executeCommand(mem, envB, baseReq("", tmp / "mem_art", "proj-b"))
      doAssert not rB.ok and rB.verdict == "command_conflict", rB.verdict
      doAssert rB.report{"code"}.getStr == $fecValidationFailed
      doAssert rB.report{"new_provider_calls"}.getInt == 0
      doAssert not mem.hasRun(projectRunId("proj-b"))

      let sqlPath = tmp / "cross_proj.sqlite"
      let sArt = tmp / "cross_art"
      createDir(sArt)
      let sA = executeCommand(sqlPath, envA, baseReq(sqlPath, sArt, "proj-a"))
      doAssert sA.ok
      let sB = executeCommand(sqlPath, envB, baseReq(sqlPath, sArt, "proj-b"))
      doAssert not sB.ok and sB.verdict == "command_conflict", sB.verdict
      doAssert sB.report{"code"}.getStr == $fecValidationFailed
      doAssert sB.report{"new_provider_calls"}.getInt == 0
      let sqlCheck = newSqliteRunStore(sqlPath)
      defer: sqlCheck.close()
      doAssert not sqlCheck.hasRun(projectRunId("proj-b"))
      var finishConflict = false
      try:
        sqlCheck.finishCommand(envB, %*{"ok": false})
      except FactoryError as e:
        finishConflict = e.code == fecValidationFailed
      doAssert finishConflict

    # 6. run / pause_after_step with expected_plan_version=0 on fresh non-existent project
    block runFreshExpectedPlanVersionZero:
      let storePath = tmp / "fresh_run_v0.sqlite"
      let artDir = tmp / "fresh_run_art"
      createDir(artDir)

      # Fresh project with expected_plan_version=1 -> stale_plan_version (0 provider calls)
      let rStale = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "fresh-run-stale",
        kind: "run",
        projectId: "fresh_stale",
        expectedPlanVersion: 1,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks"}
      ), baseReq(storePath, artDir, "fresh_stale"))
      doAssert not rStale.ok and rStale.verdict == "stale_plan_version"
      doAssert rStale.report{"code"}.getStr == $fecPlanVersionConflict
      doAssert rStale.report{"new_provider_calls"}.getInt == 0

      # Fresh project without objective & expected_plan_version=0 -> missing (not stale)
      let rMissing = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "fresh-run-missing",
        kind: "run",
        projectId: "fresh_missing",
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix}
      ), baseReq(storePath, artDir, "fresh_missing"))
      doAssert not rMissing.ok and rMissing.verdict == "missing", rMissing.verdict

      # Fresh project with objective & expected_plan_version=0 -> done
      var runReq = baseReq(storePath, artDir, "fresh_ok")
      runReq.worktree = tmp / "fresh_ok_wt"
      let rOk = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "fresh-run-ok",
        kind: "run",
        projectId: "fresh_ok",
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks", "refinement": "CSV"}
      ), runReq)
      doAssert rOk.ok and rOk.verdict == "done", rOk.verdict & " " & rOk.message

      # Fresh project pause_after_step with objective & expected_plan_version=0 -> paused_after_step
      var pasReq = baseReq(storePath, artDir, "fresh_pas")
      pasReq.worktree = tmp / "fresh_pas_wt"
      let rPas = executeCommand(storePath, CommandEnvelope(
        schema: CommandEnvelopeSchema,
        commandId: "fresh-pas-ok",
        kind: "pause_after_step",
        projectId: "fresh_pas",
        expectedPlanVersion: 0,
        hasExpectedPlanVersion: true,
        payload: %*{"cwd": fix, "objective": "Export tasks", "refinement": "CSV", "pause_after_step": true}
      ), pasReq)
      doAssert rPas.ok and rPas.verdict == "paused_after_step", rPas.verdict & " " & rPas.message

    # 7. Multi-threaded compose.executeCommand concurrent stress (artifactDir set)
    block multithreadedExecuteCommand:
      type ThreadCtx = object
        storePath: string
        artDir: string
        worktree: string
        pid: string
        cid: string
        okCount: ptr Atomic[int]
        errMsg: ptr string
      proc worker(ctx: ThreadCtx) {.thread, gcsafe.} =
        {.cast(gcsafe).}:
          try:
            var req = baseReq(ctx.storePath, ctx.artDir, ctx.pid)
            req.worktree = ctx.worktree
            let res = executeCommand(ctx.storePath, CommandEnvelope(
              schema: CommandEnvelopeSchema,
              commandId: ctx.cid,
              kind: "run",
              projectId: ctx.pid,
              expectedPlanVersion: 0,
              hasExpectedPlanVersion: true,
              payload: %*{"cwd": fix, "objective": "Export tasks", "refinement": "CSV"}
            ), req)
            if res.ok and res.verdict == "done":
              discard ctx.okCount[].fetchAdd(1)
            else:
              ctx.errMsg[] = res.verdict & ": " & res.message
          except CatchableError as e:
            ctx.errMsg[] = e.msg
      for round in 1 .. 5:
        var okCount: Atomic[int]
        okCount.store(0)
        var threads: array[4, Thread[ThreadCtx]]
        var errs: array[4, string]
        for i in 0 ..< 4:
          let art = tmp / ("mt_art_" & $round & "_" & $i)
          createDir(art)
          createThread(threads[i], worker, ThreadCtx(
            storePath: tmp / ("mt_" & $round & "_" & $i & ".sqlite"),
            artDir: art,
            worktree: tmp / ("mt_wt_" & $round & "_" & $i),
            pid: "mt_p_" & $round & "_" & $i,
            cid: "mt_c_" & $round & "_" & $i,
            okCount: addr okCount,
            errMsg: addr errs[i]
          ))
        joinThreads(threads)
        for i in 0 ..< 4:
          doAssert errs[i].len == 0, "round " & $round & " err: " & errs[i]
        doAssert okCount.load() == 4

    echo "test_command_envelope_events: ok"

main()
