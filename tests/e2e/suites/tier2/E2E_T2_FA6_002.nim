import std/os
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA6-002",
  "tier": 2,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16"],
  "title": "BudgetGuard markUnknown retains unknown micro-USD against 10 EUR cap and blocks over-budget reserve",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let g = initBudgetGuard(ctx.workdir / "ledger.json", maxEur = 10.0, usdToEur = 1.0)
  let r1 = g.reserve("run1", 6_000_000'i64)
  discard g.markUnknown(r1, "timeout")

  let st = g.status()
  t.check(jsonStr(st, "unknown_micro_usd") == "6000000", "unknown_micro_usd != 6000000")
  t.check(jsonStr(st, "remaining_eur") == "4.000000", "remaining_eur != 4.000000, got " & jsonStr(st, "remaining_eur"))

  var blocked = false
  try:
    discard g.reserve("run2", 4_100_000'i64)
  except BudgetExceededError:
    blocked = true
  t.check(blocked, "over-budget reserve did not raise BudgetExceededError")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
