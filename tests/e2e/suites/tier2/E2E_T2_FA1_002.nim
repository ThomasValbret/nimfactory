import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA1-002",
  "tier": 2,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-11", "F-12"],
  "title": "Multi-file recovery exhaustion aborts with recovery_exhausted and leaves source files untouched",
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
  let demoRepo = ctx.workdir / "demo_exh"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
  let beforeSnap = snapshotFiles(demoRepo)
  let storePath = ctx.workdir / "exh.db"
  let artDir = ctx.workdir / "art_exh"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  var res: CliResult
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")
    mockSrv.enqueueFile(injDir / "step_multi_proposal.json")
    mockSrv.enqueueFile(injDir / "step_recovery_still_multi.json")

    discard driver.project(
      "ask", storePath,
      projectId = some("p_exh"), cwdPath = some(demoRepo),
      objective = some("Export CSV"), route = some("api"),
      artifactDir = some(artDir), env = mockSrv.envOverrides(),
    )
    discard driver.project(
      "revise", storePath,
      projectId = some("p_exh"), cwdPath = some(demoRepo),
      refinement = some("Quoted CSV"), route = some("api"),
      artifactDir = some(artDir),
      expectedPlanVersion = some(1), env = mockSrv.envOverrides(),
    )

    res = driver.run(
      [
        "project", "step",
        "--store", storePath,
        "--project-id", "p_exh",
        "--cwd", demoRepo,
        "--artifact-dir", artDir,
        "--worktree", ctx.workdir / "wt_exh",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
  finally:
    mockSrv.destroy()
  t.check(res.returncode != 0, "recovery exhaustion unexpectedly exited 0")
  if res.lastJson.isSome:
    let j = res.lastJson.get()
    t.check(jsonStr(j, "verdict") == "recovery_exhausted", "expected recovery_exhausted, got: " & jsonStr(j, "verdict"))
    let applyNode = j.getOrDefault("apply")
    t.check(not jsonBool(applyNode, "wrote", true), "apply.wrote != false")
    t.check(jsonBool(applyNode, "recovery_exhausted"), "apply.recovery_exhausted != true")
    t.check(jsonInt(j, "provider_calls_this_command", -1) == 2, "provider_calls_this_command != 2")
  else:
    t.check(false, "step emitted no JSON")
  t.check(snapshotsMatch(beforeSnap, snapshotFiles(demoRepo)), "source files mutated during recovery_exhausted")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
