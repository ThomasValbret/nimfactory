import std/[options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA1-001",
  "tier": 4,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-09", "F-10", "F-11", "F-16"],
  "title": "Workload T4-01: Offline Multi-Language Autonomous Prompt-to-App (Python, Nim, C)",
  "mode": "requires_binary",
  "requires_toolchains": ["python3", "nim", "gcc"],
  "runner_kind": "nim_case",
  "timeout_sec": 180,
  "description": "Drives nimfactory_cli via MockLlmServer to create, ask, build, inspect, verify, and independently execute Python, Nim, and C CLI apps across multiple inputs in fresh workspaces."
}
"""

proc offlineMockEnv(srv: MockLlmServer): Table[string, string] =
  result = srv.envOverrides()
  result["NIMFACTORY_PROVIDER"] = "openai"
  result["GEMINI_API_KEY"] = ""
  result["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"

proc runLangBuild(
    ctx: CaseContext;
    driver: CliDriver;
    t: var CheckTracker;
    telRecords: var seq[TelemetryRecord];
    tag, recipeName, mockFile, objective, placeholderPath, placeholderContent: string;
): string =
  let wsDir = ensureWorkSubdir(ctx, "ws_" & tag)
  let storePath = ctx.workdir / (tag & ".sqlite")
  let artDir = ensureWorkSubdir(ctx, "art_" & tag)
  let wtDir = ensureWorkSubdir(ctx, "wt_" & tag)
  let projId = "t4_" & tag

  copyFile(recipePath(ctx, recipeName), wsDir / "recipe.json")
  writeProjectFile(wsDir, "AGENTS.md", "# " & tag & "\nUse standard library only.\n")
  writeProjectFile(wsDir, placeholderPath, placeholderContent)
  if tag == "py":
    writeProjectFile(wsDir, "tests/test_main.py", "import unittest\nclass T(unittest.TestCase):\n    def test_seed_placeholder(self): self.fail(\"PLACEHOLDER_PY_TEST_NOT_REPLACED\")\n")

  let mockSrv = newMockLlmServer().start()
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, mockFile))
    let env = offlineMockEnv(mockSrv)

    let createRes = driver.run(
      [
        "project", "create",
        "--store", storePath,
        "--project-id", projId,
        "--cwd", wsDir,
        "--objective", objective,
        "--command-id", "cmd-" & tag & "-create",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(createRes))
    t.check(not createRes.crashed, tag & " create crashed")
    t.check(createRes.stdoutParseErrors.len == 0, tag & " create invalid NDJSON")
    t.check(createRes.returncode == 0, tag & " create rc=" & $createRes.returncode)
    t.check(createRes.lastJson.isSome, tag & " create emitted no JSON")
    if createRes.lastJson.isSome:
      let cj = createRes.lastJson.get()
      t.check(jsonBool(cj, "ok"), tag & " create ok != true")
      t.check(jsonStr(cj, "verdict") == "project_created", tag & " create verdict=" & jsonStr(cj, "verdict"))

    let askRes = driver.run(
      [
        "project", "ask",
        "--store", storePath,
        "--project-id", projId,
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--objective", objective,
        "--route", "api",
        "--command-id", "cmd-" & tag & "-ask",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(askRes))
    t.check(not askRes.crashed, tag & " ask crashed")
    t.check(askRes.stdoutParseErrors.len == 0, tag & " ask invalid NDJSON")
    t.check(askRes.returncode == 0, tag & " ask rc=" & $askRes.returncode)
    t.check(askRes.lastJson.isSome, tag & " ask emitted no JSON")
    if askRes.lastJson.isSome:
      t.check(jsonBool(askRes.lastJson.get(), "ok"), tag & " ask ok != true")

    let runRes = driver.run(
      [
        "project", "run",
        "--store", storePath,
        "--project-id", projId,
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--worktree", wtDir,
        "--route", "api",
        "--command-id", "cmd-" & tag & "-run",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(runRes))
    t.check(not runRes.crashed, tag & " run crashed")
    t.check(runRes.stdoutParseErrors.len == 0, tag & " run invalid NDJSON")
    t.check(runRes.returncode == 0, tag & " run rc=" & $runRes.returncode)
    t.check(mockSrv.callCount() > 0, tag & " made 0 calls to MockLlmServer")

    var sawOpenAiPath = false
    for req in mockSrv.requests():
      if req.path in ["/v1/chat/completions", "/chat/completions", "/v1/responses"]:
        sawOpenAiPath = true
        break
    t.check(sawOpenAiPath, tag & " did not hit OpenAI endpoint (/v1/chat/completions or /v1/responses) on MockLlmServer")

    let inspRes = driver.inspectRun(storePath, "project:" & projId, timeoutS = 20.0)
    t.check(not inspRes.crashed, tag & " inspect crashed")
    t.check(inspRes.stdoutParseErrors.len == 0, tag & " inspect invalid NDJSON")
    t.check(inspRes.returncode == 0, tag & " inspect rc=" & $inspRes.returncode)
    t.check(inspRes.lastJson.isSome, tag & " inspect emitted no JSON")

    t.check(runRes.lastJson.isSome, tag & " run emitted no JSON")
    if runRes.lastJson.isSome:
      let j = runRes.lastJson.get()
      t.check(jsonBool(j, "ok"), tag & " ok != true")
      t.check(jsonStr(j, "verdict") == "done", tag & " verdict != done: " & jsonStr(j, "verdict"))
      return jsonStr(j, "delivered_tree")
  finally:
    mockSrv.destroy()
  ""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  var telRecords: seq[TelemetryRecord] = @[]

  # 1. Python CLI
  let pyTree = runLangBuild(
    ctx, driver, t, telRecords,
    tag = "py",
    recipeName = "python_cli_recipe_v02.json",
    mockFile = "py_app_sequence.json",
    objective = "Build a Python CLI JSON stats utility",
    placeholderPath = "src/main.py",
    placeholderContent = "# PLACEHOLDER_PY_MAIN\n",
  )
  t.check(pyTree.len > 0 and fileExists(pyTree / "src" / "main.py"), "Python delivered_tree missing src/main.py")
  t.check(pyTree.len > 0 and fileExists(pyTree / "tests" / "test_main.py"), "Python delivered_tree missing tests/test_main.py")
  if pyTree.len > 0 and fileExists(pyTree / "src" / "main.py"):
    if fileExists(pyTree / "tests" / "test_main.py"):
      let pyTestSrc = readFile(pyTree / "tests" / "test_main.py")
      t.check("TestStats" in pyTestSrc, "Python delivered_tree tests/test_main.py missing TestStats")
      t.check("PLACEHOLDER_PY_TEST_NOT_REPLACED" notin pyTestSrc and "assertTrue(True)" notin pyTestSrc,
        "Python delivered_tree tests/test_main.py still contains unreplaced seed placeholder")
      let pyUnit = runExternalCommand("python3", ["-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"], cwd = pyTree, timeoutS = 20.0)
      t.check(pyUnit.returncode == 0, "Python unittest failed: " & pyUnit.stderrRaw & pyUnit.stdoutRaw)
      t.check("Ran 3 tests" in pyUnit.stderrRaw, "Python unittest did not run 3 tests: " & pyUnit.stderrRaw & pyUnit.stdoutRaw)
    let pyOut1 = runExternalCommand("python3", ["src/main.py", "[2,4,6]"], cwd = pyTree, timeoutS = 15.0)
    t.check(pyOut1.returncode == 0, "Python built app [2,4,6] failed: " & pyOut1.stderrRaw)
    t.check("\"sum\": 12" in pyOut1.stdoutRaw or "\"sum\":12" in pyOut1.stdoutRaw, "Python [2,4,6] output mismatch: " & pyOut1.stdoutRaw)
    let pyOut2 = runExternalCommand("python3", ["src/main.py", "[10,20]"], cwd = pyTree, timeoutS = 15.0)
    t.check(pyOut2.returncode == 0, "Python built app [10,20] failed: " & pyOut2.stderrRaw)
    t.check("\"sum\": 30" in pyOut2.stdoutRaw or "\"sum\":30" in pyOut2.stdoutRaw, "Python [10,20] output mismatch: " & pyOut2.stdoutRaw)

  # 2. Nim CLI
  let nimTree = runLangBuild(
    ctx, driver, t, telRecords,
    tag = "nim",
    recipeName = "nim_cli_recipe_v02.json",
    mockFile = "nim_app_sequence.json",
    objective = "Build a Nim CLI line filter utility",
    placeholderPath = "src/app.nim",
    placeholderContent = "# PLACEHOLDER_NIM_APP\n",
  )
  t.check(nimTree.len > 0 and fileExists(nimTree / "src" / "app.nim"), "Nim delivered_tree missing src/app.nim")
  if nimTree.len > 0 and fileExists(nimTree / "src" / "app.nim"):
    let nimBin = ctx.workdir / "nim_app_verify"
    let compNim = runExternalCommand(
      "nim", ["c", "--hints:off", "--warnings:off", "--nimcache:" & (ctx.workdir / "nc_nim"), "-o:" & nimBin, "src/app.nim"],
      cwd = nimTree, timeoutS = 30.0,
    )
    t.check(compNim.returncode == 0, "Nim built app compile failed: " & compNim.stderrRaw)
    if compNim.returncode == 0:
      let execNim1 = runExternalCommand(nimBin, ["OK"], cwd = nimTree, timeoutS = 15.0)
      t.check(execNim1.returncode == 0, "Nim app OK execution failed")
      t.check("MATCHES=2" in execNim1.stdoutRaw and "OK:ready" in execNim1.stdoutRaw,
        "Nim app OK unexpected output: " & execNim1.stdoutRaw)
      let execNim2 = runExternalCommand(nimBin, ["SKIP"], cwd = nimTree, timeoutS = 15.0)
      t.check(execNim2.returncode == 0, "Nim app SKIP execution failed")
      t.check("MATCHES=1" in execNim2.stdoutRaw and "SKIP:idle" in execNim2.stdoutRaw,
        "Nim app SKIP unexpected output: " & execNim2.stdoutRaw)

  # 3. C CLI
  let cTree = runLangBuild(
    ctx, driver, t, telRecords,
    tag = "c",
    recipeName = "c_cli_recipe_v02.json",
    mockFile = "c_app_sequence.json",
    objective = "Build a C CLI checksum utility",
    placeholderPath = "src/main.c",
    placeholderContent = "/* PLACEHOLDER_C_MAIN */\n",
  )
  t.check(cTree.len > 0 and fileExists(cTree / "src" / "main.c"), "C delivered_tree missing src/main.c")
  if cTree.len > 0 and fileExists(cTree / "src" / "main.c"):
    let cBin = ctx.workdir / "c_app_verify"
    let compC = runExternalCommand("gcc", ["-Wall", "-Wextra", "-O2", "src/main.c", "-o", cBin], cwd = cTree, timeoutS = 20.0)
    t.check(compC.returncode == 0, "C built app compile failed: " & compC.stderrRaw)
    if compC.returncode == 0:
      let execC1 = runExternalCommand(cBin, ["nimfactory"], cwd = cTree, timeoutS = 15.0)
      t.check(execC1.returncode == 0, "C app nimfactory execution failed")
      t.check("LEN=10 SUM=1084" in execC1.stdoutRaw, "C app nimfactory unexpected output: " & execC1.stdoutRaw)
      let execC2 = runExternalCommand(cBin, ["abc"], cwd = cTree, timeoutS = 15.0)
      t.check(execC2.returncode == 0, "C app abc execution failed")
      t.check("LEN=3 SUM=294" in execC2.stdoutRaw, "C app abc unexpected output: " & execC2.stdoutRaw)

  let agg = aggregateTelemetry(telRecords)
  t.check(agg.wallClockMs > 0, "wall_clock_ms must be > 0")
  t.check(agg.totalTokens > 0, "total_tokens must be > 0")
  if ctx.ledgerPath.isSome:
    t.check(not fileExists(ctx.ledgerPath.get()), "offline test unexpectedly created real-API budget ledger")
  trackerToOutcome(ctx, t, telemetry = agg)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
