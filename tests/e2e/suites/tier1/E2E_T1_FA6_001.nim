import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA6-001",
  "tier": 1,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16"],
  "title": "mission-fix reports accurate prompt/completion tokens and wall-clock telemetry extracted cleanly",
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
  let srv = newMockLlmServer().start()
  var tel = initTelemetryRecord()
  try:
    let payload = readFile(ctx.repoRoot / "fixtures" / "e2e_intervention" / "inject" / "ref_fix_b.json")
    srv.enqueue(initMockResponse(content = payload, promptTokens = 175, completionTokens = 62))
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
    t.check(res.returncode == 0, "mission-fix failed rc=" & $res.returncode)
    t.check(res.durationMs > 0, "durationMs must be > 0")
    if res.lastJson.isSome:
      let j = res.lastJson.get()
      let prov = j.getOrDefault("provider")
      t.check(jsonInt(prov, "prompt_tokens") == 175, "provider.prompt_tokens != 175")
      t.check(jsonInt(prov, "completion_tokens") == 62, "provider.completion_tokens != 62")
      t.check(jsonBool(prov, "usage_reported"), "provider.usage_reported != true")
      tel = extractTelemetryFromNdjson(@[prov], wallClockMs = res.durationMs)
      t.check(tel.promptTokens == 175, "tel.promptTokens != 175")
      t.check(tel.completionTokens == 62, "tel.completionTokens != 62")
      t.check(tel.totalTokens == 237, "tel.totalTokens != 237")
      t.check(tel.wallClockMs == res.durationMs, "tel.wallClockMs mismatch")
    else:
      t.check(false, "mission-fix emitted no JSON")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t, telemetry = tel)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
