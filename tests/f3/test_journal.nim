import std/[os, json, times, strutils, osproc, streams]
import nimfactory/contracts/[errors, ids, checks, ports, events]
import nimfactory/runtime/journal/run_store

if paramCount() >= 4 and paramStr(1) == "--child-acquire":
  let dbPath = paramStr(2)
  let mission = paramStr(3)
  let owner = paramStr(4)
  let store = newSqliteRunStore(dbPath)
  defer: store.close()
  let key = ActivationKey(missionId: mission, planVersion: 1, stepId: "step-race", branch: "main")
  let acq = store.acquire(key, 5000, owner)
  let payload = %*{"kind": $acq.kind, "epoch": acq.lease.epoch, "owner": acq.lease.owner}
  echo $payload
  quit(0)

proc tempDb(name: string): string =
  result = getTempDir() / ("nf-f3-" & name & "-" & $getTime().toUnix() & ".sqlite3")

proc baseTransition(txId: string): JsonNode =
  %*{
    "transition_id": txId,
    "activation_id": "act-1",
    "attempt_id": "try-1",
    "epoch": 1,
    "invocation_validated": false,
    "state": {"phase": "running"},
    "activation_state": {"status": "running"},
    "attempt_state": {"status": "running"},
    "outbox": [
      {"message_id": "out-msg-1", "payload": {"kind": "result", "ref": "art-result-1"}}
    ]
  }

block crashBeforeCommit:
  let path = tempDb("before-commit")
  var store = newSqliteRunStore(path)
  store.commitCrashPoint = ccBeforeCommit
  var failed = false
  try:
    discard store.commitTransition("run-1", baseTransition("tx-bc"))
  except JournalStorageError:
    failed = true
  doAssert failed
  store.close()
  store = newSqliteRunStore(path)
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 0
  doAssert store.pendingOutbox("run-1").len == 0
  store.close()
  removeFile(path)

block crashAfterCommit:
  let path = tempDb("after-commit")
  var store = newSqliteRunStore(path)
  store.commitCrashPoint = ccAfterCommit
  var failed = false
  try:
    discard store.commitTransition("run-1", baseTransition("tx-ac"))
  except JournalStorageError:
    failed = true
  doAssert failed
  store.close()
  store = newSqliteRunStore(path)
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 1
  doAssert store.pendingOutbox("run-1").len == 1
  store.close()
  removeFile(path)

block outboxPublishAndAck:
  let path = tempDb("outbox-ack")
  let store = newSqliteRunStore(path)
  discard store.commitTransition("run-1", baseTransition("tx-ob"))
  doAssert store.pendingOutbox("run-1").len == 1
  let published = store.publishPending("run-1")
  doAssert published.len == 1
  doAssert store.pendingOutbox("run-1").len == 0
  store.acknowledgeOutbox("run-1", "out-msg-1")
  let rec = store.recover("run-1")
  doAssert rec["outbox_pending"].len == 0
  store.close()
  removeFile(path)

block crashBeforeAck:
  let path = tempDb("before-ack")
  var store = newSqliteRunStore(path)
  discard store.commitTransition("run-1", baseTransition("tx-ba"))
  discard store.publishPending("run-1")
  var crashed = false
  try:
    store.acknowledgeOutbox("run-1", "out-msg-1", crashAfterAck = true)
  except JournalStorageError:
    crashed = true
  doAssert crashed
  store.close()
  store = newSqliteRunStore(path)
  # ack is transactional: after successful ack + simulated crash, message is acked
  # publishing rows may remain if crash happened after commit of ack — should be acked
  let rec = store.recover("run-1")
  doAssert rec["outbox_pending"].len == 0
  store.close()
  removeFile(path)

block inboundDedupAndRetransmit:
  let path = tempDb("dedup")
  let store = newSqliteRunStore(path)
  let ev = %*{"message_id": "in-1", "kind": "handler_result", "epoch": 1,
              "attempt_id": "try-1", "activation_id": "act-1"}
  store.appendEvent("run-1", ev)
  store.appendEvent("run-1", ev)
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 1
  let del = store.acceptHandlerDelivery("run-1", ev)
  doAssert del.duplicate
  store.close()
  removeFile(path)

block newAttemptNotDedup:
  let path = tempDb("new-attempt")
  let store = newSqliteRunStore(path)
  let ev1 = %*{"message_id": "in-a", "attempt_id": "try-1"}
  let ev2 = %*{"message_id": "in-b", "attempt_id": "try-2"}
  store.appendEvent("run-1", ev1)
  store.appendEvent("run-1", ev2)
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 2
  store.close()
  removeFile(path)

