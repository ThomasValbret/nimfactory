import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA6-006",
  "tier": 2,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-13", "F-16"],
  "title": "Failed HTTP 500 provider reports ok=false, usage_reported=false, and 0 prompt/completion tokens",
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
  let srv = newMockLlmServer().start()
  try:
    srv.setFaultMode("http_500")
    let res = driver.run(
      [
        "mission-fix",
        "--repo", ctx.repoRoot / "fixtures" / "e2e_intervention" / "repo_b",
        "--oracle", ctx.repoRoot / "fixtures" / "e2e_intervention" / "oracle",
        "--route", "local",
        "--target", "src/labels.nim",
        "--diagnosis", "x",
      ],
      cwd = some(ctx.workdir),
      env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
      timeoutS = 30.0,
    )
    t.check(res.returncode == 4, "expected rc=4, got " & $res.returncode)
    if res.lastJson.isSome:
      let prov = res.lastJson.get().getOrDefault("provider")
      t.check(not jsonBool(prov, "ok", true), "provider.ok != false")
      t.check(not jsonBool(prov, "usage_reported", true), "provider.usage_reported != false")
      t.check(jsonInt(prov, "prompt_tokens", -1) == 0, "provider.prompt_tokens != 0")
      t.check(jsonInt(prov, "completion_tokens", -1) == 0, "provider.completion_tokens != 0")
    else:
      t.check(false, "mission-fix emitted no JSON")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
