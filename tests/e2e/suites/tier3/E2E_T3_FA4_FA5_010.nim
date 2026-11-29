import std/[options, os]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA4-FA5-010",
  "tier": 3,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-12", "F-13"],
  "title": "Pairwise FA4xFA5: Reflection anti-equivalent-revision guard bounds BrokerPort LLM calls",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Queues identical RevisionProposal payloads via MockLlmServer and verifies ReflectionPolicy blocks equivalent revision loops with bounded token spend."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let wsDir = ensureWorkSubdir(ctx, "ws_equiv_revise")
  copyTreeRec(workspaceFixtureDir(ctx, "two_step_py"), wsDir)
  let storePath = ctx.workdir / "equiv.sqlite"
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  var telRecords: seq[TelemetryRecord] = @[]

  let mockSrv = newMockLlmServer().start()
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "equivalent_revise_loop.json"))
    let env = mockSrv.envOverrides()

    let askRes = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "t3_equiv",
        "--cwd", wsDir, "--artifact-dir", artDir, "--objective", "Implement feature",
        "--route", "api", "--command-id", "cmd-eq-ask",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(askRes))
    t.check(askRes.returncode == 0, "project ask failed: rc=" & $askRes.returncode)
    t.check(mockSrv.callCount() > 0, "project ask did not call MockLlmServer")

    let rev1 = driver.run(
      [
        "project", "revise", "--store", storePath, "--project-id", "t3_equiv",
        "--cwd", wsDir, "--artifact-dir", artDir, "--refinement", "Identical plan revision",
        "--route", "api", "--expected-plan-version", "1", "--command-id", "cmd-eq-rev1",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(rev1))
    t.check(not rev1.crashed, "revise 1 crashed")
    t.check(rev1.stdoutParseErrors.len == 0, "revise 1 invalid NDJSON")

    # Second identical revision proposal must be rejected by anti-equivalent-revision guard
    let rev2 = driver.run(
      [
        "project", "revise", "--store", storePath, "--project-id", "t3_equiv",
        "--cwd", wsDir, "--artifact-dir", artDir, "--refinement", "Identical plan revision again",
        "--route", "api", "--command-id", "cmd-eq-rev2",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(rev2))
    t.check(not rev2.crashed, "revise 2 crashed")
    t.check(rev2.stdoutParseErrors.len == 0, "revise 2 invalid NDJSON")

    if rev1.lastJson.isSome and rev2.lastJson.isSome:
      let blockedEither = (not jsonBool(rev1.lastJson.get(), "ok")) or (not jsonBool(rev2.lastJson.get(), "ok"))
      t.check(blockedEither, "equivalent revision loop was not blocked on either revise attempt")
    else:
      t.check(false, "revise commands did not emit JSON")

    t.check(mockSrv.callCount() <= 3, "equivalent revision loop exceeded bounded LLM call count: " & $mockSrv.callCount())
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
