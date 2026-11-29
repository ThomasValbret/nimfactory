import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA1-005",
  "tier": 1,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-12"],
  "title": "Ambiguous anchor recovery succeeds via --inject-recovery and selective proof retention keeps add_csv_helpers",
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
  let repoDir = ctx.workdir / "demo_repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", repoDir)
  let storePath = ctx.workdir / "demo_rec.db"
  let artDir = ctx.workdir / "art"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")
    mockSrv.enqueueFile(injDir / "step_ambiguous_else.json")
    mockSrv.enqueueFile(injDir / "step_helpers.json")
    mockSrv.enqueueFile(injDir / "plan_revise_postconditions.json")

    let askRes = driver.project(
      "ask", storePath,
      projectId = some("p_rec"), cwdPath = some(repoDir),
      objective = some("Export CSV"), route = some("api"),
      artifactDir = some(artDir),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "ask failed")

    let rev1 = driver.project(
      "revise", storePath,
      projectId = some("p_rec"), cwdPath = some(repoDir),
      refinement = some("Two step CSV"), route = some("api"),
      artifactDir = some(artDir),
      expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(rev1.returncode == 0, "revise v2 failed")

    let stepRes = driver.run(
      [
        "project", "step",
        "--store", storePath,
        "--project-id", "p_rec",
        "--cwd", repoDir,
        "--artifact-dir", artDir,
        "--worktree", ctx.workdir / "wt_step1",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    t.check(stepRes.returncode == 0, "step recovery failed rc=" & $stepRes.returncode & " err=" & stepRes.stderrRaw)
    if stepRes.lastJson.isSome:
      let j = stepRes.lastJson.get()
      t.check(jsonBool(j, "ok"), "step ok != true")
      t.check(jsonBool(j, "via_recovery"), "via_recovery != true")
      t.check(jsonStr(j, "recovery_reason") == "anchor_ambiguous", "recovery_reason != anchor_ambiguous: " & jsonStr(j, "recovery_reason"))
      t.check(jsonInt(j, "provider_calls_this_command", -1) == 2, "provider_calls_this_command != 2")
      t.check(jsonInt(j, "api_calls_this_command", -1) == 2, "api_calls_this_command != 2")
    else:
      t.check(false, "step emitted no JSON")

    let rev2 = driver.project(
      "revise", storePath,
      projectId = some("p_rec"), cwdPath = some(repoDir),
      refinement = some("Keep postcondition compile for add_csv_helpers"),
      route = some("api"),
      artifactDir = some(artDir),
      expectedPlanVersion = some(2),
      env = mockSrv.envOverrides(),
    )
    t.check(rev2.returncode == 0, "revise postconditions failed rc=" & $rev2.returncode)
    if rev2.lastJson.isSome:
      let j2 = rev2.lastJson.get()
      var kept = false
      for item in j2.getOrDefault("proof_kept").getElems():
        if item.kind == JString and item.getStr() == "add_csv_helpers":
          kept = true
        elif item.kind == JObject and jsonStr(item, "id") == "add_csv_helpers":
          kept = true
      t.check(kept, "add_csv_helpers missing from proof_kept: " & $j2.getOrDefault("proof_kept"))
  finally:
    mockSrv.destroy()

  let snapRes = driver.project("snapshot", storePath, projectId = some("p_rec"))
  if snapRes.lastJson.isSome:
    var stepDone = false
    for st in snapRes.lastJson.get().getOrDefault("steps").getElems():
      if jsonStr(st, "id") == "add_csv_helpers" and jsonStr(st, "status") == "done":
        stepDone = true
    t.check(stepDone, "add_csv_helpers did not stay done after compatible revise")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
