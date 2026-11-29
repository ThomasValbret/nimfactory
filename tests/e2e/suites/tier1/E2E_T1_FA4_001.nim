import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA4-001",
  "tier": 1,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-17"],
  "title": "Shared SQLite RunStore isolates multiple parallel projects (hello_empty and salut_exact) cleanly",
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
  let sharedDb = ctx.workdir / "shared.db"
  let cwdAlpha = ensureWorkSubdir(ctx, "cwd_alpha")
  let cwdBeta = ensureWorkSubdir(ctx, "cwd_beta")
  let artAlpha = ensureWorkSubdir(ctx, "art_alpha")
  let artBeta = ensureWorkSubdir(ctx, "art_beta")

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "hello_empty" / "inject")
    let rA = driver.project(
      "run", sharedDb,
      projectId = some("proj_alpha"), cwdPath = some(cwdAlpha),
      objective = some("Créer hello.py qui affiche bonjour."),
      route = some("api"),
      artifactDir = some(artAlpha), worktree = some(ctx.workdir / "wt_alpha"),
      env = mockSrv.envOverrides(),
    )
    t.check(rA.returncode == 0, "proj_alpha run failed rc=" & $rA.returncode)
    t.check(rA.lastJson.isSome and jsonStr(rA.lastJson.get(), "verdict") == "done", "proj_alpha verdict != done")

    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "salut_exact" / "inject")
    let rB = driver.project(
      "run", sharedDb,
      projectId = some("proj_beta"), cwdPath = some(cwdBeta),
      objective = some("Créer salut.py qui affiche exactement merci."),
      route = some("api"),
      artifactDir = some(artBeta), worktree = some(ctx.workdir / "wt_beta"),
      env = mockSrv.envOverrides(),
    )
    t.check(rB.returncode == 0, "proj_beta run failed rc=" & $rB.returncode)
    t.check(rB.lastJson.isSome and jsonStr(rB.lastJson.get(), "verdict") == "done", "proj_beta verdict != done")
  finally:
    mockSrv.destroy()

  let sA = driver.project("snapshot", sharedDb, projectId = some("proj_alpha"))
  let sB = driver.project("snapshot", sharedDb, projectId = some("proj_beta"))
  if sA.lastJson.isSome and sB.lastJson.isSome:
    let ja = sA.lastJson.get()
    let jb = sB.lastJson.get()
    t.check(jsonStr(ja, "project_id") == "proj_alpha", "snap alpha project_id mismatch")
    t.check(jsonStr(jb, "project_id") == "proj_beta", "snap beta project_id mismatch")
    t.check(jsonStr(ja, "objective") != jsonStr(jb, "objective"), "objectives collided")
    t.check(jsonStr(ja, "accepted_tree_hash") != jsonStr(jb, "accepted_tree_hash"), "accepted_tree_hash collided")
    t.check(jsonStr(ja["steps"][0], "id") == "create_hello", "alpha step id mismatch")
    t.check(jsonStr(jb["steps"][0], "id") == "create_salut", "beta step id mismatch")
    t.check(ja.getOrDefault("events").len > 0 and jb.getOrDefault("events").len > 0, "events missing in shared store")
  else:
    t.check(false, "snapshots missing")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
