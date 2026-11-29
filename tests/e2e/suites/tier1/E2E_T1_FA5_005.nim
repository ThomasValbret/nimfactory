import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA5-005",
  "tier": 1,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "mission-fix --local-model propagates model selection through BrokerPort to MockLlmServer",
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
  try:
    let edits = readFile(ctx.repoRoot / "fixtures" / "e2e_edits_apply" / "inject" / "valid_edits.json")
    srv.enqueue(initMockResponse(content = edits, model = some("qwen2.5-coder:14b")))

    let res = driver.run(
      [
        "mission-fix",
        "--repo", ctx.repoRoot / "fixtures" / "e2e_edits_apply" / "repo",
        "--oracle", ctx.repoRoot / "fixtures" / "e2e_edits_apply" / "oracle",
        "--route", "local",
        "--local-model", "qwen2.5-coder:14b",
        "--target", "src/sample.nim",
        "--diagnosis", "alpha and beta values incorrect",
      ],
      cwd = some(ctx.workdir),
      env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
      timeoutS = 45.0,
    )
    t.check(res.returncode == 0, "mission-fix rc=" & $res.returncode & " stderr=" & res.stderrRaw)
    if srv.callCount() >= 1:
      let req = srv.requests()[0]
      t.check(req.bodyJson.isSome and jsonStr(req.bodyJson.get(), "model") == "qwen2.5-coder:14b", "request model mismatch")
    else:
      t.check(false, "MockLlmServer received 0 requests")

    if res.lastJson.isSome:
      let j = res.lastJson.get()
      t.check(jsonStr(j, "verdict") == "pass", "verdict != pass: " & jsonStr(j, "verdict"))
      t.check(jsonStr(j.getOrDefault("provider"), "model") == "qwen2.5-coder:14b", "provider.model mismatch")
      t.check(jsonBool(j.getOrDefault("verify"), "ok"), "verify.ok != true")
    else:
      t.check(false, "mission-fix emitted no JSON")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
