import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA3-FA6-008",
  "tier": 3,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-16", "F-17"],
  "title": "Pairwise FA3xFA6: Studio command_id replay makes zero new LLM calls and snapshot tracks micro-USD telemetry",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Verifies Studio POST/GET /api/command idempotent replay produces replayed=true, new_provider_calls=0, and accurate integer micro-USD cost projection."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let wsDir = ensureWorkSubdir(ctx, "ws_studio_tel")
  copyFile(recipePath(ctx, "python_cli_recipe_v02.json"), wsDir / "recipe.json")
  writeProjectFile(wsDir, "AGENTS.md", "# Python CLI\nStdlib only.\n")
  writeProjectFile(wsDir, "src/main.py", "# PLACEHOLDER_PY_MAIN\n")
  writeProjectFile(wsDir, "tests/test_main.py", "import unittest\nclass T(unittest.TestCase):\n    def test_init(self): self.assertTrue(True)\n")

  let storePath = ctx.workdir / "studio_tel.sqlite"
  let treesDir = ensureWorkSubdir(ctx, "trees")
  let artDir = ensureWorkSubdir(ctx, "artifacts")

  let mockSrv = newMockLlmServer().start()
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "py_app_sequence.json"))
    var started = false
    try:
      discard sess.start(
        store = storePath,
        projectId = "t3_studio_tel",
        trees = some(treesDir),
        cwd = some(wsDir),
        route = "api",
        artifactDir = some(artDir),
        objective = "Build Python stats CLI",
        extraEnv = mockSrv.envOverrides(),
        startupTimeoutS = 15.0,
      )
      started = true
    except StudioCrashError as exc:
      t.check(false, "Studio crashed on startup: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio failed to start: " & exc.msg)

    if started:
      let askRes = sess.postCommand(
        "ask_plan", "cmd-tel-ask-1",
        projectId = some("t3_studio_tel"),
        objective = some("Build Python CLI JSON stats utility"),
      )
      t.check(askRes.status == 200, "ask_plan status=" & $askRes.status & " body=" & askRes.bodyText)
      let callsAfterAsk = mockSrv.callCount()
      t.check(callsAfterAsk > 0, "ask_plan did not call MockLlmServer")

      # Replay identical command_id via POST /api/command
      let replayPost = sess.postCommand(
        "ask_plan", "cmd-tel-ask-1",
        projectId = some("t3_studio_tel"),
        objective = some("Build Python CLI JSON stats utility"),
      )
      t.check(replayPost.status == 200, "replay POST status=" & $replayPost.status)
      t.check(mockSrv.callCount() == callsAfterAsk, "POST replay incremented MockLlmServer callCount")
      if replayPost.jsonData.isSome:
        let rj = replayPost.jsonData.get()
        t.check(jsonBool(rj, "replayed"), "replay missing replayed=true")
        t.check(jsonInt(rj, "new_provider_calls", -1) == 0, "replay new_provider_calls != 0")
        t.check(jsonInt(rj, "new_api_calls", -1) == 0, "replay new_api_calls != 0")

      # Replay via GET /api/command?id=...
      let replayGet = sess.getCommand("cmd-tel-ask-1")
      t.check(replayGet.status == 200, "GET /api/command replay status=" & $replayGet.status)
      t.check(mockSrv.callCount() == callsAfterAsk, "GET replay incremented MockLlmServer callCount")

      let runRes = sess.postCommand("run", "cmd-tel-run-1", projectId = some("t3_studio_tel"))
      t.check(runRes.status in [200, 202], "run status=" & $runRes.status)
      if runRes.status == 202:
        let doneRun = safeWaitCommandDone(sess, "cmd-tel-run-1", timeoutS = 40.0)
        t.check(doneRun.ok, "run command did not finish: " & doneRun.err)

      let snapRes = safeGetSnapshot(sess)
      t.check(snapRes.ok, "snapshot failed: " & snapRes.err)
      if snapRes.ok:
        let raw = snapRes.snap.raw
        t.check(raw.hasKey("cost"), "snapshot missing cost object")
        if raw.hasKey("cost") and raw["cost"].kind == JObject:
          let costObj = raw["cost"]
          let hasMicroStr =
            (costObj.hasKey("cost_microusd") and costObj["cost_microusd"].kind == JString) or
            (costObj.hasKey("cost_micro_usd") and costObj["cost_micro_usd"].kind == JString)
          t.check(hasMicroStr, "snapshot cost missing integer micro-USD string: " & $costObj)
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
