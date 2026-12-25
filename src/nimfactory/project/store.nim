## Project mission persistence via RunStore port (nf_runs.state_json + events).

import std/[json, times, tables, os, strutils]
import nimfactory/contracts/[ports, events, errors]
import ./types
import ../diagnostics/private_scope

export types.projectRunId

const
  DefaultStepLeaseTtlMs* = 120_000'i64
  DefaultRunLeaseTtlMs* = 120_000'i64

var gOwnerSeq {.threadvar.}: int64

proc closeProjectStore*(store: RunStore) =
  store.close()

proc stepActivationKey*(projectId: string; planVersion: int; stepId: string): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: planVersion,
    stepId: stepId,
    branch: "main"
  )

proc runActivationKey*(projectId: string): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: 0,
    stepId: "__run__",
    branch: "main"
  )

proc reviseActivationKey*(projectId: string; planVersion: int): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: planVersion,
    stepId: "__revise__",
    branch: "main"
  )

proc askActivationKey*(projectId: string): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: 0,
    stepId: "__ask__",
    branch: "main"
  )

proc controlActivationKey*(projectId, sub: string): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: 0,
    stepId: "__" & sub & "__",
    branch: "main"
  )

proc confirmActivationKey*(projectId: string): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: 0,
    stepId: "__confirm__",
    branch: "main"
  )

proc humanGateActivationKey*(projectId: string): ActivationKey =
  ActivationKey(
    missionId: projectRunId(projectId),
    planVersion: 0,
    stepId: "__human_gate__",
    branch: "main"
  )

proc makeLeaseOwner*(role: string): string =
  inc gOwnerSeq
  let nowMs = (epochTime() * 1000.0).int64
  "pid:" & $getCurrentProcessId() & ":" & role & ":" & $nowMs & ":" & $gOwnerSeq

proc defaultStepLeaseTtlMs*(): int64 =
  let raw = getEnv("NF_STEP_LEASE_TTL_MS")
  if raw.len > 0:
    try:
      let v = parseBiggestInt(raw).int64
      if v > 0: return v
    except ValueError:
      discard
  DefaultStepLeaseTtlMs

proc defaultRunLeaseTtlMs*(): int64 =
  let raw = getEnv("NF_RUN_LEASE_TTL_MS")
  if raw.len > 0:
    try:
      let v = parseBiggestInt(raw).int64
      if v > 0: return v
    except ValueError:
      discard
  DefaultRunLeaseTtlMs

proc commitProjectDoc*(store: RunStore; doc: ProjectDoc; key: ActivationKey; lease: Lease;
                       expectedPlanVersion: int = -1;
                       eventKind: string = ""; eventPayload: JsonNode = nil) =
  let state = docToJson(doc)
  let corr = currentTraceCorrelation()
  var ev: JsonNode = nil
  var kind = eventKind
  if corr.kind != JNull and kind.len == 0: kind = "project.state_checkpoint"
  if kind.len > 0:
    ev = if eventPayload.isNil: newJObject() else: eventPayload.copy()
    ev["project_id"] = %doc.projectId
    ev["ts"] = %utcIsoNow()
    if corr.kind != JNull:
      ev["trace_correlation"] = corr
      ev["state_sha256"] = %writeTraceState($state)
      ev["state_plan_version"] = %doc.currentPlanVersion
      ev["state_verdict"] = %doc.lastVerdict
      ev["state_accepted_tree_hash"] = %doc.acceptedTreeHash
  store.commitProjectState(
    projectRunId(doc.projectId),
    key,
    lease,
    state,
    expectedPlanVersion = expectedPlanVersion,
    eventKind = kind,
    eventPayload = ev
  )

proc loadProject*(store: RunStore; projectId: string): tuple[ok: bool; doc: ProjectDoc; err: string] =
  let rid = projectRunId(projectId)
  if not store.hasRun(rid):
    return (false, ProjectDoc(), "unknown project_id: " & projectId)
  let state = store.getRunState(rid)
  if state{"kind"}.getStr != "project_mission":
    return (false, ProjectDoc(), "run is not a project_mission: " & projectId)
  (true, docFromJson(state), "")

proc newDeliveryEffectJournal*(store: RunStore; projectId: string;
                               planVersion: int; key: ActivationKey; lease: Lease;
                               commandId = ""): DeliveryEffectJournal =
  ## Persist through the same RunStore and current lease as the project.
  ## The writer reloads the durable doc rather than replacing it with a
  ## captured mutable copy of a caller's ProjectDoc.
  let effectId = lease.owner & "/" & key.stepId & "/" & lease.attemptId & "/" & $lease.epoch
  result = DeliveryEffectJournal(effectId: effectId)
  result.persist = proc(record: JsonNode) =
    let loaded = loadProject(store, projectId)
    if not loaded.ok or loaded.doc.currentPlanVersion != planVersion:
      raise newFactoryError(fecPlanVersionConflict, "delivery journal project/plan changed", phase = "local_delivery")
    if loaded.doc.aborted:
      raise newFactoryError(fecValidationFailed, "project aborted before delivery effect", phase = "local_delivery")
    if deliveryRecoveryRequired(loaded.doc) and
       loaded.doc.deliveryEffect{"effect_id"}.getStr != effectId:
      raise newFactoryError(fecValidationFailed, "another delivery effect requires reconciliation", phase = "local_delivery")
    var current = loaded.doc
    record["project_id"] = %projectId
    record["plan_version"] = %planVersion
    record["command_id"] = %commandId
    record["lease_owner"] = %lease.owner
    record["lease_attempt_id"] = %lease.attemptId
    record["lease_epoch"] = %lease.epoch
    record["lease_step_id"] = %key.stepId
    current.deliveryEffect = record
    commitProjectDoc(store, current, key, lease, planVersion,
      "local_delivery.effect_checkpoint", record)

proc saveProject*(store: RunStore; doc: ProjectDoc) =
  let rid = projectRunId(doc.projectId)
  store.ensureRunId(rid)
  store.putRunState(rid, docToJson(doc))

proc emitProjectEvent*(store: RunStore; projectId, kind: string; body: JsonNode) =
  ## Copy body so callers can keep an unmutated report node.
  let rid = projectRunId(projectId)
  var ev = if body.isNil: newJObject() else: body.copy()
  ev["kind"] = %kind
  ev["project_id"] = %projectId
  ev["ts"] = %utcIsoNow()
  let corr = currentTraceCorrelation()
  if corr.kind != JNull: ev["trace_correlation"] = corr
  let norm = normalizeRunEvent(rid, 0, ev)
  store.appendEvent(rid, norm)

proc newProjectDoc*(projectId, cwd, objective: string): ProjectDoc =
  result.kind = "project_mission"
  result.projectId = projectId
  result.cwd = cwd
  result.objective = objective
  result.refinements = @[]
  result.planVersions = @[]
  result.currentPlanVersion = 0
  result.steps = @[]
  result.mandates = newJObject()
  result.usageByRole = initTable[string, UsageRollup]()
  result.usageByTask = initTable[string, Table[string, UsageRollup]]()
  result.worktree = ""
  result.nextAction = "ask"
