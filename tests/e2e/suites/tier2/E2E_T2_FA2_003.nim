import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA2-003",
  "tier": 2,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-06", "F-08"],
  "title": "CLI inspect and resume on unknown run_id fail with exit 2 and create zero ghost rows in SQLite",
  "mode": "requires_binary",
  "requires_toolchains": ["sqlite3"],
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
  let store = ctx.workdir / "ghost.db"
  let graph = ctx.repoRoot / "recipes" / "m1_diamond.json"

  let inspRes = driver.inspectRun(store, "ghost")
  t.check(inspRes.returncode == 2, "inspect ghost expected rc=2, got " & $inspRes.returncode)
  if inspRes.lastJson.isSome:
    t.check(jsonStr(inspRes.lastJson.get(), "code") == "missing_required_input", "inspect ghost code mismatch: " & $inspRes.lastJson.get())
  else:
    t.check(false, "inspect ghost emitted no JSON")

  let resRes = driver.resumeGraph(store, "ghost", graph)
  t.check(resRes.returncode == 2, "resume ghost expected rc=2, got " & $resRes.returncode)
  if resRes.lastJson.isSome:
    t.check(jsonStr(resRes.lastJson.get(), "code") == "missing_required_input", "resume ghost code mismatch: " & $resRes.lastJson.get())
  else:
    t.check(false, "resume ghost emitted no JSON")

  let sqlRes = runExternalCommand(
    "sqlite3",
    ["-json", store, "SELECT count(*) AS cnt FROM nf_runs WHERE run_id='ghost';"],
    cwd = ctx.workdir,
  )
  t.check(sqlRes.returncode == 0, "sqlite3 query failed: " & sqlRes.stderrRaw)
  if sqlRes.returncode == 0:
    let rows = parseJson(sqlRes.stdoutRaw.strip())
    t.check(rows.kind == JArray and rows.len == 1 and jsonInt(rows[0], "cnt", -1) == 0, "ghost row found in nf_runs: " & sqlRes.stdoutRaw)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
