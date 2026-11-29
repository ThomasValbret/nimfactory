import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA4-005",
  "tier": 2,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07", "F-08", "F-17"],
  "title": "Studio concurrent run commands: duplicate cmd_a returns 202 active, distinct cmd_b gets already_running",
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
  let repoDir = ensureWorkSubdir(ctx, "hello_repo")
  let artDir = ensureWorkSubdir(ctx, "art")
  let storePath = ctx.workdir / "studio_dup.db"
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  var stEnv = mockSrv.envOverrides()
  stEnv["NIMFACTORY_STUDIO_DEMO_DELAY_MS"] = "500"
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_dup",
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      objective = "Créer hello.py qui affiche bonjour.",
      extraEnv = stEnv,
      startupTimeoutS = 15.0,
    )
    try:
      let askRes = sess.postCommand("ask_plan", "cmd_ask_0", objective = some("Créer hello.py qui affiche bonjour."))
      t.check(askRes.status == 200, "ask_plan HTTP " & $askRes.status)

      let rA1 = sess.postCommand("run", "cmd_a")
      t.check(rA1.status == 202, "cmd_a 1st expected 202, got " & $rA1.status)

      let rA2 = sess.postCommand("run", "cmd_a")
      t.check(rA2.status == 202, "cmd_a duplicate expected 202, got " & $rA2.status)
      if rA2.jsonData.isSome:
        t.check(jsonStr(rA2.jsonData.get(), "status") == "active", "cmd_a duplicate status != active: " & $rA2.jsonData.get())

      let rB = sess.postCommand("run", "cmd_b")
      t.check(rB.status in [200, 202, 409], "cmd_b unexpected HTTP " & $rB.status)
      if rB.status == 202:
        let (okB, doneB, errB, _) = safeWaitCommandDone(sess, "cmd_b", timeoutS = 30.0)
        t.check(okB, "wait cmd_b failed: " & errB)
        if okB:
          t.check(jsonStr(doneB, "verdict") == "already_running", "cmd_b expected verdict=already_running, got: " & $doneB)
          t.check(jsonInt(doneB, "provider_calls_this_command", -1) == 0, "cmd_b provider_calls_this_command != 0")
      elif rB.jsonData.isSome:
        t.check(jsonStr(rB.jsonData.get(), "verdict") == "already_running", "cmd_b expected already_running")

      let (okA, doneA, errA, _) = safeWaitCommandDone(sess, "cmd_a", timeoutS = 30.0)
      t.check(okA, "wait cmd_a failed: " & errA)
      if okA:
        t.check(jsonStr(doneA, "status") == "done", "cmd_a status != done: " & $doneA)
    except StudioCrashError as exc:
      t.check(false, "StudioCrashError: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio error: " & exc.msg)
    finally:
      discard sess.stop()
  except CatchableError as exc:
    t.check(false, "Studio start error: " & exc.msg)
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
