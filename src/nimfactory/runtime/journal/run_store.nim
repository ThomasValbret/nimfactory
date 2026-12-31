## Durable RunStore: SQLite backend, outbox, dedup, lease/epoch, recover.

import std/[json, os, strutils, times, tables]
import nimfactory/contracts/[ports, errors, checks, ids, events]
import ./sqlite_ffi
import ./schema
import nimfactory/diagnostics/private_scope

export JournalStorageError

type
  CommitCrashPoint* = enum
    ccNone
    ccBeforeCommit
    ccAfterCommitBeforeOutboxVisible
    ccAfterCommit

  SqliteRunStore* = ref object of RunStore
    dbPath*: string
    db*: SqliteDb
    readonly*: bool
    commitCrashPoint*: CommitCrashPoint

  DeliveryResult* = object
    accepted*: bool
    duplicate*: bool
    staleEpoch*: bool
    reason*: string

proc safeRollback(db: SqliteDb) =
  if db != nil:
    try:
      execSql(db, "ROLLBACK")
    except CatchableError:
      discard

proc openDb(path: string): SqliteDb =
  var db: SqliteDb = nil
  let rc = sqlite3_open(path.cstring, addr db)
  if rc != SQLITE_OK:
    var msg = "failed to open sqlite db at " & path
    if db != nil:
      msg = sqliteErr(db, msg)
      discard sqlite3_close(db)
    raise newException(JournalStorageError, msg)
  if sqlite3_busy_timeout(db, 15000'i32) != SQLITE_OK:
    let msg = sqliteErr(db, "failed to configure sqlite busy_timeout")
    discard sqlite3_close(db)
    raise newException(JournalStorageError, msg)
  applySchema(db)
  result = db

proc openReadonlyDb(path: string): SqliteDb =
  var db: SqliteDb = nil
  const openReadonly = 1'i32
  let rc = sqlite3_open_v2(path.cstring, addr db, openReadonly, nil)
  if rc != SQLITE_OK:
    var msg = "failed to open readonly sqlite db at " & path
    if db != nil:
      msg = sqliteErr(db, msg)
      discard sqlite3_close(db)
    raise newException(JournalStorageError, msg)
  if sqlite3_busy_timeout(db, 15000'i32) != SQLITE_OK:
    let msg = sqliteErr(db, "failed to configure readonly sqlite busy_timeout")
    discard sqlite3_close(db)
    raise newException(JournalStorageError, msg)
  result = db

proc newSqliteRunStore*(dbPath: string): SqliteRunStore =
  let parent = splitPath(dbPath).head
  if parent.len > 0 and not dirExists(parent):
    createDir(parent)
  SqliteRunStore(dbPath: dbPath, db: openDb(dbPath), readonly: false,
                 commitCrashPoint: ccNone)

proc newReadonlySqliteRunStore*(dbPath: string): SqliteRunStore =
  SqliteRunStore(dbPath: dbPath, db: openReadonlyDb(dbPath), readonly: true,
                 commitCrashPoint: ccNone)

method close*(s: SqliteRunStore) =
  if s.db != nil:
    discard sqlite3_close(s.db)
    s.db = nil

method storagePath*(s: SqliteRunStore): string =
  s.dbPath

proc cloneStoreAt*(s: SqliteRunStore; newPath: string): SqliteRunStore =
  if fileExists(s.dbPath):
    copyFile(s.dbPath, newPath)
  newSqliteRunStore(newPath)

method hasRun*(s: SqliteRunStore; runId: string): bool =
  ## True only if the run row already exists (does not create).
  let existing = queryAll(s.db,
    "SELECT run_id FROM nf_runs WHERE run_id = ?", [runId])
  existing.len > 0

proc ensureRunInTxn(s: SqliteRunStore; runId: string) =
  runPrepared(s.db,
    "INSERT OR IGNORE INTO nf_runs(run_id, epoch, owner_token, state_json, event_seq) VALUES(?, 1, '', '{}', 0)",
    [runId])

proc ensureRun(s: SqliteRunStore; runId: string) =
  if s.hasRun(runId):
    return
  s.ensureRunInTxn(runId)

method ensureRunId*(s: SqliteRunStore; runId: string) =
  ## Public: create an empty run row if missing (project missions, etc.).
  ensureRun(s, runId)

proc extractDoneAttempt(node: JsonNode): tuple[isDone: bool; finalTree: string; mandatory: seq[string]] =
  if node.isNil or node.kind != JObject:
    return
  let st = if node.hasKey("state") and node["state"].kind == JObject: node["state"] else: nil
  let claimsDone =
    node{"verdict"}.getStr == "done" or
    node{"status"}.getStr == "done" or
    node{"last_verdict"}.getStr == "done" or
    node{"next_action"}.getStr == "done" or
    (not st.isNil and (
      st{"verdict"}.getStr == "done" or
      st{"status"}.getStr == "done" or
      st{"last_verdict"}.getStr == "done" or
      st{"next_action"}.getStr == "done"
    ))
  if not claimsDone:
    return
  result.isDone = true
  for cand in [
    node{"final_tree"}.getStr(""),
    (if not st.isNil: st{"final_tree"}.getStr("") else: ""),
    (if not st.isNil: st{"accepted_tree_ref"}.getStr("") else: "")
  ]:
    if cand.len > 0:
      result.finalTree = cand
      break
  proc collectIds(arr: JsonNode; dst: var seq[string]) =
    if arr.isNil or arr.kind != JArray:
      return
    for item in arr:
      if item.kind == JString:
        dst.add(item.getStr())
      elif item.kind == JObject and item.hasKey("check_id") and item["check_id"].kind == JString:
        dst.add(item["check_id"].getStr())
  for arr in [
    node{"mandatory_check_ids"},
    node{"mandatory_checks"},
    (if not st.isNil: st{"mandatory_check_ids"} else: nil),
    (if not st.isNil: st{"mandatory_checks"} else: nil),
    (if not st.isNil: st{"checks"} else: nil)
  ]:
    if not arr.isNil and arr.kind == JArray and arr.len > 0:
      collectIds(arr, result.mandatory)
      break

proc planVersionFromRunState(s: SqliteRunStore; runId: string): int =
  ## Prefer current_plan_version from the project document; default 0 (unknown).
  let rows = queryAll(s.db, "SELECT state_json FROM nf_runs WHERE run_id = ?", [runId])
  if rows.len == 0 or rows[0].len == 0:
    return 0
  try:
    let st = parseJson(rows[0])
    if st.kind == JObject:
      return st{"current_plan_version"}.getInt(0)
  except CatchableError:
    discard
  0

proc enforceDoneInTxn(s: SqliteRunStore; runId, finalTree: string;
                      mandatoryChecks: seq[string]): DoneResult =
  result.finalTree = finalTree
  if finalTree.strip().len == 0:
    result.ok = false
    result.reason = "final_tree is empty"
    return
  if finalTree != finalTree.strip():
    result.ok = false
    result.reason = "final_tree must not have leading/trailing whitespace"
    return
  if mandatoryChecks.len == 0:
    result.ok = false
    result.reason = "mandatory_checks is empty"
    return
  let rows = queryAll(s.db,
    "SELECT result_json FROM nf_verdicts WHERE run_id = ? AND tree_ref = ?",
    [runId, finalTree])
  var resList: seq[CheckResult] = @[]
  var byCheck = initTable[string, CheckResult]()
  for r in rows:
    let cr = checkResultFromJson(parseJson(r))
    resList.add(cr)
    if cr.status == csDeferred:
      result.deferredChecks.add($cr.checkId)
    if cr.outcome == coFail or cr.status == csFailed:
      result.failedChecks.add($cr.checkId)
    byCheck[$cr.checkId] = cr
  var mIds: seq[CheckId] = @[]
  for cid in mandatoryChecks:
    mIds.add(checkId(cid))
    if cid notin byCheck:
      result.missingChecks.add(cid)
    else:
      let cr = byCheck[cid]
      if cr.status != csExecuted or cr.outcome != coPass or ($cr.observation).strip().len == 0:
        result.missingChecks.add(cid)
  let ledger = VerdictLedger(
    schema: VerdictLedgerSchema,
    missionId: missionId(runId),
    planVersion: s.planVersionFromRunState(runId),
    finalTree: treeId(finalTree),
    mandatoryCheckIds: mIds,
    results: resList,
    verdict: vdDone,
    recordedAt: 0
  )
  let eval = evaluateDone(ledger)
  result.ok = eval.ok
  result.reason = eval.reason

proc pendingDeliveryEffectInTxn(s: SqliteRunStore; runId: string): JsonNode =
  let row = queryRow(s.db, "SELECT state_json FROM nf_runs WHERE run_id = ?", [runId])
  if row.found and row.cols[0].len > 0:
    let state = parseJson(row.cols[0])
    let effect = state{"delivery_effect"}
    if not effect.isNil and effect.kind != JNull and
       (effect.kind != JObject or
        effect{"schema"}.getStr != "nimfactory.delivery-effect/0.1" or
        effect{"effect_id"}.getStr.len == 0 or
        effect{"phase"}.getStr notin ["completed", "compensated", "reconciled_preimage",
          "reconciled_commit", "reconciled_delta"]):
      return effect
  nil

proc requireNoUnfencedDeliveryReplacement(s: SqliteRunStore; runId: string; state: JsonNode) =
  let pending = s.pendingDeliveryEffectInTxn(runId)
  if not pending.isNil and state{"delivery_effect"} != pending:
    raise newFactoryError(fecValidationFailed,
      "pending delivery effect cannot be changed by an unfenced state replacement", phase = "journal")

method putRunState*(s: SqliteRunStore; runId: string; state: JsonNode) =
  ## All state replacements (including non-done) preserve a pending effect.
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    s.ensureRunInTxn(runId)
    s.requireNoUnfencedDeliveryReplacement(runId, state)
    let doneReq = extractDoneAttempt(state)
    if doneReq.isDone:
      let doneRes = s.enforceDoneInTxn(runId, doneReq.finalTree, doneReq.mandatory)
      if not doneRes.ok:
        raise newFactoryError(fecCheckFailed,
          "putRunState refused done: " & doneRes.reason,
          phase = "journal", refs = @[runId, doneReq.finalTree])
    runPrepared(s.db, "UPDATE nf_runs SET state_json = ? WHERE run_id = ?",
      [$state, runId])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

method getRunState*(s: SqliteRunStore; runId: string): JsonNode =
  ## Read state_json; returns empty object if missing/null.
  if not s.hasRun(runId):
    return newJObject()
  let rows = queryAll(s.db, "SELECT state_json FROM nf_runs WHERE run_id = ?", [runId])
  if rows.len == 0 or rows[0].len == 0:
    return newJObject()
  try:
    result = parseJson(rows[0])
    if result.kind != JObject:
      result = newJObject()
  except CatchableError:
    result = newJObject()

proc nextEventSeq(s: SqliteRunStore; runId: string): int =
  runPrepared(s.db, "UPDATE nf_runs SET event_seq = event_seq + 1 WHERE run_id = ?", [runId])
  let rows = queryAll(s.db, "SELECT event_seq FROM nf_runs WHERE run_id = ?", [runId])
  if rows.len == 0:
    raise newException(JournalStorageError, "missing run " & runId)
  parseInt(rows[0])

proc appendEventInTxn(s: SqliteRunStore; runId: string; ev: JsonNode) =
  let seqNo = s.nextEventSeq(runId)
  let node = normalizeRunEvent(runId, seqNo.int64, ev)
  runPrepared(s.db,
    "INSERT INTO nf_events(run_id, seq, message_id, event_json) VALUES(?, ?, '', ?)",
    [runId, $seqNo, $node])

method currentEpoch*(s: SqliteRunStore; runId: string): int =
  ensureRun(s, runId)
  let rows = queryAll(s.db, "SELECT epoch FROM nf_runs WHERE run_id = ?", [runId])
  parseInt(rows[0])

method claimLease*(s: SqliteRunStore; runId: string; ownerToken: string): int =
  ensureRun(s, runId)
  runPrepared(s.db,
    "UPDATE nf_runs SET owner_token = ?, epoch = epoch + 1 WHERE run_id = ?",
    [ownerToken, runId])
  s.currentEpoch(runId)

proc transitionCommitted(s: SqliteRunStore; runId, transitionId: string): bool =
  let rows = queryAll(s.db,
    "SELECT transition_id FROM nf_transitions WHERE run_id = ? AND transition_id = ?",
    [runId, transitionId])
  rows.len > 0

proc loadCommittedTransition(s: SqliteRunStore; runId, transitionId: string): JsonNode =
  let rows = queryAll(s.db,
    "SELECT transition_json FROM nf_transitions WHERE run_id = ? AND transition_id = ?",
    [runId, transitionId])
  if rows.len == 0:
    return newJNull()
  parseJson(rows[0])

proc runEpochInTxn(s: SqliteRunStore; runId: string): int =
  let rows = queryAll(s.db, "SELECT epoch FROM nf_runs WHERE run_id = ?", [runId])
  if rows.len == 0:
    raise newException(JournalStorageError, "missing run " & runId)
  parseInt(rows[0])

proc jsonSubstateText(transition: JsonNode; key: string): string =
  if not transition.hasKey(key):
    return "null"
  let node = transition[key]
  if node.kind == JNull:
    return "null"
  $node

proc validateTransitionFields(transition: JsonNode) =
  let actId = transition{"activation_id"}.getStr("")
  let attId = transition{"attempt_id"}.getStr("")
  if actId.len > 0 and not transition.hasKey("activation_state"):
    raise newFactoryError(fecMissingRequiredInput,
      "transition with activation_id requires activation_state",
      phase = "journal", retryable = false)
  if attId.len > 0 and not transition.hasKey("attempt_state"):
    raise newFactoryError(fecMissingRequiredInput,
      "transition with attempt_id requires attempt_state",
      phase = "journal", retryable = false)

method appendEvent*(s: SqliteRunStore; runId: string; event: JsonNode) =
  let mid =
    if not event.isNil and event.kind == JObject: event{"message_id"}.getStr("")
    else: ""
  execSql(s.db, "BEGIN IMMEDIATE")
  var inTxn = true
  try:
    s.ensureRunInTxn(runId)
    if mid.len > 0:
      let seen = queryAll(s.db,
        "SELECT message_id FROM nf_inbound_consumed WHERE run_id = ? AND message_id = ?",
        [runId, mid])
      if seen.len > 0:
        execSql(s.db, "COMMIT")
        inTxn = false
        return
    if not event.isNil and event.kind == JObject and event.hasKey("epoch") and
       event["epoch"].kind == JInt:
      let evEpoch = event["epoch"].getInt(-1)
      if evEpoch >= 0:
        let cur = s.runEpochInTxn(runId)
        if evEpoch < cur:
          raise newFactoryError(fecStaleSnapshot,
            "late delivery from epoch " & $evEpoch & " (current " & $cur & ")",
            phase = "journal", retryable = false)
    let seq = s.nextEventSeq(runId)
    var node =
      if event.isNil or event.kind != JObject: newJObject()
      else: event.copy()
    if node{"schema"}.getStr("").len == 0:
      node["schema"] = %EventSchema
    node["seq"] = %seq
    node["run_id"] = %runId
    if node{"kind"}.getStr("").strip().len == 0:
      node["kind"] = %"event"
    if not (node.hasKey("ts") and node["ts"].kind == JString and
            isValidUtcIso8601(node["ts"].getStr(""))):
      node["ts"] = %utcIsoNow()
    runPrepared(s.db,
      "INSERT INTO nf_events(run_id, seq, message_id, event_json) VALUES(?, ?, ?, ?)",
      [runId, $seq, mid, $node])
    if mid.len > 0:
      runPrepared(s.db,
        "INSERT INTO nf_inbound_consumed(run_id, message_id) VALUES(?, ?)",
        [runId, mid])
    execSql(s.db, "COMMIT")
    inTxn = false
  except CatchableError:
    if inTxn:
      safeRollback(s.db)
    raise

method commitTransition*(s: SqliteRunStore; runId: string; transition: JsonNode): JsonNode =
  ensureRun(s, runId)
  let transitionId = transition{"transition_id"}.getStr("")
  ## Idempotent replay: an already-persisted transition_id returns the stored JSON
  ## without re-checking epoch and without mutating events, state, or outbox.
  if transitionId.len > 0 and s.transitionCommitted(runId, transitionId):
    return s.loadCommittedTransition(runId, transitionId)

  validateTransitionFields(transition)

  if s.commitCrashPoint == ccBeforeCommit:
    raise newException(JournalStorageError, "simulated crash before commit")

  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    let curEpoch = s.runEpochInTxn(runId)
    ## Mutating transitions must carry an integer epoch matching the current owner.
    if not transition.hasKey("epoch") or transition["epoch"].kind != JInt:
      raise newFactoryError(fecMissingRequiredInput,
        "transition.epoch required for mutating commit", phase = "journal",
        retryable = false)
    let txEpoch = transition["epoch"].getInt
    if txEpoch != curEpoch:
      raise newFactoryError(fecStaleSnapshot,
        "transition epoch " & $txEpoch & " does not match run epoch " & $curEpoch,
        phase = "journal", retryable = false)
    let doneReq = extractDoneAttempt(transition)
    if doneReq.isDone:
      let doneRes = s.enforceDoneInTxn(runId, doneReq.finalTree, doneReq.mandatory)
      if not doneRes.ok:
        raise newFactoryError(fecCheckFailed,
          "commitTransition refused done: " & doneRes.reason,
          phase = "journal", retryable = false,
          refs = @[runId, doneReq.finalTree])
    if transition.hasKey("state"):
      s.requireNoUnfencedDeliveryReplacement(runId, transition["state"])
      runPrepared(s.db,
        "UPDATE nf_runs SET state_json = ? WHERE run_id = ?",
        [$transition["state"], runId])
    let actId = transition{"activation_id"}.getStr("")
    let attId = transition{"attempt_id"}.getStr("")
    let epoch = txEpoch
    let validated = if transition{"invocation_validated"}.getBool(false): "1" else: "0"
    if actId.len > 0:
      runPrepared(s.db,
        "INSERT OR REPLACE INTO nf_activations(run_id, activation_id, state_json, epoch, invocation_validated) VALUES(?, ?, ?, ?, ?)",
        [runId, actId, jsonSubstateText(transition, "activation_state"), $epoch, validated])
    if actId.len > 0 and attId.len > 0:
      runPrepared(s.db,
        "INSERT OR REPLACE INTO nf_attempts(run_id, activation_id, attempt_id, state_json) VALUES(?, ?, ?, ?)",
        [runId, actId, attId, jsonSubstateText(transition, "attempt_state")])
    if transition.hasKey("result_refs"):
      discard transition["result_refs"]
    if transition.hasKey("external_effects"):
      for eff in transition["external_effects"]:
        let eid = eff{"effect_id"}.getStr("")
        if eid.len == 0:
          continue
        runPrepared(s.db,
          "INSERT OR REPLACE INTO nf_external_effects(run_id, effect_id, activation_id, attempt_id, status, receipt_ref) VALUES(?, ?, ?, ?, ?, ?)",
          [runId, eid, eff{"activation_id"}.getStr(actId), eff{"attempt_id"}.getStr(attId),
           eff{"status"}.getStr("unknown"), eff{"receipt_ref"}.getStr("")])
    let seq = s.nextEventSeq(runId)
    var ev = %*{"kind": "transition", "seq": seq, "body": transition}
    if transitionId.len > 0:
      ev["transition_id"] = %transitionId
    runPrepared(s.db,
      "INSERT INTO nf_events(run_id, seq, message_id, event_json) VALUES(?, ?, '', ?)",
      [runId, $seq, $ev])
    if transition.hasKey("outbox"):
      for msg in transition["outbox"]:
        let mid = msg{"message_id"}.getStr("")
        if mid.len == 0:
          continue
        let rows = queryAll(s.db,
          "SELECT message_id FROM nf_outbox WHERE run_id = ? AND message_id = ?",
          [runId, mid])
        if rows.len == 0:
          runPrepared(s.db,
            "INSERT INTO nf_outbox(run_id, message_id, payload_json, status, created_seq) VALUES(?, ?, ?, 'pending', ?)",
            [runId, mid, $msg, $seq])
    if transitionId.len > 0:
      runPrepared(s.db,
        "INSERT INTO nf_transitions(run_id, transition_id, transition_json) VALUES(?, ?, ?)",
        [runId, transitionId, $transition])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

  if s.commitCrashPoint == ccAfterCommit:
    raise newException(JournalStorageError, "simulated crash after commit")

  transition

proc pendingOutbox*(s: SqliteRunStore; runId: string): seq[JsonNode] =
  let rows = queryAll(s.db,
    "SELECT payload_json FROM nf_outbox WHERE run_id = ? AND status = 'pending' ORDER BY created_seq",
    [runId])
  for r in rows:
    result.add(parseJson(r))

proc publishPending*(s: SqliteRunStore; runId: string): seq[JsonNode] =
  result = s.pendingOutbox(runId)
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    runPrepared(s.db,
      "UPDATE nf_outbox SET status = 'publishing' WHERE run_id = ? AND status = 'pending'",
      [runId])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

proc redistributeUnackedOutbox*(s: SqliteRunStore; runId: string): seq[JsonNode] =
  let rows = queryAll(s.db,
    "SELECT payload_json FROM nf_outbox WHERE run_id = ? AND status = 'publishing' ORDER BY created_seq",
    [runId])
  for r in rows:
    result.add(parseJson(r))
  if result.len == 0:
    return
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    runPrepared(s.db,
      "UPDATE nf_outbox SET status = 'pending' WHERE run_id = ? AND status = 'publishing'",
      [runId])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

proc acknowledgeOutbox*(s: SqliteRunStore; runId, messageId: string;
                        crashAfterAck = false) =
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    runPrepared(s.db,
      "UPDATE nf_outbox SET status = 'acked' WHERE run_id = ? AND message_id = ?",
      [runId, messageId])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise
  if crashAfterAck:
    raise newException(JournalStorageError, "simulated crash after outbox ack")

method invocationMayBeRequested*(s: SqliteRunStore; runId, activationId, attemptId: string): bool =
  let rows = queryAll(s.db,
    "SELECT invocation_validated FROM nf_activations WHERE run_id = ? AND activation_id = ?",
    [runId, activationId])
  if rows.len == 0:
    return true
  if rows[0] == "1":
    return false
  true

proc acceptHandlerDelivery*(s: SqliteRunStore; runId: string; delivery: JsonNode): DeliveryResult =
  result = DeliveryResult(accepted: false)
  let mid = delivery{"message_id"}.getStr("")
  let epoch = delivery{"epoch"}.getInt(-1)
  if epoch >= 0 and epoch < s.currentEpoch(runId):
    return DeliveryResult(accepted: false, staleEpoch: true,
      reason: "stale owner epoch")
  if mid.len > 0:
    let seen = queryAll(s.db,
      "SELECT message_id FROM nf_inbound_consumed WHERE run_id = ? AND message_id = ?",
      [runId, mid])
    if seen.len > 0:
      return DeliveryResult(accepted: true, duplicate: true, reason: "dedup message_id")
    s.appendEvent(runId, delivery)
    return DeliveryResult(accepted: true, reason: "consumed")
  return DeliveryResult(accepted: false, reason: "missing message_id")

method recover*(s: SqliteRunStore; runId: string): JsonNode =
  ## Read-only recovery: unknown run_id must not create durable state.
  if not s.hasRun(runId):
    raise newFactoryError(fecMissingRequiredInput,
      "unknown run_id (refuse recover without creating state): " & runId,
      phase = "journal", retryable = false)
  result = newJObject()
  result["run_id"] = %runId
  let stateRows = queryAll(s.db, "SELECT state_json FROM nf_runs WHERE run_id = ?", [runId])
  if stateRows.len > 0:
    result["state"] = parseJson(stateRows[0])
  else:
    result["state"] = newJNull()
  result["epoch"] = %s.currentEpoch(runId)
  let ownerRows = queryAll(s.db, "SELECT owner_token FROM nf_runs WHERE run_id = ?", [runId])
  result["owner_token"] = if ownerRows.len > 0: %ownerRows[0] else: %""

  var events = newJArray()
  let evRows = queryAll(s.db,
    "SELECT event_json FROM nf_events WHERE run_id = ? ORDER BY seq", [runId])
  for e in evRows:
    events.add(parseJson(e))
  result["events"] = events

  var acts = newJObject()
  let actIds = queryAll(s.db, "SELECT activation_id FROM nf_activations WHERE run_id = ?", [runId])
  for aid in actIds:
    let st = queryAll(s.db,
      "SELECT state_json FROM nf_activations WHERE run_id = ? AND activation_id = ?",
      [runId, aid])
    let ep = queryAll(s.db,
      "SELECT epoch FROM nf_activations WHERE run_id = ? AND activation_id = ?",
      [runId, aid])
    let val = queryAll(s.db,
      "SELECT invocation_validated FROM nf_activations WHERE run_id = ? AND activation_id = ?",
      [runId, aid])
    acts[aid] = %*{
      "state": if st.len > 0: parseJson(st[0]) else: newJNull(),
      "epoch": if ep.len > 0: parseInt(ep[0]) else: 0,
      "invocation_validated": if val.len > 0 and val[0] == "1": true else: false,
    }
  result["activations"] = acts

  var effects = newJArray()
  let effIds = queryAll(s.db, "SELECT effect_id FROM nf_external_effects WHERE run_id = ?", [runId])
  for eid in effIds:
    let status = queryAll(s.db,
      "SELECT status FROM nf_external_effects WHERE run_id = ? AND effect_id = ?",
      [runId, eid])
    let receipt = queryAll(s.db,
      "SELECT receipt_ref FROM nf_external_effects WHERE run_id = ? AND effect_id = ?",
      [runId, eid])
    let act = queryAll(s.db,
      "SELECT activation_id FROM nf_external_effects WHERE run_id = ? AND effect_id = ?",
      [runId, eid])
    let att = queryAll(s.db,
      "SELECT attempt_id FROM nf_external_effects WHERE run_id = ? AND effect_id = ?",
      [runId, eid])
    effects.add(%*{
      "effect_id": eid,
      "activation_id": if act.len > 0: act[0] else: "",
      "attempt_id": if att.len > 0: att[0] else: "",
      "status": if status.len > 0: status[0] else: "unknown",
      "receipt_ref": if receipt.len > 0: receipt[0] else: "",
    })
  result["external_effects"] = effects

  var pending = newJArray()
  let outRows = queryAll(s.db,
    "SELECT payload_json FROM nf_outbox WHERE run_id = ? AND status IN ('pending', 'publishing') ORDER BY created_seq",
    [runId])
  for o in outRows:
    pending.add(parseJson(o))
  result["outbox_pending"] = pending

  var denied = newJArray()
  for aid, entry in acts.pairs:
    if entry{"invocation_validated"}.getBool(false):
      denied.add(%*{
        "activation_id": aid,
        "reason": "invocation_validated",
        "reinvoke_allowed": false,
      })
  result["reinvoke_policy"] = denied

proc effectOutcomeUnknown*(s: SqliteRunStore; runId, effectId: string): bool =
  let rows = queryAll(s.db,
    "SELECT status FROM nf_external_effects WHERE run_id = ? AND effect_id = ?",
    [runId, effectId])
  if rows.len == 0:
    return false
  rows[0] in ["effect_outcome_unknown", "unknown"]

# --- v0.2 RunStore port methods ---

const DefaultProjectLeaseTtlMs = 120_000'i64

proc leaseKeyString(key: ActivationKey): string =
  activationKeyString(key)

proc projectRunIdLocal(projectId: string): string =
  "project:" & projectId

proc cmdTransitionIdLocal(commandId: string): string =
  "project.cmd:" & commandId

proc projectRunLeaseKey(projectId: string): ActivationKey =
  ActivationKey(
    missionId: projectRunIdLocal(projectId),
    planVersion: 0,
    stepId: "__run__",
    branch: "main"
  )

proc parseOwnerPidLocal(owner: string): int =
  if not owner.startsWith("pid:"):
    return 0
  let rest = owner[4 .. ^1]
  var endIdx = 0
  while endIdx < rest.len and rest[endIdx] in {'0'..'9'}:
    inc endIdx
  if endIdx == 0:
    return 0
  try:
    parseInt(rest[0 ..< endIdx])
  except ValueError:
    0

method acquire*(s: SqliteRunStore; key: ActivationKey; ttlMs: int64; owner: string = ""): AcquireResult =
  let lk = leaseKeyString(key)
  let nowMs = (epochTime() * 1000.0).int64
  let ttl = if ttlMs > 0: ttlMs else: 30_000'i64
  let ownerStr = if owner.len > 0: owner else: "pid:" & $getCurrentProcessId()
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    let existing = queryRow(s.db,
      "SELECT attempt_id, epoch, owner, expires_at, outcome FROM nf_leases WHERE lease_key = ?",
      [lk])
    if existing.found:
      let oldAtt = existing.cols[0]
      let oldEpoch = parseInt(existing.cols[1])
      let oldOwner = existing.cols[2]
      let oldExpires = parseBiggestInt(existing.cols[3])
      let oldOutcome = existing.cols[4]
      if oldOutcome.len == 0 and oldExpires > nowMs:
        execSql(s.db, "COMMIT")
        return AcquireResult(
          kind: aqBusy,
          lease: Lease(attemptId: oldAtt, epoch: oldEpoch, owner: oldOwner, expiresAt: oldExpires)
        )
      let newEpoch = oldEpoch + 1
      let newAtt = "att-" & $newEpoch
      let newExpires = nowMs + ttl
      let kind = if oldOutcome.len == 0 and oldExpires <= nowMs: aqRecovered else: aqAcquired
      runPrepared(s.db,
        "UPDATE nf_leases SET attempt_id = ?, epoch = ?, owner = ?, expires_at = ?, outcome = '' WHERE lease_key = ?",
        [newAtt, $newEpoch, ownerStr, $newExpires, lk])
      s.ensureRunInTxn(key.missionId)
      var ev = %*{
        "kind": (if kind == aqRecovered: "lease.recovered" else: "lease.acquired"),
        "mission_id": key.missionId,
        "plan_version": key.planVersion,
        "step_id": key.stepId,
        "branch": key.branch,
        "attempt_id": newAtt,
        "epoch": newEpoch,
        "owner": ownerStr,
        "expires_at": newExpires
      }
      if kind == aqRecovered:
        ev["prior_attempt_id"] = %oldAtt
        ev["prior_epoch"] = %oldEpoch
        ev["prior_owner"] = %oldOwner
        ev["prior_expires_at"] = %oldExpires
      s.appendEventInTxn(key.missionId, ev)
      execSql(s.db, "COMMIT")
      return AcquireResult(
        kind: kind,
        lease: Lease(attemptId: newAtt, epoch: newEpoch, owner: ownerStr, expiresAt: newExpires)
      )
    let newEpoch = 1
    let newAtt = "att-1"
    let newExpires = nowMs + ttl
    runPrepared(s.db,
      "INSERT INTO nf_leases(lease_key, mission_id, plan_version, step_id, branch, attempt_id, epoch, owner, expires_at, outcome) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, '')",
      [lk, key.missionId, $key.planVersion, key.stepId, key.branch, newAtt, $newEpoch, ownerStr, $newExpires])
    s.ensureRunInTxn(key.missionId)
    s.appendEventInTxn(key.missionId, %*{
      "kind": "lease.acquired",
      "mission_id": key.missionId,
      "plan_version": key.planVersion,
      "step_id": key.stepId,
      "branch": key.branch,
      "attempt_id": newAtt,
      "epoch": newEpoch,
      "owner": ownerStr,
      "expires_at": newExpires
    })
    execSql(s.db, "COMMIT")
    AcquireResult(
      kind: aqAcquired,
      lease: Lease(attemptId: newAtt, epoch: newEpoch, owner: ownerStr, expiresAt: newExpires)
    )
  except CatchableError:
    safeRollback(s.db)
    raise

method heartbeat*(s: SqliteRunStore; key: ActivationKey; lease: Lease; ttlMs: int64 = 30_000): bool =
  let lk = leaseKeyString(key)
  let nowMs = (epochTime() * 1000.0).int64
  let newExpires = nowMs + (if ttlMs > 0: ttlMs else: 30_000'i64)
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    runPrepared(s.db,
      "UPDATE nf_leases SET expires_at = ? WHERE lease_key = ? AND epoch = ? AND attempt_id = ? AND outcome = '' AND expires_at > ?",
      [$newExpires, lk, $lease.epoch, lease.attemptId, $nowMs])
    let changed = sqlite3_changes(s.db)
    execSql(s.db, "COMMIT")
    changed > 0
  except CatchableError:
    safeRollback(s.db)
    raise

proc executionActive(s: SqliteRunStore; runId: string): bool =
  ## Checked inside the transaction that reads or updates the project.
  queryRow(s.db, "SELECT 1 FROM nf_leases WHERE mission_id=? AND outcome='' " &
    "AND expires_at>? AND (plan_version>0 OR step_id IN ('__run__','__ask__','__revise__')) LIMIT 1",
    [runId, $int64(epochTime() * 1000)]).found

proc acknowledgeAtRelease(s: SqliteRunStore; key: ActivationKey; lease: Lease) =
  # Direct steps and error exits may never return to the run loop. Acknowledge
  # only when the last live execution leaves, retaining its actual verdict.
  if not key.missionId.startsWith("project:") or
     (key.planVersion == 0 and key.stepId notin ["__run__", "__ask__", "__revise__"]): return
  let row = queryRow(s.db, "SELECT state_json FROM nf_runs WHERE run_id=?", [key.missionId])
  if not row.found or "pause_requested" notin row.cols[0]: return
  let state = parseJson(row.cols[0])
  if not state{"pause_requested"}.getBool or state{"aborted"}.getBool or
     s.executionActive(key.missionId): return
  state["paused"] = %true
  state["pause_requested"] = %false
  # Preserve the actual execution verdict; the next operator action is resume.
  state["next_action"] = %"resume"
  runPrepared(s.db, "UPDATE nf_runs SET state_json=? WHERE run_id=?", [$state, key.missionId])
  s.appendEventInTxn(key.missionId, %*{"kind":"project.paused", "ts":utcIsoNow(),
    "project_id":state{"project_id"}, "plan_version":state{"current_plan_version"},
    "attempt_id":lease.attemptId, "epoch":lease.epoch, "boundary":"lease_release"})

method release*(s: SqliteRunStore; key: ActivationKey; lease: Lease; outcome: AttemptOutcome) =
  let lk = leaseKeyString(key)
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    let existing = queryRow(s.db,
      "SELECT attempt_id, epoch, owner, expires_at, outcome FROM nf_leases WHERE lease_key = ?",
      [lk])
    if not existing.found:
      s.ensureRunInTxn(key.missionId)
      s.appendEventInTxn(key.missionId, %*{
        "kind": "lease.stale_rejected",
        "operation": "release",
        "reason": "lease_missing",
        "mission_id": key.missionId,
        "plan_version": key.planVersion,
        "step_id": key.stepId,
        "branch": key.branch,
        "attempt_id": lease.attemptId,
        "epoch": lease.epoch,
        "owner": lease.owner,
        "outcome": $outcome
      })
      execSql(s.db, "COMMIT")
      return
    let curAtt = existing.cols[0]
    let curEpoch = parseInt(existing.cols[1])
    let curOwner = existing.cols[2]
    let curOutcome = existing.cols[4]
    if curEpoch != lease.epoch or curAtt != lease.attemptId:
      let reason = if curEpoch != lease.epoch: "epoch_mismatch" else: "attempt_mismatch"
      s.ensureRunInTxn(key.missionId)
      s.appendEventInTxn(key.missionId, %*{
        "kind": "lease.stale_rejected",
        "operation": "release",
        "reason": reason,
        "mission_id": key.missionId,
        "plan_version": key.planVersion,
        "step_id": key.stepId,
        "branch": key.branch,
        "attempt_id": lease.attemptId,
        "epoch": lease.epoch,
        "owner": lease.owner,
        "outcome": $outcome,
        "current_epoch": curEpoch,
        "current_attempt_id": curAtt,
        "current_owner": curOwner
      })
      execSql(s.db, "COMMIT")
      return
    if curOutcome.len > 0:
      execSql(s.db, "COMMIT")
      return
    runPrepared(s.db,
      "UPDATE nf_leases SET outcome = ? WHERE lease_key = ? AND epoch = ? AND attempt_id = ? AND outcome = ''",
      [$outcome, lk, $lease.epoch, lease.attemptId])
    s.ensureRunInTxn(key.missionId)
    s.appendEventInTxn(key.missionId, %*{
      "kind": "lease.released",
      "mission_id": key.missionId,
      "plan_version": key.planVersion,
      "step_id": key.stepId,
      "branch": key.branch,
      "attempt_id": lease.attemptId,
      "epoch": lease.epoch,
      "owner": curOwner,
      "outcome": $outcome
    })
    if parseBiggestInt(existing.cols[3]) > int64(epochTime() * 1000):
      s.acknowledgeAtRelease(key, lease)
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

method peekLease*(s: SqliteRunStore; key: ActivationKey): LeaseSnapshot =
  let lk = leaseKeyString(key)
  let row = queryRow(s.db,
    "SELECT attempt_id, epoch, owner, expires_at, outcome FROM nf_leases WHERE lease_key = ?",
    [lk])
  if not row.found:
    return LeaseSnapshot(found: false)
  let nowMs = (epochTime() * 1000.0).int64
  let lease = Lease(
    attemptId: row.cols[0],
    epoch: parseInt(row.cols[1]),
    owner: row.cols[2],
    expiresAt: parseBiggestInt(row.cols[3])
  )
  let outcome = row.cols[4]
  let active = outcome.len == 0 and lease.expiresAt > nowMs
  let expired = outcome.len == 0 and lease.expiresAt <= nowMs
  LeaseSnapshot(
    found: true,
    active: active,
    expired: expired,
    lease: lease,
    outcome: outcome
  )

method commitProjectState*(s: SqliteRunStore; runId: string; key: ActivationKey; lease: Lease;
                           newState: JsonNode; expectedPlanVersion: int = -1;
                           eventKind: string = "";
                           eventPayload: JsonNode = nil) =
  if newState.isNil or newState.kind != JObject:
    raise newFactoryError(fecValidationFailed, "newState must be a JSON object", phase = "journal")
  let lk = leaseKeyString(key)
  let nowMs = (epochTime() * 1000.0).int64
  execSql(s.db, "BEGIN IMMEDIATE")
  var inTxn = true
  try:
    let row = queryRow(s.db,
      "SELECT attempt_id, epoch, owner, expires_at, outcome FROM nf_leases WHERE lease_key = ?",
      [lk])
    var rejectReason = ""
    var curEpoch = 0
    var curAtt = ""
    var curOwner = ""
    if not row.found:
      rejectReason = "lease_missing"
    else:
      curAtt = row.cols[0]
      curEpoch = parseInt(row.cols[1])
      curOwner = row.cols[2]
      let curExpires = parseBiggestInt(row.cols[3])
      let curOutcome = row.cols[4]
      if curEpoch != lease.epoch:
        rejectReason = "epoch_mismatch"
      elif curAtt != lease.attemptId:
        rejectReason = "attempt_mismatch"
      elif curOutcome.len > 0:
        rejectReason = "lease_released"
      elif curExpires <= nowMs:
        rejectReason = "lease_expired"
    if rejectReason.len > 0:
      s.ensureRunInTxn(runId)
      var ev = %*{
        "kind": "lease.stale_rejected",
        "operation": "commit_project_state",
        "reason": rejectReason,
        "mission_id": key.missionId,
        "plan_version": key.planVersion,
        "step_id": key.stepId,
        "branch": key.branch,
        "attempt_id": lease.attemptId,
        "epoch": lease.epoch,
        "owner": lease.owner
      }
      if row.found:
        ev["current_epoch"] = %curEpoch
        ev["current_attempt_id"] = %curAtt
        ev["current_owner"] = %curOwner
      s.appendEventInTxn(runId, ev)
      execSql(s.db, "COMMIT")
      inTxn = false
      raise newFactoryError(fecLeaseConflict,
        "commitProjectState rejected: " & rejectReason,
        phase = "journal", refs = @[runId, key.stepId, $lease.epoch])

    s.ensureRunInTxn(runId)
    let stRow = queryRow(s.db, "SELECT state_json FROM nf_runs WHERE run_id = ?", [runId])
    let previous = if stRow.found and stRow.cols[0].len > 0: parseJson(stRow.cols[0]) else: newJObject()
    let curPlanVer = previous{"current_plan_version"}.getInt
    if expectedPlanVersion >= 0 and curPlanVer != expectedPlanVersion:
      raise newFactoryError(fecPlanVersionConflict,
        "expected plan version " & $expectedPlanVersion & " got " & $curPlanVer,
        phase = "journal", refs = @[runId, $expectedPlanVersion, $curPlanVer])

    # A stale ProjectDoc must not erase a pending delivery effect or
    # claim another command's external effects as completed. This check is
    # inside the same transaction as the state replacement.
    let oldEffect = s.pendingDeliveryEffectInTxn(runId)
    if not oldEffect.isNil:
      let nextEffect = newState{"delivery_effect"}
      if nextEffect.isNil or nextEffect{"effect_id"}.getStr.len == 0 or
         nextEffect{"effect_id"}.getStr != oldEffect{"effect_id"}.getStr:
        raise newFactoryError(fecValidationFailed,
          "pending delivery effect cannot be discarded by state replacement", phase = "journal")
      if nextEffect != oldEffect:
        let sameLease = oldEffect{"lease_owner"}.getStr == lease.owner and
          oldEffect{"lease_attempt_id"}.getStr == lease.attemptId and
          oldEffect{"lease_epoch"}.getInt == lease.epoch and
          oldEffect{"lease_step_id"}.getStr == key.stepId
        # The sole cross-attempt terminal transition is an explicit, checked
        # preimage reconciliation. It never asserts that the old effect ran.
        let observation = nextEffect{"reconciliation"}
        let preimageReconciled = eventKind == "local_delivery.reconciled_preimage" and
          key.stepId == "__run__" and nextEffect{"phase"}.getStr == "reconciled_preimage" and
          oldEffect{"schema"}.getStr == "nimfactory.delivery-effect/0.1" and
          oldEffect{"destination_before_hash"}.getStr.len > 0 and
          observation{"preimage_matches"}.getBool and
          observation{"current_tree_hash"}.getStr == oldEffect{"destination_before_hash"}.getStr and
          observation{"current_git"} == oldEffect{"git_before"} and
          observation{"current_git","index_clean"}.getBool
        # Recovery events preserve original evidence and use the fresh run
        # lease only for the narrowly admitted observation/restore transition.
        var oldEvidence = oldEffect.copy()
        var newEvidence = nextEffect.copy()
        for field in ["phase", "reconciliation", "restore_intent"]:
          if oldEvidence.hasKey(field): oldEvidence.delete(field)
          if newEvidence.hasKey(field): newEvidence.delete(field)
        let sameEvidence = oldEvidence == newEvidence and key.stepId == "__run__" and
          oldEffect{"recovery_version"}.getInt == 1
        let priorPhase = oldEffect{"phase"}.getStr
        let nextPhase = nextEffect{"phase"}.getStr
        let commitReconciled = sameEvidence and eventKind == "local_delivery.reconciled_commit" and
          priorPhase in ["commit_ready", "git_committed"] and nextPhase == "reconciled_commit" and
          observation{"commit"}.getStr.len > 0 and
          observation{"current_git","head"}.getStr == observation{"commit"}.getStr and
          observation{"current_git","index_clean"}.getBool and
          observation{"current_git","branch"}.getStr == oldEffect{"requested_branch"}.getStr and
          observation{"parent"}.getStr == oldEffect{"git_before_delta","head"}.getStr and
          observation{"commit_tree"}.getStr == oldEffect{"expected_commit_tree"}.getStr and
          observation{"commit_message"}.getStr == oldEffect{"commit_message"}.getStr and
          observation{"current_tree_hash"}.getStr == oldEffect{"destination_after_hash"}.getStr and
          observation{"backup_hash"} == oldEffect{"backup_hash"} and
          observation{"receipt_fingerprint"}.getStr.len > 0 and
          observation{"receipt_fingerprint"} == newState{"local_delivery","fingerprint"}
        let restore = nextEffect{"restore_intent"}
        let restoreAuthorized = sameEvidence and eventKind == "local_delivery.restore_intent" and
          priorPhase in ["delta_ready", "applying", "restoring_preimage"] and
          nextPhase == "restoring_preimage" and
          restore{"lease_owner"}.getStr == lease.owner and
          restore{"lease_attempt_id"}.getStr == lease.attemptId and
          restore{"lease_epoch"}.getInt == lease.epoch and
          restore{"observation","virtual_preimage_hash"}.getStr == oldEffect{"delta_before_hash"}.getStr and
          restore{"observation","current_git"} == oldEffect{"git_before_delta"} and
          restore{"observation","backup_hash"} == oldEffect{"backup_hash"}
        let deltaReconciled = sameEvidence and eventKind == "local_delivery.reconciled_delta" and
          priorPhase == "restoring_preimage" and nextPhase == "reconciled_delta" and
          oldEffect{"restore_intent"} == restore and
          restore{"lease_owner"}.getStr == lease.owner and
          restore{"lease_attempt_id"}.getStr == lease.attemptId and
          restore{"lease_epoch"}.getInt == lease.epoch and
          observation{"preimage_matches"}.getBool and
          observation{"current_tree_hash"}.getStr == oldEffect{"delta_before_hash"}.getStr and
          observation{"current_git"} == oldEffect{"git_before_delta"} and
          observation{"backup_hash"} == oldEffect{"backup_hash"}
        if not sameLease and not (preimageReconciled and oldEvidence == newEvidence) and
           not commitReconciled and not restoreAuthorized and not deltaReconciled:
          raise newFactoryError(fecLeaseConflict,
            "pending delivery effect belongs to another attempt", phase = "journal")
    # A control and a step own different leases. A pause must never replace a
    # freshly written step, nor may a stale checkpoint erase a pending request.
    var state = newState
    var emitted = eventKind
    if key.stepId == "__pause__" and eventKind == "project.paused":
      if previous{"aborted"}.getBool:
        raise newFactoryError(fecLeaseConflict, "project aborted during pause", phase = "journal")
      state = previous
      if s.executionActive(runId):
        emitted = "project.pause_requested"
        state["pause_requested"] = %true
        state["paused"] = %false
      else:
        for field in ["paused", "pause_requested", "last_verdict", "next_action",
                      "pending_human_gates"]:
          state[field] = newState[field]
    elif previous{"pause_requested"}.getBool and eventKind notin
         ["project.paused", "project.paused_after_step", "project.aborted"]:
      if eventKind == "project.resumed" and s.executionActive(runId):
        raise newFactoryError(fecLeaseConflict, "pause boundary not reached", phase = "journal")
      if eventKind != "project.resumed" and not newState{"pause_requested"}.getBool:
        state = newState.copy()
        state["pause_requested"] = %true
        state["paused"] = %false
    let doneReq = extractDoneAttempt(state)
    if doneReq.isDone:
      let doneRes = s.enforceDoneInTxn(runId, doneReq.finalTree, doneReq.mandatory)
      if not doneRes.ok:
        raise newFactoryError(fecCheckFailed,
          "commitProjectState refused done: " & doneRes.reason,
          phase = "journal", refs = @[runId, doneReq.finalTree])

    runPrepared(s.db, "UPDATE nf_runs SET state_json = ? WHERE run_id = ?",
      [$state, runId])
    if emitted.len > 0:
      var ev = if eventPayload.isNil: newJObject() else: eventPayload.copy()
      ev["kind"] = %emitted
      if emitted == "project.pause_requested":
        ev["verdict"] = %"pause_requested"
        ev["pending_human_gate"] = %false
        ev["step_id"] = %""
      if ev.hasKey("state_sha256") and state != newState:
        ev["state_sha256"] = %writeTraceState($state)
        ev["state_verdict"] = state{"last_verdict"}
      ev["epoch"] = %lease.epoch
      ev["attempt_id"] = %lease.attemptId
      s.appendEventInTxn(runId, ev)
    execSql(s.db, "COMMIT")
    inTxn = false
  except CatchableError:
    if inTxn:
      safeRollback(s.db)
    raise

method recordVerdict*(s: SqliteRunStore; runId: string; checkResult: CheckResult) =
  validateCheckResult(checkResult)
  s.ensureRunId(runId)
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    runPrepared(s.db,
      "INSERT OR REPLACE INTO nf_verdicts(run_id, check_id, tree_ref, status, outcome, result_json) VALUES(?, ?, ?, ?, ?, ?)",
      [runId, $checkResult.checkId, $checkResult.treeRef,
       $checkResult.status, $checkResult.outcome, $checkResultToJson(checkResult)])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

method tryMarkDone*(s: SqliteRunStore; runId: string; finalTree: string;
                    mandatoryChecks: seq[string]): DoneResult =
  execSql(s.db, "BEGIN IMMEDIATE")
  try:
    result = s.enforceDoneInTxn(runId, finalTree, mandatoryChecks)
    if not result.ok:
      execSql(s.db, "COMMIT")
      return
    s.ensureRunId(runId)
    let stateRows = queryAll(s.db, "SELECT state_json FROM nf_runs WHERE run_id = ?", [runId])
    var stateNode =
      if stateRows.len > 0 and stateRows[0].len > 0: parseJson(stateRows[0])
      else: newJObject()
    if stateNode.kind != JObject:
      stateNode = newJObject()
    stateNode["verdict"] = %"done"
    stateNode["status"] = %"done"
    stateNode["final_tree"] = %finalTree
    stateNode["mandatory_check_ids"] = %mandatoryChecks
    stateNode["last_verdict"] = %"done"
    stateNode["next_action"] = %"done"
    runPrepared(s.db, "UPDATE nf_runs SET state_json = ? WHERE run_id = ?",
      [$stateNode, runId])
    let seq = s.nextEventSeq(runId)
    let ev = %*{
      "schema": EventSchema,
      "kind": "run.done",
      "seq": seq,
      "run_id": runId,
      "ts": utcIsoNow(),
      "final_tree": finalTree
    }
    runPrepared(s.db,
      "INSERT INTO nf_events(run_id, seq, message_id, event_json) VALUES(?, ?, '', ?)",
      [runId, $seq, $ev])
    execSql(s.db, "COMMIT")
  except CatchableError:
    safeRollback(s.db)
    raise

method loadCommand*(s: SqliteRunStore; projectId, commandId: string): CommandRecord =
  result.phase = cpAbsent
  result.body = newJNull()
  if commandId.len == 0:
    return
  let rows = queryAll(s.db,
    "SELECT transition_json FROM nf_transitions WHERE run_id = ? AND transition_id = ?",
    [projectRunIdLocal(projectId), cmdTransitionIdLocal(commandId)])
  if rows.len == 0:
    return
  let body = parseJson(rows[0])
  result.body = body
  result.phase = if body{"status"}.getStr == "done": cpDone else: cpActive

proc sqliteCommandMatches(stored: JsonNode; env: CommandEnvelope; reqHash: string): bool =
  if stored.isNil or stored.kind != JObject:
    return false
  if stored.hasKey("request_hash") and stored["request_hash"].kind == JString and
     stored["request_hash"].getStr("").len > 0:
    return stored["request_hash"].getStr("") == reqHash
  if stored{"command"}.getStr("") != env.kind:
    return false
  if stored{"project_id"}.getStr("") != env.projectId:
    return false
  if stored.hasKey("expected_plan_version") and env.hasExpectedPlanVersion and
     stored{"expected_plan_version"}.getInt(-1) != env.expectedPlanVersion:
    return false
  true

method beginCommand*(s: SqliteRunStore; env: CommandEnvelope): CommandRecord =
  result.phase = cpAbsent
  result.body = newJNull()
  if env.commandId.len == 0:
    return
  let rid = projectRunIdLocal(env.projectId)
  let tid = cmdTransitionIdLocal(env.commandId)
  let reqHash = commandRequestFingerprint(env)
  execSql(s.db, "BEGIN IMMEDIATE")
  var inTxn = true
  try:
    let rows = queryRows(s.db,
      "SELECT run_id, transition_json FROM nf_transitions WHERE transition_id = ? LIMIT 1",
      [tid])
    if rows.len > 0:
      let existingRid = rows[0][0]
      let body = parseJson(rows[0][1])
      if existingRid != rid or not sqliteCommandMatches(body, env, reqHash):
        execSql(s.db, "COMMIT")
        inTxn = false
        raise newFactoryError(fecValidationFailed,
          "command_id conflict: request payload/kind/project_id mismatch for " & env.commandId,
          phase = "journal", refs = @[env.projectId, env.commandId])
      result.body = body
      result.phase = if body{"status"}.getStr == "done": cpDone else: cpActive
      execSql(s.db, "COMMIT")
      inTxn = false
      return
    s.ensureRunInTxn(rid)
    let payloadObj =
      if env.payload.isNil or env.payload.kind != JObject: newJObject()
      else: env.payload.copy()
    let refinement = payloadObj{"refinement"}.getStr("")
    let cmdSchema =
      if env.schema.len > 0: env.schema
      else: CommandEnvelopeSchema
    var body = %*{
      "schema": cmdSchema,
      "status": "active",
      "command": env.kind,
      "command_id": env.commandId,
      "project_id": env.projectId,
      "has_expected_plan_version": env.hasExpectedPlanVersion,
      "payload": payloadObj,
      "request_hash": reqHash,
      "refinement": refinement,
      "owner": "pid:" & $getCurrentProcessId(),
      "started_ts": utcIsoNow()
    }
    if env.hasExpectedPlanVersion:
      body["expected_plan_version"] = %env.expectedPlanVersion
    runPrepared(s.db,
      "INSERT INTO nf_transitions(run_id, transition_id, transition_json) VALUES(?, ?, ?)",
      [rid, tid, $body])
    execSql(s.db, "COMMIT")
    inTxn = false
    result.phase = cpFresh
    result.body = body
  except CatchableError:
    if inTxn:
      safeRollback(s.db)
    raise

method finishCommand*(s: SqliteRunStore; env: CommandEnvelope; receipt: JsonNode) =
  if env.commandId.len == 0:
    return
  let cmdSchema =
    if env.schema.len > 0: env.schema
    else: CommandEnvelopeSchema
  let rid = projectRunIdLocal(env.projectId)
  let tid = cmdTransitionIdLocal(env.commandId)
  execSql(s.db, "BEGIN IMMEDIATE")
  var inTxn = true
  try:
    let globalRows = queryRows(s.db,
      "SELECT run_id, transition_json FROM nf_transitions WHERE transition_id = ? LIMIT 1",
      [tid])
    if globalRows.len > 0 and globalRows[0][0] != rid:
      execSql(s.db, "COMMIT")
      inTxn = false
      raise newFactoryError(fecValidationFailed,
        "command_id conflict: project_id mismatch for " & env.commandId,
        phase = "journal", refs = @[env.projectId, env.commandId])
    s.ensureRunInTxn(rid)
    var existingBody = newJObject()
    if globalRows.len > 0 and globalRows[0][1].len > 0:
      try:
        let parsed = parseJson(globalRows[0][1])
        if parsed.kind == JObject:
          existingBody = parsed
      except CatchableError:
        discard
    var body =
      if receipt.isNil or receipt.kind != JObject: newJObject()
      else: receipt.copy()
    body["schema"] = %cmdSchema
    body["status"] = %"done"
    body["command_id"] = %env.commandId
    body["project_id"] = %env.projectId
    if body{"command"}.getStr("").len == 0:
      let cmdName =
        if env.kind.len > 0: env.kind
        else: existingBody{"command"}.getStr("")
      if cmdName.len > 0:
        body["command"] = %cmdName
    if not body.hasKey("request_hash") or body{"request_hash"}.getStr("").len == 0:
      if existingBody.hasKey("request_hash") and existingBody{"request_hash"}.getStr("").len > 0:
        body["request_hash"] = existingBody["request_hash"]
      elif body{"command"}.getStr("").len > 0:
        var fpEnv = env
        if fpEnv.kind.len == 0: fpEnv.kind = body{"command"}.getStr("")
        body["request_hash"] = %commandRequestFingerprint(fpEnv)
    if not body.hasKey("has_expected_plan_version"):
      if existingBody.hasKey("has_expected_plan_version"):
        body["has_expected_plan_version"] = existingBody["has_expected_plan_version"]
      elif env.hasExpectedPlanVersion:
        body["has_expected_plan_version"] = %true
    if not body.hasKey("expected_plan_version"):
      if existingBody.hasKey("expected_plan_version"):
        body["expected_plan_version"] = existingBody["expected_plan_version"]
      elif env.hasExpectedPlanVersion:
        body["expected_plan_version"] = %env.expectedPlanVersion
    if not body.hasKey("payload"):
      if existingBody.hasKey("payload") and existingBody["payload"].kind == JObject:
        body["payload"] = existingBody["payload"]
      elif not env.payload.isNil and env.payload.kind == JObject:
        body["payload"] = env.payload.copy()
    if not body.hasKey("started_ts") and existingBody.hasKey("started_ts"):
      body["started_ts"] = existingBody["started_ts"]
    if not body.hasKey("owner") and existingBody.hasKey("owner"):
      body["owner"] = existingBody["owner"]
    body["finished_ts"] = %utcIsoNow()

    if globalRows.len == 0:
      runPrepared(s.db,
        "INSERT INTO nf_transitions(run_id, transition_id, transition_json) VALUES(?, ?, ?)",
        [rid, tid, $body])
    else:
      runPrepared(s.db,
        "UPDATE nf_transitions SET transition_json = ? WHERE run_id = ? AND transition_id = ?",
        [$body, rid, tid])

    let cmdOk = body{"ok"}.getBool(false)
    var ev = %*{
      "kind": (if cmdOk: "command.completed" else: "command.rejected"),
      "project_id": env.projectId,
      "command_id": env.commandId,
      "payload": {
        "command": body{"command"}.getStr(""),
        "ok": cmdOk,
        "verdict": body{"verdict"}.getStr(""),
        "code": body{"code"}.getStr("")
      }
    }
    if body.hasKey("current_plan_version") and body["current_plan_version"].kind == JInt and
       body["current_plan_version"].getBiggestInt() >= 0:
      ev["plan_version"] = body["current_plan_version"]
    s.appendEventInTxn(rid, ev)
    execSql(s.db, "COMMIT")
    inTxn = false
  except CatchableError:
    if inTxn:
      safeRollback(s.db)
    raise

method claimProjectRunLease*(s: SqliteRunStore; projectId: string;
                             holderPid: int; schema: string): RunLeaseClaim =
  let pidToUse = if holderPid > 0: holderPid else: getCurrentProcessId()
  let acq = s.acquire(projectRunLeaseKey(projectId), DefaultProjectLeaseTtlMs, "pid:" & $pidToUse)
  if acq.kind == aqBusy:
    return RunLeaseClaim(
      ok: false, alreadyHeld: true,
      holderPid: parseOwnerPidLocal(acq.lease.owner),
      owner: acq.lease.owner,
      lease: acq.lease,
      message: "project run already active owner=" & acq.lease.owner
    )
  RunLeaseClaim(
    ok: true, alreadyHeld: false,
    holderPid: pidToUse,
    owner: acq.lease.owner,
    lease: acq.lease,
    message: "lease acquired"
  )

method peekProjectRunLease*(s: SqliteRunStore; projectId: string): RunLeasePeek =
  let snap = s.peekLease(projectRunLeaseKey(projectId))
  if snap.found and snap.active:
    return RunLeasePeek(
      active: true,
      holderPid: parseOwnerPidLocal(snap.lease.owner),
      holderAlive: true,
      owner: snap.lease.owner,
      expiresAt: snap.lease.expiresAt
    )
  RunLeasePeek(
    active: false,
    holderPid: (if snap.found: parseOwnerPidLocal(snap.lease.owner) else: 0),
    holderAlive: false,
    owner: (if snap.found: snap.lease.owner else: ""),
    expiresAt: (if snap.found: snap.lease.expiresAt else: 0'i64)
  )

method releaseProjectRunLease*(s: SqliteRunStore; projectId: string;
                               holderPid: int; schema: string) =
  let snap = s.peekLease(projectRunLeaseKey(projectId))
  if snap.found and snap.outcome.len == 0:
    s.release(projectRunLeaseKey(projectId), snap.lease, aoReleased)

method readProjectSnapshot*(s: SqliteRunStore; projectId: string;
                            recentEventLimit: int): ProjectSnapshot =
  let id = projectRunIdLocal(projectId)
  execSql(s.db, "BEGIN")
  var committed = false
  try:
    let row = queryRow(s.db, "SELECT state_json, event_seq FROM nf_runs WHERE run_id=?", [id])
    if not row.found:
      execSql(s.db, "COMMIT")
      committed = true
      return ProjectSnapshot(found: false)
    result.found = true
    result.stateJson = row.cols[0]
    result.executionActive = s.executionActive(id)
    if row.cols[1].len > 0:
      result.eventSeq = parseBiggestInt(row.cols[1])
    let lk = leaseKeyString(projectRunLeaseKey(projectId))
    let leaseRow = queryRow(s.db,
      "SELECT attempt_id, epoch, owner, expires_at, outcome FROM nf_leases WHERE lease_key = ?",
      [lk])
    if leaseRow.found:
      let nowMs = (epochTime() * 1000.0).int64
      let attId = leaseRow.cols[0]
      let ep = parseInt(leaseRow.cols[1])
      let ownerStr = leaseRow.cols[2]
      let expiresAt = parseBiggestInt(leaseRow.cols[3])
      let outcome = leaseRow.cols[4]
      result.hasLease = true
      result.leaseStatus =
        if outcome.len == 0 and expiresAt > nowMs: "active"
        elif outcome.len == 0: "expired"
        else: "done"
      result.leaseOwner = ownerStr
      result.leaseAttemptId = attId
      result.leaseEpoch = ep
      result.leaseExpiresAt = expiresAt
      result.leaseHolderPid = parseOwnerPidLocal(ownerStr)
    let evRows = queryRows(s.db,
      "SELECT seq, event_json FROM nf_events WHERE run_id=? ORDER BY seq DESC LIMIT ?",
      [id, $recentEventLimit])
    result.recentEvents = @[]
    for i in countdown(evRows.high, 0):
      let evSeq = parseBiggestInt(evRows[i][0])
      let payload = parseJson(evRows[i][1])
      result.recentEvents.add(ProjectEventRow(seq: evSeq, payload: payload))
    execSql(s.db, "COMMIT")
    committed = true
  finally:
    if not committed:
      safeRollback(s.db)

method listProjectIds*(s: SqliteRunStore): seq[string] =
  const prefix = "project:"
  let rows = queryAll(s.db,
    "SELECT run_id FROM nf_runs WHERE run_id LIKE ? ORDER BY run_id ASC",
    ["project:%"])
  for rid in rows:
    if rid.len > prefix.len and rid.startsWith(prefix):
      result.add(rid[prefix.len .. ^1])

method readEvents*(s: SqliteRunStore; runId: string; afterSeq: int64 = 0;
                   limit: int = 100): seq[JsonNode] =
  if limit <= 0:
    return @[]
  let rows = queryRows(s.db,
    "SELECT seq, event_json FROM nf_events WHERE run_id = ? AND seq > ? ORDER BY seq ASC LIMIT ?",
    [runId, $afterSeq, $limit])
  for row in rows:
    let seqNo = parseBiggestInt(row[0])
    var node = parseJson(row[1])
    result.add(normalizeRunEvent(runId, seqNo, node))
