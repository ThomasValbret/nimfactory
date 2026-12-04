## M11 étape 7 — resolve A/B/C track observations from store receipts.
## Client-only observations remain accepted for offline fixtures, but production
## compares prefer durable run/command/send ids from the journal.

import std/[json, strutils, tables, sequtils]
import nimfactory/contracts/[ports, errors]
import ./types
import ./race_receipt
import ./store

proc parseTrackObservation*(t: JsonNode): TrackObservationInput =
  ## Map public compare payload → TrackObservationInput (M11 fields included).
  if t.isNil or t.kind != JObject:
    return
  result = TrackObservationInput(
    trackId: t{"track_id"}.getStr,
    mode: t{"mode"}.getStr,
    oraclePass: t{"oracle_pass"}.getBool(false),
    independentlyVerified: t{"independently_verified"}.getBool(false),
    firstResultKept: t{"first_result_kept"}.getBool(true),
    interventions: t{"interventions"}.getInt,
    resumes: t{"resumes"}.getInt,
    lostWorkEvents: t{"lost_work_events"}.getInt,
    durationMs: t{"duration_ms"}.getBiggestInt.int64,
    specialistCalls: t{"specialist_calls"}.getInt,
    specialistCostMicroUsd: t{"specialist_cost_microusd"}.getStr("0"),
    specialistAccountingKind: t{"specialist_accounting_kind"}.getStr("reported"),
    coderCostMicroUsd: t{"coder_cost_microusd"}.getStr("0"),
    coderAccountingKind: t{"coder_accounting_kind"}.getStr("reported"),
    promptTokens: t{"prompt_tokens"}.getInt,
    completionTokens: t{"completion_tokens"}.getInt,
    calls: t{"calls"}.getInt,
    stopReason: t{"stop_reason"}.getStr,
    notes: t{"notes"}.getStr,
    budgetCeilingMicroUsd: t{"budget_ceiling_microusd"}.getStr(""),
    runId: t{"run_id"}.getStr(""),
    commandId: t{"command_id"}.getStr(""),
    observationSource: t{"observation_source"}.getStr(""),
    finalProofPresent: t{"final_proof_present"}.getBool(
      t{"oracle_pass"}.getBool(false) or t{"independently_verified"}.getBool(false)),
    comparisonStatus: t{"comparison_status"}.getStr(""),
    strategyGainClaimed: t{"strategy_gain_claimed"}.getBool(false),
    realProvider: t{"real_provider"}.getBool(false)
  )
  let sendIds = t{"send_ids"}
  if sendIds != nil and sendIds.kind == JArray:
    for s in sendIds:
      let id = s.getStr.strip()
      if id.len > 0: result.sendIds.add(id)
  let attempts = t{"attempts"}
  if attempts != nil and attempts.kind == JArray:
    for a in attempts: result.attempts.add(a)
  let toolCalls = t{"tool_calls"}
  if toolCalls != nil and toolCalls.kind == JArray:
    for x in toolCalls: result.toolCalls.add(x)
  let checks = t{"checks"}
  if checks != nil and checks.kind == JArray:
    for x in checks: result.checks.add(x)
  let diffs = t{"diffs"}
  if diffs != nil and diffs.kind == JArray:
    for d in diffs: result.diffs.add(d.getStr)
  let errors = t{"errors"}
  if errors != nil and errors.kind == JArray:
    for e in errors: result.errors.add(e.getStr)
  let envelopes = t{"envelopes"}
  if envelopes != nil and envelopes.kind == JArray:
    for e in envelopes: result.envelopes.add(e)
  let scopes = t{"session_scopes"}
  if scopes != nil and scopes.kind == JArray:
    for s in scopes: result.sessionScopes.add(s.getStr)

proc resolveRunIdForTrack(projectId, runIdHint: string): string =
  let hint = runIdHint.strip()
  if hint.len == 0:
    return projectRunId(projectId)
  if hint.startsWith("project:") or hint.startsWith("run:"):
    return hint
  ## Accept bare project id as project run.
  projectRunId(hint)

