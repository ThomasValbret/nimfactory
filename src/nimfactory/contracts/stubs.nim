## Contractual in-memory stubs for ports not yet owned by Wave A lots.
## Observable invariants match the port contracts; not production backends.

import std/[algorithm, json, tables, strutils, times]
import ./ids
import ./ports
import ./result
import ./errors
import ./checks
import ./events

type
  MemoryArtifactStore* = ref object of ArtifactStore
    blobs: Table[string, string]
    manifests: Table[string, ArtifactManifest]
    nextId: int

  MemoryRunStore* = ref object of RunStore
    events: Table[string, seq[JsonNode]]
    state: Table[string, JsonNode]
    epochs: Table[string, int]
    owners: Table[string, string]
    seenMessageIds: Table[string, bool]
    leases: Table[string, tuple[lease: Lease, outcome: string]]
    verdicts: Table[string, seq[CheckResult]]
    commands: Table[string, CommandRecord]
    commandProjects: Table[string, string]

  MemoryBudgetLedger* = ref object of BudgetLedger
    reservations: Table[string, JsonNode]
    settled: Table[string, bool]
    unknown: Table[string, string]
    ceilingMicroUsd: int64
    usedMicroUsd: int64

proc newMemoryArtifactStore*(): MemoryArtifactStore =
  MemoryArtifactStore(blobs: initTable[string, string](),
                      manifests: initTable[string, ArtifactManifest](),
                      nextId: 1)

method put*(s: MemoryArtifactStore; data: string; mime, origin: string): PutResult =
  var existing = ""
  for id, blob in s.blobs:
    if blob == data:
      existing = id
      break
  if existing.len > 0:
    var m = s.manifests[existing]
    if origin.len > 0 and not m.origin.contains(origin):
      m.origin = m.origin & "|" & origin
      s.manifests[existing] = m
    return PutResult(id: artifactRef(existing), created: false)
  let id = "art-stub-" & $s.nextId
  inc s.nextId
  s.blobs[id] = data
  s.manifests[id] = ArtifactManifest(
    id: artifactRef(id),
    hashAlg: "stub",
    hash: $data.len,
    mime: mime,
    size: data.len.int64,
    origin: origin
  )
  PutResult(id: artifactRef(id), created: true)

method read*(s: MemoryArtifactStore; id: ArtifactRef): string =
  let key = $id
  if key notin s.blobs:
    raise newFactoryError(fecMissingRequiredInput, "unknown artifact " & key,
      phase = "artifact")
  s.blobs[key]

method describe*(s: MemoryArtifactStore; id: ArtifactRef): ArtifactManifest =
  let key = $id
  if key notin s.manifests:
    raise newFactoryError(fecMissingRequiredInput, "unknown artifact " & key,
      phase = "artifact")
  s.manifests[key]

proc newMemoryRunStore*(): MemoryRunStore =
  MemoryRunStore(
    events: initTable[string, seq[JsonNode]](),
    state: initTable[string, JsonNode](),
    epochs: initTable[string, int](),
    owners: initTable[string, string](),
    seenMessageIds: initTable[string, bool](),
    leases: initTable[string, tuple[lease: Lease, outcome: string]](),
    verdicts: initTable[string, seq[CheckResult]](),
    commands: initTable[string, CommandRecord](),
    commandProjects: initTable[string, string]()
  )

method close*(s: MemoryRunStore) =
  discard

method storagePath*(s: MemoryRunStore): string =
  ":memory:"

method hasRun*(s: MemoryRunStore; runId: string): bool =
  runId in s.state or runId in s.epochs

method ensureRunId*(s: MemoryRunStore; runId: string) =
  if runId notin s.epochs:
    s.epochs[runId] = 1
  if runId notin s.state:
    s.state[runId] = newJObject()
  if runId notin s.events:
    s.events[runId] = @[]

proc extractMemDoneAttempt(node: JsonNode): tuple[isDone: bool; finalTree: string; mandatory: seq[string]] =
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

