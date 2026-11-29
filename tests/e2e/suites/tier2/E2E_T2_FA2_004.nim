import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA2-004",
  "tier": 2,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-07", "F-08"],
  "title": "CLI project revise with stale expected_plan_version fails with exit 3 and stale_plan_version",
  "mode": "requires_binary",
  "requires_toolchains": ["nim", "gcc"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let proj = ctx.workdir / "proj"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", proj)
  let store = ctx.workdir / "stale.db"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    let askRes = driver.project(
      "ask", store,
      projectId = some("p1"), cwdPath = some(proj),
      objective = some("Export CSV"), route = some("api"),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "ask failed")

    let revRes = driver.project(
      "revise", store,
      projectId = some("p1"), cwdPath = some(proj),
      refinement = some("Stale"), route = some("api"),
      commandId = some("cmd-stale"), expectedPlanVersion = some(99),
      env = mockSrv.envOverrides(),
    )
    t.check(revRes.returncode == 3, "stale revise expected rc=3, got " & $revRes.returncode)
    if revRes.lastJson.isSome:
      let j = revRes.lastJson.get()
      t.check(not jsonBool(j, "ok", true), "stale revise ok != false")
      t.check(jsonStr(j, "verdict") == "stale_plan_version", "expected stale_plan_version, got: " & jsonStr(j, "verdict"))
      t.check(jsonInt(j, "current_plan_version") == 1, "current_plan_version != 1")
      t.check(jsonInt(j, "to_version") == 1, "to_version != 1")
    else:
      t.check(false, "stale revise emitted no JSON")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
