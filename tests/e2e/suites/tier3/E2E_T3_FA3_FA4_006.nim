import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA3-FA4-006",
  "tier": 3,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-12", "F-17"],
  "title": "Pairwise FA3xFA4: Studio pause_after_step, revise_plan with expected_plan_version, stale 409, and resume",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Drives StudioSession through ask_plan, pause_after_step, optimistic revise_plan, stale version 409 rejection, and resume without SIGSEGV."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let wsDir = ensureWorkSubdir(ctx, "ws_studio_mwf")
  copyTreeRec(workspaceFixtureDir(ctx, "industrial_suite"), wsDir)
  let storePath = ctx.workdir / "studio_mwf.sqlite"
  let treesDir = ensureWorkSubdir(ctx, "trees")
  let artDir = ensureWorkSubdir(ctx, "artifacts")

  let mockSrv = newMockLlmServer().start()
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "industrial_multi_wf.json"))
    var started = false
    try:
      discard sess.start(
        store = storePath,
        projectId = "t3_studio_mwf",
        trees = some(treesDir),
        cwd = some(wsDir),
        route = "api",
        artifactDir = some(artDir),
        objective = "Coordinate industrial schema and gateway pipeline",
        extraEnv = mockSrv.envOverrides(),
        startupTimeoutS = 15.0,
      )
      started = true
    except StudioCrashError as exc:
      t.check(false, "Studio crashed on startup: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio failed to start: " & exc.msg)

    if started:
      let spa = sess.verifySpaShellAndAssets()
      t.check(jsonInt(spa, "root_status") == 200, "GET / != 200")
      t.check(spa["missing_ids"].len == 0, "SPA missing IDs: " & $spa["missing_ids"])

      let askRes = sess.postCommand(
        "ask_plan", "cmd-st-ask-1",
        projectId = some("t3_studio_mwf"),
        objective = some("Initialize schema and gateway pipeline"),
      )
      t.check(askRes.status == 200, "ask_plan status=" & $askRes.status & " body=" & askRes.bodyText)

      let pauseRes = sess.postCommand(
        "pause_after_step", "cmd-st-pause-1",
        projectId = some("t3_studio_mwf"),
        pauseAfterStep = true,
        maxSteps = some(1),
      )
      t.check(pauseRes.status in [200, 202], "pause_after_step status=" & $pauseRes.status)
      if pauseRes.status == 202:
        let donePause = safeWaitCommandDone(sess, "cmd-st-pause-1", timeoutS = 35.0)
        t.check(donePause.ok, "pause_after_step did not finish: " & donePause.err)

      # Negative stale expected_plan_version -> 409
      let staleRev = sess.postCommand(
        "revise_plan", "cmd-st-rev-stale",
        projectId = some("t3_studio_mwf"),
        expectedPlanVersion = some(999),
        refinement = some("Stale revision"),
      )
      t.check(staleRev.status == 409, "stale revise_plan expected 409, got " & $staleRev.status)

      # Valid revise_plan v1 -> v2
      let revRes = sess.postCommand(
        "revise_plan", "cmd-st-rev-1",
        projectId = some("t3_studio_mwf"),
        expectedPlanVersion = some(1),
        refinement = some("Enable tax validation in ingest_parser while preserving schema_init"),
      )
      t.check(revRes.status == 200, "revise_plan status=" & $revRes.status & " body=" & revRes.bodyText)
      if revRes.jsonData.isSome:
        let rj = revRes.jsonData.get()
        t.check(rj.hasKey("proof_kept"), "revise receipt missing proof_kept")

      let resCmd = sess.postCommand("resume", "cmd-st-resume-1", projectId = some("t3_studio_mwf"))
      t.check(resCmd.status in [200, 202], "resume status=" & $resCmd.status)
      if resCmd.status == 202:
        let doneRes = safeWaitCommandDone(sess, "cmd-st-resume-1", timeoutS = 35.0)
        t.check(doneRes.ok, "resume did not finish: " & doneRes.err)

      let snapRes = safeGetSnapshot(sess)
      t.check(snapRes.ok, "GET /api/snapshot failed: " & snapRes.err)
      if snapRes.ok:
        t.check(snapRes.snap.currentPlanVersion >= 2, "expected plan version >= 2, got " & $snapRes.snap.currentPlanVersion)
        t.check(snapRes.snap.steps.len > 0, "snapshot steps empty")
  except StudioCrashError as exc:
    t.check(false, "StudioCrashError (segfault=" & $exc.isSegfault & "): " & exc.msg)
  except CatchableError as exc:
    t.check(false, "Studio exception: " & exc.msg)
  finally:
    discard sess.stop()
    mockSrv.destroy()

  t.check(not sess.crashed, "Studio session crashed")
  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
