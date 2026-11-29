import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA4-001",
  "tier": 2,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-08", "F-17"],
  "title": "Stale expected_plan_version rejected with HTTP 409 in Studio and exit 3 in CLI (zero provider calls)",
  "mode": "requires_studio",
  "requires_toolchains": ["nim", "gcc"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  let cliOpt = resolveCli(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let repo = ctx.workdir / "repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", repo)
  let store = ctx.workdir / "stale_both.db"
  let artDir = ensureWorkSubdir(ctx, "art")
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")

    let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
    try:
      discard sess.start(
        store = store,
        projectId = "p_stale_both",
        cwd = some(repo),
        route = "api",
        artifactDir = some(artDir),
        objective = "Export CSV",
        extraEnv = mockSrv.envOverrides(),
        startupTimeoutS = 15.0,
      )
      try:
        discard sess.postCommand("ask_plan", "c_ask", objective = some("Export CSV"))
        let r2 = sess.postCommand("revise_plan", "c_rev2", expectedPlanVersion = some(1), refinement = some("Quoted CSV"))
        t.check(r2.status == 200, "revise to v2 failed HTTP " & $r2.status)

        let rStale = sess.postCommand("revise_plan", "cmd-stale-st", expectedPlanVersion = some(1), refinement = some("Stale"))
        t.check(rStale.status == 409, "Studio stale expected 409, got " & $rStale.status)
        if rStale.jsonData.isSome:
          let js = rStale.jsonData.get()
          t.check(not jsonBool(js, "ok", true), "Studio stale ok != false")
          t.check(jsonStr(js, "verdict") == "stale_plan_version", "Studio stale verdict != stale_plan_version: " & jsonStr(js, "verdict"))
          t.check(jsonInt(js, "provider_calls_this_command", 0) == 0, "Studio stale provider_calls != 0")
          t.check(jsonInt(js, "current_plan_version") == 2, "Studio stale current_plan_version != 2")
      except StudioCrashError as exc:
        t.check(false, "StudioCrashError: " & exc.msg)
      except CatchableError as exc:
        t.check(false, "Studio error: " & exc.msg)
      finally:
        discard sess.stop()
    except CatchableError as exc:
      t.check(false, "Studio start error: " & exc.msg)

    let cStale = driver.project(
      "revise", store,
      projectId = some("p_stale_both"), cwdPath = some(repo),
      refinement = some("Stale CLI"), route = some("api"),
      commandId = some("cmd-stale-cli"), expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(cStale.returncode == 3, "CLI stale expected rc=3, got " & $cStale.returncode)
    if cStale.lastJson.isSome:
      let jc = cStale.lastJson.get()
      t.check(not jsonBool(jc, "ok", true), "CLI stale ok != false")
      t.check(jsonStr(jc, "verdict") == "stale_plan_version", "CLI stale verdict != stale_plan_version")
      t.check(jsonInt(jc, "provider_calls_this_command", 0) == 0, "CLI stale provider_calls != 0")
      t.check(jsonInt(jc, "current_plan_version") == 2, "CLI stale current_plan_version != 2")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