proc checkMemDone(s: MemoryRunStore; runId, finalTree: string;
                  mandatoryChecks: seq[string]): DoneResult =
  result.finalTree = finalTree
  var mIds: seq[CheckId] = @[]
  for cid in mandatoryChecks:
    mIds.add(checkId(cid))
  let resList = if runId in s.verdicts: s.verdicts[runId] else: @[]
  var byCheck = initTable[string, CheckResult]()
  for cr in resList:
    if $cr.treeRef == finalTree:
      if cr.status == csDeferred:
        result.deferredChecks.add($cr.checkId)
      if cr.outcome == coFail or cr.status == csFailed:
        result.failedChecks.add($cr.checkId)
      byCheck[$cr.checkId] = cr
  for cid in mandatoryChecks:
    if cid notin byCheck:
      result.missingChecks.add(cid)
    else:
      let cr = byCheck[cid]
      if cr.status != csExecuted or cr.outcome != coPass or ($cr.observation).strip().len == 0:
        result.missingChecks.add(cid)
  var planVer = 0
  if runId in s.state:
    let st = s.state[runId]
    if not st.isNil and st.kind == JObject:
      planVer = st{"current_plan_version"}.getInt(0)
  let ledger = VerdictLedger(
    schema: VerdictLedgerSchema,
    missionId: missionId(runId),
    planVersion: planVer,
    finalTree: treeId(finalTree),
    mandatoryCheckIds: mIds,
    results: resList,
    verdict: vdDone,
    recordedAt: 0
  )
  let eval = evaluateDone(ledger)
  result.ok = eval.ok
  result.reason = eval.reason

method putRunState*(s: MemoryRunStore; runId: string; state: JsonNode) =
  let doneReq = extractMemDoneAttempt(state)
  if doneReq.isDone:
    let doneRes = s.checkMemDone(runId, doneReq.finalTree, doneReq.mandatory)
    if not doneRes.ok:
      raise newFactoryError(fecCheckFailed,
        "putRunState refused done: " & doneRes.reason,
        phase = "journal", refs = @[runId, doneReq.finalTree])
  s.ensureRunId(runId)
  s.state[runId] = state

method getRunState*(s: MemoryRunStore; runId: string): JsonNode =
  if runId in s.state:
    return s.state[runId]
  newJObject()

method currentEpoch*(s: MemoryRunStore; runId: string): int =
  s.ensureRunId(runId)
  s.epochs[runId]

method claimLease*(s: MemoryRunStore; runId: string; ownerToken: string): int =
  s.ensureRunId(runId)
  s.owners[runId] = ownerToken
  s.epochs[runId] = s.epochs[runId] + 1
  s.epochs[runId]

method invocationMayBeRequested*(s: MemoryRunStore; runId, activationId, attemptId: string): bool =
  true

method appendEvent*(s: MemoryRunStore; runId: string; event: JsonNode) =
  s.ensureRunId(runId)
  let mid =
    if not event.isNil and event.kind == JObject: event{"message_id"}.getStr("")
    else: ""
  let dedupKey = runId & ":" & mid
  if mid.len > 0 and dedupKey in s.seenMessageIds:
    return
  if not event.isNil and event.kind == JObject and event.hasKey("epoch") and
     event["epoch"].kind == JInt:
    let evEpoch = event["epoch"].getInt(-1)
    if evEpoch >= 0 and evEpoch < s.epochs[runId]:
      raise newFactoryError(fecStaleSnapshot,
        "late delivery from epoch " & $evEpoch & " (current " & $s.epochs[runId] & ")",
        phase = "journal", retryable = false)
  if mid.len > 0:
    s.seenMessageIds[dedupKey] = true
  let seqNo = (s.events[runId].len + 1).int64
  var node =
    if event.isNil or event.kind != JObject: newJObject()
    else: event.copy()
  if node{"schema"}.getStr("").len == 0:
    node["schema"] = %EventSchema
  node["seq"] = %seqNo
  node["run_id"] = %runId
  if node{"kind"}.getStr("").strip().len == 0:
    node["kind"] = %"event"
  if not (node.hasKey("ts") and node["ts"].kind == JString and isValidUtcIso8601(node["ts"].getStr(""))):
    node["ts"] = %utcIsoNow()
  s.events[runId].add(node)

method commitTransition*(s: MemoryRunStore; runId: string; transition: JsonNode): JsonNode =
  let doneReq = extractMemDoneAttempt(transition)
  if doneReq.isDone:
    let doneRes = s.checkMemDone(runId, doneReq.finalTree, doneReq.mandatory)
    if not doneRes.ok:
      raise newFactoryError(fecCheckFailed,
        "commitTransition refused done: " & doneRes.reason,
        phase = "journal", refs = @[runId, doneReq.finalTree])
  s.ensureRunId(runId)
  s.state[runId] = if transition.hasKey("state"): transition["state"] else: transition
  s.events[runId].add(%*{"kind": "transition", "body": transition})
  transition

