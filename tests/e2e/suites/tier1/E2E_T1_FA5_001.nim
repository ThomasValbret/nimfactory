import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA5-001",
  "tier": 1,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "mission-fix --route local routes through BrokerPort to MockLlmServer /api/chat and passes oracle",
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

  # This fixture is a local-only mock, not a localhost relay to a paid provider.
  let hadLocalOnly = existsEnv("NIMFACTORY_LOCAL_ONLY")
  let previousLocalOnly = getEnv("NIMFACTORY_LOCAL_ONLY")
  putEnv("NIMFACTORY_LOCAL_ONLY", "1")
  defer:
    if hadLocalOnly: putEnv("NIMFACTORY_LOCAL_ONLY", previousLocalOnly)
    else: delEnv("NIMFACTORY_LOCAL_ONLY")

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let srv = newMockLlmServer().start()
  try:
    let payload = readFile(ctx.repoRoot / "fixtures" / "e2e_intervention" / "inject" / "ref_fix_b.json")
    srv.enqueue(initMockResponse(content = payload, promptTokens = 160, completionTokens = 45))

    let res = driver.run(
      [
        "mission-fix",
        "--repo", ctx.repoRoot / "fixtures" / "e2e_intervention" / "repo_b",
        "--oracle", ctx.repoRoot / "fixtures" / "e2e_intervention" / "oracle",
        "--route", "local",
        "--target", "src/labels.nim",
        "--diagnosis", "formatUserLabel ignores blank input",
      ],
      cwd = some(ctx.workdir),
      env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
      timeoutS = 45.0,
    )
    t.check(res.returncode == 0, "mission-fix rc=" & $res.returncode & " stderr=" & res.stderrRaw)
    t.check(res.stdoutParseErrors.len == 0, "stdout NDJSON errors")
    t.check(srv.callCount() == 1, "expected MockLlmServer callCount=1, got " & $srv.callCount())
    if srv.callCount() >= 1:
      t.check(srv.requests()[0].path == "/api/chat", "expected /api/chat, got: " & srv.requests()[0].path)
    if res.lastJson.isSome:
      let j = res.lastJson.get()
      t.check(jsonStr(j, "verdict") == "pass", "verdict != pass: " & jsonStr(j, "verdict"))
      t.check(jsonBool(j.getOrDefault("verify"), "ok"), "verify.ok != true")
      let prov = j.getOrDefault("provider")
      t.check(jsonStr(prov, "provider_kind") == "ollama", "provider_kind != ollama")
      t.check(jsonBool(prov, "cost_known"), "attested local provider cost must be known")
      t.check(jsonStr(prov, "cost_microusd") == "0", "attested local provider cost must be zero")
      t.check("provider_cost_microusd = 0" in jsonStr(prov, "cost_note"), "cost_note missing zero microusd note: " & jsonStr(prov, "cost_note"))
      t.check("host-attested local-only" in jsonStr(prov, "cost_note"), "cost_note must identify local-only host attestation")
    else:
      t.check(false, "mission-fix emitted no JSON")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
