import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA4-006",
  "tier": 2,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07", "F-08"],
  "title": "Real SqliteRunStore epoch/lease/done-gate races and CommandEnvelope negative boundaries via NimFactory suites & CLI",
  "mode": "requires_binary",
  "requires_toolchains": ["nim", "sqlite3"],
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

  # 1. Compile and execute NimFactory's actual SqliteRunStore journal suite
  #    (lease epoch increment, stale epoch rejection, concurrent handle race,
  #     crash recovery, and transactional done gate)
  let (jOk, jComp, jRun) = compileAndRunRepoNimTest(
    ctx,
    "tests/f3/test_journal.nim",
    "test_journal",
    timeoutS = 60.0,
  )
  t.check(jOk, "compile test_journal failed: " & jComp.stderrRaw)
  if jOk:
    t.check(jRun.returncode == 0, "test_journal failed rc=" & $jRun.returncode & " err=" & jRun.stderrRaw)
    t.check("test_journal: ok" in jRun.stdoutRaw, "unexpected test_journal output: " & jRun.stdoutRaw)

  # 2. Compile and execute NimFactory's actual CommandEnvelope & RunStore.acquire suite
  let (cOk, cComp, cRun) = compileAndRunRepoNimTest(
    ctx,
    "tests/f0/test_contracts_v02.nim",
    "test_contracts_v02",
    timeoutS = 60.0,
  )
  t.check(cOk, "compile test_contracts_v02 failed: " & cComp.stderrRaw)
  if cOk:
    t.check(cRun.returncode == 0, "test_contracts_v02 failed rc=" & $cRun.returncode & " err=" & cRun.stderrRaw)
    t.check("test_contracts_v02: ok" in cRun.stdoutRaw, "unexpected test_contracts_v02 output: " & cRun.stdoutRaw)

  # 3. Compile and execute NimFactory's actual project command receipt & stale version suite
  let (pOk, pComp, pRun) = compileAndRunRepoNimTest(
    ctx,
    "tests/studio/test_project_command.nim",
    "test_project_command",
    timeoutS = 60.0,
  )
  t.check(pOk, "compile test_project_command failed: " & pComp.stderrRaw)
  if pOk:
    t.check(pRun.returncode == 0, "test_project_command failed rc=" & $pRun.returncode & " err=" & pRun.stderrRaw)

  # 4. Drive real nimfactory_cli negative RunStore boundaries: unknown run-id on inspect & resume
  let dbPath = ctx.workdir / "boundary.db"
  let graphPath = ctx.repoRoot / "recipes" / "m1_diamond.json"
  let rKnown = driver.runGraph(graphPath, dbPath, "r_known")
  t.check(rKnown.returncode == 0, "r_known run failed rc=" & $rKnown.returncode)

  let inspUnk = driver.inspectRun(dbPath, "r_unknown_bva")
  t.check(inspUnk.returncode == 2, "inspect unknown run-id expected rc=2, got " & $inspUnk.returncode)
  if inspUnk.lastJson.isSome:
    t.check(jsonStr(inspUnk.lastJson.get(), "code") == "missing_required_input", "inspect unknown expected missing_required_input: " & $inspUnk.lastJson.get())
  else:
    t.check(false, "inspect unknown emitted no JSON")

  let resUnk = driver.resumeGraph(dbPath, "r_unknown_bva", graphPath)
  t.check(resUnk.returncode == 2, "resume unknown run-id expected rc=2, got " & $resUnk.returncode)
  if resUnk.lastJson.isSome:
    t.check(jsonStr(resUnk.lastJson.get(), "code") == "missing_required_input", "resume unknown expected missing_required_input: " & $resUnk.lastJson.get())
  else:
    t.check(false, "resume unknown emitted no JSON")

  let runsRes = runExternalCommand(
    "sqlite3",
    ["-json", dbPath, "SELECT run_id FROM nf_runs ORDER BY run_id;"],
    cwd = ctx.workdir,
  )
  t.check(runsRes.returncode == 0, "sqlite3 nf_runs query failed: " & runsRes.stderrRaw)
  if runsRes.returncode == 0 and runsRes.stdoutRaw.strip().len > 0:
    let rows = parseJson(runsRes.stdoutRaw.strip())
    t.check(rows.kind == JArray and rows.len == 1, "unknown inspect/resume mutated nf_runs: " & runsRes.stdoutRaw)
    if rows.len == 1:
      t.check(jsonStr(rows[0], "run_id") == "r_known", "unexpected run_id in nf_runs: " & $rows[0])

  # 5. Drive real nimfactory_cli negative CommandEnvelope boundaries: stale expected_plan_version & missing args
  let demoRepo = ctx.workdir / "demo_repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
  let artDir = ensureWorkSubdir(ctx, "art_bva")
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let projDb = ctx.workdir / "proj_bva.db"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")

    let askRes = driver.project(
      "ask", projDb,
      projectId = some("p_bva"),
      cwdPath = some(demoRepo),
      objective = some("Exporter CSV"),
      route = some("api"),
      artifactDir = some(artDir),
      commandId = some("c-bva-ask"),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "project ask failed rc=" & $askRes.returncode)

    let revOk = driver.project(
      "revise", projDb,
      projectId = some("p_bva"),
      cwdPath = some(demoRepo),
      refinement = some("Quoted CSV"),
      route = some("api"),
      artifactDir = some(artDir),
      commandId = some("c-bva-rev1"),
      expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(revOk.returncode == 0, "project revise v1->v2 failed rc=" & $revOk.returncode)

    let staleRev = driver.project(
      "revise", projDb,
      projectId = some("p_bva"),
      cwdPath = some(demoRepo),
      refinement = some("Stale"),
      route = some("api"),
      artifactDir = some(artDir),
      commandId = some("c-bva-stale99"),
      expectedPlanVersion = some(99),
      env = mockSrv.envOverrides(),
    )
    t.check(staleRev.returncode == 3, "stale expected_plan_version 99 expected rc=3, got " & $staleRev.returncode)
    if staleRev.lastJson.isSome:
      let js = staleRev.lastJson.get()
      t.check(not jsonBool(js, "ok", true), "stale revise ok != false")
      t.check(jsonStr(js, "verdict") == "stale_plan_version", "stale revise verdict != stale_plan_version: " & jsonStr(js, "verdict"))
      t.check(jsonInt(js, "current_plan_version") == 2, "stale revise current_plan_version != 2")
      t.check(jsonInt(js, "new_provider_calls", -1) == 0, "stale revise new_provider_calls != 0")
    else:
      t.check(false, "stale revise emitted no JSON")

    let missingArgsRes = driver.run(["project", "revise", "--store", projDb, "--project-id", "p_bva", "--route", "api"], cwd = some(ctx.workdir))
    t.check(missingArgsRes.returncode == 2, "project revise missing --refinement expected rc=2, got " & $missingArgsRes.returncode)
  finally:
    mockSrv.destroy()

  let stateCheck = runExternalCommand(
    "sqlite3",
    ["-json", projDb, "SELECT json_extract(state_json, '$.current_plan_version') AS pv FROM nf_runs WHERE run_id='project:p_bva';"],
    cwd = ctx.workdir,
  )
  t.check(stateCheck.returncode == 0, "sqlite3 state_json query failed: " & stateCheck.stderrRaw)
  if stateCheck.returncode == 0 and stateCheck.stdoutRaw.strip().len > 0:
    let sRows = parseJson(stateCheck.stdoutRaw.strip())
    t.check(sRows.kind == JArray and sRows.len == 1 and jsonInt(sRows[0], "pv") == 2, "plan version mutated after stale revise: " & stateCheck.stdoutRaw)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
