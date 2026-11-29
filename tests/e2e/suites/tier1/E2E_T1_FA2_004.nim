import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA2-004",
  "tier": 1,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-07", "F-08"],
  "title": "CLI project revise command_id idempotency replays without new provider or API calls",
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
  let store = ctx.workdir / "idem.db"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")

    let askRes = driver.project(
      "ask", store,
      projectId = some("p1"), cwdPath = some(proj),
      objective = some("Export CSV"), route = some("api"),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "ask failed rc=" & $askRes.returncode)

    let rev1 = driver.project(
      "revise", store,
      projectId = some("p1"), cwdPath = some(proj),
      refinement = some("Quoted CSV"), route = some("api"),
      commandId = some("cmd-fa2-004"), expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(rev1.returncode == 0, "first revise failed rc=" & $rev1.returncode)
    if rev1.lastJson.isSome:
      let j1 = rev1.lastJson.get()
      t.check(jsonInt(j1, "to_version") == 2, "first revise to_version != 2")
      t.check(not jsonBool(j1, "replayed", true), "first revise replayed != false")
      t.check(jsonInt(j1, "new_provider_calls", -1) == 1, "first revise new_provider_calls != 1")
    else:
      t.check(false, "first revise emitted no JSON")

    let rev2 = driver.project(
      "revise", store,
      projectId = some("p1"), cwdPath = some(proj),
      refinement = some("Quoted CSV"), route = some("api"),
      commandId = some("cmd-fa2-004"), expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(rev2.returncode == 0, "replayed revise failed rc=" & $rev2.returncode)
    if rev2.lastJson.isSome:
      let j2 = rev2.lastJson.get()
      t.check(jsonInt(j2, "to_version") == 2, "replayed revise to_version != 2")
      t.check(jsonBool(j2, "replayed"), "replayed revise replayed != true")
      t.check(jsonInt(j2, "new_provider_calls", -1) == 0, "replayed revise new_provider_calls != 0")
      t.check(jsonInt(j2, "new_api_calls", -1) == 0, "replayed revise new_api_calls != 0")
    else:
      t.check(false, "replayed revise emitted no JSON")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
