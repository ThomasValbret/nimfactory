import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA1-004",
  "tier": 1,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-05", "F-12"],
  "title": "Loan notebook out-of-tree before/after oracle, SHA-256 accepted_tree_hash, and SQLite persistence across restart",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)

  let loanRepo = ctx.workdir / "loan_repo"
  createDir(loanRepo)
  copyDirExcluding(ctx.repoRoot / "fixtures" / "loan_notebook" / "skeleton", loanRepo / "skeleton", [])
  copyDirExcluding(ctx.repoRoot / "fixtures" / "loan_notebook" / "oracle", loanRepo / "oracle", [])
  copyFileWithPermissions(ctx.repoRoot / "fixtures" / "loan_notebook" / "recipe.json", loanRepo / "recipe.json")
  copyFileWithPermissions(ctx.repoRoot / "fixtures" / "loan_notebook" / "RECIPE.md", loanRepo / "RECIPE.md")

  let oracleScript = loanRepo / "oracle" / "verify_studio_change.py"
  let dbPath = ctx.workdir / "loans.sqlite"
  let pidFile = ctx.workdir / "loan_server.pid"
  let p1 = allocateFreePort()

  let beforeEnv = {
    "LOAN_ORACLE_MODE": "before",
    "LOAN_APP_BEFORE": loanRepo / "skeleton" / "app.py",
    "LOAN_DB": dbPath,
    "LOAN_PID": pidFile,
    "LOAN_PORT": $p1,
  }.toTable
  let beforeRes = runExternalCommand("python3", [oracleScript], cwd = loanRepo, env = beforeEnv, timeoutS = 30.0)
  t.check(beforeRes.returncode == 0, "before oracle failed rc=" & $beforeRes.returncode & " out=" & beforeRes.stdoutRaw & " err=" & beforeRes.stderrRaw)

  let storePath = ctx.workdir / "loan_store.db"
  let artDir = ctx.workdir / "art_loan"
  let wtDir = ctx.workdir / "wt_loan"
  let mockSrv = newMockLlmServer().start()
  var runRes: CliResult
  try:
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "loan_notebook" / "builder" / "inject")
    runRes = driver.run(
      [
        "project", "run",
        "--store", storePath,
        "--project-id", "loan_p1",
        "--cwd", loanRepo,
        "--artifact-dir", artDir,
        "--worktree", wtDir,
        "--objective", "Implement POST /loans/{id}/return",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
  finally:
    mockSrv.destroy()
  t.check(runRes.returncode == 0, "loan project run failed rc=" & $runRes.returncode & " stderr=" & runRes.stderrRaw)
  t.check(runRes.stdoutParseErrors.len == 0, "loan project run stdout NDJSON errors")

  var deliveredTree = ""
  var deliveredHash = ""
  if runRes.lastJson.isSome:
    let j = runRes.lastJson.get()
    t.check(jsonBool(j, "ok"), "loan project run ok != true")
    t.check(jsonStr(j, "verdict") == "done", "loan project run verdict != done: " & jsonStr(j, "verdict"))
    deliveredHash = jsonStr(j, "delivered_hash")
    deliveredTree = jsonStr(j, "delivered_tree")
    let accHash = jsonStr(j, "accepted_tree_hash")
    t.check(isHex64(deliveredHash), "delivered_hash is not 64-hex SHA-256: " & deliveredHash)
    t.check(accHash == deliveredHash, "accepted_tree_hash != delivered_hash: " & accHash & " vs " & deliveredHash)
    t.check(deliveredTree.len > 0 and fileExists(deliveredTree / "skeleton" / "app.py"), "delivered skeleton/app.py missing")
  else:
    t.check(false, "loan project run emitted no JSON")

  if deliveredTree.len > 0 and fileExists(deliveredTree / "skeleton" / "app.py"):
    let p2 = allocateFreePort()
    let afterEnv = {
      "LOAN_ORACLE_MODE": "after",
      "LOAN_APP_AFTER": deliveredTree / "skeleton" / "app.py",
      "LOAN_DB": dbPath,
      "LOAN_PID": pidFile,
      "LOAN_PORT": $p2,
    }.toTable
    let afterRes = runExternalCommand("python3", [oracleScript], cwd = loanRepo, env = afterEnv, timeoutS = 30.0)
    t.check(afterRes.returncode == 0, "after oracle failed rc=" & $afterRes.returncode & " out=" & afterRes.stdoutRaw)
    try:
      let report = parseJson(afterRes.stdoutRaw)
      var persistPassed = false
      for c in report.getOrDefault("controls").getElems():
        if jsonStr(c, "name") == "persistence_after_restart" and jsonStr(c, "status") == "passed":
          persistPassed = true
      t.check(persistPassed, "persistence_after_restart not passed in oracle report")
    except CatchableError as exc:
      t.check(false, "failed parsing after oracle JSON: " & exc.msg)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
