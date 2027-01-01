import std/[os, json, locks, random, typedthreads]
import nimfactory
import nimfactory/budget/budget

proc tempDb(name: string): string =
  let base = getCurrentDir() / "build" / "f14-tmp"
  createDir(base)
  let p = base / ("ledger-" & name & "-" & $rand(1_000_000_000))
  let root = p & ".ledger"
  if dirExists(root):
    removeDir(root)
  p

proc scopeRun(): string = "proj-1/run-1"
proc scopePrep(): string = scopeRun() & "/prep-1"
proc scopeTask(): string = scopePrep() & "/task-1"

proc setupRunLedger(db: string): FileBudgetLedger =
  let l = openFileBudgetLedger(db)
  l.defineScope("proj-1", "1000000", 20)
  l.defineScope(scopeRun(), "500000", 10)
  l.defineScope(scopePrep(), "200000", 5)
  l.defineScope(scopeTask(), "100000", 2)
  l

block capabilitiesHonestNaming:
  let caps = fileBudgetLedgerCapabilities()
  doAssert caps.backend == "file_journal"
  doAssert caps.sharedInProcess
  doAssert caps.journalRecovery
  doAssert not caps.multiProcessLock

block usageMissingCounterNotZero:
  let u = usageFromJson(%*{"accounting_kind": "reported", "input_tokens": 10})
  doAssert not u.outputTokens.present
  doAssert not u.costPresent
  let (_, ok) = effectiveCostMicroUsd(u)
  doAssert not ok

block rejectNegativeMicroUsdAndSends:
  let db = tempDb("negative")
  let l = openFileBudgetLedger(db)
  l.defineScope("leaf", "100", 5)
  var raisedUsd = false
  try:
    discard l.reserve("leaf", "att-neg-usd", 1, "-50")
  except FactoryError as e:
    raisedUsd = true
    doAssert e.code == fecValidationFailed
  doAssert raisedUsd
  var raisedSends = false
  try:
    discard l.reserve("leaf", "att-neg-send", -3, "10")
  except FactoryError as e:
    raisedSends = true
    doAssert e.code == fecValidationFailed
  doAssert raisedSends
  var reserved = parseBigIntStr("0")
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == "leaf":
      reserved = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reserved == 0
  var raisedOver = false
  try:
    discard l.reserve("leaf", "att-over", 1, "120")
  except FactoryError as e:
    raisedOver = true
    doAssert e.code == fecBudgetExhausted
  doAssert raisedOver
  l.closeFileBudgetLedger()

block sharedInProcessHandlesShareAuthority:
  let db = tempDb("shared-handles")
  let l1 = openFileBudgetLedger(db)
  l1.defineScope("leaf", "100", 10)
  let l2 = openFileBudgetLedger(db)
  doAssert cast[pointer](l1) == cast[pointer](l2)
  discard l1.reserve("leaf", "att-a", 1, "70")
  var raised = false
  try:
    discard l2.reserve("leaf", "att-b", 1, "70")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecBudgetExhausted
  doAssert raised
  var reserved = 0'i64
  for s in l1.snapshot()["scopes"]:
    if s["scope"].getStr == "leaf":
      reserved = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reserved == 70
  l1.closeFileBudgetLedger()
  l2.closeFileBudgetLedger()

block symlinkParentsSharePhysicalAuthority:
  ## A1-R1: open both handles before reservation; symlink must not dual-count.
  let base = getCurrentDir() / "build" / "f14-tmp" /
             ("symlink-" & $getCurrentProcessId() & "-" & $rand(1_000_000_000))
  if dirExists(base): removeDir(base)
  createDir(base)
  let realDir = base / "real"
  createDir(realDir)
  let aliasDir = base / "alias"
  if symlinkExists(aliasDir) or fileExists(aliasDir) or dirExists(aliasDir):
    removeFile(aliasDir)
  createSymlink(realDir, aliasDir)
  let l1 = openFileBudgetLedger(realDir / "book")
  let l2 = openFileBudgetLedger(aliasDir / "book")
  doAssert cast[pointer](l1) == cast[pointer](l2)
  l1.defineScope("run", "100", 10)
  discard l1.reserve("run", "att-a", 1, "70")
  var raised = false
  try:
    discard l2.reserve("run", "att-b", 1, "70")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecBudgetExhausted
  doAssert raised
  l1.closeFileBudgetLedger()
  l2.closeFileBudgetLedger()
  let l3 = openFileBudgetLedger(aliasDir / "book")
  var reserved = 0'i64
  for s in l3.snapshot()["scopes"]:
    if s["scope"].getStr == "run":
      reserved = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reserved == 70
  var raised2 = false
  try:
    discard l3.reserve("run", "att-c", 1, "70")
  except FactoryError:
    raised2 = true
  doAssert raised2
  l3.closeFileBudgetLedger()

