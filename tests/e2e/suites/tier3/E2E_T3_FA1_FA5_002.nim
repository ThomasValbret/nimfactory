import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA1-FA5-002",
  "tier": 3,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-10", "F-13", "F-14"],
  "title": "Pairwise FA1xFA5: Builder with explicit recovery after BrokerPort 429 and oversized frugal context guard",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Verifies one physical send on HTTP 429, explicit retry under a distinct command and direct-profile attempt, and frugal PrepOrder context budget without silent truncation of oversized files."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let wsDir = ensureWorkSubdir(ctx, "ws_oversized")
  copyTreeRec(workspaceFixtureDir(ctx, "oversized_context_py"), wsDir)
  # Ensure huge_blob.txt is genuinely oversized (> 80KB) with a detectable marker
  var blob = "# OVERSIZED_DATA_HEADER\n"
  for i in 0 ..< 2500:
    blob.add("ROW_" & $i & "_DO_NOT_TRUNCATE_SILENTLY_PAYLOAD_PADDING_0123456789ABCDEF\n")
  writeFile(wsDir / "data" / "huge_blob.txt", blob)

  let storePath = ctx.workdir / "oversized.sqlite"
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  let wtDir = ensureWorkSubdir(ctx, "worktrees")
  var telRecords: seq[TelemetryRecord] = @[]

  let mockSrv = newMockLlmServer().start()
  try:
    # Enqueue one 429 fault before role-mapped plan/impl responses
    mockSrv.enqueue(initMockResponse(content = "rate limited", status = 429, faultMode = some("http_429")))
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "oversized_py_sequence.json"))
    let env = mockSrv.envOverrides()

    let refusedAsk = driver.run(
      [
        "project", "ask",
        "--store", storePath,
        "--project-id", "t3_oversized",
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--objective", "Check src/main.py without silently truncating oversized context",
        "--route", "api",
        "--command-id", "cmd-t3-002-ask-429",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(refusedAsk))
    t.check(not refusedAsk.crashed, "project ask crashed under 429 fault")
    t.check(refusedAsk.stdoutParseErrors.len == 0, "project ask stdout invalid NDJSON under 429")
    t.check(refusedAsk.returncode != 0, "429 must not report successful planning")
    t.check(mockSrv.callCount() == 1, "profiled 429 must cause exactly one HTTP call")
    var firstAttempt = ""
    if refusedAsk.lastJson.isSome:
      let j = refusedAsk.lastJson.get()
      t.check(not jsonBool(j, "ok"), "429 must not report success")
      t.check(jsonStr(j, "verdict") in ["api_unavailable", "model_failed"],
        "unexpected 429 verdict: " & jsonStr(j, "verdict"))
      t.check(jsonInt(j, "current_plan_version") == 0, "429 must not create a plan")
      let receipt = j{"provider", "direct_profile_admission"}
      t.check(jsonBool(receipt, "broker_invoked"), "429 must retain its broker receipt")
      t.check(jsonStr(receipt, "profile_id") == "planner", "429 must retain the planner profile")
      firstAttempt = jsonStr(receipt, "attempt_id")
      t.check(firstAttempt.len > 0, "429 missing direct attempt identity")
    else:
      t.check(false, "429 emitted no JSON receipt")

    # The operator explicitly retries planning. A different command prevents
    # replaying the previous receipt, and the same project/goal is retained.
    let askRes = driver.run(
      [
        "project", "ask",
        "--store", storePath,
        "--project-id", "t3_oversized",
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--objective", "Check src/main.py without silently truncating oversized context",
        "--route", "api",
        "--command-id", "cmd-t3-002-ask-retry",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(askRes))
    t.check(not askRes.crashed, "explicit project ask retry crashed")
    t.check(askRes.stdoutParseErrors.len == 0, "explicit project ask retry stdout invalid NDJSON")
    t.check(askRes.returncode == 0, "explicit planning retry failed: " & askRes.stdoutRaw)
    t.check(mockSrv.callCount() == 2, "explicit retry must cause exactly one additional HTTP call")
    if askRes.lastJson.isSome:
      let j = askRes.lastJson.get()
      t.check(jsonBool(j, "ok") and jsonInt(j, "current_plan_version") == 1,
        "explicit retry must produce the first valid plan")
      let receipt = j{"provider", "direct_profile_admission"}
      let secondAttempt = jsonStr(receipt, "attempt_id")
      t.check(jsonBool(receipt, "broker_invoked") and jsonStr(receipt, "profile_id") == "planner",
        "explicit retry must use the planner profile")
      t.check(secondAttempt.len > 0 and firstAttempt.len > 0 and secondAttempt != firstAttempt,
        "explicit retry must carry a fresh direct attempt identity")
    else:
      t.check(false, "explicit retry emitted no JSON receipt")

    let runRes = driver.run(
      [
        "project", "run",
        "--store", storePath,
        "--project-id", "t3_oversized",
        "--cwd", wsDir,
        "--artifact-dir", artDir,
        "--worktree", wtDir,
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(runRes))
    t.check(not runRes.crashed, "project run crashed")
    t.check(runRes.stdoutParseErrors.len == 0, "project run stdout invalid NDJSON")
    t.check(mockSrv.callCount() > 0, "BrokerPort did not route requests to MockLlmServer")

    # Verify frugal context did not blindly dump huge_blob.txt into prompt payloads
    for req in mockSrv.requests():
      t.check("OVERSIZED_DATA_HEADER" notin req.bodyRaw, "Oversized huge_blob.txt leaked into LLM prompt payload")
      t.check(req.bodyRaw.len < 65536, "Prompt payload exceeded 64KB frugal context limit: " & $req.bodyRaw.len)

    if runRes.lastJson.isSome:
      let j = runRes.lastJson.get()
      let verdict = jsonStr(j, "verdict")
      t.check(verdict in ["done", "blocked", "api_unavailable", "provider_error"],
        "unexpected verdict: " & verdict)
      if verdict == "done":
        t.check(jsonBool(j, "ok"), "verdict=done must have ok=true")
    else:
      t.check(false, "project run emitted no JSON receipt")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
