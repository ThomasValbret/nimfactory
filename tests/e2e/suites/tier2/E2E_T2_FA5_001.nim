import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA5-001",
  "tier": 2,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "mission-fix --route api without API keys fails cleanly with exit 4 api_unavailable",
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
  let res = driver.run(
    [
      "mission-fix",
      "--repo", ctx.repoRoot / "fixtures" / "e2e_intervention" / "repo_b",
      "--symptom", ctx.repoRoot / "fixtures" / "e2e_intervention" / "SYMPTOM.md",
      "--oracle", ctx.repoRoot / "fixtures" / "e2e_intervention" / "oracle",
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
    timeoutS = 20.0,
  )
  t.check(res.returncode == 4, "expected rc=4, got " & $res.returncode)
  if res.lastJson.isSome:
    let j = res.lastJson.get()
    t.check(jsonStr(j, "verdict") == "api_unavailable", "expected api_unavailable, got: " & jsonStr(j, "verdict"))
    let prov = j.getOrDefault("provider")
    t.check(jsonStr(prov, "code") == "provider_unavailable", "provider.code != provider_unavailable")
    t.check(not jsonBool(prov, "available", true), "provider.available != false")
    t.check(not jsonBool(j.getOrDefault("verify"), "ran", true), "verify.ran != false")
  else:
    t.check(false, "emitted no JSON")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
