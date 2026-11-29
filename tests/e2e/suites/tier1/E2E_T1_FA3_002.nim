import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA3-002",
  "tier": 1,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Studio write-enabled ask_plan -> run -> waitCommandDone reaches done with served_tree match",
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
  let treesDir = artDir / "trees"
  createDir(treesDir)
  let storePath = ctx.workdir / "studio.db"
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_hello",
      trees = some(treesDir),
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      objective = "Créer hello.py qui affiche bonjour.",
      extraEnv = mockSrv.envOverrides(),
      startupTimeoutS = 15.0,
    )
    try:
      let (ok0, snap0, err0, cr0) = safeGetSnapshot(sess)
      t.check(ok0 and not cr0, "initial snapshot failed: " & err0)
      if ok0:
        t.check(snap0.xStudioWrites, "X-Studio-Writes != 1")
        t.check(snap0.xStudioSources, "X-Studio-Sources != 1")

      let askRes = sess.postCommand("ask_plan", "cmd-st-ask-1", objective = some("Créer hello.py qui affiche bonjour."))
      t.check(askRes.status == 200, "ask_plan HTTP " & $askRes.status & " body=" & askRes.bodyText)

      let runRes = sess.postCommand("run", "cmd-st-run-1")
      t.check(runRes.status in [200, 202], "run HTTP " & $runRes.status & " body=" & runRes.bodyText)

      let (okDone, doneData, errDone, crDone) = safeWaitCommandDone(sess, "cmd-st-run-1", timeoutS = 30.0)
      t.check(okDone and not crDone, "waitCommandDone failed: " & errDone)
      if okDone:
        t.check(jsonStr(doneData, "status") == "done", "command status != done: " & $doneData)

      let (ok1, snap1, err1, cr1) = safeGetSnapshot(sess)
      t.check(ok1 and not cr1, "post-run snapshot failed: " & err1)
      if ok1:
        t.check(snap1.lastVerdict == "done", "lastVerdict != done: " & snap1.lastVerdict)
        t.check(snap1.steps.len >= 1, "steps empty")
        if snap1.steps.len >= 1:
          let st0 = snap1.steps[0]
          t.check(jsonBool(st0.getOrDefault("served_tree"), "matches_accepted"), "served_tree.matches_accepted != true: " & $st0)
    except StudioCrashError as exc:
      t.check(false, "StudioCrashError: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio error: " & exc.msg)
    finally:
      discard sess.stop()
  except StudioCrashError as exc:
    t.check(false, "Studio start crashed: " & exc.msg)
  except CatchableError as exc:
    t.check(false, "Studio start error: " & exc.msg)
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