block validatedInvocationNotReinvoked:
  let path = tempDb("validated")
  let store = newSqliteRunStore(path)
  var tx = baseTransition("tx-val")
  tx["invocation_validated"] = %true
  tx["attempt_id"] = %"try-done"
  discard store.commitTransition("run-1", tx)
  doAssert not store.invocationMayBeRequested("run-1", "act-1", "try-done")
  let rec = store.recover("run-1")
  doAssert rec["reinvoke_policy"].len == 1
  doAssert rec["reinvoke_policy"][0]{"reinvoke_allowed"}.getBool(true) == false
  store.close()
  removeFile(path)

block staleEpochAfterResume:
  let path = tempDb("stale-epoch")
  let store = newSqliteRunStore(path)
  discard store.commitTransition("run-1", baseTransition("tx-e1"))
  doAssert store.currentEpoch("run-1") == 1
  discard store.claimLease("run-1", "worker-b")
  doAssert store.currentEpoch("run-1") == 2
  let late = %*{"message_id": "late-1", "epoch": 1, "kind": "stale_result",
                 "result_ref": "art-stale"}
  var raised = false
  try:
    store.appendEvent("run-1", late)
  except FactoryError as e:
    raised = true
    doAssert e.code == fecStaleSnapshot
  doAssert raised
  let del = store.acceptHandlerDelivery("run-1", late)
  doAssert del.staleEpoch
  let rec = store.recover("run-1")
  doAssert rec["epoch"].getInt == 2
  store.close()
  removeFile(path)

block staleEpochCommitRejected:
  let path = tempDb("stale-commit")
  let store = newSqliteRunStore(path)
  discard store.commitTransition("run-1", baseTransition("tx-good"))
  discard store.claimLease("run-1", "owner-2")
  var hijack = baseTransition("tx-bad")
  hijack["epoch"] = %1
  hijack["state"] = %*{"phase": "hijacked"}
  var rejected = false
  try:
    discard store.commitTransition("run-1", hijack)
  except FactoryError as e:
    rejected = true
    doAssert e.code == fecStaleSnapshot
  doAssert rejected
  let rec = store.recover("run-1")
  doAssert rec["state"]["phase"].getStr == "running"
  doAssert rec["events"].len == 1
  doAssert store.pendingOutbox("run-1").len == 1
  store.close()
  removeFile(path)

block resumeCommitRaceAcrossHandles:
  let path = tempDb("resume-race")
  var storeA = newSqliteRunStore(path)
  discard storeA.commitTransition("run-1", baseTransition("tx-race"))
  let recBefore = storeA.recover("run-1")
  storeA.close()
  let storeB = newSqliteRunStore(path)
  discard storeB.claimLease("run-1", "resumed-worker")
  storeA = newSqliteRunStore(path)
  var lateTx = baseTransition("tx-late-owner")
  lateTx["epoch"] = %1
  var failed = false
  try:
    discard storeA.commitTransition("run-1", lateTx)
  except FactoryError as e:
    failed = true
    doAssert e.code == fecStaleSnapshot
  doAssert failed
  let rec = storeB.recover("run-1")
  doAssert rec["epoch"].getInt == 2
  doAssert $rec["state"] == $recBefore["state"]
  doAssert rec["events"].len == recBefore["events"].len
  storeA.close()
  storeB.close()
  removeFile(path)

block interruptedPublishRedelivery:
  let path = tempDb("publish-redeliver")
  var store = newSqliteRunStore(path)
  discard store.commitTransition("run-1", baseTransition("tx-pub"))
  discard store.publishPending("run-1")
  store.close()
  store = newSqliteRunStore(path)
  let rec = store.recover("run-1")
  doAssert rec["outbox_pending"].len == 1
  doAssert store.publishPending("run-1").len == 0
  let unacked = store.redistributeUnackedOutbox("run-1")
  doAssert unacked.len == 1
  doAssert unacked[0]{"message_id"}.getStr == "out-msg-1"
  let again = store.publishPending("run-1")
  doAssert again.len == 1
  doAssert again[0]{"message_id"}.getStr == "out-msg-1"
  store.close()
  removeFile(path)

