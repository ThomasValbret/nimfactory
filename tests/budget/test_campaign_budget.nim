import std/[json, os, tempfiles, unittest]
import nimfactory/budget/budget
import nimfactory/contracts/[ports, errors]

proc usage(cost: string): JsonNode =
  %*{"accounting_kind": "reported", "input_tokens": 1,
     "output_tokens": 1, "cached_tokens": 0, "cost_microusd": cost}

proc reservation(snapshot: JsonNode; attempt: string): JsonNode =
  for row in snapshot{"reservations"}.getElems:
    if row{"attempt_id"}.getStr == attempt: return row
  newJNull()

suite "campaign shared budget authority":
  test "snapshot exposes actual reservation states across reopen":
    let tmp = createTempDir("nf-campaign-ledger-", "")
    defer: removeDir(tmp)
    let path = tmp / "shared"
    let ledger = openFileBudgetLedger(path)
    ledger.defineScope("default", "100", 10)
    ensureBudgetLeaf(ledger, "default/one", "100", 10)
    for id in ["open", "unknown", "settled", "released"]:
      discard ledger.reserve("default/one", id, 1, "10")
    ledger.markUnknown("rsv-unknown", "observed uncertain send")
    ledger.settle("rsv-settled", usage("7"))
    ledger.releaseBeforeSend("rsv-released")
    let snap = ledger.snapshot()
    check reservation(snap, "open"){"state"}.getStr == "reserved"
    check reservation(snap, "unknown"){"state"}.getStr == "unknown"
    check reservation(snap, "settled"){"state"}.getStr == "settled"
    check reservation(snap, "released").kind == JNull
    check snap{"capabilities", "released_reservations_removed"}.getBool
    check budgetProjection(ledger, "default/one"){"unknown_reservations"}.getInt == 1
    check budgetProjection(ledger, "default/two"){"unknown_reservations"}.getInt == 0
    ledger.closeFileBudgetLedger()
    let reopened = openFileBudgetLedger(path)
    defer: reopened.closeFileBudgetLedger()
    check reservation(reopened.snapshot(), "unknown"){"state"}.getStr == "unknown"
    check reservation(reopened.snapshot(), "released").kind == JNull
    # A released pre-send identity may be reused, retaining the existing API.
    discard reopened.reserve("default/one", "released", 1, "10")
    check reservation(reopened.snapshot(), "released"){"state"}.getStr == "reserved"
    var count = 0
    for row in reopened.snapshot()["reservations"]:
      if row{"attempt_id"}.getStr == "released": inc count
    check count == 1

  test "two project scopes cannot each spend the shared parent ceiling":
    let tmp = createTempDir("nf-campaign-parent-", "")
    defer: removeDir(tmp)
    let ledger = openFileBudgetLedger(tmp / "shared")
    defer: ledger.closeFileBudgetLedger()
    ledger.defineScope("default", "10", 10)
    ensureBudgetLeaf(ledger, "default/one", "10", 10)
    ensureBudgetLeaf(ledger, "default/two", "10", 10)
    discard ledger.reserve("default/one", "first", 1, "6")
    ledger.settle("rsv-first", usage("6"))
    expect FactoryError:
      discard ledger.reserve("default/two", "second", 1, "5")
    check budgetProjection(ledger, "default"){"spent_microusd"}.getStr == "6"
    check budgetProjection(ledger, "default"){"remaining_microusd"}.getStr == "4"

  test "opening a project ledger cannot silently restore default ceilings":
    let tmp = createTempDir("nf-campaign-reopen-", "")
    defer: removeDir(tmp)
    let storePath = tmp / "state.sqlite"
    let ledger = openProjectBudgetLedger(storePath, "small", "10", 2)
    discard ledger.reserve("default/small", "one", 1, "6")
    ledger.settle("rsv-one", usage("6"))
    ledger.closeFileBudgetLedger()
    let reopened = openProjectBudgetLedger(storePath, "small")
    defer: reopened.closeFileBudgetLedger()
    let view = budgetProjection(reopened, "default")
    check view{"ceiling_microusd"}.getStr == "10"
    check view{"max_sends"}.getInt == 2
    check view{"remaining_microusd"}.getStr == "4"

  test "failed release rolls back its state projection with the balances":
    let tmp = createTempDir("nf-campaign-release-", "")
    defer: removeDir(tmp)
    let ledger = openFileBudgetLedger(tmp / "shared")
    defer: ledger.closeFileBudgetLedger()
    ledger.defineScope("default", "20", 2)
    discard ledger.reserve("default", "first", 1, "10")
    budgetLedgerTestPersistFail = true
    try:
      expect FactoryError: ledger.releaseBeforeSend("rsv-first")
    finally: budgetLedgerTestPersistFail = false
    check reservation(ledger.snapshot(), "first"){"state"}.getStr == "reserved"
    check budgetProjection(ledger, "default"){"reserved_microusd"}.getStr == "10"
