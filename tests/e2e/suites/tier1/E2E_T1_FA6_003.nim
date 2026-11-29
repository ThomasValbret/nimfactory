import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA6-003",
  "tier": 1,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16"],
  "title": "BudgetGuard micro-USD estimation, reserve, settle, releaseBeforeSend, and persistence",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  t.check(estimateGpt4oMiniMicroUsd(1000, 500) == 450, "estimateGpt4oMiniMicroUsd(1000, 500) != 450")

  let ledgerPath = ctx.workdir / "ledger.json"
  let g1 = initBudgetGuard(ledgerPath, 10.0, 1.0)
  let r1 = g1.reserve("run1", 1000, note = "explicit")
  discard g1.settle(r1, promptTokens = 100, completionTokens = 50, actualMicroUsd = some(300'i64))
  let r2 = g1.reserve("run2", 1000, note = "estimated")
  discard g1.settle(r2, promptTokens = 1000, completionTokens = 500)
  let r3 = g1.reserve("run3", 2000, note = "cancel")
  discard g1.releaseBeforeSend(r3, "cancelled")

  let g2 = initBudgetGuard(ledgerPath, 10.0, 1.0)
  let st = g2.status()
  t.check(jsonStr(st, "spent_micro_usd") == "750", "spent_micro_usd != 750: " & $st)
  t.check(jsonStr(st, "reserved_micro_usd") == "0", "reserved_micro_usd != 0")
  t.check(jsonStr(st, "unknown_micro_usd") == "0", "unknown_micro_usd != 0")
  t.check(jsonStr(st, "remaining_eur") == "9.999250", "remaining_eur mismatch: " & jsonStr(st, "remaining_eur"))

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
