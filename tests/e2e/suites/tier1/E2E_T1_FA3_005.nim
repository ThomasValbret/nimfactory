import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA3-005",
  "tier": 1,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Studio concurrent GET /api/snapshot polling during pause_after_step and resume completes with zero SIGSEGV",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let repoDir = ctx.workdir / "linked_repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "linked_two_files", repoDir)
  let artDir = ensureWorkSubdir(ctx, "art")
  let storePath = ctx.workdir / "studio_conc.db"
  let injDir = ctx.repoRoot / "fixtures" / "linked_two_files" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  var stEnv = mockSrv.envOverrides()
  stEnv["NIMFACTORY_STUDIO_DEMO_DELAY_MS"] = "150"
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_conc",
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      objective = "Renommer greeting en formal_greeting et câbler main.py",
      extraEnv = stEnv,
      startupTimeoutS = 15.0,
    )
    try:
      let askRes = sess.postCommand("ask_plan", "cmd-c-ask", objective = some("Renommer greeting en formal_greeting"))
      t.check(askRes.status == 200, "ask_plan HTTP " & $askRes.status)

      let pauseRes = sess.postCommand("pause_after_step", "cmd-c-pause", pauseAfterStep = true)
      t.check(pauseRes.status in [200, 202], "pause_after_step HTTP " & $pauseRes.status)

      # Rapidly poll GET /api/snapshot while background worker runs
      for i in 0 ..< 8:
        let (okS, snap, errS, crS) = safeGetSnapshot(sess)
        t.check(okS and not crS, "snapshot poll #" & $i & " during pause_after_step failed: " & errS)
        if not okS or crS:
          break
        sleep(35)

      let (okP, _, errP, crP) = safeWaitCommandDone(sess, "cmd-c-pause", timeoutS = 30.0)
      t.check(okP and not crP, "wait pause_after_step failed: " & errP)

      let resCmd = sess.postCommand("resume", "cmd-c-resume")
      t.check(resCmd.status in [200, 202], "resume HTTP " & $resCmd.status)

      for i in 0 ..< 8:
        let (okS, snap, errS, crS) = safeGetSnapshot(sess)
        t.check(okS and not crS, "snapshot poll #" & $i & " during resume failed: " & errS)
        if not okS or crS:
          break
        sleep(35)

      let (okR, doneR, errR, crR) = safeWaitCommandDone(sess, "cmd-c-resume", timeoutS = 30.0)
      t.check(okR and not crR, "wait resume failed: " & errR)
      if okR:
        t.check(jsonStr(doneR, "status") == "done", "resume command status != done: " & $doneR)

      let (okFin, snapFin, errFin, crFin) = safeGetSnapshot(sess)
      t.check(okFin and not crFin, "final snapshot failed: " & errFin)
      t.check(not sess.crashed, "Studio crashed during polling")
      if okFin:
        t.check(snapFin.schema == StudioSchema, "final snapshot schema invalid")
    except StudioCrashError as exc:
      t.check(false, "StudioCrashError (segfault=" & $exc.isSegfault & "): " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio error: " & exc.msg)
    finally:
      let stopRc = sess.stop()
      t.check(stopRc.isSome and stopRc.get() in [0, 143], "Studio abnormal stop rc=" & $stopRc & " stderr=" & sess.lastStderr)
  except StudioCrashError as exc:
    t.check(false, "Studio start crashed: " & exc.msg)
  except CatchableError as exc:
    t.check(false, "Studio start error: " & exc.msg)
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