method recover*(s: MemoryRunStore; runId: string): JsonNode =
  result = newJObject()
  result["run_id"] = %runId
  if runId in s.state:
    result["state"] = s.state[runId]
  else:
    result["state"] = newJNull()
  var ev = newJArray()
  if runId in s.events:
    for e in s.events[runId]:
      ev.add(e)
  result["events"] = ev

proc memLeaseKey(key: ActivationKey): string =
  activationKeyString(key)

proc appendMemEvent(s: MemoryRunStore; runId: string; ev: JsonNode) =
  s.ensureRunId(runId)
  let seqNo = (s.events[runId].len + 1).int64
  let node = normalizeRunEvent(runId, seqNo, ev)
  s.events[runId].add(node)

method acquire*(s: MemoryRunStore; key: ActivationKey; ttlMs: int64; owner: string = ""): AcquireResult =
  let lk = memLeaseKey(key)
  let nowMs = (epochTime() * 1000.0).int64
  let ttl = if ttlMs > 0: ttlMs else: 30_000'i64
  let ownerStr = if owner.len > 0: owner else: "worker"
  if lk in s.leases:
    let cur = s.leases[lk]
    if cur.outcome.len == 0 and cur.lease.expiresAt > nowMs:
      return AcquireResult(kind: aqBusy, lease: cur.lease)
    let ep = cur.lease.epoch + 1
    let nl = Lease(attemptId: "att-" & $ep, epoch: ep, owner: ownerStr, expiresAt: nowMs + ttl)
    let k = if cur.outcome.len == 0 and cur.lease.expiresAt <= nowMs: aqRecovered else: aqAcquired
    s.leases[lk] = (nl, "")
    var ev = %*{
      "kind": (if k == aqRecovered: "lease.recovered" else: "lease.acquired"),
      "mission_id": key.missionId,
      "plan_version": key.planVersion,
      "step_id": key.stepId,
      "branch": key.branch,
      "attempt_id": nl.attemptId,
      "epoch": nl.epoch,
      "owner": nl.owner,
      "expires_at": nl.expiresAt
    }
    if k == aqRecovered:
      ev["prior_attempt_id"] = %cur.lease.attemptId
      ev["prior_epoch"] = %cur.lease.epoch
      ev["prior_owner"] = %cur.lease.owner
      ev["prior_expires_at"] = %cur.lease.expiresAt
    appendMemEvent(s, key.missionId, ev)
    return AcquireResult(kind: k, lease: nl)
  let nl = Lease(attemptId: "att-1", epoch: 1, owner: ownerStr, expiresAt: nowMs + ttl)
  s.leases[lk] = (nl, "")
  appendMemEvent(s, key.missionId, %*{
    "kind": "lease.acquired",
    "mission_id": key.missionId,
    "plan_version": key.planVersion,
    "step_id": key.stepId,
    "branch": key.branch,
    "attempt_id": nl.attemptId,
    "epoch": nl.epoch,
    "owner": nl.owner,
    "expires_at": nl.expiresAt
  })
  AcquireResult(kind: aqAcquired, lease: nl)