block persistFailureThenRetryCoherent:
  let db = tempDb("persist-fail")
  var l = openFileBudgetLedger(db)
  l.defineScope("leaf", "1000", 10)
  budgetLedgerTestPersistFail = true
  var failed = false
  try:
    discard l.reserve("leaf", "att-persist", 1, "55")
  except FactoryError as e:
    failed = true
    doAssert e.code == fecEffectOutcomeUnknown
  doAssert failed
  budgetLedgerTestPersistFail = false
  var reservedMem = 0'i64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == "leaf":
      reservedMem = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reservedMem == 0
  let r2 = l.reserve("leaf", "att-persist", 1, "55")
  doAssert r2["state"].getStr == "reserved"
  l.closeFileBudgetLedger()
  l = openFileBudgetLedger(db)
  var reservedDisk = 0'i64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == "leaf":
      reservedDisk = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reservedDisk == 55
  l.closeFileBudgetLedger()

block idempotencyConflictOnDifferentAmount:
  let db = tempDb("idempotency-conflict")
  let l = openFileBudgetLedger(db)
  l.defineScope("leaf", "500", 10)
  discard l.reserve("leaf", "att-x", 1, "10")
  var raised = false
  try:
    discard l.reserve("leaf", "att-x", 1, "90")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecValidationFailed
  doAssert raised
  l.closeFileBudgetLedger()

block journalTailRecoveryWithoutSnapshot:
  let db = tempDb("journal-recovery")
  var l = openFileBudgetLedger(db)
  l.defineScope("leaf", "200", 5)
  discard l.reserve("leaf", "att-jr", 1, "80")
  let root = db & ".ledger"
  let statePath = root / "state.json"
  doAssert fileExists(statePath)
  removeFile(statePath)
  l.closeFileBudgetLedger()
  l = openFileBudgetLedger(db)
  var reserved = 0'i64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == "leaf":
      reserved = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reserved == 80
  l.closeFileBudgetLedger()

block nestedReserveAndSettle:
  let db = tempDb("nested")
  var l = setupRunLedger(db)
  let r = l.reserve(scopeTask(), "att-nested-1", 1, "40000")
  doAssert r["state"].getStr == "reserved"
  let usage = %*{
    "accounting_kind": "reported",
    "input_tokens": 100,
    "output_tokens": 50,
    "cached_tokens": 25,
    "cost_microusd": "12000",
    "role": "main"
  }
  l.settle(r["reservation_id"].getStr, usage)
  let snap = l.snapshot()
  let scopes = snap["scopes"]
  var runSpent = ""
  for s in scopes:
    if s["scope"].getStr == scopeRun():
      runSpent = s["spent_microusd"].getStr
  doAssert parseBigIntStr(runSpent) == 12000
  l.closeFileBudgetLedger()

block idempotentReserveAndDuplicateSettle:
  let db = tempDb("idempotent")
  let l = setupRunLedger(db)
  let r1 = l.reserve(scopeTask(), "att-dup", 1, "10000")
  let r2 = l.reserve(scopeTask(), "att-dup", 1, "10000")
  doAssert r1["reservation_id"] == r2["reservation_id"]
  let usage = %*{"accounting_kind": "reported", "cost_microusd": "9000"}
  l.settle("rsv-att-dup", usage)
  l.settle("rsv-att-dup", usage)
  var spent = 0'i64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == scopeTask():
      spent = parseBigIntStr(s["spent_microusd"].getStr)
  doAssert spent == 9000
  l.closeFileBudgetLedger()