block incompleteTransitionRejected:
  let path = tempDb("incomplete-tx")
  let store = newSqliteRunStore(path)
  var bad = %*{
    "transition_id": "tx-incomplete",
    "activation_id": "act-1",
    "attempt_id": "try-1",
    "epoch": 1,
    "invocation_validated": false,
    "state": {"phase": "running"},
    "outbox": []
  }
  var rejected = false
  try:
    discard store.commitTransition("run-1", bad)
  except FactoryError as e:
    rejected = true
    doAssert e.code == fecMissingRequiredInput
  doAssert rejected
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 0
  store.close()
  removeFile(path)

block idempotentTransitionAfterLeaseBump:
  let path = tempDb("idempotent-after-lease")
  let store = newSqliteRunStore(path)
  let tx = baseTransition("tx-replay")
  discard store.commitTransition("run-1", tx)
  discard store.claimLease("run-1", "new-owner")
  let replayed = store.commitTransition("run-1", tx)
  doAssert replayed["transition_id"].getStr == "tx-replay"
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 1
  doAssert store.pendingOutbox("run-1").len == 1
  store.close()
  removeFile(path)

block unknownExternalEffectPreserved:
  let path = tempDb("unknown-effect")
  let store = newSqliteRunStore(path)
  var tx = baseTransition("tx-unk")
  tx["external_effects"] = %*[
    {"effect_id": "eff-1", "status": "effect_outcome_unknown",
     "receipt_ref": "art-rcpt-1", "activation_id": "act-1", "attempt_id": "try-1"}
  ]
  discard store.commitTransition("run-1", tx)
  doAssert store.effectOutcomeUnknown("run-1", "eff-1")
  let rec = store.recover("run-1")
  doAssert rec["external_effects"].len == 1
  doAssert rec["external_effects"][0]{"status"}.getStr == "effect_outcome_unknown"
  store.close()
  removeFile(path)

block idempotentTransition:
  let path = tempDb("idempotent-tx")
  let store = newSqliteRunStore(path)
  let tx = baseTransition("tx-once")
  discard store.commitTransition("run-1", tx)
  discard store.commitTransition("run-1", tx)
  let rec = store.recover("run-1")
  doAssert rec["events"].len == 1
  doAssert store.pendingOutbox("run-1").len == 1
  store.close()
  removeFile(path)

block artifactRefOpaqueString:
  let aref = artifactRef("art-result-001")
  doAssert $aref == "art-result-001"

block missingAndWrongTypeEpochRejected:
  ## A1-R4: commitTransition without integer epoch must fail without mutating state or outbox.
  let path = tempDb("missing-epoch")
  let store = newSqliteRunStore(path)
  discard store.commitTransition("run-ep", baseTransition("tx-init"))
  let recBefore = store.recover("run-ep")
  for badTx in [
    %*{
      "transition_id": "tx-no-epoch",
      "activation_id": "act-x",
      "attempt_id": "try-x",
      "state": {"phase": "hijacked"},
      "activation_state": {"status": "running"},
      "attempt_state": {"status": "running"},
      "outbox": [{"message_id": "out-bad-1", "payload": {"x": 1}}]
    },
    %*{
      "transition_id": "tx-str-epoch",
      "epoch": "1",
      "activation_id": "act-x",
      "attempt_id": "try-x",
      "state": {"phase": "hijacked"},
      "activation_state": {"status": "running"},
      "attempt_state": {"status": "running"},
      "outbox": [{"message_id": "out-bad-2", "payload": {"x": 2}}]
    }
  ]:
    var raised = false
    try:
      discard store.commitTransition("run-ep", badTx)
    except FactoryError as e:
      raised = true
      doAssert e.code == fecMissingRequiredInput
    doAssert raised
  let recAfter = store.recover("run-ep")
  doAssert $recAfter["state"] == $recBefore["state"]
  doAssert recAfter["events"].len == recBefore["events"].len
  doAssert store.pendingOutbox("run-ep").len == 1
  store.close()
  removeFile(path)

