import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA1-001",
  "tier": 2,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-05", "F-12"],
  "title": "Block defective witnesses T1 comment-only, T2 HTTP 200 no-op, T3 rollback, and comment-only CLI step",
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
  let baseApp = readFile(ctx.repoRoot / "fixtures" / "loan_notebook" / "skeleton" / "app.py")
  let oracleScript = ctx.repoRoot / "fixtures" / "loan_notebook" / "oracle" / "verify_studio_change.py"

  # T1: comment only, T2: HTTP 200 no-op, T3: rollback
  let variants = @[
    ("t1_comment", baseApp & "\n# POST /loans/{id}/return\n"),
    ("t2_http200_noop", baseApp.replace(
      "self._json(404, {\"ok\": False, \"message\": \"not found\"})",
      "if path.startswith(\"/loans/\") and path.endswith(\"/return\"):\n            self._json(200, {\"ok\": True})\n            return\n        self._json(404, {\"ok\": False, \"message\": \"not found\"})",
    )),
    ("t3_rollback", baseApp.replace(
      "self._json(404, {\"ok\": False, \"message\": \"not found\"})",
      "if path.startswith(\"/loans/\") and path.endswith(\"/return\"):\n            parts = path.strip(\"/\").split(\"/\")\n            lid = int(parts[1])\n            with connect() as conn:\n                conn.execute(\"UPDATE loans SET returned_on='2026-11-28' WHERE id=?\", (lid,))\n                conn.rollback()\n            self._json(200, {\"ok\": True, \"id\": lid})\n            return\n        self._json(404, {\"ok\": False, \"message\": \"not found\"})",
    )),
  ]

  for (label, code) in variants:
    let appDir = ensureWorkSubdir(ctx, label)
    writeProjectFile(appDir, "skeleton/app.py", code)
    copyFileWithPermissions(
      ctx.repoRoot / "fixtures" / "loan_notebook" / "skeleton" / "schema.sql",
      appDir / "skeleton" / "schema.sql",
    )
    let p = allocateFreePort()
    let env = {
      "LOAN_ORACLE_MODE": "adapter",
      "LOAN_APP_AFTER": appDir / "skeleton" / "app.py",
      "LOAN_DB": appDir / "loans.sqlite",
      "LOAN_PID": appDir / "server.pid",
      "LOAN_PORT": $p,
    }.toTable
    let res = runExternalCommand("python3", [oracleScript], cwd = appDir, env = env, timeoutS = 30.0)
    t.check(res.returncode != 0, label & " oracle unexpectedly returned 0")
    try:
      let rep = parseJson(res.stdoutRaw)
      t.check(not jsonBool(rep, "ok", true), label & " oracle reported ok=true")
    except CatchableError:
      discard

  # Comment-only step on demo_tasks_cli must fail with verify_failed, never done
  let demoRepo = ctx.workdir / "demo_cmt"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
  let storePath = ctx.workdir / "cmt.db"
  let artDir = ctx.workdir / "art_cmt"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  var stepRes: CliResult
  try:
    mockSrv.enqueueFile(injDir / "plan_v1.json")
    mockSrv.enqueueFile(injDir / "plan_v2.json")
    mockSrv.enqueueFile(injDir / "step_comment_only.json")

    discard driver.project(
      "ask", storePath,
      projectId = some("p_cmt"), cwdPath = some(demoRepo),
      objective = some("Export CSV"), route = some("api"),
      artifactDir = some(artDir), env = mockSrv.envOverrides(),
    )
    discard driver.project(
      "revise", storePath,
      projectId = some("p_cmt"), cwdPath = some(demoRepo),
      refinement = some("Quoted CSV"), route = some("api"),
      artifactDir = some(artDir),
      expectedPlanVersion = some(1), env = mockSrv.envOverrides(),
    )
    stepRes = driver.project(
      "step", storePath,
      projectId = some("p_cmt"), cwdPath = some(demoRepo),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_cmt"),
      route = some("api"), env = mockSrv.envOverrides(),
    )
  finally:
    mockSrv.destroy()
  t.check(stepRes.returncode != 0, "comment-only step unexpectedly exited 0")
  if stepRes.lastJson.isSome:
    let j = stepRes.lastJson.get()
    t.check(not jsonBool(j, "ok", true), "comment-only step ok=true")
    t.check(jsonStr(j, "verdict") == "verify_failed", "expected verify_failed, got: " & jsonStr(j, "verdict"))
  else:
    t.check(false, "comment-only step emitted no JSON")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
