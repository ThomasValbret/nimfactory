import std/[options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA1-007",
  "tier": 4,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-09", "F-10", "F-11", "F-16"],
  "title": "Workload T4-07: Real-API Multi-Language Autonomous Prompt-to-App (Python + Nim)",
  "mode": "real_api",
  "requires_toolchains": ["python3", "nim", "gcc"],
  "runner_kind": "nim_case",
  "timeout_sec": 300,
  "expected": {
    "estimated_max_micro_usd": 2000000,
    "max_cost_eur": "2.00"
  },
  "description": "Double-locked real-API workload building and independently verifying Python and Nim CLI apps from simple prompts without MockLlmServer."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  let (ready, reason) = checkAnyRealApiKey(ctx)
  if not ready:
    return failOutcome(ctx, "Real-API gate check failed: " & reason)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  var apiEnv = buildRealApiEnv(ctx)
  apiEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = ""
  if apiEnv.getOrDefault("GEMINI_API_KEY", "").strip().len > 0 and
     apiEnv.getOrDefault("NIMFACTORY_PROVIDER", "").strip().len == 0:
    apiEnv["NIMFACTORY_PROVIDER"] = "gemini"
  var telRecords: seq[TelemetryRecord] = @[]

  # 1. Python CLI app via real API
  let pyWs = ensureWorkSubdir(ctx, "real_py")
  copyFile(recipePath(ctx, "python_cli_recipe_v02.json"), pyWs / "recipe.json")
  writeProjectFile(pyWs, "AGENTS.md", "# Real API Python CLI\nStdlib only.\n")
  writeProjectFile(pyWs, "src/__init__.py", "")
  writeProjectFile(pyWs, "src/main.py", "def compute_stats(nums):\n    return {}\n")
  writeProjectFile(pyWs, "tests/test_main.py", "import unittest\nfrom src.main import compute_stats\nclass T(unittest.TestCase):\n    def test_sum(self): self.assertEqual(compute_stats([1,2,3])['sum'], 6)\n")

  let pyAsk = driver.run(
    [
      "project", "ask", "--store", ctx.workdir / "real_py.sqlite", "--project-id", "real_py_cli",
      "--cwd", pyWs, "--artifact-dir", ensureWorkSubdir(ctx, "art_real_py"),
      "--objective", "Implement compute_stats(nums) returning count, sum, min, max and CLI JSON output in src/main.py",
      "--route", "api", "--command-id", "cmd-real-py-ask",
    ],
    cwd = some(ctx.workdir), env = apiEnv, timeoutS = 90.0,
  )
  telRecords.add(telemetryFromCli(pyAsk))
  let pyAskDiag =
    if pyAsk.lastJson.isSome:
      " verdict=" & jsonStr(pyAsk.lastJson.get(), "verdict") &
      " msg=" & redactSecrets(jsonStr(pyAsk.lastJson.get(), "message"))
    else:
      " err=" & redactSecrets(pyAsk.stderrRaw.strip())
  t.check(not pyAsk.crashed and pyAsk.returncode == 0, "Real-API Python ask failed: rc=" & $pyAsk.returncode & pyAskDiag)

  let pyRun = driver.run(
    [
      "project", "run", "--store", ctx.workdir / "real_py.sqlite", "--project-id", "real_py_cli",
      "--cwd", pyWs, "--artifact-dir", ctx.workdir / "art_real_py",
      "--worktree", ensureWorkSubdir(ctx, "wt_real_py"),
      "--route", "api", "--command-id", "cmd-real-py-run",
    ],
    cwd = some(ctx.workdir), env = apiEnv, timeoutS = 120.0,
  )
  telRecords.add(telemetryFromCli(pyRun))
  t.check(not pyRun.crashed and pyRun.returncode == 0, "Real-API Python run failed: rc=" & $pyRun.returncode)
  if pyRun.lastJson.isSome:
    let pj = pyRun.lastJson.get()
    t.check(jsonBool(pj, "ok") and jsonStr(pj, "verdict") == "done", "Real-API Python verdict=" & jsonStr(pj, "verdict"))
    let pyTree =
      if jsonStr(pj, "delivered_tree").len > 0: jsonStr(pj, "delivered_tree")
      else: jsonStr(pj, "accepted_tree_ref")
    t.check(pyTree.len > 0 and fileExists(pyTree / "src" / "main.py"), "Real-API Python delivered_tree missing src/main.py: " & pyTree)
    if pyTree.len > 0 and fileExists(pyTree / "src" / "main.py"):
      let uRes = runExternalCommand("python3", ["-m", "unittest", "discover", "-s", "tests"], cwd = pyTree, timeoutS = 20.0)
      t.check(uRes.returncode == 0, "Real-API Python unittest failed: " & uRes.stderrRaw)
      let pyProbe = runExternalCommand(
        "python3",
        ["-c", "import json; from src.main import compute_stats; r = compute_stats([2,4,6]); assert r['sum'] == 12 and r['count'] == 3 and r['min'] == 2 and r['max'] == 6; print(json.dumps(r))"],
        cwd = pyTree,
        timeoutS = 20.0,
      )
      t.check(pyProbe.returncode == 0, "Real-API Python independent check failed: " & pyProbe.stderrRaw)

  # 2. Nim CLI app via real API
  let nimWs = ensureWorkSubdir(ctx, "real_nim")
  copyFile(recipePath(ctx, "nim_cli_recipe_v02.json"), nimWs / "recipe.json")
  writeProjectFile(nimWs, "AGENTS.md", "# Real API Nim CLI\nPure Nim stdlib only.\n")
  writeProjectFile(nimWs, "src/app.nim", "echo \"TODO\"\n")

  let nimAsk = driver.run(
    [
      "project", "ask", "--store", ctx.workdir / "real_nim.sqlite", "--project-id", "real_nim_cli",
      "--cwd", nimWs, "--artifact-dir", ensureWorkSubdir(ctx, "art_real_nim"),
      "--objective", "Write src/app.nim that prints OK:nimfactory when executed with no arguments",
      "--route", "api", "--command-id", "cmd-real-nim-ask",
    ],
    cwd = some(ctx.workdir), env = apiEnv, timeoutS = 90.0,
  )
  telRecords.add(telemetryFromCli(nimAsk))
  let nimAskDiag =
    if nimAsk.lastJson.isSome:
      " verdict=" & jsonStr(nimAsk.lastJson.get(), "verdict") &
      " msg=" & redactSecrets(jsonStr(nimAsk.lastJson.get(), "message"))
    else:
      " err=" & redactSecrets(nimAsk.stderrRaw.strip())
  t.check(not nimAsk.crashed and nimAsk.returncode == 0, "Real-API Nim ask failed: rc=" & $nimAsk.returncode & nimAskDiag)

  let nimRun = driver.run(
    [
      "project", "run", "--store", ctx.workdir / "real_nim.sqlite", "--project-id", "real_nim_cli",
      "--cwd", nimWs, "--artifact-dir", ctx.workdir / "art_real_nim",
      "--worktree", ensureWorkSubdir(ctx, "wt_real_nim"),
      "--route", "api", "--command-id", "cmd-real-nim-run",
    ],
    cwd = some(ctx.workdir), env = apiEnv, timeoutS = 120.0,
  )
  telRecords.add(telemetryFromCli(nimRun))
  t.check(not nimRun.crashed and nimRun.returncode == 0, "Real-API Nim run failed: rc=" & $nimRun.returncode)
  if nimRun.lastJson.isSome:
    let nj = nimRun.lastJson.get()
    t.check(jsonBool(nj, "ok") and jsonStr(nj, "verdict") == "done", "Real-API Nim verdict=" & jsonStr(nj, "verdict"))
    let nimTree =
      if jsonStr(nj, "delivered_tree").len > 0: jsonStr(nj, "delivered_tree")
      else: jsonStr(nj, "accepted_tree_ref")
    t.check(nimTree.len > 0 and fileExists(nimTree / "src" / "app.nim"), "Real-API Nim delivered_tree missing src/app.nim: " & nimTree)
    if nimTree.len > 0 and fileExists(nimTree / "src" / "app.nim"):
      createDir(nimTree / "build")
      let comp = runExternalCommand(
        "nim", ["c", "--hints:off", "--warnings:off", "--nimcache:" & (ctx.workdir / "nc_real_nim"), "-o:" & (nimTree / "build" / "app"), "src/app.nim"],
        cwd = nimTree, timeoutS = 30.0,
      )
      t.check(comp.returncode == 0, "Real-API Nim compile failed: " & comp.stderrRaw)
      if comp.returncode == 0:
        let runApp = runExternalCommand(nimTree / "build" / "app", [], cwd = nimTree, timeoutS = 10.0)
        t.check(runApp.returncode == 0 and "OK" in runApp.stdoutRaw, "Real-API Nim execution output: " & runApp.stdoutRaw)

  let agg = aggregateTelemetry(telRecords)
  t.check(agg.totalTokens > 0, "Real-API telemetry totalTokens must be > 0")
  t.check(agg.accountingKind != "none", "Real-API telemetry accountingKind must not be none")
  trackerToOutcome(ctx, t, telemetry = agg)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
