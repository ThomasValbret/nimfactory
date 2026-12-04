import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA1-003",
  "tier": 2,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-05", "F-12"],
  "title": "Equivalent plan revision rejected (revise_equivalent) and tampered tree triggers proof_stale",
  "mode": "requires_binary",
  "requires_toolchains": ["python3", "nim", "gcc"],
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

  # (a) Equivalent revise guard
  let demoRepo = ctx.workdir / "demo_eq"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
  let storeA = ctx.workdir / "eq.db"
  let artA = ctx.workdir / "art_eq"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")
    mockSrv.enqueueFile(injDir / "step_multi_proposal.json")
    mockSrv.enqueueFile(injDir / "step_recovery_revise_plan.json")
    mockSrv.enqueueFile(injDir / "plan_revise_equivalent.json")

    discard driver.project("ask", storeA, projectId = some("p_eq"), cwdPath = some(demoRepo), objective = some("Export CSV"), route = some("api"), artifactDir = some(artA), env = mockSrv.envOverrides())
    discard driver.project("revise", storeA, projectId = some("p_eq"), cwdPath = some(demoRepo), refinement = some("Quoted CSV"), route = some("api"), artifactDir = some(artA), expectedPlanVersion = some(1), env = mockSrv.envOverrides())
    let trigRes = driver.run(
      [
        "project", "step",
        "--store", storeA,
        "--project-id", "p_eq",
        "--cwd", demoRepo,
        "--artifact-dir", artA,
        "--worktree", ctx.workdir / "wt_eq",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    t.check(trigRes.lastJson.isSome and jsonStr(trigRes.lastJson.get(), "verdict") == "revise_plan_needed", "expected revise_plan_needed")

    let eqRev = driver.project(
      "revise", storeA,
      projectId = some("p_eq"), cwdPath = some(demoRepo),
      refinement = some("Same plan"), route = some("api"),
      artifactDir = some(artA), expectedPlanVersion = some(2),
      env = mockSrv.envOverrides(),
    )
    t.check(eqRev.returncode != 0, "equivalent revise unexpectedly succeeded")
    if eqRev.lastJson.isSome:
      let j = eqRev.lastJson.get()
      t.check(not jsonBool(j, "ok", true), "equivalent revise ok != false")
      t.check(jsonStr(j, "verdict") == "revise_equivalent", "expected revise_equivalent, got: " & jsonStr(j, "verdict"))
      t.check(jsonBool(j, "revise_plan_pending"), "revise_plan_pending should remain true")

    # (b) Tampered accepted tree -> proof_stale
    let helloDir = ensureWorkSubdir(ctx, "hello_ws")
    let storeB = ctx.workdir / "stale.db"
    let artB = ctx.workdir / "art_stale"
    mockSrv.reset()
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "hello_empty" / "inject")
    let runB = driver.project(
      "run", storeB,
      projectId = some("p_stale"), cwdPath = some(helloDir),
      objective = some("hello"), route = some("api"),
      artifactDir = some(artB), worktree = some(ctx.workdir / "wt_stale"),
      env = mockSrv.envOverrides(),
    )
    t.check(runB.returncode == 0, "initial hello_empty run failed")
    let accepted = if runB.lastJson.isSome: jsonStr(runB.lastJson.get(), "accepted_tree_ref") else: ""
    t.check(accepted.len > 0 and parentDir(accepted) == artB / "trees", "receipt tree missing or outside artifacts")
    let helloFile = accepted / "hello.py"
    t.check(fileExists(helloFile), "accepted hello.py missing")
    if fileExists(helloFile):
      writeFile(helloFile, "print(\"tampered\")\n")
      let stRes = driver.project("status", storeB, projectId = some("p_stale"), cwdPath = some(helloDir), artifactDir = some(artB))
      if stRes.lastJson.isSome:
        let sj = stRes.lastJson.get()
        t.check(jsonStr(sj, "proof_freshness") == "stale", "expected proof_freshness=stale, got: " & jsonStr(sj, "proof_freshness"))
        t.check(not jsonBool(sj, "proof_matches_files", true), "expected proof_matches_files=false")
      let recheck = driver.project(
        "run", storeB,
        projectId = some("p_stale"), cwdPath = some(helloDir),
        route = some("api"),
        artifactDir = some(artB), worktree = some(ctx.workdir / "wt_stale2"),
        commandId = some("cmd-stale-2"),
        env = mockSrv.envOverrides(),
      )
      t.check(recheck.returncode != 0, "recheck on tampered tree unexpectedly exited 0")
      if recheck.lastJson.isSome:
        let rj = recheck.lastJson.get()
        t.check(not jsonBool(rj, "ok", true), "recheck ok != false")
        t.check(jsonStr(rj, "verdict") == "proof_stale", "expected proof_stale, got: " & jsonStr(rj, "verdict"))
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
