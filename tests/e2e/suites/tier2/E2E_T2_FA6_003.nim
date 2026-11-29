import std/[json, math, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA6-003",
  "tier": 2,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16"],
  "title": "Negative boundary checks for parseMicroUsd, initBudgetGuard, and initTelemetryRecord",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  template expectValErr(name: string; body: untyped) =
    block:
      var raised = false
      try:
        body
      except ValueError:
        raised = true
      t.check(raised, name & " did not raise ValueError")

  expectValErr("parseMicroUsd(-1)"): discard parseMicroUsd(-1'i64)
  expectValErr("parseMicroUsd(float)"): discard parseMicroUsd(newJFloat(1.5))
  expectValErr("parseMicroUsd(bool)"): discard parseMicroUsd(newJBool(true))
  expectValErr("parseMicroUsd(12.5)"): discard parseMicroUsd("12.5")
  expectValErr("parseMicroUsd(empty)"): discard parseMicroUsd("")
  expectValErr("parseMicroUsd(abc)"): discard parseMicroUsd("abc")

  let lp = ctx.workdir / "bad_ledger.json"
  for badMax in [10.01, 0.0, -1.0, NaN, Inf, -Inf]:
    expectValErr("initBudgetGuard(maxEur=" & $badMax & ")"):
      discard initBudgetGuard(lp, maxEur = badMax, usdToEur = 1.0)
  for badRate in [0.0, -0.5, NaN, Inf]:
    expectValErr("initBudgetGuard(usdToEur=" & $badRate & ")"):
      discard initBudgetGuard(lp, maxEur = 10.0, usdToEur = badRate)

  expectValErr("initTelemetryRecord(cost=-1)"): discard initTelemetryRecord(costMicroUsd = "-1")
  expectValErr("initTelemetryRecord(kind=bogus)"): discard initTelemetryRecord(accountingKind = "bogus")
  expectValErr("initTelemetryRecord(wall=-1)"): discard initTelemetryRecord(wallClockMs = -1)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
