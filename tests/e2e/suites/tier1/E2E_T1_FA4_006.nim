import std/[json, options, os, sets, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA4-006",
  "tier": 1,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07", "F-08"],
  "title": "Real SqliteRunStore schema/runs/verdicts inspection and CommandEnvelope persistence & replay via nimfactory_cli",
  "mode": "requires_binary",
  "requires_toolchains": ["sqlite3", "python3"],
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
  let dbPath = ctx.workdir / "run.db"
  let graphPath = ctx.repoRoot / "recipes" / "m1_diamond.json"

  # 1. Invoke real nimfactory_cli run on recipes/m1_diamond.json for two distinct runs
  for runId in ["r_alpha", "r_beta"]:
    let r = driver.runGraph(graphPath, dbPath, runId)
    t.check(r.returncode == 0, runId & " run failed rc=" & $r.returncode & " stderr=" & r.stderrRaw)
    t.check(r.stdoutParseErrors.len == 0, runId & " stdout NDJSON errors")
    if r.lastJson.isSome:
      let j = r.lastJson.get()
      t.check(jsonStr(j, "run_id") == runId, "run_id mismatch: " & jsonStr(j, "run_id"))
      t.check(jsonStr(j, "status") == "completed", runId & " status != completed: " & jsonStr(j, "status"))
      t.check(jsonInt(j, "activation_commits") == 5, runId & " activation_commits != 5")
    else:
      t.check(false, runId & " emitted no JSON")

  # 2. Invoke real nimfactory_cli project run into the same SqliteRunStore to populate nf_verdicts
  let pyWs = ensureWorkSubdir(ctx, "salut_ws")
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "salut_exact" / "inject")
    let pRun = driver.project(
      "run", dbPath,
      projectId = some("p_verdict_alpha"),
      cwdPath = some(pyWs),
      objective = some("Créer salut.py qui affiche exactement merci."),
      route = some("api"),
      artifactDir = some(ctx.workdir / "art_salut"),
      worktree = some(ctx.workdir / "wt_salut"),
      env = mockSrv.envOverrides(),
    )
    t.check(pRun.returncode == 0, "project run salut_exact failed rc=" & $pRun.returncode)
    if pRun.lastJson.isSome:
      t.check(jsonBool(pRun.lastJson.get(), "ok"), "project run salut_exact ok != true")
      t.check(jsonStr(pRun.lastJson.get(), "verdict") == "done", "project run salut_exact verdict != done")

    # 3. Invoke real nimfactory_cli project ask + project revise (--command-id + --expected-plan-version) + replay
    let demoRepo = ctx.workdir / "demo_repo"
    copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
    let artDir = ensureWorkSubdir(ctx, "art_demo")
    let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
    mockSrv.reset()
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")

    let askRes = driver.project(
      "ask", dbPath,
      projectId = some("p_cmd_env"),
      cwdPath = some(demoRepo),
      objective = some("Exporter CSV"),
      route = some("api"),
      artifactDir = some(artDir),
      commandId = some("cmd-ask-fa4-006"),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "project ask failed rc=" & $askRes.returncode)
    t.check(askRes.lastJson.isSome and jsonBool(askRes.lastJson.get(), "ok"), "project ask ok != true")

    let rev1 = driver.project(
      "revise", dbPath,
      projectId = some("p_cmd_env"),
      cwdPath = some(demoRepo),
      refinement = some("Quoted CSV"),
      route = some("api"),
      artifactDir = some(artDir),
      commandId = some("cmd-rev-fa4-006"),
      expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(rev1.returncode == 0, "first project revise failed rc=" & $rev1.returncode)
    if rev1.lastJson.isSome:
      let jr1 = rev1.lastJson.get()
      t.check(jsonBool(jr1, "ok"), "first revise ok != true")
      t.check(jsonInt(jr1, "to_version") == 2, "first revise to_version != 2")
      t.check(not jsonBool(jr1, "replayed", true), "first revise replayed != false")
      t.check(jsonInt(jr1, "new_provider_calls", -1) == 1, "first revise new_provider_calls != 1")
    else:
      t.check(false, "first revise emitted no JSON")

    let revReplay = driver.project(
      "revise", dbPath,
      projectId = some("p_cmd_env"),
      cwdPath = some(demoRepo),
      refinement = some("Quoted CSV"),
      route = some("api"),
      artifactDir = some(artDir),
      commandId = some("cmd-rev-fa4-006"),
      expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(revReplay.returncode == 0, "replay project revise failed rc=" & $revReplay.returncode)
    if revReplay.lastJson.isSome:
      let jr2 = revReplay.lastJson.get()
      t.check(jsonBool(jr2, "ok"), "replay revise ok != true")
      t.check(jsonInt(jr2, "to_version") == 2, "replay revise to_version != 2")
      t.check(jsonBool(jr2, "replayed"), "replay revise replayed != true")
      t.check(jsonInt(jr2, "historical_provider_calls", -1) == 1, "replay historical_provider_calls != 1")
      t.check(jsonInt(jr2, "new_provider_calls", -1) == 0, "replay new_provider_calls != 0")
    else:
      t.check(false, "replay revise emitted no JSON")
  finally:
    mockSrv.destroy()

  # 4. Inspect REAL SQLite tables and rows created by nimfactory_cli (zero hardcoded DDL)
  t.check(fileExists(dbPath), "run.db was not created by nimfactory_cli")
  if fileExists(dbPath):
    let tblRes = runExternalCommand(
      "sqlite3",
      ["-json", dbPath, "SELECT name FROM sqlite_master WHERE type='table' ORDER BY name;"],
      cwd = ctx.workdir,
    )
    t.check(tblRes.returncode == 0, "sqlite3 table query failed: " & tblRes.stderrRaw)
    if tblRes.returncode == 0 and tblRes.stdoutRaw.strip().len > 0:
      let tblRows = parseJson(tblRes.stdoutRaw.strip())
      var tableNames = initHashSet[string]()
      for row in tblRows:
        tableNames.incl(jsonStr(row, "name"))
      for requiredTbl in ["nf_runs", "nf_leases", "nf_transitions", "nf_verdicts"]:
        t.check(requiredTbl in tableNames, "missing real RunStore table: " & requiredTbl)

    let leaseColsRes = runExternalCommand(
      "sqlite3",
      ["-json", dbPath, "PRAGMA table_info(nf_leases);"],
      cwd = ctx.workdir,
    )
    t.check(leaseColsRes.returncode == 0, "sqlite3 PRAGMA nf_leases failed: " & leaseColsRes.stderrRaw)
    if leaseColsRes.returncode == 0 and leaseColsRes.stdoutRaw.strip().len > 0:
      let colRows = parseJson(leaseColsRes.stdoutRaw.strip())
      var colNames = initHashSet[string]()
      for row in colRows:
        colNames.incl(jsonStr(row, "name"))
      for requiredCol in ["lease_key", "mission_id", "plan_version", "step_id", "branch", "epoch", "owner", "expires_at", "outcome"]:
        t.check(requiredCol in colNames, "nf_leases missing column: " & requiredCol)

    let runsRes = runExternalCommand(
      "sqlite3",
      ["-json", dbPath, "SELECT run_id, epoch, event_seq FROM nf_runs WHERE run_id IN ('r_alpha', 'r_beta') ORDER BY run_id;"],
      cwd = ctx.workdir,
    )
    t.check(runsRes.returncode == 0, "sqlite3 nf_runs query failed: " & runsRes.stderrRaw)
    if runsRes.returncode == 0 and runsRes.stdoutRaw.strip().len > 0:
      let runRows = parseJson(runsRes.stdoutRaw.strip())
      t.check(runRows.kind == JArray and runRows.len == 2, "expected 2 isolated nf_runs rows, got: " & runsRes.stdoutRaw)
      if runRows.len == 2:
        t.check(jsonStr(runRows[0], "run_id") == "r_alpha" and jsonInt(runRows[0], "epoch") >= 1 and jsonInt(runRows[0], "event_seq") > 0, "r_alpha nf_runs invalid")
        t.check(jsonStr(runRows[1], "run_id") == "r_beta" and jsonInt(runRows[1], "epoch") >= 1 and jsonInt(runRows[1], "event_seq") > 0, "r_beta nf_runs invalid")

    let txRes = runExternalCommand(
      "sqlite3",
      ["-json", dbPath, "SELECT run_id, transition_id, json_extract(transition_json, '$.command_id') AS cid, json_extract(transition_json, '$.status') AS st FROM nf_transitions WHERE run_id='project:p_cmd_env' AND transition_id='project.cmd:cmd-rev-fa4-006';"],
      cwd = ctx.workdir,
    )
    t.check(txRes.returncode == 0, "sqlite3 nf_transitions query failed: " & txRes.stderrRaw)
    if txRes.returncode == 0 and txRes.stdoutRaw.strip().len > 0:
      let txRows = parseJson(txRes.stdoutRaw.strip())
      t.check(txRows.kind == JArray and txRows.len == 1, "expected 1 persisted CommandEnvelope row, got: " & txRes.stdoutRaw)
      if txRows.len == 1:
        t.check(jsonStr(txRows[0], "cid") == "cmd-rev-fa4-006", "persisted command_id mismatch")
        t.check(jsonStr(txRows[0], "st") == "done", "persisted command status != done")

    let verdRes = runExternalCommand(
      "sqlite3",
      ["-json", dbPath, "SELECT check_id, status, outcome FROM nf_verdicts WHERE run_id='project:p_verdict_alpha' ORDER BY check_id;"],
      cwd = ctx.workdir,
    )
    t.check(verdRes.returncode == 0, "sqlite3 nf_verdicts query failed: " & verdRes.stderrRaw)
    if verdRes.returncode == 0 and verdRes.stdoutRaw.strip().len > 0:
      let vRows = parseJson(verdRes.stdoutRaw.strip())
      t.check(vRows.kind == JArray and vRows.len >= 3, "expected >= 3 verdict rows in nf_verdicts, got: " & verdRes.stdoutRaw)
      for vr in vRows:
        t.check(jsonStr(vr, "status") == "executed" and jsonStr(vr, "outcome") == "pass", "unexpected verdict row: " & $vr)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
