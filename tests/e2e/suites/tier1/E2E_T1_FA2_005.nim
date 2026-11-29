import std/[json, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA2-005",
  "tier": 1,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-04", "F-05"],
  "title": "Contracts v0.2 unit suite passes and all 4 normative v0.2 schemas and positive fixtures parse strictly",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let (compOk, compRes, runRes) = compileAndRunRepoNimTest(
    ctx,
    "tests/f0/test_contracts_v02.nim",
    "test_contracts_v02",
    timeoutS = 50.0,
  )
  t.check(compOk, "compile test_contracts_v02 failed: " & compRes.stderrRaw)
  if compOk:
    t.check(runRes.returncode == 0, "test_contracts_v02 failed rc=" & $runRes.returncode & " err=" & runRes.stderrRaw)

  for schemaName in [
    "nimfactory.check-spec.0.2.json",
    "nimfactory.check-result.0.2.json",
    "nimfactory.verdict-ledger.0.2.json",
    "nimfactory.command-envelope.0.2.json",
  ]:
    let p = ctx.repoRoot / "schemas" / schemaName
    t.check(fileExists(p), "missing schema: " & p)
    if fileExists(p):
      let parsed = parseJsonStrict(readFile(p), p)
      t.check(parsed.kind == JObject and parsed.hasKey("$id"), schemaName & " invalid schema object")

  for fixName in [
    "check_spec_ok.json",
    "check_result_ok.json",
    "verdict_ledger_ok.json",
    "command_envelope_ok.json",
  ]:
    let p = ctx.repoRoot / "tests" / "fixtures" / "contracts" / fixName
    t.check(fileExists(p), "missing fixture: " & p)
    if fileExists(p):
      let parsed = parseJsonStrict(readFile(p), p)
      t.check(parsed.kind == JObject and parsed.hasKey("schema"), fixName & " invalid contract fixture")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
