## Acceptance: BudgetLedger is the injectable AccountingSink (M7 lot 2).

import std/[json, options]
import nimfactory/contracts/[ports, stubs, errors]
import nimfactory/adapters/nimgraph/accounting_bridge
import core/[ids, types]

proc aid(run, node: string; attempt = 0): AttemptId =
  AttemptId(runId: RunId(run), nodeId: NodeId(node), branch: "main", attempt: Natural(attempt))

block reserveSettleSharedCeiling:
  let ledger = newMemoryBudgetLedger(ceilingMicroUsd = 5_000)
  let sink = budgetLedgerAsAccountingSink(ledger, ceilingMicroUsd = 5_000)
  let scope = AccountingScope(runId: RunId("r1"), subgraphId: none(string))
  let e1 = sink.reserve(aid("r1", "n1"), scope, 3_000)
  doAssert e1.isNone, $e1
  let e2 = sink.reserve(aid("r1", "n2"), scope, 3_000)
  doAssert e2.isSome, "second reserve must hit shared BudgetLedger ceiling"
  let snap = sink.snapshot()
  doAssert snap.reservedMicroUsd == 3_000
  let usage = %*{"cost_microusd": "2500", "accounting_kind": "reported"}
  let es = sink.settle(aid("r1", "n1"), scope, 2_500, usage)
  doAssert es.isNone, $es
  let snap2 = sink.snapshot()
  doAssert snap2.spentMicroUsd == 2_500
  doAssert snap2.settledCount == 1

block releaseBeforeSend:
  let ledger = newMemoryBudgetLedger(ceilingMicroUsd = 10_000)
  let sink = budgetLedgerAsAccountingSink(ledger, ceilingMicroUsd = 10_000)
  let scope = AccountingScope(runId: RunId("r2"), subgraphId: some("sub"))
  doAssert sink.reserve(aid("r2", "x"), scope, 4_000).isNone
  doAssert sink.releaseBeforeSend(aid("r2", "x"), scope).isNone
  let snap = sink.snapshot()
  doAssert snap.releasedCount == 1
  # Ceiling freed: another 4k reserve must succeed
  doAssert sink.reserve(aid("r2", "y"), scope, 4_000).isNone

block idempotentReserve:
  let ledger = newMemoryBudgetLedger(ceilingMicroUsd = 10_000)
  let sink = budgetLedgerAsAccountingSink(ledger, ceilingMicroUsd = 10_000)
  let scope = AccountingScope(runId: RunId("r3"), subgraphId: none(string))
  let a = aid("r3", "same", 1)
  doAssert sink.reserve(a, scope, 1_000).isNone
  doAssert sink.reserve(a, scope, 1_000).isNone
  doAssert sink.snapshot().reservedMicroUsd == 1_000

echo "test_accounting_bridge: ok"
