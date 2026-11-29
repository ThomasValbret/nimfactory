import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA4-005",
  "tier": 1,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-12"],
  "title": "Selective proof invalidation keeps compatible proof and drops proof on expanded criteria",
  "mode": "requires_binary",
  "requires_toolchains": ["nim", "gcc"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let repo = ctx.workdir / "repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", repo)
  let store = ctx.workdir / "sel.db"
  let artDir = ctx.workdir / "art"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")
    mockSrv.enqueueFile(injDir / "step_helpers.json")
    mockSrv.enqueueFile(injDir / "plan_revise_postconditions.json")
    mockSrv.enqueueFile(injDir / "plan_revise_add_export_criteria.json")

    discard driver.project("ask", store, projectId = some("p_sel"), cwdPath = some(repo), objective = some("Export CSV"), route = some("api"), artifactDir = some(artDir), env = mockSrv.envOverrides())
    discard driver.project("revise", store, projectId = some("p_sel"), cwdPath = some(repo), refinement = some("Quoted CSV"), route = some("api"), artifactDir = some(artDir), expectedPlanVersion = some(1), env = mockSrv.envOverrides())

    let pauseRun = driver.project(
      "run", store,
      projectId = some("p_sel"), cwdPath = some(repo),
      route = some("api"),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_s1"),
      commandId = some("c_s1"), pauseAfterStep = true,
      env = mockSrv.envOverrides(),
    )
    t.check(pauseRun.returncode == 0, "step 1 pause run failed")

    # (a) Compatible postconditions -> proof_kept retains add_csv_helpers
    let revKeep = driver.project(
      "revise", store,
      projectId = some("p_sel"), cwdPath = some(repo),
      refinement = some("Keep postconditions"), route = some("api"),
      artifactDir = some(artDir), expectedPlanVersion = some(2),
      env = mockSrv.envOverrides(),
    )
    t.check(revKeep.returncode == 0, "revise postconditions failed rc=" & $revKeep.returncode)
    if revKeep.lastJson.isSome:
      var kept = false
      for x in revKeep.lastJson.get().getOrDefault("proof_kept").getElems():
        if (x.kind == JString and x.getStr() == "add_csv_helpers") or (x.kind == JObject and jsonStr(x, "id") == "add_csv_helpers"):
          kept = true
      t.check(kept, "add_csv_helpers not in proof_kept")

    # (b) Expanded criteria -> proof_dropped drops add_csv_helpers with proof_does_not_cover_criteria
    let revDrop = driver.project(
      "revise", store,
      projectId = some("p_sel"), cwdPath = some(repo),
      refinement = some("Add export criteria to helpers"), route = some("api"),
      artifactDir = some(artDir), expectedPlanVersion = some(3),
      env = mockSrv.envOverrides(),
    )
    t.check(revDrop.returncode == 0, "revise add_export_criteria failed rc=" & $revDrop.returncode)
    if revDrop.lastJson.isSome:
      var droppedWithReason = false
      for x in revDrop.lastJson.get().getOrDefault("proof_dropped").getElems():
        if x.kind == JObject and jsonStr(x, "id") == "add_csv_helpers" and jsonStr(x, "reason") == "proof_does_not_cover_criteria":
          droppedWithReason = true
      t.check(droppedWithReason, "add_csv_helpers missing proof_does_not_cover_criteria in proof_dropped: " & $revDrop.lastJson.get().getOrDefault("proof_dropped"))
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
