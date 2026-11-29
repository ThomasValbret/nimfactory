import std/[options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA1-002",
  "tier": 4,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-09", "F-10", "F-11"],
  "title": "Workload T4-02: Offline Extra-Language Builder (Go and Node.js)",
  "mode": "requires_binary",
  "requires_toolchains": ["go", "node"],
  "runner_kind": "nim_case",
  "timeout_sec": 180,
  "description": "Drives nimfactory_cli via MockLlmServer to create, ask, build, inspect, test, and run Go and Node.js CLI utilities across multiple inputs when go and node are on PATH."
}
"""

proc offlineMockEnv(srv: MockLlmServer): Table[string, string] =
  result = srv.envOverrides()
  result["NIMFACTORY_PROVIDER"] = "openai"
  result["GEMINI_API_KEY"] = ""
  result["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"

proc runExtraLang(
    ctx: CaseContext;
    driver: CliDriver;
    mockSrv: MockLlmServer;
    t: var CheckTracker;
    telRecords: var seq[TelemetryRecord];
    tag, projId, recipeName, mockFile, objective: string;
    seedFiles: openArray[(string, string)];
): string =
  mockSrv.reset()
  configureMockFromFile(mockSrv, mockLlmPath(ctx, mockFile))
  let env = offlineMockEnv(mockSrv)

  let wsDir = ensureWorkSubdir(ctx, "ws_" & tag)
  copyFile(recipePath(ctx, recipeName), wsDir / "recipe.json")
  for (rel, content) in seedFiles:
    writeProjectFile(wsDir, rel, content)

  let storePath = ctx.workdir / (tag & ".sqlite")
  let artDir = ensureWorkSubdir(ctx, "art_" & tag)
  let wtDir = ensureWorkSubdir(ctx, "wt_" & tag)

  let createRes = driver.run(
    [
      "project", "create", "--store", storePath, "--project-id", projId,
      "--cwd", wsDir, "--objective", objective,
      "--command-id", "cmd-" & tag & "-create",
    ],
    cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
  )
  telRecords.add(telemetryFromCli(createRes))
  t.check(not createRes.crashed, tag & " create crashed")
  t.check(createRes.stdoutParseErrors.len == 0, tag & " create invalid NDJSON")
  t.check(createRes.returncode == 0, tag & " create failed: rc=" & $createRes.returncode)
  t.check(createRes.lastJson.isSome, tag & " create emitted no JSON")
  if createRes.lastJson.isSome:
    t.check(jsonBool(createRes.lastJson.get(), "ok"), tag & " create ok != true")

  let askRes = driver.run(
    [
      "project", "ask", "--store", storePath, "--project-id", projId,
      "--cwd", wsDir, "--artifact-dir", artDir,
      "--objective", objective, "--route", "api",
      "--command-id", "cmd-" & tag & "-ask",
    ],
    cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
  )
  telRecords.add(telemetryFromCli(askRes))
  t.check(not askRes.crashed, tag & " ask crashed")
  t.check(askRes.stdoutParseErrors.len == 0, tag & " ask invalid NDJSON")
  t.check(askRes.returncode == 0, tag & " ask failed: rc=" & $askRes.returncode)
  t.check(askRes.lastJson.isSome, tag & " ask emitted no JSON")
  if askRes.lastJson.isSome:
    t.check(jsonBool(askRes.lastJson.get(), "ok"), tag & " ask ok != true")

  let runRes = driver.run(
    [
      "project", "run", "--store", storePath, "--project-id", projId,
      "--cwd", wsDir, "--artifact-dir", artDir,
      "--worktree", wtDir, "--route", "api",
      "--command-id", "cmd-" & tag & "-run",
    ],
    cwd = some(ctx.workdir), env = env, timeoutS = 60.0,
  )
  telRecords.add(telemetryFromCli(runRes))
  t.check(not runRes.crashed, tag & " run crashed")
  t.check(runRes.stdoutParseErrors.len == 0, tag & " run invalid NDJSON")
  t.check(runRes.returncode == 0, tag & " run failed: rc=" & $runRes.returncode)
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
    t.check(jsonBool(j, "ok"), tag & " run ok != true")
    t.check(jsonStr(j, "verdict") == "done", tag & " verdict != done: " & jsonStr(j, "verdict"))
    return jsonStr(j, "delivered_tree")
  ""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  var telRecords: seq[TelemetryRecord] = @[]

  let mockSrv = newMockLlmServer().start()
  try:
    # 1. Go CLI workspace (dedicated go_app_sequence.json)
    let goTree = runExtraLang(
      ctx, driver, mockSrv, t, telRecords,
      tag = "go",
      projId = "t4_go",
      recipeName = "go_cli_recipe_v02.json",
      mockFile = "go_app_sequence.json",
      objective = "Build Go CLI doubling sum utility",
      seedFiles = [
        ("AGENTS.md", "# Go CLI\nStdlib only.\n"),
        ("go.mod", "module example.com/nfgo\n\ngo 1.22\n"),
        ("main.go", "// PLACEHOLDER\n"),
      ],
    )
    t.check(goTree.len > 0 and fileExists(goTree / "main.go"), "Go delivered_tree missing main.go")
    t.check(goTree.len > 0 and fileExists(goTree / "main_test.go"), "Go delivered_tree missing main_test.go")
    if goTree.len > 0 and fileExists(goTree / "main.go"):
      let goTest = runExternalCommand("go", ["test", "-v", "./..."], cwd = goTree, timeoutS = 30.0)
      t.check(goTest.returncode == 0, "go test failed: " & goTest.stderrRaw & goTest.stdoutRaw)
      t.check("PASS" in goTest.stdoutRaw, "go test output missing PASS: " & goTest.stdoutRaw)
      let goExec1 = runExternalCommand("go", ["run", ".", "3", "4"], cwd = goTree, timeoutS = 30.0)
      t.check(goExec1.returncode == 0 and "DOUBLE_SUM=14" in goExec1.stdoutRaw,
        "go run 3 4 unexpected output: " & goExec1.stdoutRaw)
      let goExec2 = runExternalCommand("go", ["run", ".", "5", "10"], cwd = goTree, timeoutS = 30.0)
      t.check(goExec2.returncode == 0 and "DOUBLE_SUM=30" in goExec2.stdoutRaw,
        "go run 5 10 unexpected output: " & goExec2.stdoutRaw)

    # 2. Node.js CLI workspace (dedicated node_app_sequence.json)
    let nodeTree = runExtraLang(
      ctx, driver, mockSrv, t, telRecords,
      tag = "node",
      projId = "t4_node",
      recipeName = "node_cli_recipe_v02.json",
      mockFile = "node_app_sequence.json",
      objective = "Build Node.js ESM slugify CLI",
      seedFiles = [
        ("AGENTS.md", "# Node CLI\nESM stdlib only.\n"),
        ("package.json", "{\"name\":\"nf-node-cli\",\"version\":\"1.0.0\",\"type\":\"module\"}\n"),
        ("src/index.mjs", "// PLACEHOLDER\n"),
      ],
    )
    t.check(nodeTree.len > 0 and fileExists(nodeTree / "src" / "index.mjs"), "Node delivered_tree missing src/index.mjs")
    t.check(nodeTree.len > 0 and fileExists(nodeTree / "tests" / "index.test.mjs"), "Node delivered_tree missing tests/index.test.mjs")
    if nodeTree.len > 0 and fileExists(nodeTree / "src" / "index.mjs"):
      let nodeTest = runExternalCommand("node", ["--test", "tests/index.test.mjs"], cwd = nodeTree, timeoutS = 20.0)
      t.check(nodeTest.returncode == 0, "node --test failed: " & nodeTest.stderrRaw & nodeTest.stdoutRaw)
      let nodeExec1 = runExternalCommand("node", ["src/index.mjs", "Hello NimFactory 2026!"], cwd = nodeTree, timeoutS = 15.0)
      t.check(nodeExec1.returncode == 0 and "SLUG=hello-nimfactory-2026" in nodeExec1.stdoutRaw,
        "node exec 1 unexpected output: " & nodeExec1.stdoutRaw)
      let nodeExec2 = runExternalCommand("node", ["src/index.mjs", "Test 42"], cwd = nodeTree, timeoutS = 15.0)
      t.check(nodeExec2.returncode == 0 and "SLUG=test-42" in nodeExec2.stdoutRaw,
        "node exec 2 unexpected output: " & nodeExec2.stdoutRaw)
  finally:
    mockSrv.destroy()

  let agg = aggregateTelemetry(telRecords)
  t.check(agg.wallClockMs > 0, "wall_clock_ms must be > 0")
  t.check(agg.totalTokens > 0, "total_tokens must be > 0")
  if ctx.ledgerPath.isSome:
    t.check(not fileExists(ctx.ledgerPath.get()), "offline test unexpectedly created real-API budget ledger")
  trackerToOutcome(ctx, t, telemetry = agg)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