block releaseBeforeSendOnly:
  let db = tempDb("release")
  let l = setupRunLedger(db)
  let r = l.reserve(scopeTask(), "att-rel", 1, "15000")
  l.releaseBeforeSend(r["reservation_id"].getStr)
  var raised = false
  try:
    l.releaseBeforeSend("rsv-att-rel")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecMissingRequiredInput
  doAssert raised
  l.closeFileBudgetLedger()

block unknownSendKeepsReserve:
  let db = tempDb("unknown")
  let l = setupRunLedger(db)
  let r = l.reserve(scopeTask(), "att-unk", 1, "30000")
  l.markUnknown(r["reservation_id"].getStr, "transport timeout after dispatch")
  let before = l.snapshot()
  var reservedRun = 0'i64
  for s in before["scopes"]:
    if s["scope"].getStr == scopeRun():
      reservedRun = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert reservedRun >= 30000
  var raised = false
  try:
    l.releaseBeforeSend(r["reservation_id"].getStr)
  except FactoryError as e:
    raised = true
    doAssert e.code == fecValidationFailed
  doAssert raised
  l.closeFileBudgetLedger()

block resumeAfterReserve:
  let db = tempDb("resume")
  var l = setupRunLedger(db)
  discard l.reserve(scopeTask(), "att-resume", 1, "22000")
  l.closeFileBudgetLedger()
  l = openFileBudgetLedger(db)
  let again = l.reserve(scopeTask(), "att-resume", 1, "22000")
  doAssert again["state"].getStr == "reserved"
  doAssert again["max_microusd"].getStr == "22000"
  l.closeFileBudgetLedger()

block stableSnapshotAcrossReopen:
  # Public snapshots are keyed evidence. Preserve every field and the
  # authoritative files, including unknown and settled reservations.
  let db = tempDb("stable-snapshot")
  var l = openFileBudgetLedger(db)
  l.defineScope("root", "1000", 20)
  l.defineScope("root/z", "500", 10)
  l.defineScope("root/a", "500", 10)
  for attempt in ["att-z", "att-a", "att-y", "att-b", "att-c", "att-release"]:
    let scope = if attempt in ["att-z", "att-y", "att-c"]: "root/z" else: "root/a"
    discard l.reserve(scope, attempt, 1, "20")
  l.settle("rsv-att-z", %*{"accounting_kind":"reported","cost_microusd":"7"})
  l.settle("rsv-att-b", %*{"accounting_kind":"reported","cost_microusd":"9"})
  l.markUnknown("rsv-att-a", "unknown response")
  l.markUnknown("rsv-att-y", "unknown response")
  l.releaseBeforeSend("rsv-att-release")
  let before = l.snapshot()
  doAssert before["scopes"].len == 3
  for i, key in ["root", "root/a", "root/z"]:
    doAssert before["scopes"][i]["scope"].getStr == key
  doAssert before["reservations"].len == 5
  for i, key in ["att-a", "att-b", "att-c", "att-y", "att-z"]:
    doAssert before["reservations"][i]["attempt_id"].getStr == key
    let expected = ["unknown", "settled", "reserved", "unknown", "settled"]
    doAssert before["reservations"][i]["state"].getStr == expected[i]
  let parent = before["scopes"][0]
  doAssert parent["spent_microusd"].getStr == "16"
  doAssert parent["reserved_microusd"].getStr == "60"
  doAssert parent["sends_spent"].getInt == 2
  doAssert parent["sends_reserved"].getInt == 3
  let root = db & ".ledger"
  let stateBytes = readFile(root / "state.json")
  let journalBytes = readFile(root / "journal.ndjson")
  l.closeFileBudgetLedger()
  for _ in 0..<4:
    l = openFileBudgetLedger(db)
    doAssert l.snapshot() == before
    doAssert $l.snapshot() == $before
    l.reloadFileBudgetLedgerFromDisk()
    doAssert $l.snapshot() == $before
    l.closeFileBudgetLedger()
    doAssert readFile(root / "state.json") == stateBytes
    doAssert readFile(root / "journal.ndjson") == journalBytes

block obsoleteAttemptStillCounts:
  let db = tempDb("obsolete")
  let l = setupRunLedger(db)
  let r = l.reserve(scopeTask(), "att-old", 1, "18000")
  let usage = %*{
    "accounting_kind": "reported",
    "cost_microusd": "17500",
    "obsolete_attempt": true
  }
  l.settle(r["reservation_id"].getStr, usage)
  var spent = 0'i64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == scopeTask():
      spent = parseBigIntStr(s["spent_microusd"].getStr)
  doAssert spent == 17500
  l.closeFileBudgetLedger()