block tryMarkDoneAndCommitTransitionDoneGate:
  let path = tempDb("done-gate")
  let store = newSqliteRunStore(path)
  let runId = "run-done-gate"
  store.ensureRunId(runId)
  let tree = "tree-sha256-" & "a".repeat(64)

  # Empty / missing verdict fails
  let dMissing = store.tryMarkDone(runId, tree, @["chk-1"])
  doAssert not dMissing.ok
  doAssert "chk-1" in dMissing.missingChecks

  # Whitespace-padded finalTree fails
  let dWs = store.tryMarkDone(runId, " " & tree & " ", @["chk-1"])
  doAssert not dWs.ok

  # commitTransition & putRunState reject done without satisfied verdicts
  var txRejected = false
  try:
    discard store.commitTransition(runId, %*{
      "transition_id": "tx-bad-done",
      "epoch": store.currentEpoch(runId),
      "state": {"verdict": "done", "status": "done", "final_tree": tree, "mandatory_check_ids": ["chk-1"]}
    })
  except FactoryError as e:
    txRejected = true
    doAssert e.code == fecCheckFailed
  doAssert txRejected

  var putRejected = false
  try:
    store.putRunState(runId, %*{"verdict": "done", "status": "done", "final_tree": tree, "mandatory_check_ids": ["chk-1"]})
  except FactoryError as e:
    putRejected = true
    doAssert e.code == fecCheckFailed
  doAssert putRejected

  # Deferred check blocks done even if mandatory check passed
  let crPass = CheckResult(
    schema: CheckResultSchema,
    checkId: checkId("chk-1"),
    kind: ckCommand,
    status: csExecuted,
    outcome: coPass,
    treeRef: treeId(tree),
    observation: artifactRef("art-sha256-obs1"),
    exitCode: 0,
    ranAt: 100
  )
  store.recordVerdict(runId, crPass)
  let crDef = CheckResult(
    schema: CheckResultSchema,
    checkId: checkId("chk-extra"),
    kind: ckOracle,
    status: csDeferred,
    outcome: coFail,
    treeRef: treeId(tree),
    observation: artifactRef(""),
    exitCode: 0,
    ranAt: 101
  )
  store.recordVerdict(runId, crDef)
  let dDeferred = store.tryMarkDone(runId, tree, @["chk-1"])
  doAssert not dDeferred.ok
  doAssert "chk-extra" in dDeferred.deferredChecks

  # Resolve deferred check -> tryMarkDone succeeds atomically & emits run.done
  var crExtraPass = crDef
  crExtraPass.status = csExecuted
  crExtraPass.outcome = coPass
  crExtraPass.observation = artifactRef("art-sha256-obs2")
  store.recordVerdict(runId, crExtraPass)
  let dOk = store.tryMarkDone(runId, tree, @["chk-1", "chk-extra"])
  doAssert dOk.ok, dOk.reason
  let st = store.getRunState(runId)
  doAssert st{"verdict"}.getStr == "done"
  doAssert st{"final_tree"}.getStr == tree
  let rec = store.recover(runId)
  var sawRunDone = false
  for ev in rec["events"]:
    if ev{"kind"}.getStr == "run.done" and ev{"final_tree"}.getStr == tree:
      sawRunDone = true
  doAssert sawRunDone
  store.close()
  removeFile(path)

