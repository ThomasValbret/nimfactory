import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA4-004",
  "tier": 1,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-11"],
  "title": "Candidate tree isolation keeps source repo 100% byte-identical and writes verified snapshots to art/trees",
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
  let beforeSnap = snapshotFiles(repo)

  let store = ctx.workdir / "iso.db"
  let artDir = ctx.workdir / "art"
  let wtParent = ctx.workdir / "wt_parent"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  var runRes: CliResult
  try:
    mockSrv.configureInjectDir(injDir)
    discard driver.project("ask", store, projectId = some("p_iso"), cwdPath = some(repo), objective = some("Export CSV"), route = some("api"), artifactDir = some(artDir), env = mockSrv.envOverrides())
    discard driver.project("revise", store, projectId = some("p_iso"), cwdPath = some(repo), refinement = some("Quoted CSV"), route = some("api"), artifactDir = some(artDir), expectedPlanVersion = some(1), env = mockSrv.envOverrides())
    runRes = driver.project("run", store, projectId = some("p_iso"), cwdPath = some(repo), route = some("api"), artifactDir = some(artDir), worktree = some(wtParent), env = mockSrv.envOverrides(), timeoutS = 90.0)
  finally:
    mockSrv.destroy()
  t.check(runRes.returncode == 0, "run failed rc=" & $runRes.returncode)
  t.check(runRes.lastJson.isSome and jsonStr(runRes.lastJson.get(), "verdict") == "done", "run verdict != done")

  let afterSnap = snapshotFiles(repo)
  t.check(snapshotsMatch(beforeSnap, afterSnap), "source repo files modified by worktree-isolated run")
  t.check(dirExists(wtParent), "wt_parent directory missing")
  let status = driver.project("status", store, projectId = some("p_iso"), cwdPath = some(repo), artifactDir = some(artDir))
  t.check(status.returncode == 0 and status.lastJson.isSome, "status receipts unavailable")
  let report = if status.lastJson.isSome: status.lastJson.get() else: newJObject()
  for id in ["add_csv_helpers", "wire_export_csv"]:
    var found = false
    for step in report{"steps"}:
      if jsonStr(step, "id") == id:
        let root = jsonStr(step, "accepted_tree_ref",
          jsonStr(step{"result"}, "accepted_tree_ref"))
        found = root.len > 0 and parentDir(root) == artDir / "trees" and dirExists(root)
    t.check(found, "accepted tree " & id & " missing from receipt or disk")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
