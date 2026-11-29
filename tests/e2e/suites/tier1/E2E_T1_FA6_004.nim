import std/strutils
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA6-004",
  "tier": 1,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-13", "F-16"],
  "title": "Production FileBudgetLedger unit suite (tests/f14/test_budget.nim) compiles and passes",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let (ok, comp, runRes) = compileAndRunRepoNimTest(ctx, "tests/f14/test_budget.nim", "test_budget", timeoutS = 75.0)
  t.check(ok, "compile test_budget failed: " & comp.stderrRaw)
  if ok:
    t.check(runRes.returncode == 0, "test_budget failed rc=" & $runRes.returncode & " err=" & runRes.stderrRaw)
    t.check("test_budget: ok" in runRes.stdoutRaw, "test_budget stdout mismatch: " & runRes.stdoutRaw)
  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