method heartbeat*(s: MemoryRunStore; key: ActivationKey; lease: Lease; ttlMs: int64 = 30_000): bool =
  let lk = memLeaseKey(key)
  if lk notin s.leases:
    return false
  var cur = s.leases[lk]
  let nowMs = (epochTime() * 1000.0).int64
  if cur.outcome.len > 0 or cur.lease.epoch != lease.epoch or
     cur.lease.attemptId != lease.attemptId or cur.lease.expiresAt <= nowMs:
    return false
  cur.lease.expiresAt = nowMs + (if ttlMs > 0: ttlMs else: 30_000'i64)
  s.leases[lk] = cur
  true

method release*(s: MemoryRunStore; key: ActivationKey; lease: Lease; outcome: AttemptOutcome) =
  let lk = memLeaseKey(key)
  if lk notin s.leases:
    appendMemEvent(s, key.missionId, %*{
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
    return
  var cur = s.leases[lk]
  if cur.lease.epoch != lease.epoch or cur.lease.attemptId != lease.attemptId:
    let reason = if cur.lease.epoch != lease.epoch: "epoch_mismatch" else: "attempt_mismatch"
    appendMemEvent(s, key.missionId, %*{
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
      "current_epoch": cur.lease.epoch,
      "current_attempt_id": cur.lease.attemptId,
      "current_owner": cur.lease.owner
    })
    return
  if cur.outcome.len > 0:
    return
  cur.outcome = $outcome
  s.leases[lk] = cur
  appendMemEvent(s, key.missionId, %*{
    "kind": "lease.released",
    "mission_id": key.missionId,
    "plan_version": key.planVersion,
    "step_id": key.stepId,
    "branch": key.branch,
    "attempt_id": lease.attemptId,
    "epoch": lease.epoch,
    "owner": cur.lease.owner,
    "outcome": $outcome
  })

method peekLease*(s: MemoryRunStore; key: ActivationKey): LeaseSnapshot =
  let lk = memLeaseKey(key)
  if lk notin s.leases:
    return LeaseSnapshot(found: false)
  let cur = s.leases[lk]
  let nowMs = (epochTime() * 1000.0).int64
  let active = cur.outcome.len == 0 and cur.lease.expiresAt > nowMs
  let expired = cur.outcome.len == 0 and cur.lease.expiresAt <= nowMs
  LeaseSnapshot(
    found: true,
    active: active,
    expired: expired,
    lease: cur.lease,
    outcome: cur.outcome
  )

method commitProjectState*(s: MemoryRunStore; runId: string; key: ActivationKey; lease: Lease;
                           newState: JsonNode; expectedPlanVersion: int = -1;
                           eventKind: string = "";
                           eventPayload: JsonNode = nil) =
  if newState.isNil or newState.kind != JObject:
    raise newFactoryError(fecValidationFailed, "newState must be a JSON object", phase = "journal")
  let lk = memLeaseKey(key)
  let nowMs = (epochTime() * 1000.0).int64
  var rejectReason = ""
  var hasCur = false
  var cur: tuple[lease: Lease, outcome: string]
  if lk notin s.leases:
    rejectReason = "lease_missing"
  else:
    hasCur = true
    cur = s.leases[lk]
    if cur.lease.epoch != lease.epoch:
      rejectReason = "epoch_mismatch"
    elif cur.lease.attemptId != lease.attemptId:
      rejectReason = "attempt_mismatch"
    elif cur.outcome.len > 0:
      rejectReason = "lease_released"
    elif cur.lease.expiresAt <= nowMs:
      rejectReason = "lease_expired"
  if rejectReason.len > 0:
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
    if hasCur:
      ev["current_epoch"] = %cur.lease.epoch
      ev["current_attempt_id"] = %cur.lease.attemptId
      ev["current_owner"] = %cur.lease.owner
    appendMemEvent(s, runId, ev)
    raise newFactoryError(fecLeaseConflict,
      "commitProjectState rejected: " & rejectReason,
      phase = "journal", refs = @[runId, key.stepId, $lease.epoch])

  if expectedPlanVersion >= 0:
    let curPlanVer =
      if runId in s.state and s.state[runId].kind == JObject:
        s.state[runId]{"current_plan_version"}.getInt(0)
      else: 0
    if curPlanVer != expectedPlanVersion:
      raise newFactoryError(fecPlanVersionConflict,
        "expected plan version " & $expectedPlanVersion & " got " & $curPlanVer,
        phase = "journal", refs = @[runId, $expectedPlanVersion, $curPlanVer])

  let doneReq = extractMemDoneAttempt(newState)
  if doneReq.isDone:
    let doneRes = s.checkMemDone(runId, doneReq.finalTree, doneReq.mandatory)
    if not doneRes.ok:
      raise newFactoryError(fecCheckFailed,
        "commitProjectState refused done: " & doneRes.reason,
        phase = "journal", refs = @[runId, doneReq.finalTree])

  s.ensureRunId(runId)
  s.state[runId] = newState
  if eventKind.len > 0:
    var ev = if eventPayload.isNil: newJObject() else: eventPayload.copy()
    ev["kind"] = %eventKind
    ev["epoch"] = %lease.epoch
    ev["attempt_id"] = %lease.attemptId
    appendMemEvent(s, runId, ev)

method recordVerdict*(s: MemoryRunStore; runId: string; checkResult: CheckResult) =
  validateCheckResult(checkResult)
  s.ensureRunId(runId)
  if runId notin s.verdicts:
    s.verdicts[runId] = @[]
  for i in 0 ..< s.verdicts[runId].len:
    if s.verdicts[runId][i].checkId == checkResult.checkId and
       s.verdicts[runId][i].treeRef == checkResult.treeRef:
      s.verdicts[runId][i] = checkResult
      return
  s.verdicts[runId].add(checkResult)

method tryMarkDone*(s: MemoryRunStore; runId: string; finalTree: string;
                    mandatoryChecks: seq[string]): DoneResult =
  result = s.checkMemDone(runId, finalTree, mandatoryChecks)
  if result.ok:
    s.ensureRunId(runId)
    var st = s.getRunState(runId)
    if st.kind != JObject: st = newJObject()
    st["verdict"] = %"done"
    st["status"] = %"done"
    st["final_tree"] = %finalTree
    st["mandatory_check_ids"] = %mandatoryChecks
    st["last_verdict"] = %"done"
    st["next_action"] = %"done"
    s.state[runId] = st
    let seqNo = s.events[runId].len + 1
    s.events[runId].add(%*{
      "schema": EventSchema,
      "kind": "run.done",
      "seq": seqNo,
      "run_id": runId,
      "ts": utcIsoNow(),
      "final_tree": finalTree
    })

method loadCommand*(s: MemoryRunStore; projectId, commandId: string): CommandRecord =
  let k = projectId & ":" & commandId
  if commandId.len == 0 or k notin s.commands:
    return CommandRecord(phase: cpAbsent, body: newJNull())
  s.commands[k]

proc memCommandMatches(stored: JsonNode; env: CommandEnvelope; reqHash: string): bool =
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

method beginCommand*(s: MemoryRunStore; env: CommandEnvelope): CommandRecord =
  if env.commandId.len == 0:
    return CommandRecord(phase: cpAbsent, body: newJNull())
  if env.commandId in s.commandProjects and s.commandProjects[env.commandId] != env.projectId:
    raise newFactoryError(fecValidationFailed,
      "command_id conflict: request payload/kind/project_id mismatch for " & env.commandId,
      phase = "journal", refs = @[env.projectId, env.commandId])
  let k = env.projectId & ":" & env.commandId
  let reqHash = commandRequestFingerprint(env)
  if k in s.commands:
    let existing = s.commands[k]
    if not memCommandMatches(existing.body, env, reqHash):
      raise newFactoryError(fecValidationFailed,
        "command_id conflict: request payload/kind mismatch for " & env.commandId,
        phase = "journal", refs = @[env.projectId, env.commandId])
    return existing
  let payloadObj =
    if env.payload.isNil or env.payload.kind != JObject: newJObject()
    else: env.payload.copy()
  var body = %*{
    "schema": (if env.schema.len > 0: env.schema else: CommandEnvelopeSchema),
    "status": "active",
    "command": env.kind,
    "command_id": env.commandId,
    "project_id": env.projectId,
    "has_expected_plan_version": env.hasExpectedPlanVersion,
    "payload": payloadObj,
    "request_hash": reqHash,
    "refinement": payloadObj{"refinement"}.getStr(""),
    "owner": "memory",
    "started_ts": utcIsoNow()
  }
  if env.hasExpectedPlanVersion:
    body["expected_plan_version"] = %env.expectedPlanVersion
  s.commandProjects[env.commandId] = env.projectId
  s.commands[k] = CommandRecord(phase: cpActive, body: body)
  CommandRecord(phase: cpFresh, body: body)

method finishCommand*(s: MemoryRunStore; env: CommandEnvelope; receipt: JsonNode) =
  if env.commandId.len == 0:
    return
  if env.commandId in s.commandProjects and s.commandProjects[env.commandId] != env.projectId:
    raise newFactoryError(fecValidationFailed,
      "command_id conflict: project_id mismatch for " & env.commandId,
      phase = "journal", refs = @[env.projectId, env.commandId])
  let k = env.projectId & ":" & env.commandId
  let cmdSchema =
    if env.schema.len > 0: env.schema
    else: CommandEnvelopeSchema
  let existingBody =
    if k in s.commands and s.commands[k].body != nil and s.commands[k].body.kind == JObject:
      s.commands[k].body
    else: newJObject()
  var body = if receipt.isNil or receipt.kind != JObject: newJObject() else: receipt.copy()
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
  s.commandProjects[env.commandId] = env.projectId
  s.commands[k] = CommandRecord(phase: cpDone, body: body)
  let rid = "project:" & env.projectId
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
  appendMemEvent(s, rid, ev)

proc memProjectRunKey(projectId: string): ActivationKey =
  ActivationKey(missionId: "project:" & projectId, planVersion: 0, stepId: "__run__", branch: "main")

proc parseMemOwnerPid(owner: string): int =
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

method claimProjectRunLease*(s: MemoryRunStore; projectId: string;
                             holderPid: int; schema: string): RunLeaseClaim =
  let ownerStr = if holderPid > 0: "pid:" & $holderPid else: "run"
  let acq = s.acquire(memProjectRunKey(projectId), 120_000'i64, ownerStr)
  if acq.kind == aqBusy:
    return RunLeaseClaim(
      ok: false, alreadyHeld: true,
      holderPid: parseMemOwnerPid(acq.lease.owner),
      owner: acq.lease.owner,
      lease: acq.lease,
      message: "project run already active owner=" & acq.lease.owner
    )
  RunLeaseClaim(
    ok: true, alreadyHeld: false,
    holderPid: parseMemOwnerPid(acq.lease.owner),
    owner: acq.lease.owner,
    lease: acq.lease,
    message: "lease acquired"
  )

method peekProjectRunLease*(s: MemoryRunStore; projectId: string): RunLeasePeek =
  let snap = s.peekLease(memProjectRunKey(projectId))
  if snap.found and snap.active:
    return RunLeasePeek(
      active: true,
      holderPid: parseMemOwnerPid(snap.lease.owner),
      holderAlive: true,
      owner: snap.lease.owner,
      expiresAt: snap.lease.expiresAt
    )
  RunLeasePeek(
    active: false,
    holderPid: (if snap.found: parseMemOwnerPid(snap.lease.owner) else: 0),
    holderAlive: false,
    owner: (if snap.found: snap.lease.owner else: ""),
    expiresAt: (if snap.found: snap.lease.expiresAt else: 0'i64)
  )

method releaseProjectRunLease*(s: MemoryRunStore; projectId: string;
                               holderPid: int; schema: string) =
  let snap = s.peekLease(memProjectRunKey(projectId))
  if snap.found and snap.outcome.len == 0:
    s.release(memProjectRunKey(projectId), snap.lease, aoReleased)

method readProjectSnapshot*(s: MemoryRunStore; projectId: string;
                            recentEventLimit: int): ProjectSnapshot =
  let rid = "project:" & projectId
  if not s.hasRun(rid):
    return ProjectSnapshot(found: false)
  result.found = true
  result.stateJson = $s.getRunState(rid)
  let evs = if rid in s.events: s.events[rid] else: @[]
  result.eventSeq = evs.len.int64
  let snap = s.peekLease(memProjectRunKey(projectId))
  if snap.found:
    result.hasLease = true
    result.leaseStatus =
      if snap.active: "active"
      elif snap.expired: "expired"
      else: "done"
    result.leaseOwner = snap.lease.owner
    result.leaseAttemptId = snap.lease.attemptId
    result.leaseEpoch = snap.lease.epoch
    result.leaseExpiresAt = snap.lease.expiresAt
    result.leaseHolderPid = parseMemOwnerPid(snap.lease.owner)
  let startIdx = max(0, evs.len - recentEventLimit)
  for i in startIdx ..< evs.len:
    let seqNo = evs[i]{"seq"}.getBiggestInt((i + 1).int64)
    result.recentEvents.add(ProjectEventRow(seq: seqNo, payload: evs[i]))

method listProjectIds*(s: MemoryRunStore): seq[string] =
  const prefix = "project:"
  for k, _ in s.state:
    if k.len > prefix.len and k.startsWith(prefix):
      result.add(k[prefix.len .. ^1])
  result.sort()

method readEvents*(s: MemoryRunStore; runId: string; afterSeq: int64 = 0;
                   limit: int = 100): seq[JsonNode] =
  if limit <= 0 or runId notin s.events:
    return @[]
  for i in 0 ..< s.events[runId].len:
    let ev = s.events[runId][i]
    let seqNo = ev{"seq"}.getBiggestInt((i + 1).int64)
    if seqNo > afterSeq:
      result.add(normalizeRunEvent(runId, seqNo, ev))
      if result.len >= limit:
        break

proc newMemoryBudgetLedger*(ceilingMicroUsd: int64 = 1_000_000): MemoryBudgetLedger =
  MemoryBudgetLedger(
    reservations: initTable[string, JsonNode](),
    settled: initTable[string, bool](),
    unknown: initTable[string, string](),
    ceilingMicroUsd: ceilingMicroUsd,
    usedMicroUsd: 0
  )

proc parseMemAmount(raw: string; label = "amount"): int64 =
  if raw.len == 0 or raw != raw.strip():
    raise newFactoryError(fecValidationFailed,
      label & " must be a non-empty unpadded integer", phase = "budget")
  for ch in raw:
    if ch notin {'0'..'9'}:
      raise newFactoryError(fecValidationFailed,
        label & " must be a non-negative integer", phase = "budget")
  try:
    result = parseBiggestInt(raw).int64
  except ValueError:
    raise newFactoryError(fecValidationFailed,
      label & " out of range", phase = "budget")
  if result < 0:
    raise newFactoryError(fecValidationFailed,
      label & " must be non-negative", phase = "budget")

method reserve*(l: MemoryBudgetLedger; scope, attemptId: string; maxSends: int;
                maxMicroUsd: string): JsonNode =
  if attemptId in l.reservations:
    return l.reservations[attemptId]
  let amount = parseMemAmount(maxMicroUsd, "max_microusd")
  if amount > l.ceilingMicroUsd or l.usedMicroUsd > l.ceilingMicroUsd - amount:
    raise newFactoryError(fecBudgetExhausted, "budget ceiling exceeded",
      phase = "budget")
  l.usedMicroUsd += amount
  result = %*{
    "reservation_id": "rsv-" & attemptId,
    "attempt_id": attemptId,
    "scope": scope,
    "max_sends": maxSends,
    "max_microusd": maxMicroUsd,
    "state": "reserved"
  }
  l.reservations[attemptId] = result

method settle*(l: MemoryBudgetLedger; reservationId: string; usage: JsonNode) =
  if not usage.isNil and usage.kind == JObject:
    for key in ["cost_microusd", "provider_cost_microusd"]:
      if key in usage and usage[key].kind != JNull:
        let node = usage[key]
        if node.kind == JString:
          discard parseMemAmount(node.getStr(), key)
        elif node.kind == JInt:
          if node.getBiggestInt() < 0:
            raise newFactoryError(fecValidationFailed,
              key & " must be non-negative", phase = "budget")
        else:
          raise newFactoryError(fecValidationFailed,
            key & " must be integer or integer string", phase = "budget")
  let attemptId = reservationId.replace("rsv-", "")
  if attemptId in l.settled:
    return
  l.settled[attemptId] = true
  if attemptId in l.reservations:
    var r = l.reservations[attemptId]
    r["state"] = %"settled"
    r["usage"] = usage
    l.reservations[attemptId] = r

method markUnknown*(l: MemoryBudgetLedger; reservationId: string; reason: string) =
  l.unknown[reservationId] = reason
  let attemptId = reservationId.replace("rsv-", "")
  if attemptId in l.reservations:
    var r = l.reservations[attemptId]
    r["state"] = %"unknown"
    r["reason"] = %reason
    l.reservations[attemptId] = r

method releaseBeforeSend*(l: MemoryBudgetLedger; reservationId: string) =
  let attemptId = reservationId.replace("rsv-", "")
  if attemptId in l.settled or reservationId in l.unknown:
    raise newFactoryError(fecValidationFailed,
      "cannot release after send/settle/unknown", phase = "budget")
  if attemptId in l.reservations:
    let amount = l.reservations[attemptId]["max_microusd"].getStr("0").parseBiggestInt()
    l.usedMicroUsd -= amount
    l.reservations.del(attemptId)

type
  AcceptAllGraphValidator* = ref object of GraphValidator

method validate*(v: AcceptAllGraphValidator; graph: JsonNode): CommonResult =
  var r = defaultResult(rsOk)
  r.outputs = %*{"accepted": true}
  r
