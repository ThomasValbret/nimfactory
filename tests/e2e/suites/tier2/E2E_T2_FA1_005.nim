import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA1-005",
  "tier": 2,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-08", "F-13"],
  "title": "Empty plan rejected (plan_failed) and HTTP 500 local provider yields model_failed without crash",
  "mode": "requires_binary",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)

  # (a) Empty plan
  let demoRepo = ctx.workdir / "demo_empty"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
  let emptySrv = newMockLlmServer().start()
  var askRes: CliResult
  try:
    emptySrv.enqueueFile(ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject" / "empty_plan.json")
    askRes = driver.project(
      "ask", ctx.workdir / "empty.db",
      projectId = some("p_empty"), cwdPath = some(demoRepo),
      objective = some("Empty plan"), route = some("api"),
      env = emptySrv.envOverrides(),
    )
  finally:
    emptySrv.destroy()
  t.check(askRes.returncode != 0, "empty_plan unexpectedly exited 0")
  if askRes.lastJson.isSome:
    let j = askRes.lastJson.get()
    t.check(jsonStr(j, "verdict") == "plan_failed", "expected plan_failed, got: " & jsonStr(j, "verdict"))
    t.check(j.getOrDefault("steps").len == 0, "expected 0 steps on plan_failed")
  else:
    t.check(false, "empty_plan ask emitted no JSON")

  # (b) MockLlmServer http_500 on mission-fix --route local
  let srv = newMockLlmServer().start()
  try:
    srv.setFaultMode("http_500")
    let fixRes = driver.run(
      [
        "mission-fix",
        "--repo", ctx.repoRoot / "fixtures" / "e2e_bugfix" / "variant_a",
        "--oracle", ctx.repoRoot / "fixtures" / "e2e_bugfix" / "oracle",
        "--route", "local",
        "--target", "src/normalize.nim",
        "--diagnosis", "off by one",
      ],
      cwd = some(ctx.workdir),
      env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
      timeoutS = 30.0,
    )
    t.check(fixRes.returncode != 0, "http_500 mission-fix unexpectedly exited 0")
    t.check(not fixRes.crashed, "http_500 caused crash")
    t.check(fixRes.stdoutParseErrors.len == 0, "http_500 stdout invalid NDJSON")
    if fixRes.lastJson.isSome:
      t.check(jsonStr(fixRes.lastJson.get(), "verdict") == "model_failed", "expected model_failed, got: " & jsonStr(fixRes.lastJson.get(), "verdict"))
    else:
      t.check(false, "mission-fix emitted no JSON")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
