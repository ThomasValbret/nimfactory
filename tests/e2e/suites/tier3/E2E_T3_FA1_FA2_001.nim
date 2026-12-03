import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA1-FA2-001",
  "tier": 3,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-05", "F-08", "F-10", "F-11"],
  "title": "Pairwise FA1xFA2: Python builder via MockLlmServer, strict NDJSON CLI, and done gate",
  "mode": "requires_binary",
  "requires_toolchains": ["python3", "nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Verifies prompt-to-app build reaches done only after executed checks on final SHA-256 tree while rejecting comment-only stubs."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let wsDir = ensureWorkSubdir(ctx, "ws_py_builder")
  let storePath = ctx.workdir / "project.sqlite"
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  let wtDir = ensureWorkSubdir(ctx, "worktrees")
  let stubWsDir = ensureWorkSubdir(ctx, "ws_stub_check")
  let stubStore = ctx.workdir / "stub.sqlite"

  copyFile(recipePath(ctx, "python_cli_recipe_v02.json"), wsDir / "recipe.json")
  writeProjectFile(wsDir, "AGENTS.md", "# Python CLI\nKeep stdlib only.\n")
  writeProjectFile(wsDir, "src/main.py", "# PLACEHOLDER_PY_MAIN\n")
  writeProjectFile(wsDir, "tests/test_main.py", "import unittest\nclass T(unittest.TestCase):\n    def test_placeholder(self): self.assertTrue(True)\n")

  copyFile(recipePath(ctx, "python_cli_recipe_v02.json"), stubWsDir / "recipe.json")
  writeProjectFile(stubWsDir, "src/main.py", "# TODO: implement stats later\n")
  writeProjectFile(
    stubWsDir,
    "tests/test_main.py",
    "import unittest\nfrom src.main import compute_stats\nclass T(unittest.TestCase):\n    def test_ok(self): self.assertEqual(compute_stats([1,2])['sum'], 3)\n",
  )

  var telRecords: seq[TelemetryRecord] = @[]
  let mockSrv = newMockLlmServer().start()
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "py_app_sequence.json"))
    let env = mockSrv.envOverrides()

    let askRes = driver.run(
      [
        "project", "ask",
        "--store", storePath,
        "--project-id", "t3_fa1_fa2",
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--objective", "Build a Python CLI JSON stats utility with unit tests",
        "--route", "api",
        "--command-id", "cmd-t3-001-ask",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(askRes))
    t.check(not askRes.crashed, "project ask crashed: rc=" & $askRes.returncode)
    t.check(askRes.stdoutParseErrors.len == 0, "project ask stdout not valid NDJSON: " & askRes.stdoutParseErrors.join(", "))
    t.check(askRes.returncode == 0, "project ask exit=" & $askRes.returncode & " stderr=" & askRes.stderrRaw)

    let runRes = driver.run(
      [
        "project", "run",
        "--store", storePath,
        "--project-id", "t3_fa1_fa2",
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--worktree", wtDir,
        "--route", "api",
        "--command-id", "cmd-t3-001-run",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(runRes))
    t.check(not runRes.crashed, "project run crashed: rc=" & $runRes.returncode)
    t.check(runRes.stdoutParseErrors.len == 0, "project run stdout not valid NDJSON: " & runRes.stdoutParseErrors.join(", "))
    t.check(runRes.returncode == 0, "project run expected exit 0, got " & $runRes.returncode & " msg=" & runRes.stdoutRaw)
    t.check(mockSrv.callCount() > 0, "MockLlmServer received 0 calls (OPENAI_BASE_URL/OLLAMA_HOST not wired)")

    if runRes.lastJson.isSome:
      let j = runRes.lastJson.get()
      t.check(jsonBool(j, "ok"), "project run ok != true: " & $j)
      t.check(jsonStr(j, "verdict") == "done", "project run verdict != done: " & jsonStr(j, "verdict"))
      let treeDir = jsonStr(j, "delivered_tree")
      let treeHash = jsonStr(j, "delivered_hash")
      t.check(treeDir.len > 0 and dirExists(treeDir), "delivered_tree missing: " & treeDir)
      t.check(treeHash.len > 0, "delivered_hash missing")
      if treeDir.len > 0 and fileExists(treeDir / "src" / "main.py"):
        let execOut = runExternalCommand("python3", ["src/main.py", "[2,4,6]"], cwd = treeDir, timeoutS = 15.0)
        t.check(execOut.returncode == 0, "built Python app failed: " & execOut.stderrRaw)
        t.check("\"sum\": 12" in execOut.stdoutRaw or "\"sum\":12" in execOut.stdoutRaw, "unexpected stats output: " & execOut.stdoutRaw)
    else:
      t.check(false, "project run emitted no JSON")

    # Negative check: comment-only stub must NOT transition to done
    let stubSrv = newMockLlmServer().start()
    try:
      stubSrv.setRoleMap({
        "Tu proposes un plan": initMockResponse($( %*{
          "summary": "Stub plan",
          "hypothesis": "Single step",
          "optional_question": "",
          "final_criteria": ["chk-py-unittest"],
          "steps": [{"id": "s1", "title": "Leave comment only", "depends_on": [], "postconditions": ["Tests pass"]}],
          "mandate_sketch": {"goal": "Comment stub", "constraints": [], "files_likely": ["src/main.py"]},
        })),
        "Réalise cette étape dans le mandat": initMockResponse($( %*{
          "target_file": "src/main.py",
          "decision": "comment_only_stub",
          "edits": [{"oldText": "# TODO: implement stats later", "newText": "# TODO: still comment only"}],
        })),
      }.toTable)
      let sEnv = stubSrv.envOverrides()
      discard driver.run(
        [
          "project", "ask", "--store", stubStore, "--project-id", "t3_stub_neg",
          "--cwd", stubWsDir, "--objective", "Implement compute_stats", "--route", "api",
        ],
        cwd = some(ctx.workdir),
        env = sEnv,
        timeoutS = 30.0,
      )
      let stubRun = driver.run(
        [
          "project", "run", "--store", stubStore, "--project-id", "t3_stub_neg",
          "--cwd", stubWsDir, "--worktree", ensureWorkSubdir(ctx, "stub_wt"), "--route", "api",
        ],
        cwd = some(ctx.workdir),
        env = sEnv,
        timeoutS = 30.0,
      )
      t.check(stubRun.stdoutParseErrors.len == 0, "stub run stdout invalid NDJSON")
      if stubRun.lastJson.isSome:
        t.check(jsonStr(stubRun.lastJson.get(), "verdict") != "done", "comment-only stub falsely reached verdict=done")
    finally:
      stubSrv.destroy()
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