block m2aLeasesCommitEventsAndContention:
  let path = tempDb("m2a-leases")
  let store = newSqliteRunStore(path)

  # 1. Collision-free lease_key with ':' in IDs
  let k1 = ActivationKey(missionId: "project:a", planVersion: 1, stepId: "b", branch: "main")
  let k2 = ActivationKey(missionId: "project", planVersion: 1, stepId: "a:b", branch: "main")
  let aK1 = store.acquire(k1, 5000, "owner-1")
  let aK2 = store.acquire(k2, 5000, "owner-2")
  doAssert aK1.kind == aqAcquired and aK2.kind == aqAcquired
  doAssert aK1.lease.epoch == 1 and aK2.lease.epoch == 1

  # 2. acquire -> aqBusy -> TTL expiry -> aqRecovered (epoch = 2)
  let key = ActivationKey(missionId: "project:m2a-j", planVersion: 1, stepId: "step-1", branch: "main")
  doAssert not store.peekLease(key).found
  let acq1 = store.acquire(key, 50, "worker-1")
  doAssert acq1.kind == aqAcquired and acq1.lease.epoch == 1
  let busy = store.acquire(key, 5000, "worker-2")
  doAssert busy.kind == aqBusy and busy.lease.epoch == 1
  doAssert store.peekLease(key).active

  # Initial commitProjectState on new nf_runs row + expectedPlanVersion
  store.commitProjectState("project:m2a-j", key, acq1.lease,
    %*{"kind": "project_mission", "project_id": "m2a-j", "current_plan_version": 1},
    expectedPlanVersion = 0,
    eventKind = "project.ask",
    eventPayload = %*{"plan_version": 1})

  # expectedPlanVersion mismatch raises fecPlanVersionConflict
  var verRejected = false
  try:
    store.commitProjectState("project:m2a-j", key, acq1.lease,
      %*{"kind": "project_mission", "project_id": "m2a-j", "current_plan_version": 2},
      expectedPlanVersion = 0)
  except FactoryError as e:
    verRejected = true
    doAssert e.code == fecPlanVersionConflict
  doAssert verRejected

  # done gate inside commitProjectState raises fecCheckFailed
  var doneRejected = false
  try:
    store.commitProjectState("project:m2a-j", key, acq1.lease,
      %*{"kind": "project_mission", "project_id": "m2a-j", "verdict": "done", "final_tree": "", "mandatory_check_ids": ["chk-1"]},
      expectedPlanVersion = 1)
  except FactoryError as e:
    doneRejected = true
    doAssert e.code == fecCheckFailed
  doAssert doneRejected

  # Wait for TTL expiry -> heartbeat must return false; commitProjectState logs lease.stale_rejected without mutating state
  sleep(80)
  let pExp = store.peekLease(key)
  doAssert pExp.found and not pExp.active and pExp.expired
  doAssert not store.heartbeat(key, acq1.lease, 5000)

  var expCommitRejected = false
  try:
    store.commitProjectState("project:m2a-j", key, acq1.lease,
      %*{"kind": "project_mission", "project_id": "m2a-j", "current_plan_version": 99},
      expectedPlanVersion = 1)
  except FactoryError as e:
    expCommitRejected = true
    doAssert e.code == fecLeaseConflict
  doAssert expCommitRejected
  doAssert store.getRunState("project:m2a-j"){"current_plan_version"}.getInt == 1

  # Recover into epoch 2 -> stale epoch 1 release rejected & logged without clobbering epoch 2
  let acq2 = store.acquire(key, 5000, "worker-2")
  doAssert acq2.kind == aqRecovered and acq2.lease.epoch == 2
  store.release(key, acq1.lease, aoFailed)
  let p2 = store.peekLease(key)
  doAssert p2.active and p2.lease.epoch == 2 and p2.outcome == ""

  # Stale epoch 1 commitProjectState after recovery
  var staleCommitRejected = false
  try:
    store.commitProjectState("project:m2a-j", key, acq1.lease,
      %*{"kind": "project_mission", "project_id": "m2a-j", "current_plan_version": 88},
      expectedPlanVersion = 1)
  except FactoryError as e:
    staleCommitRejected = true
    doAssert e.code == fecLeaseConflict
  doAssert staleCommitRejected
  doAssert store.getRunState("project:m2a-j"){"current_plan_version"}.getInt == 1

  # Idempotent release on epoch 2
  store.release(key, acq2.lease, aoSucceeded)
  store.release(key, acq2.lease, aoFailed)
  let pRel = store.peekLease(key)
  doAssert pRel.found and not pRel.active and not pRel.expired and pRel.outcome == "succeeded"

  # readEvents pagination + audit event kinds
  let evs = store.readEvents("project:m2a-j", afterSeq = 0, limit = 100)
  var sawAcquired, sawRecovered, sawReleased, sawStale = false
  for ev in evs:
    case ev{"kind"}.getStr
    of "lease.acquired": sawAcquired = true
    of "lease.recovered": sawRecovered = true
    of "lease.released": sawReleased = true
    of "lease.stale_rejected": sawStale = true
    else: discard
  doAssert sawAcquired and sawRecovered and sawReleased and sawStale
  if evs.len >= 3:
    let page = store.readEvents("project:m2a-j", afterSeq = 1, limit = 2)
    doAssert page.len == 2
    doAssert page[0]{"seq"}.getInt == 2
    doAssert page[1]{"seq"}.getInt == 3

  store.close()
  removeFile(path)

  # 3. Multi-process concurrent newSqliteRunStore + acquire contention (0 SQLITE_BUSY)
  let racePath = tempDb("m2a-race")
  let exe = getAppFilename()
  var procs: seq[Process] = @[]
  for idx in 1..4:
    procs.add(startProcess(exe, args = @["--child-acquire", racePath, "project:race", "proc-" & $idx],
      options = {poUsePath, poStdErrToStdOut}))
  var acquiredCount = 0
  var busyCount = 0
  for p in procs:
    let outText = p.outputStream.readAll()
    let ec = p.waitForExit()
    doAssert ec == 0, "concurrent sqlite child failed: " & outText
    doAssert "SQLITE_BUSY" notin outText and "database is locked" notin outText, outText
    let j = parseJson(outText.strip())
    if j{"kind"}.getStr == "acquired": inc acquiredCount
    elif j{"kind"}.getStr == "busy": inc busyCount
  doAssert acquiredCount == 1 and busyCount == 3,
    "expected 1 acquired and 3 busy, got acquired=" & $acquiredCount & " busy=" & $busyCount
  removeFile(racePath)

