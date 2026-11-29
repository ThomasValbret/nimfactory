import std/[json, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA6-005",
  "tier": 2,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-06", "F-16"],
  "title": "F14/A1-R5 budget invariants and unknown provider effect unit tests and scenarios pass",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let scDir = ctx.repoRoot / "tests" / "fixtures" / "qualification" / "scenarios"
  for sc in ["qual-a1-f14-budget-invariants.json", "qual-unknown-provider-effect.json"]:
    let sp = scDir / sc
    t.check(fileExists(sp), "missing scenario: " & sp)
    if fileExists(sp):
      let doc = parseJsonStrict(readFile(sp), sp)
      t.check(doc.kind == JObject, sc & " invalid JSON")

  for (relPath, binName) in [
    ("tests/f0/test_a1_r5.nim", "test_a1_r5"),
    ("tests/f14/test_budget.nim", "test_budget"),
  ]:
    let (ok, comp, runRes) = compileAndRunRepoNimTest(ctx, relPath, binName, timeoutS = 75.0)
    t.check(ok, "compile " & relPath & " failed: " & comp.stderrRaw)
    if ok:
      t.check(runRes.returncode == 0, relPath & " failed rc=" & $runRes.returncode)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