block preparerRelectorCosts:
  let db = tempDb("roles")
  let l = setupRunLedger(db)
  let prep = l.reserve(scopePrep(), "att-prep", 1, "8000")
  let refl = l.reserve(scopePrep(), "att-refl", 1, "5000")
  l.settle(prep["reservation_id"].getStr, %*{
    "accounting_kind": "reported",
    "cost_microusd": "7000",
    "role": "preparer",
    "local_resources": %*{"cpu_ms": 120}
  })
  l.settle(refl["reservation_id"].getStr, %*{
    "accounting_kind": "estimated",
    "provider_cost_microusd": "4500",
    "role": "reflector"
  })
  var prepSpent: int64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == scopePrep():
      prepSpent = parseBigIntStr(s["spent_microusd"].getStr)
  doAssert prepSpent == 11500
  l.closeFileBudgetLedger()

block independentWorkerHandles:
  # A project may remain open on the main thread while a command thread
  # settles a reservation and exits. Both handles see the same authority.
  let db = tempDb("thread-open")
  let main = setupRunLedger(db)
  var address: pointer
  proc settleOnWorker(arg: tuple[path: string, address: ptr pointer]) {.thread.} =
    {.cast(gcsafe).}:
      let worker = openFileBudgetLedger(arg.path)
      defer: worker.closeFileBudgetLedger()
      arg.address[] = cast[pointer](worker)
      let r = worker.reserve(scopeTask(), "threaded", 1, "1000")
      worker.settle(r["reservation_id"].getStr,
                    %*{"accounting_kind":"reported", "cost_microusd":"750"})
  var thread: Thread[tuple[path: string, address: ptr pointer]]
  createThread(thread, settleOnWorker, (db, addr address))
  joinThread(thread)
  doAssert address != nil and address != cast[pointer](main), "worker shared an ORC handle"
  proc checkSpent(ledger: FileBudgetLedger) =
    var found = false
    for row in ledger.snapshot()["scopes"]:
      if row["scope"].getStr == scopeTask():
        found = true
        doAssert row["spent_microusd"].getStr == "750"
        doAssert row["reserved_microusd"].getStr == "0"
    doAssert found
  checkSpent(main)
  main.defineScope("after-exit", "10", 1)
  main.closeFileBudgetLedger()
  let reopened = openFileBudgetLedger(db)
  checkSpent(reopened)
  reopened.closeFileBudgetLedger()

