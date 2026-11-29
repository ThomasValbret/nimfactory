import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA4-008",
  "tier": 4,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07", "F-12", "F-13", "F-16", "F-17"],
  "title": "Workload T4-08: Real-API Industrial Multi-Workflow & Studio Control",
  "mode": "real_api",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 300,
  "expected": {
    "estimated_max_micro_usd": 2000000,
    "max_cost_eur": "2.00"
  },
  "description": "Double-locked real-API workload driving StudioSession and CLI multi-step ask_plan, pause_after_step, revise_plan, resume, idempotent replay, and accurate TelemetryRecord."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  let (ready, reason) = checkAnyRealApiKey(ctx)
  if not ready:
    return failOutcome(ctx, "Real-API gate check failed: " & reason)

  var t = initCheckTracker()
  let wsDir = ensureWorkSubdir(ctx, "real_studio_mwf")
  copyTreeRec(workspaceFixtureDir(ctx, "two_step_py"), wsDir)
  let storePath = ctx.workdir / "real_studio.sqlite"
  let treesDir = ensureWorkSubdir(ctx, "trees")
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  var apiEnv = buildRealApiEnv(ctx)
  apiEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = ""
  if apiEnv.getOrDefault("GEMINI_API_KEY", "").strip().len > 0 and
     apiEnv.getOrDefault("NIMFACTORY_PROVIDER", "").strip().len == 0:
    apiEnv["NIMFACTORY_PROVIDER"] = "gemini"
  var sw = initStopwatch()
  sw.start()
  var snapRawOpt = none(JsonNode)

  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    var started = false
    try:
      discard sess.start(
        store = storePath,
        projectId = "real_studio_wf",
        trees = some(treesDir),
        cwd = some(wsDir),
        route = "api",
        artifactDir = some(artDir),
        objective = "Update src/app.py STATUS to approved and keep unit tests green",
        extraEnv = apiEnv,
        startupTimeoutS = 15.0,
      )
      started = true
    except StudioCrashError as exc:
      t.check(false, "Studio crashed on startup: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio failed to start: " & exc.msg)

    if started:
      let askRes = sess.postCommand(
        "ask_plan", "cmd-real-st-ask",
        projectId = some("real_studio_wf"),
        objective = some("Update src/app.py STATUS to approved and preserve format_greeting"),
      )
      let askSnippet = redactSecrets(askRes.bodyText[0 ..< min(240, askRes.bodyText.len)])
      t.check(askRes.status == 200, "Real-API ask_plan status=" & $askRes.status & " body=" & askSnippet)

      # Replay check (0 new API calls)
      let replayRes = sess.postCommand(
        "ask_plan", "cmd-real-st-ask",
        projectId = some("real_studio_wf"),
        objective = some("Update src/app.py STATUS to approved and preserve format_greeting"),
      )
      t.check(replayRes.status == 200, "Real-API ask_plan replay status=" & $replayRes.status)
      if replayRes.jsonData.isSome:
        let rj = replayRes.jsonData.get()
        t.check(jsonBool(rj, "replayed"), "replay missing replayed=true")
        t.check(jsonInt(rj, "new_api_calls", -1) == 0, "replay new_api_calls != 0")

      let pauseRes = sess.postCommand(
        "pause_after_step", "cmd-real-st-pause",
        projectId = some("real_studio_wf"),
        pauseAfterStep = true,
        maxSteps = some(1),
      )
      t.check(pauseRes.status in [200, 202], "Real-API pause_after_step status=" & $pauseRes.status)
      if pauseRes.status == 202:
        let doneP = safeWaitCommandDone(sess, "cmd-real-st-pause", timeoutS = 90.0)
        t.check(doneP.ok, "pause_after_step failed: " & doneP.err)

      let revRes = sess.postCommand(
        "revise_plan", "cmd-real-st-rev",
        projectId = some("real_studio_wf"),
        expectedPlanVersion = some(1),
        refinement = some("Ensure format_greeting unit test passes cleanly"),
      )
      t.check(revRes.status == 200, "Real-API revise_plan status=" & $revRes.status)

      let resCmd = sess.postCommand("resume", "cmd-real-st-resume", projectId = some("real_studio_wf"))
      t.check(resCmd.status in [200, 202], "Real-API resume status=" & $resCmd.status)
      if resCmd.status == 202:
        let doneR = safeWaitCommandDone(sess, "cmd-real-st-resume", timeoutS = 120.0)
        t.check(doneR.ok, "resume failed: " & doneR.err)

      let snapRes = safeGetSnapshot(sess)
      t.check(snapRes.ok, "snapshot failed: " & snapRes.err)
      if snapRes.ok:
        t.check(snapRes.snap.currentPlanVersion >= 2, "expected plan_version >= 2")
        t.check(snapRes.snap.raw.hasKey("usage_by_role"), "Studio snapshot missing usage_by_role")
        if snapRes.snap.raw.hasKey("usage_by_role"):
          let roleUsage = snapRes.snap.raw["usage_by_role"]
          if roleUsage.kind == JObject and roleUsage.hasKey("_total"):
            let totCheck = verifyUsageByRoleTotal(roleUsage)
            t.check(totCheck.ok, "usage_by_role _total mismatch: " & totCheck.mismatches.join(", "))
        snapRawOpt = some(snapRes.snap.raw)
  except StudioCrashError as exc:
    t.check(false, "StudioCrashError (segfault=" & $exc.isSegfault & "): " & exc.msg)
  except CatchableError as exc:
    t.check(false, "Studio exception: " & exc.msg)
  finally:
    discard sess.stop()

  t.check(not sess.crashed, "Studio session crashed")
  let wallMs = sw.stop()
  let tel =
    if snapRawOpt.isSome:
      extractTelemetryFromNdjson([snapRawOpt.get()], wallClockMs = wallMs)
    else:
      initTelemetryRecord(wallClockMs = wallMs)
  t.check(tel.totalTokens > 0, "Real-API Studio telemetry totalTokens must be > 0")
  t.check(tel.accountingKind != "none", "Real-API Studio telemetry accountingKind must not be none")
  trackerToOutcome(ctx, t, telemetry = tel)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
