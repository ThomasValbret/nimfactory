import std/[json, options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA5-002",
  "tier": 2,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "BrokerPort handles all 6 MockLlmServer fault modes cleanly (exit 4 model_failed, zero crash, zero mutations)",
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
  let repoCopy = ctx.workdir / "repo_b"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "e2e_intervention" / "repo_b", repoCopy, [])
  let beforeSnap = snapshotFiles(repoCopy)

  let srv = newMockLlmServer().start()
  try:
    for fm in ["http_401", "http_429", "http_500", "malformed_json", "empty_content", "drop_connection"]:
      srv.setFaultMode(fm)
      let res = driver.run(
        [
          "mission-fix",
          "--repo", repoCopy,
          "--oracle", ctx.repoRoot / "fixtures" / "e2e_intervention" / "oracle",
          "--route", "local",
          "--target", "src/labels.nim",
          "--diagnosis", "fix blank input",
        ],
        cwd = some(ctx.workdir),
        env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
        timeoutS = 20.0,
      )
      t.check(not res.crashed, fm & " crashed rc=" & $res.returncode)
      t.check(res.returncode == 4, fm & " expected rc=4, got " & $res.returncode)
      t.check(res.stdoutParseErrors.len == 0, fm & " stdout NDJSON parse errors")
      if res.lastJson.isSome:
        let j = res.lastJson.get()
        t.check(not jsonBool(j, "ok", true), fm & " ok != false")
        t.check(jsonStr(j, "verdict") == "model_failed", fm & " expected model_failed, got: " & jsonStr(j, "verdict"))
      else:
        t.check(false, fm & " emitted no JSON")
  finally:
    srv.destroy()

  t.check(snapshotsMatch(beforeSnap, snapshotFiles(repoCopy)), "repo_b files mutated on fault")
  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