proc enrichTrackFromStore*(
    store: RunStore;
    projectId: string;
    track: var TrackObservationInput
) =
  ## When run_id / command_id present, pull durable attempt/send ids + proofs
  ## from the journal. Client fields remain defaults when store is silent.
  if store.isNil: return
  let hasId = track.runId.strip().len > 0 or track.commandId.strip().len > 0
  if not hasId: return
  let rid = resolveRunIdForTrack(projectId, track.runId)
  if not store.hasRun(rid):
    track.comparisonStatus = "missing_id"
    track.observationSource = "client"
    return
  let events = store.readEvents(rid, 0, 50_000)
  if events.len == 0:
    if track.comparisonStatus.len == 0:
      track.comparisonStatus = "no_final_proof"
    track.observationSource = "store"
    return
  let hints = extractTrackHintsFromEvents(events, track.trackId)
  if hints.diffs.len > 0: track.diffs = hints.diffs
  if hints.checks.len > 0: track.checks = hints.checks
  if hints.errors.len > 0: track.errors = hints.errors
  if hints.attempts.len > 0: track.attempts = hints.attempts
  track.resumes = max(track.resumes, hints.resumes)
  track.lostWorkEvents = max(track.lostWorkEvents, hints.lostWork)
  var seenSend: Table[string, bool]
  for s in track.sendIds: seenSend[s] = true
  var foundProof = track.finalProofPresent
  var foundCmd = track.commandId.strip().len == 0
  for ev in events:
    if ev.isNil or ev.kind != JObject: continue
    let payload =
      if ev{"payload"} != nil and ev{"payload"}.kind == JObject: ev{"payload"}
      else: ev
    let cmd = ev{"command_id"}.getStr(payload{"command_id"}.getStr(""))
    if track.commandId.len > 0 and cmd.len > 0 and cmd != track.commandId:
      continue
    if track.commandId.len > 0 and cmd == track.commandId:
      foundCmd = true
    let sendId = payload{"send_id"}.getStr(
      payload{"provider_attempt", "send_id"}.getStr(
        payload{"provider_attempt", "attempt_id"}.getStr(
          ev{"attempt_id"}.getStr(""))))
    if sendId.len > 0 and sendId notin seenSend:
      seenSend[sendId] = true
      track.sendIds.add(sendId)
    let kind = ev{"kind"}.getStr
    if kind in ["catalog.compare", "project.verify", "local_delivery.sealed",
                "typed_recipe.specialist", "project.step_done"]:
      foundProof = true
    if payload{"oracle_pass"}.kind == JBool:
      track.oraclePass = payload{"oracle_pass"}.getBool
      foundProof = true
    if payload{"specialist_calls"}.getInt > 0:
      track.specialistCalls = max(track.specialistCalls,
        payload{"specialist_calls"}.getInt)
    if kind == "typed_recipe.specialist":
      track.specialistCalls = max(track.specialistCalls, 1)
  track.finalProofPresent = foundProof
  if track.commandId.len > 0 and not foundCmd:
    track.comparisonStatus = "missing_id"
  elif not foundProof:
    track.comparisonStatus = "no_final_proof"
  elif track.comparisonStatus.len == 0:
    track.comparisonStatus = "ok"
  track.observationSource =
    if track.observationSource == "client": "mixed"
    else: "store"

proc loadEvaluatedImprovement*(
    doc: ProjectDoc;
    proposalId: string
): JsonNode =
  ## Server-immutable evaluated proposal (if registered).
  if doc.qualifiedExecution.isNil or doc.qualifiedExecution.kind != JObject:
    return nil
  let bag = doc.qualifiedExecution{"evaluated_improvements"}
  if bag.isNil or bag.kind != JObject: return nil
  let node = bag{proposalId}
  if node.isNil or node.kind != JObject: return nil
  node

proc storeEvaluatedImprovement*(
    doc: var ProjectDoc;
    proposalJson: JsonNode
) =
  ## Persist evaluated proposal keyed by proposal_id (immutable register).
  if proposalJson.isNil or proposalJson.kind != JObject:
    raise newFactoryError(fecValidationFailed,
      "evaluated improvement required", phase = "catalog_memory")
  let pid = proposalJson{"proposal_id"}.getStr
  if pid.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "proposal_id required to register improvement", phase = "catalog_memory")
  if doc.qualifiedExecution.isNil or doc.qualifiedExecution.kind != JObject:
    doc.qualifiedExecution = newJObject()
  if doc.qualifiedExecution{"evaluated_improvements"} == nil or
     doc.qualifiedExecution{"evaluated_improvements"}.kind != JObject:
    doc.qualifiedExecution["evaluated_improvements"] = newJObject()
  let existing = doc.qualifiedExecution{"evaluated_improvements", pid}
  if existing != nil and existing.kind == JObject:
    ## Immutable: refuse silent overwrite with different body.
    if $existing != $proposalJson:
      raise newFactoryError(fecValidationFailed,
        "evaluated improvement already registered and immutable",
        phase = "catalog_memory")
    return
  doc.qualifiedExecution{"evaluated_improvements"}[pid] = proposalJson.copy()