block concurrentNearCeiling:
  # Thread-local ORC facades share the same journal authority, not the same
  # reference-counted handle. A barrier makes all eight handles coexist.
  const nThreads = 8
  type
    StartGate = object
      lock: Lock
      changed: Cond
      ready: int
      go: bool
    WorkerArg = tuple[path: cstring, tid: int, gate: ptr StartGate,
                      outcome: ptr int, address: ptr pointer]
  proc worker(arg: WorkerArg) {.thread.} =
    {.cast(gcsafe).}:
      var ledger: FileBudgetLedger
      try:
        ledger = openFileBudgetLedger($arg.path)
        arg.address[] = cast[pointer](ledger)
      except CatchableError:
        arg.outcome[] = -2
      defer:
        if not ledger.isNil: ledger.closeFileBudgetLedger()
      acquire(arg.gate[].lock)
      inc arg.gate[].ready
      broadcast(arg.gate[].changed)
      while not arg.gate[].go:
        wait(arg.gate[].changed, arg.gate[].lock)
      release(arg.gate[].lock)
      if ledger.isNil: return
      try:
        let reservation = ledger.reserve(scopeTask(), "att-conc-" & $arg.tid, 1, "15000")
        arg.outcome[] = if reservation["state"].getStr == "reserved": 1 else: -3
      except FactoryError as e:
        arg.outcome[] = if e.code == fecBudgetExhausted: -1 else: -2
      except CatchableError:
        arg.outcome[] = -2
  proc checkReservations(ledger: FileBudgetLedger) =
    let snap = ledger.snapshot()
    for scope in ["proj-1", scopeRun(), scopePrep(), scopeTask()]:
      var found = false
      for row in snap["scopes"]:
        if row["scope"].getStr == scope:
          found = true
          doAssert row["sends_reserved"].getInt == 2
          doAssert row["reserved_microusd"].getStr == "30000"
          doAssert row["sends_spent"].getInt == 0
          doAssert row["spent_microusd"].getStr == "0"
      doAssert found
  for round in 0..<8:
    let db = tempDb("concurrent-" & $round)
    let main = setupRunLedger(db)
    var gate: StartGate
    initLock(gate.lock)
    initCond(gate.changed)
    var outcomes: array[nThreads, int]
    var addresses: array[nThreads, pointer]
    var threads: array[nThreads, Thread[WorkerArg]]
    for i in 0..<nThreads:
      createThread(threads[i], worker,
        (db.cstring, i, addr gate, addr outcomes[i], addr addresses[i]))
    acquire(gate.lock)
    while gate.ready < nThreads: wait(gate.changed, gate.lock)
    for i in 0..<nThreads:
      doAssert addresses[i] != nil and addresses[i] != cast[pointer](main)
      for j in 0..<i: doAssert addresses[i] != addresses[j]
    gate.go = true
    broadcast(gate.changed)
    release(gate.lock)
    joinThreads(threads)
    var okCount, failCount: int
    for outcome in outcomes:
      doAssert outcome in [-1, 1], "unexpected worker error: " & $outcome
      if outcome == 1: inc okCount
      else: inc failCount
    doAssert okCount >= 1
    doAssert failCount >= 1
    doAssert okCount + failCount == nThreads
    doAssert okCount == 2 and failCount == 6
    checkReservations(main)
    main.closeFileBudgetLedger()
    let reopened = openFileBudgetLedger(db)
    checkReservations(reopened)
    reopened.closeFileBudgetLedger()
    deinitCond(gate.changed)
    deinitLock(gate.lock)
  echo "NF_BUDGET_CONCURRENT_HANDLES_OK cohorts=8 workers=8 admitted=2 denied=6"

block nestedSubtasksShareParent:
  let db = tempDb("subtasks")
  let l = setupRunLedger(db)
  let task2Scope = scopePrep() & "/task-2"
  l.defineScope(task2Scope, "100000", 2)
  discard l.reserve(scopeTask(), "att-t1", 1, "50000")
  discard l.reserve(task2Scope, "att-t2", 1, "40000")
  var runReserved: int64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == scopeRun():
      runReserved = parseBigIntStr(s["reserved_microusd"].getStr)
  doAssert runReserved == 90000
  discard l.reserve(scopeTask(), "att-t1b", 1, "50000")
  var raised = false
  try:
    discard l.reserve(scopeTask(), "att-t3", 1, "5000")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecBudgetExhausted
  doAssert raised
  l.closeFileBudgetLedger()

block lexicalAliasShareAuthority:
  ## A1-R1: open both handles before first reservation; `./` alias shares authority.
  let base = getCurrentDir() / "build" / "f14-tmp" /
             ("lex-" & $getCurrentProcessId() & "-" & $rand(1_000_000_000))
  if dirExists(base): removeDir(base)
  createDir(base)
  let p1 = base / "alias-budget"
  let p2 = base & "/./alias-budget"
  let l1 = openFileBudgetLedger(p1)
  let l2 = openFileBudgetLedger(p2)
  doAssert cast[pointer](l1) == cast[pointer](l2)
  l1.defineScope("run", "100", 10)
  discard l1.reserve("run", "b1", 1, "70")
  var raised = false
  try:
    discard l2.reserve("run", "b2", 1, "70")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecBudgetExhausted
  doAssert raised
  l1.closeFileBudgetLedger()
  l2.closeFileBudgetLedger()

block rejectEmptyAndMalformedAmounts:
  let db = tempDb("empty-amt")
  let l = openFileBudgetLedger(db)
  for badCeiling in ["", "   ", "abc", "12.5", " 10"]:
    var raised = false
    try:
      l.defineScope("bad", badCeiling, 1)
    except FactoryError as e:
      raised = true
      doAssert e.code == fecValidationFailed
    doAssert raised, "expected fecValidationFailed for ceiling: " & badCeiling
  l.defineScope("leaf", "100", 5)
  for badAmt in ["", "  ", "xyz", "10 "]:
    var raised = false
    try:
      discard l.reserve("leaf", "att-bad-" & badAmt, 1, badAmt)
    except FactoryError as e:
      raised = true
      doAssert e.code == fecValidationFailed
    doAssert raised, "expected fecValidationFailed for reserve amount: " & badAmt
  l.closeFileBudgetLedger()

