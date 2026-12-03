import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA2-FA4-004",
  "tier": 3,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-07", "F-08"],
  "title": "Pairwise FA2xFA4: Atomic ActivationKey lease concurrency, command_id replay, and plan version guard",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Verifies command_id idempotence (0 new LLM calls), stale expected_plan_version rejection, and single-winner concurrent project step lease."
}
"""

type
  StepWorkerArg = object
    binPath: string
    storePath: string
    wsDir: string
    wtDir: string
    artDir: string
    workDir: string
    openaiBaseUrl: string
    ollamaHost: string
    cmdId: string
    resPtr: ptr CliResult

proc stepWorker(arg: StepWorkerArg) {.thread, gcsafe.} =
  var env = initTable[string, string]()
  env["OPENAI_API_KEY"] = "sk-mock-e2e-000000000000"
  env["OPENAI_BASE_URL"] = arg.openaiBaseUrl
  env["OPENAI_API_BASE"] = arg.openaiBaseUrl
  env["OLLAMA_HOST"] = arg.ollamaHost
  arg.resPtr[] = runCli(
    [
      "project", "step",
      "--store", arg.storePath,
      "--project-id", "t3_lease_proj",
      "--cwd", arg.wsDir,
      "--worktree", arg.wtDir,
      "--artifact-dir", arg.artDir,
      "--route", "api",
      "--command-id", arg.cmdId,
    ],
    cwd = some(arg.workDir),
    env = env,
    timeoutS = 30.0,
    binary = some(arg.binPath),
  )

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let wsDir = ensureWorkSubdir(ctx, "ws_two_step")
  copyTreeRec(workspaceFixtureDir(ctx, "two_step_py"), wsDir)
  let storePath = ctx.workdir / "lease.sqlite"
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  let wt1 = ensureWorkSubdir(ctx, "wt1")
  let wt2 = ensureWorkSubdir(ctx, "wt2")
  var telRecords: seq[TelemetryRecord] = @[]

  let mockSrv = newMockLlmServer().start()
  try:
    let planResp = initMockResponse(
      content = $( %*{
        "summary": "Two step greeting",
        "hypothesis": "Atomic lease test",
        "optional_question": "",
        "final_criteria": ["chk-two-step-py"],
        "steps": [
          {"id": "step_1", "title": "Update greeting", "depends_on": [], "postconditions": ["unittest passes"]}
        ],
        "mandate_sketch": {"goal": "Update greeting", "constraints": [], "files_likely": ["src/app.py"]},
      }),
      promptTokens = 120,
      completionTokens = 55,
    )
    let slowImpl = initMockResponse(
      content = $( %*{
        "target_file": "src/app.py",
        "decision": "approve_status",
        "edits": [{"oldText": "STATUS = \"pending\"", "newText": "STATUS = \"approved\""}],
      }),
      promptTokens = 160,
      completionTokens = 65,
      delayS = 1.2,
    )
    mockSrv.setRoleMap({
      "Tu proposes un plan": planResp,
      "Réalise cette étape dans le mandat": slowImpl,
      "Tu révises la version active": planResp,
    }.toTable)
    let env = mockSrv.envOverrides()

    # 1. ask_plan + idempotent command_id replay
    let ask1 = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "t3_lease_proj",
        "--cwd", wsDir, "--artifact-dir", artDir, "--objective", "Approve status",
        "--route", "api", "--command-id", "cmd-ask-idem-1",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(ask1))
    t.check(ask1.returncode == 0, "initial project ask failed: rc=" & $ask1.returncode)
    let countAfterAsk = mockSrv.callCount()
    t.check(countAfterAsk > 0, "project ask did not invoke MockLlmServer")

    let askReplay = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "t3_lease_proj",
        "--cwd", wsDir, "--artifact-dir", artDir, "--objective", "Approve status",
        "--route", "api", "--command-id", "cmd-ask-idem-1",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    t.check(askReplay.returncode == 0, "replayed project ask failed: rc=" & $askReplay.returncode)
    t.check(mockSrv.callCount() == countAfterAsk, "idempotent command_id replay triggered new LLM calls")
    if askReplay.lastJson.isSome:
      t.check(jsonBool(askReplay.lastJson.get(), "replayed"), "replay missing replayed=true")

    # 2. Stale expected_plan_version must be rejected
    let staleRev = driver.run(
      [
        "project", "revise", "--store", storePath, "--project-id", "t3_lease_proj",
        "--cwd", wsDir, "--refinement", "Stale attempt", "--route", "api",
        "--expected-plan-version", "99", "--command-id", "cmd-rev-stale",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    t.check(staleRev.returncode != 0, "stale expected_plan_version=99 unexpectedly succeeded")
    if staleRev.lastJson.isSome:
      t.check(jsonStr(staleRev.lastJson.get(), "verdict") == "stale_plan_version",
        "expected stale_plan_version verdict, got " & jsonStr(staleRev.lastJson.get(), "verdict"))
    t.check(mockSrv.callCount() == countAfterAsk, "stale revise made an LLM call")

    # 3. Concurrent project step contention on same ActivationKey
    var resA: CliResult
    var resB: CliResult
    var thrA: Thread[StepWorkerArg]
    var thrB: Thread[StepWorkerArg]
    let baseCalls = mockSrv.callCount()
    createThread(thrA, stepWorker, StepWorkerArg(
      binPath: cliOpt.get(), storePath: storePath, wsDir: wsDir, wtDir: wt1,
      artDir: artDir, workDir: ctx.workdir, openaiBaseUrl: mockSrv.openaiBaseUrl,
      ollamaHost: mockSrv.ollamaHost, cmdId: "cmd-step-race-a", resPtr: addr resA,
    ))
    sleep(80)
    createThread(thrB, stepWorker, StepWorkerArg(
      binPath: cliOpt.get(), storePath: storePath, wsDir: wsDir, wtDir: wt2,
      artDir: artDir, workDir: ctx.workdir, openaiBaseUrl: mockSrv.openaiBaseUrl,
      ollamaHost: mockSrv.ollamaHost, cmdId: "cmd-step-race-b", resPtr: addr resB,
    ))
    joinThread(thrA)
    joinThread(thrB)
    telRecords.add(telemetryFromCli(resA))
    telRecords.add(telemetryFromCli(resB))

    let winnerCount = (if resA.returncode == 0: 1 else: 0) + (if resB.returncode == 0: 1 else: 0)
    t.check(winnerCount == 1, "expected exactly 1 concurrent step winner, got " & $winnerCount)
    t.check(mockSrv.callCount() - baseCalls == 1,
      "expected exactly 1 LLM call during concurrent step contention, got " & $(mockSrv.callCount() - baseCalls))
    let loserRes = if resA.returncode != 0: resA else: resB
    if loserRes.returncode != 0 and loserRes.lastJson.isSome:
      let v = jsonStr(loserRes.lastJson.get(), "verdict")
      t.check(v in ["already_running", "command_active", "blocked", "lease_busy"],
        "unexpected contender verdict: " & v)
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
