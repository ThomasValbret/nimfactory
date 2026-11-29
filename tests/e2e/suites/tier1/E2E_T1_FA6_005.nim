import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA6-005",
  "tier": 1,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-08", "F-16"],
  "title": "Replayed project revise accounts zero new_provider_calls and zero new_api_calls while preserving historical_provider_calls",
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
  let store = ctx.workdir / "tel_idem.db"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")

    let askRes = driver.project("ask", store, projectId = some("p_tel"), cwdPath = some(proj), objective = some("Export CSV"), route = some("api"), env = mockSrv.envOverrides())
    t.check(askRes.returncode == 0, "ask failed")

    let rev1 = driver.project("revise", store, projectId = some("p_tel"), cwdPath = some(proj), refinement = some("Quoted CSV"), route = some("api"), commandId = some("cid-fa6-5"), expectedPlanVersion = some(1), env = mockSrv.envOverrides())
    t.check(rev1.returncode == 0, "revise 1 failed")

    let rev2 = driver.project("revise", store, projectId = some("p_tel"), cwdPath = some(proj), refinement = some("Quoted CSV"), route = some("api"), commandId = some("cid-fa6-5"), expectedPlanVersion = some(1), env = mockSrv.envOverrides())
    t.check(rev2.returncode == 0, "revise replay failed")
    if rev2.lastJson.isSome:
      let j = rev2.lastJson.get()
      t.check(jsonBool(j, "replayed"), "replayed != true")
      t.check(jsonInt(j, "historical_provider_calls", -1) == 1, "historical_provider_calls != 1")
      t.check(jsonInt(j, "historical_api_calls", -1) == 1, "historical_api_calls != 1")
      t.check(jsonInt(j, "new_provider_calls", -1) == 0, "new_provider_calls != 0")
      t.check(jsonInt(j, "new_api_calls", -1) == 0, "new_api_calls != 0")
    else:
      t.check(false, "replay emitted no JSON")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