block rejectEmptyCostInSettle:
  let db = tempDb("empty-settle")
  let l = openFileBudgetLedger(db)
  l.defineScope("leaf", "1000", 5)
  let r = l.reserve("leaf", "att-empty-cost", 1, "200")
  var raised = false
  try:
    l.settle(r["reservation_id"].getStr, %*{
      "accounting_kind": "reported",
      "cost_microusd": ""
    })
  except FactoryError as e:
    raised = true
    doAssert e.code == fecValidationFailed
  doAssert raised
  var reserved = 0'i64
  var spent = 0'i64
  for s in l.snapshot()["scopes"]:
    if s["scope"].getStr == "leaf":
      reserved = parseBigIntStr(s["reserved_microusd"].getStr)
      spent = parseBigIntStr(s["spent_microusd"].getStr)
  doAssert reserved == 200
  doAssert spent == 0
  l.closeFileBudgetLedger()

block overflowSafeCeilingCheck:
  let db = tempDb("overflow-safe")
  let l = openFileBudgetLedger(db)
  let maxI64 = $high(int64)
  l.defineScope("huge", maxI64, 5)
  discard l.reserve("huge", "att-big-1", 1, $(high(int64) - 10))
  var raised = false
  try:
    discard l.reserve("huge", "att-big-2", 1, "20")
  except FactoryError as e:
    raised = true
    doAssert e.code == fecBudgetExhausted
  doAssert raised
  l.closeFileBudgetLedger()

block bug5SettleOverflowAndJFloatRejection:
  # Bug 5a: settle where spent + actual > high(int64) MUST raise FactoryError cleanly (no OverflowDefect)
  let db = tempDb("settle-overflow")
  let l = openFileBudgetLedger(db)
  let maxI64 = $high(int64)
  l.defineScope("r", maxI64, 10)
  discard l.reserve("r", "att-s1", 1, "100")
  l.settle("rsv-att-s1", %*{"accounting_kind": "reported", "cost_microusd": "100"})
  discard l.reserve("r", "att-s2", 1, "500")
  var overflowErr = false
  try:
    l.settle("rsv-att-s2", %*{"accounting_kind": "reported", "cost_microusd": maxI64})
  except FactoryError as e:
    overflowErr = true
    doAssert e.code == fecBudgetExhausted
  doAssert overflowErr, "settle with spent + actual > high(int64) must raise FactoryError"

  # Bug 5b: settle MUST reject non-int/non-string cost_microusd & provider_cost_microusd (e.g. JFloat 12.5, JBool)
  # even under accounting_kind == "estimated"
  for badUsage in [
    %*{"accounting_kind": "estimated", "cost_microusd": 12.5},
    %*{"accounting_kind": "estimated", "provider_cost_microusd": 12.5},
    %*{"accounting_kind": "estimated", "cost_microusd": true},
    %*{"accounting_kind": "reported", "cost_microusd": 9.99}
  ]:
    var floatRejected = false
    try:
      l.settle("rsv-att-s2", badUsage)
    except FactoryError as e:
      floatRejected = true
      doAssert e.code == fecValidationFailed
    doAssert floatRejected, "settle must reject non-integer cost field: " & $badUsage
  l.closeFileBudgetLedger()

  # Bug 5c: MemoryBudgetLedger parity (high(int64) overflow & JFloat rejection)
  let ml = newMemoryBudgetLedger(high(int64))
  discard ml.reserve("r", "m1", 1, "100")
  var memOverflow = false
  try:
    discard ml.reserve("r", "m2", 1, maxI64)
  except FactoryError as e:
    memOverflow = true
    doAssert e.code == fecBudgetExhausted
  doAssert memOverflow
  var memFloatRejected = false
  try:
    ml.settle("rsv-m1", %*{"accounting_kind": "estimated", "cost_microusd": 12.5})
  except FactoryError as e:
    memFloatRejected = true
    doAssert e.code == fecValidationFailed
  doAssert memFloatRejected

echo "test_budget: ok"