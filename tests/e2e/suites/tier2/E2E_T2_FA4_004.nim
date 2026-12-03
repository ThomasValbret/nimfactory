import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA4-004",
  "tier": 2,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-11", "F-12"],
  "title": "Occupied --worktree refused (worktree_refused) and blocked revise_plan_needed refuses step with zero provider calls",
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
  let store = ctx.workdir / "refuse.db"
  let artDir = ctx.workdir / "art"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")
    mockSrv.setRoleRuleFile("Réalise cette étape dans le mandat", injDir / "step_helpers.json")

    discard driver.project("ask", store, projectId = some("p_ref"), cwdPath = some(repo), objective = some("Export CSV"), route = some("api"), artifactDir = some(artDir), env = mockSrv.envOverrides())
    discard driver.project("revise", store, projectId = some("p_ref"), cwdPath = some(repo), refinement = some("Quoted CSV"), route = some("api"), artifactDir = some(artDir), expectedPlanVersion = some(1), env = mockSrv.envOverrides())

    # (a) Occupied worktree
    let busyWt = ensureWorkSubdir(ctx, "busy_wt")
    writeFile(busyWt / "existing.txt", "keep-me-intact\n")
    let busyRes = driver.project(
      "step", store,
      projectId = some("p_ref"), cwdPath = some(repo),
      artifactDir = some(artDir), worktree = some(busyWt),
      route = some("api"), env = mockSrv.envOverrides(),
    )
    t.check(busyRes.returncode != 0, "occupied worktree unexpectedly exited 0")
    if busyRes.lastJson.isSome:
      let j = busyRes.lastJson.get()
      t.check(not jsonBool(j, "ok", true), "occupied worktree ok != false")
      t.check(jsonStr(j, "verdict") == "apply_failed", "expected apply_failed, got: " & jsonStr(j, "verdict"))
      t.check(jsonStr(j, "refuse_code") == "worktree_refused", "expected worktree_refused, got: " & jsonStr(j, "refuse_code"))
    t.check(readFile(busyWt / "existing.txt") == "keep-me-intact\n", "busy_wt/existing.txt was modified")

    # (b) Trigger revise_plan_needed, then verify next step refuses with zero provider calls
    mockSrv.reset()
    mockSrv.enqueueFile(injDir / "step_multi_proposal.json")
    mockSrv.enqueueFile(injDir / "step_recovery_revise_plan.json")
    let trigRes = driver.run(
      [
        "project", "step",
        "--store", store,
        "--project-id", "p_ref",
        "--cwd", repo,
        "--artifact-dir", artDir,
        "--worktree", ctx.workdir / "wt_trig",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    t.check(trigRes.lastJson.isSome and jsonStr(trigRes.lastJson.get(), "verdict") == "revise_plan_needed", "expected revise_plan_needed")

    let blockedStep = driver.project(
      "step", store,
      projectId = some("p_ref"), cwdPath = some(repo),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_blk"),
      route = some("api"), env = mockSrv.envOverrides(),
    )
    t.check(blockedStep.returncode != 0, "blocked step unexpectedly exited 0")
    if blockedStep.lastJson.isSome:
      let jb = blockedStep.lastJson.get()
      t.check(jsonStr(jb, "verdict") == "revise_plan_needed", "expected revise_plan_needed, got: " & jsonStr(jb, "verdict"))
      t.check(jsonInt(jb, "provider_calls_this_command", -1) == 0, "blocked step provider_calls_this_command != 0")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
