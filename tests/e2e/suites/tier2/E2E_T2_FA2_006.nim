import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA2-006",
  "tier": 2,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-08", "F-13"],
  "title": "CLI project run --route api without API keys fails deterministically with exit 4 api_unavailable",
  "mode": "requires_binary",
  "requires_toolchains": [],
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
  let proj = ctx.workdir / "proj"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", proj)
  let store = ctx.workdir / "nokey.db"

  let res = driver.run(
    [
      "project", "run",
      "--store", store,
      "--project-id", "p_nokey",
      "--cwd", proj,
      "--objective", "Export CSV",
      "--route", "api",
    ],
    cwd = some(ctx.workdir),
    env = {
      "OPENAI_API_KEY": "",
      "GEMINI_API_KEY": "",
      "GOOGLE_API_KEY": "",
      "ANTHROPIC_API_KEY": "",
      "NIMFACTORY_PROVIDER": "",
      "NIMFACTORY_MODEL": "",
      "NIMFACTORY_BASE_URL": "",
      "NIMFACTORY_DISABLE_KEYS_FILE": "1",
    }.toTable,
    timeoutS = 30.0,
  )
  t.check(res.returncode == 4, "expected exit 4, got " & $res.returncode)
  if res.lastJson.isSome:
    let j = res.lastJson.get()
    t.check(not jsonBool(j, "ok", true), "ok != false")
    t.check(jsonStr(j, "verdict") == "api_unavailable", "expected api_unavailable, got: " & jsonStr(j, "verdict"))
  else:
    t.check(false, "emitted no JSON")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
