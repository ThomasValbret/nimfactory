## Inject nimfactory BudgetLedger as nimgraph AccountingSink (C5).
## One micro-USD source of truth: the ledger; the sink never develops its own.

import std/[json, options, locks, tables]
import nimfactory/contracts/[ports, errors]
import core/[ids, types]

type
  LedgerSinkState = ref object
    lock: Lock
    ledger: BudgetLedger
    ceilingMicroUsd: int64
    ## attemptKey → reservation_id returned by BudgetLedger.reserve
    reservations: Table[string, string]
    spentMicroUsd: int64
    reservedMicroUsd: int64
    unknownHeldMicroUsd: int64
    settledCount: int
    unknownCount: int
    releasedCount: int

proc attemptKey(id: AttemptId): string =
  ## Stable opaque key shared by ledger reserve/settle and the sink.
  $id.runId & "/" & $id.nodeId & "/" & id.branch & "/" & $id.attempt

proc scopeString(scope: AccountingScope): string =
  let sub =
    if scope.subgraphId.isSome: scope.subgraphId.get()
    else: ""
  if sub.len > 0: $scope.runId & "/" & sub
  else: $scope.runId

proc mapFactoryErr(e: ref FactoryError): Option[RuntimeError] =
  some(makeError(ekContract, $e.code, e.msg, NodeId("")))

proc budgetLedgerAsAccountingSink*(
    ledger: BudgetLedger;
    ceilingMicroUsd: int64 = 1_000_000'i64): AccountingSink =
  ## Expose a BudgetLedger as the injectable AccountingSink for nimgraph runs.
  doAssert not ledger.isNil, "BudgetLedger required for AccountingSink bridge"
  var st = LedgerSinkState(
    ledger: ledger,
    ceilingMicroUsd: ceilingMicroUsd,
    reservations: initTable[string, string]()
  )
  initLock(st.lock)

  result = AccountingSink(
    reserve: proc(id: AttemptId; scope: AccountingScope;
                  estimateMicroUsd: int64): Option[RuntimeError] {.gcsafe.} =
      if estimateMicroUsd < 0:
        return some(makeError(ekValidation, "errInvalidEstimate",
          "estimateMicroUsd must be >= 0", id.nodeId))
      let key = attemptKey(id)
      acquire(st.lock)
      defer: release(st.lock)
      if key in st.reservations:
        return none(RuntimeError)
      try:
        let reserved = st.ledger.reserve(
          scopeString(scope), key, maxSends = 1, $estimateMicroUsd)
        let resId =
          if reserved.hasKey("reservation_id"): reserved["reservation_id"].getStr()
          else: "rsv-" & key
        st.reservations[key] = resId
        st.reservedMicroUsd += estimateMicroUsd
        none(RuntimeError)
      except FactoryError as fe:
        mapFactoryErr(fe)
      except CatchableError as e:
        some(makeError(ekContract, "errAccountingReserve", e.msg, id.nodeId))
    ,
    settle: proc(id: AttemptId; scope: AccountingScope;
                 actualMicroUsd: int64; usage: JsonNode): Option[RuntimeError] {.gcsafe.} =
      discard scope
      if actualMicroUsd < 0:
        return some(makeError(ekValidation, "errInvalidActual",
          "actualMicroUsd must be >= 0", id.nodeId))
      let key = attemptKey(id)
      acquire(st.lock)
      defer: release(st.lock)
      let resId = st.reservations.getOrDefault(key, "rsv-" & key)
      var u =
        if usage.isNil or usage.kind != JObject: newJObject()
        else: usage
      if not u.hasKey("cost_microusd"):
        u["cost_microusd"] = %($actualMicroUsd)
      if not u.hasKey("accounting_kind"):
        u["accounting_kind"] = %"reported"
      try:
        st.ledger.settle(resId, u)
        st.spentMicroUsd += actualMicroUsd
        if st.reservedMicroUsd >= actualMicroUsd:
          st.reservedMicroUsd -= actualMicroUsd
        else:
          st.reservedMicroUsd = 0
        inc st.settledCount
        st.reservations.del(key)
        none(RuntimeError)
      except FactoryError as fe:
        mapFactoryErr(fe)
      except CatchableError as e:
        some(makeError(ekContract, "errAccountingSettle", e.msg, id.nodeId))
    ,
    markUnknown: proc(id: AttemptId; scope: AccountingScope): Option[RuntimeError] {.gcsafe.} =
      discard scope
      let key = attemptKey(id)
      acquire(st.lock)
      defer: release(st.lock)
      let resId = st.reservations.getOrDefault(key, "rsv-" & key)
      try:
        st.ledger.markUnknown(resId, "nimgraph_sink_unknown")
        st.unknownHeldMicroUsd += 0
        inc st.unknownCount
        none(RuntimeError)
      except FactoryError as fe:
        mapFactoryErr(fe)
      except CatchableError as e:
        some(makeError(ekContract, "errAccountingUnknown", e.msg, id.nodeId))
    ,
    releaseBeforeSend: proc(id: AttemptId; scope: AccountingScope): Option[RuntimeError] {.gcsafe.} =
      discard scope
      let key = attemptKey(id)
      acquire(st.lock)
      defer: release(st.lock)
      if key notin st.reservations:
        return none(RuntimeError)
      let resId = st.reservations[key]
      try:
        # Best-effort: free local reserved counter using ledger reservation max if present.
        let prior = st.reservations[key]
        discard prior
        st.ledger.releaseBeforeSend(resId)
        st.reservations.del(key)
        # Snapshot reserved is advisory; clamp after release.
        st.reservedMicroUsd = 0
        inc st.releasedCount
        none(RuntimeError)
      except FactoryError as fe:
        mapFactoryErr(fe)
      except CatchableError as e:
        some(makeError(ekContract, "errAccountingRelease", e.msg, id.nodeId))
    ,
    snapshot: proc(): AccountingSnapshot {.gcsafe.} =
      acquire(st.lock)
      defer: release(st.lock)
      AccountingSnapshot(
        capMicroUsd: some(st.ceilingMicroUsd),
        spentMicroUsd: st.spentMicroUsd,
        reservedMicroUsd: st.reservedMicroUsd,
        unknownHeldMicroUsd: st.unknownHeldMicroUsd,
        settledCount: st.settledCount,
        unknownCount: st.unknownCount,
        releasedCount: st.releasedCount
      )
  )
