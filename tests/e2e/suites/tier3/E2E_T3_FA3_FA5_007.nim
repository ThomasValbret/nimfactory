import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA3-FA5-007",
  "tier": 3,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-13", "F-15", "F-17"],
  "title": "Pairwise FA3xFA5: Studio BrokerPort 500 error visibility and HostServices.confirm approval flow",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Verifies Studio surfaces BrokerPort http_500 failures honestly without marking done, and supports HostServices.confirm confirm_response command_id provenance."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let wsDir = ensureWorkSubdir(ctx, "ws_confirm")
  copyTreeRec(workspaceFixtureDir(ctx, "two_step_py"), wsDir)
  let storePath = ctx.workdir / "confirm.sqlite"
  let treesDir = ensureWorkSubdir(ctx, "trees")
  let artDir = ensureWorkSubdir(ctx, "artifacts")

  let mockSrv = newMockLlmServer().start()
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "confirm_tool_sequence.json"))
    mockSrv.setFaultMode("http_500")
    var started = false
    try:
      discard sess.start(
        store = storePath,
        projectId = "t3_confirm",
        trees = some(treesDir),
        cwd = some(wsDir),
        route = "api",
        artifactDir = some(artDir),
        objective = "Modify protected configuration with confirmation",
        extraEnv = mockSrv.envOverrides(),
        startupTimeoutS = 15.0,
      )
      started = true
    except StudioCrashError as exc:
      t.check(false, "Studio crashed on startup: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio failed to start: " & exc.msg)

    if started:
      # 1. Under http_500 fault, Studio must NOT report done
      let faultAsk = sess.postCommand(
        "ask_plan", "cmd-fault-ask",
        projectId = some("t3_confirm"),
        objective = some("Modify protected configuration"),
      )
      t.check(faultAsk.status != 200, "ask_plan succeeded despite http_500 fault: status=" & $faultAsk.status)
      let snapFault = safeGetSnapshot(sess)
      t.check(snapFault.ok, "snapshot failed during fault: " & snapFault.err)
      if snapFault.ok:
        t.check(snapFault.snap.lastVerdict != "done", "Studio falsely reported verdict=done after http_500")

      # 2. Clear fault and run confirm-gated workflow
      mockSrv.setFaultMode("none")
      let okAsk = sess.postCommand(
        "ask_plan", "cmd-ok-ask",
        projectId = some("t3_confirm"),
        objective = some("Update STATUS in src/app.py with explicit confirmation"),
      )
      t.check(okAsk.status == 200, "ask_plan failed after fault cleared: status=" & $okAsk.status)

      let runRes = sess.postCommand("run", "cmd-ok-run", projectId = some("t3_confirm"))
      t.check(runRes.status in [200, 202], "run status=" & $runRes.status)
      if runRes.status == 202:
        discard safeWaitCommandDone(sess, "cmd-ok-run", timeoutS = 30.0)

      # 3. Exercise confirm_response CommandEnvelope via POST /api/command
      let confirmPayload = %*{
        "command": "confirm_response",
        "command_id": "cmd-confirm-approve-1",
        "project_id": "t3_confirm",
        "confirm_id": "confirm-step-1",
        "approved": true,
      }
      var hdrs = initTable[string, string]()
      hdrs["Content-Type"] = "application/json"
      let confProbe = safeProbeRaw(sess, "POST", "/api/command", body = some($confirmPayload), headers = hdrs)
      t.check(confProbe.ok and not confProbe.crashed, "confirm_response probe crashed/errored: " & confProbe.err)
      if confProbe.ok:
        t.check(confProbe.res.status in [200, 202],
          "confirm_response expected 200/202, got " & $confProbe.res.status & " body=" & confProbe.res.bodyText)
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
