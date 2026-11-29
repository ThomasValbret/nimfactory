import std/[options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA5-003",
  "tier": 2,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "Slow provider timeout kills process tree cleanly within bounded timeout without crash",
  "mode": "requires_binary",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let srv = newMockLlmServer().start()
  try:
    srv.setFaultMode("slow_timeout")
    srv.setSlowDelay(5.0)
    let res = driver.run(
      [
        "mission-fix",
        "--repo", ctx.repoRoot / "fixtures" / "e2e_intervention" / "repo_b",
        "--oracle", ctx.repoRoot / "fixtures" / "e2e_intervention" / "oracle",
        "--route", "local",
        "--target", "src/labels.nim",
        "--diagnosis", "fix blank input",
      ],
      cwd = some(ctx.workdir),
      env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
      timeoutS = 1.0,
    )
    t.check(res.timedOut or res.returncode != 0, "expected timeout or nonzero rc")
    t.check(not res.crashed, "timeout run should not be marked crashed")
    t.check(res.durationMs < 4000, "timeout took too long: " & $res.durationMs & "ms")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