block m2bCommandEnvelopeAndEventStream:
  let path = tempDb("m2b-journal")
  let store = newSqliteRunStore(path)
  defer:
    store.close()
    if fileExists(path): removeFile(path)

  # 1. beginCommand aligns empty schema to CommandEnvelopeSchema and checks request_hash
  let env = CommandEnvelope(
    schema: "",
    commandId: "cmd-j-1",
    kind: "create_project",
    projectId: "proj-j",
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: %*{"objective": "One", "cwd": "/work"}
  )
  let cFresh = store.beginCommand(env)
  doAssert cFresh.phase == cpFresh
  doAssert cFresh.body{"schema"}.getStr == CommandEnvelopeSchema
  doAssert cFresh.body{"request_hash"}.getStr == commandRequestFingerprint(env)
  doAssert isValidUtcIso8601(cFresh.body{"started_ts"}.getStr)

  # Conflict while active raises fecValidationFailed without mutating
  var envMismatch = env
  envMismatch.payload = %*{"objective": "Two", "cwd": "/work"}
  var conflictActive = false
  try:
    discard store.beginCommand(envMismatch)
  except FactoryError as e:
    conflictActive = e.code == fecValidationFailed
  doAssert conflictActive

  store.finishCommand(env, %*{"ok": true, "verdict": "project_created", "current_plan_version": 0})
  let cDone = store.beginCommand(env)
  doAssert cDone.phase == cpDone
  doAssert cDone.body{"command"}.getStr == "create_project"
  doAssert cDone.body{"request_hash"}.getStr == commandRequestFingerprint(env)
  doAssert cDone.body{"expected_plan_version"}.getInt == 0
  doAssert cDone.body{"payload"}{"objective"}.getStr == "One"

  # Conflict when done raises fecValidationFailed without overwriting stored receipt
  var envKindConflict = env
  envKindConflict.kind = "pause"
  var conflictDone = false
  try:
    discard store.beginCommand(envKindConflict)
  except FactoryError as e:
    conflictDone = e.code == fecValidationFailed
  doAssert conflictDone
  doAssert store.loadCommand("proj-j", "cmd-j-1").body{"command"}.getStr == "create_project"

  # Rejected command emits command.rejected
  let envRej = CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-j-rej",
    kind: "pause",
    projectId: "proj-j",
    expectedPlanVersion: 9,
    hasExpectedPlanVersion: true,
    payload: newJObject()
  )
  doAssert store.beginCommand(envRej).phase == cpFresh
  store.finishCommand(envRej, %*{"ok": false, "verdict": "stale_plan_version", "code": "plan_version_conflict"})

  # 2. appendEvent atomic in-txn dedup & epoch check + strict nimfactory.event/0.2 readEvents
  store.appendEvent("project:proj-j", %*{"kind": "custom.note", "message_id": "mid-j-1", "extra": 42})
  store.appendEvent("project:proj-j", %*{"kind": "custom.note", "message_id": "mid-j-1", "extra": 99})
  discard store.claimLease("project:proj-j", "owner-2") # epoch -> 2
  var staleEv = false
  try:
    store.appendEvent("project:proj-j", %*{"kind": "custom.late", "message_id": "mid-j-late", "epoch": 1})
  except FactoryError as e:
    staleEv = e.code == fecStaleSnapshot
  doAssert staleEv

  let evs = store.readEvents("project:proj-j", afterSeq = 0, limit = 50)
  doAssert evs.len == 3
  doAssert evs[0]{"kind"}.getStr == "command.completed"
  doAssert evs[1]{"kind"}.getStr == "command.rejected"
  doAssert evs[2]{"kind"}.getStr == "custom.note"
  doAssert evs[2]{"payload"}{"extra"}.getInt == 42
  for i, ev in evs:
    doAssert ev{"seq"}.getInt == i + 1
    discard runEventFromJson(ev)
  let page = store.readEvents("project:proj-j", afterSeq = 1, limit = 1)
  doAssert page.len == 1 and page[0]{"seq"}.getInt == 2

echo "test_journal: ok"