import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA4-002",
  "tier": 1,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-08", "F-17"],
  "title": "Workflow pause-after-step halts after step 1 and resume completes step 2 to done",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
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
  let repo = ctx.workdir / "linked"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "linked_two_files", repo)
  let store = ctx.workdir / "pause.db"
  let artDir = ctx.workdir / "art"
  let injDir = ctx.repoRoot / "fixtures" / "linked_two_files" / "inject"

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(injDir)
    let pauseRun = driver.project(
      "run", store,
      projectId = some("p_pause"), cwdPath = some(repo),
      objective = some("Renommer greeting en formal_greeting et câbler main.py"),
      route = some("api"),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_pause"),
      commandId = some("c_pause"), pauseAfterStep = true,
      env = mockSrv.envOverrides(),
    )
    t.check(pauseRun.returncode == 0, "pause-after-step failed rc=" & $pauseRun.returncode)
    if pauseRun.lastJson.isSome:
      let jp = pauseRun.lastJson.get()
      t.check(jsonBool(jp, "ok"), "pause ok != true")
      t.check(jsonStr(jp, "verdict") == "paused_after_step", "expected paused_after_step, got: " & jsonStr(jp, "verdict"))
      t.check(jsonStr(jp, "paused_after_step") == "update_greet", "expected paused_after_step=update_greet, got: " & jsonStr(jp, "paused_after_step"))
    else:
      t.check(false, "pauseRun emitted no JSON")

    let snapMid = driver.project("snapshot", store, projectId = some("p_pause"))
    if snapMid.lastJson.isSome:
      let steps = snapMid.lastJson.get().getOrDefault("steps")
      t.check(steps.len == 2, "expected 2 steps")
      if steps.len == 2:
        t.check(jsonStr(steps[0], "status") == "done", "step 1 status != done")
        t.check(jsonStr(steps[1], "status") == "pending", "step 2 status != pending")

    let resRun = driver.project(
      "resume", store,
      projectId = some("p_pause"), cwdPath = some(repo),
      route = some("api"),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_res"),
      commandId = some("c_res"),
      execute = true,
      env = mockSrv.envOverrides(),
    )
    t.check(resRun.returncode == 0, "resume failed rc=" & $resRun.returncode)
    if resRun.lastJson.isSome:
      let jr = resRun.lastJson.get()
      t.check(jsonBool(jr, "ok"), "resume ok != true")
      t.check(jsonStr(jr, "verdict") == "done", "resume verdict != done: " & jsonStr(jr, "verdict"))
  finally:
    mockSrv.destroy()

  let snapEnd = driver.project("snapshot", store, projectId = some("p_pause"))
  if snapEnd.lastJson.isSome:
    let steps = snapEnd.lastJson.get().getOrDefault("steps")
    if steps.len == 2:
      t.check(jsonStr(steps[1], "status") == "done", "step 2 status != done after resume")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
