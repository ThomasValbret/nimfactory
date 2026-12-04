## Project race receipt from recorded events / track observations.
## Domain-pure: contracts only. Replay of a receipt never invokes tools.

import std/[json, strutils, tables, algorithm, sequtils, times]
import ../contracts/[race_receipt, events, canonical, errors]

export race_receipt

type
  TrackObservationInput* = object
    ## Caller-supplied per-track observations (from a finished offline campaign
    ## or extracted from events). Projection only — never mutates workspaces.
    trackId*: string
    mode*: string
    oraclePass*: bool
    independentlyVerified*: bool
    firstResultKept*: bool
    interventions*: int
    resumes*: int
    lostWorkEvents*: int
    durationMs*: int64
    specialistCalls*: int
    specialistCostMicroUsd*: string
    specialistAccountingKind*: string
    coderCostMicroUsd*: string
    coderAccountingKind*: string
    promptTokens*: int
    completionTokens*: int
    calls*: int
    toolCalls*: seq[JsonNode]
    diffs*: seq[string]
    checks*: seq[JsonNode]
    errors*: seq[string]
    attempts*: seq[JsonNode]
    envelopes*: seq[JsonNode]
    sessionScopes*: seq[string]
    stopReason*: string
    notes*: string
    ## M11 étape 7 — comparable A/B/C fields
    budgetCeilingMicroUsd*: string   ## verified ceiling; empty = undeclared
    runId*: string                   ## durable run / project run id
    commandId*: string               ## command envelope id
    sendIds*: seq[string]            ## durable provider send identities
    observationSource*: string       ## store | client | mixed
    finalProofPresent*: bool         ## candidate/oracle proof present
    comparisonStatus*: string        ## ok | missing_id | no_final_proof | non_comparable_budget
    strategyGainClaimed*: bool       ## client claim; server may refuse
    realProvider*: bool              ## true only for authorized real provider

  RaceBuildInput* = object
    receiptId*: string
    recipeId*: string
    recipeVersion*: int
    projectId*: string
    runId*: string
    comparisonScope*: string
    simulatedProvider*: bool
    provenance*: string
    events*: seq[JsonNode]
    tracks*: seq[TrackObservationInput]

proc eventPayload(ev: JsonNode): JsonNode =
  if ev.isNil or ev.kind != JObject: return newJObject()
  let nested = ev{"payload"}
  if nested != nil and nested.kind == JObject: return nested
  ev

proc collectIdsFromEvents(events: openArray[JsonNode]): tuple[
    commands, attempts, envelopes: seq[string]] =
  result.commands = @[]
  result.attempts = @[]
  result.envelopes = @[]
  var seenC, seenA, seenE: Table[string, bool]
  for ev in events:
    if ev.isNil or ev.kind != JObject: continue
    let payload = eventPayload(ev)
    let cmd = ev{"command_id"}.getStr(payload{"command_id"}.getStr(""))
    let att = ev{"attempt_id"}.getStr(payload{"attempt_id"}.getStr(
      payload{"provider_attempt", "attempt_id"}.getStr("")))
    let env = payload{"envelope_id"}.getStr(payload{"command_envelope", "command_id"}.getStr(""))
    if cmd.len > 0 and cmd notin seenC:
      seenC[cmd] = true
      result.commands.add(cmd)
    if att.len > 0 and att notin seenA:
      seenA[att] = true
      result.attempts.add(att)
    if env.len > 0 and env notin seenE:
      seenE[env] = true
      result.envelopes.add(env)

proc durableSendIds(track: TrackObservationInput): seq[string] =
  ## Prefer explicit send_ids; else attempt_id / envelope send identity.
  result = @[]
  var seen: Table[string, bool]
  for s in track.sendIds:
    let id = s.strip()
    if id.len > 0 and id notin seen:
      seen[id] = true
      result.add(id)
  for a in track.attempts:
    if a.isNil or a.kind != JObject: continue
    let sid = a{"send_id"}.getStr(a{"provider_send_id"}.getStr(
      a{"attempt_id"}.getStr("")))
    if sid.len > 0 and sid notin seen:
      seen[sid] = true
      result.add(sid)

proc evaluationUsefulProjection(track: TrackObservationInput): QualTrackMetrics =
  ## Keep only evaluation-useful fields; respect declared session scopes.
  ## Cost merges by durable send/attempt id — identical (tokens,cost,model)
  ## with distinct send_ids stay distinct.
  var statusNote = track.notes
  if track.comparisonStatus.len > 0:
    if statusNote.len > 0: statusNote.add("; ")
    statusNote.add("status=" & track.comparisonStatus)
  if track.observationSource.len > 0:
    if statusNote.len > 0: statusNote.add("; ")
    statusNote.add("source=" & track.observationSource)
  result = QualTrackMetrics(
    trackId: track.trackId,
    mode: track.mode,
    oraclePass: track.oraclePass,
    independentlyVerified: track.independentlyVerified,
    firstResultKept: track.firstResultKept,
    interventions: track.interventions,
    resumes: track.resumes,
    lostWorkEvents: track.lostWorkEvents,
    durationMs: track.durationMs,
    specialistCalls: track.specialistCalls,
    specialistCostAttributed: track.specialistCalls > 0,
    toolCalls: track.toolCalls,
    diffs: track.diffs,
    checks: track.checks,
    errors: track.errors,
    attempts: track.attempts,
    envelopes: track.envelopes,
    sessionScopes: track.sessionScopes,
    stopReason: track.stopReason,
    notes: statusNote,
    cost: emptyCostBucket()
  )
  let sends = durableSendIds(track)
  ## When durable send ids exist, each send contributes once (no token-tuple merge).
  let coderCalls =
    if sends.len > 0: max(0, sends.len - (if track.specialistCalls > 0: 1 else: 0))
    else: max(0, track.calls - track.specialistCalls)
  var coder = costFromAccounting(
    track.coderAccountingKind, track.coderCostMicroUsd,
    calls = coderCalls,
    promptTokens = track.promptTokens,
    completionTokens = track.completionTokens)
  mergeCost(result.cost, coder)
  ## Specialist cost attributed only when specialist actually ran.
  if track.specialistCalls > 0:
    var spec = costFromAccounting(
      track.specialistAccountingKind, track.specialistCostMicroUsd,
      calls = track.specialistCalls)
    mergeCost(result.cost, spec)
    result.specialistCostAttributed = true
  ## Strategy-gain claim without specialist or real provider is not attributed.
  if track.strategyGainClaimed and
     (track.specialistCalls <= 0 or not track.realProvider):
    if result.notes.len > 0: result.notes.add("; ")
    result.notes.add("strategy_gain_refused")
  ## Persist durable send ids into attempts projection for receipt identity.
  if sends.len > 0 and result.attempts.len == 0:
    for sid in sends:
      result.attempts.add(%*{"send_id": sid})

proc buildRaceReceipt*(input: RaceBuildInput): RaceReceipt =
  ## Assemble a race receipt. Always marks sideEffectsOnReplay = false.
  let ids = collectIdsFromEvents(input.events)
  result = RaceReceipt(
    schema: RaceReceiptSchema,
    receiptId: (if input.receiptId.len > 0: input.receiptId
                else: "race-" & $int64(epochTime() * 1000)),
    recipeId: input.recipeId,
    recipeVersion: input.recipeVersion,
    projectId: input.projectId,
    runId: input.runId,
    commandIds: ids.commands,
    attemptIds: ids.attempts,
    envelopeIds: ids.envelopes,
    comparisonScope: input.comparisonScope,
    simulatedProvider: input.simulatedProvider,
    sideEffectsOnReplay: false,
    provenance: input.provenance,
    tracks: @[]
  )
  for t in input.tracks:
    result.tracks.add(evaluationUsefulProjection(t))
  result.fingerprint = raceReceiptFingerprint(result)
  validateRaceReceipt(result)

proc replayRaceReceipt*(receipt: RaceReceipt): JsonNode =
  ## Pure re-projection of an existing receipt. Never executes tools / writes.
  if receipt.sideEffectsOnReplay:
    raise newFactoryError(fecValidationFailed,
      "refuse replay: side_effects_on_replay must be false", phase = "race_receipt")
  validateRaceReceipt(receipt)
  result = raceReceiptToJson(receipt)
  result["replayed"] = %true
  result["tool_side_effects"] = %false
  result["replayed_at"] = %now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc extractTrackHintsFromEvents*(
    events: openArray[JsonNode];
    trackId: string
): tuple[diffs: seq[string]; checks: seq[JsonNode]; errors: seq[string];
          attempts: seq[JsonNode]; resumes: int; lostWork: int] =
  ## Pull evaluation-useful fragments out of raw engine events for one track label.
  result.diffs = @[]
  result.checks = @[]
  result.errors = @[]
  result.attempts = @[]
  result.resumes = 0
  result.lostWork = 0
  for ev in events:
    if ev.isNil or ev.kind != JObject: continue
    let kind = ev{"kind"}.getStr
    let payload = eventPayload(ev)
    let label = payload{"track_id"}.getStr(payload{"qual_track"}.getStr(""))
    if label.len > 0 and label != trackId: continue
    if kind == "project.resume" or kind == "project.resumed":
      inc result.resumes
    if kind in ["project.aborted", "project.step_refused"] or
       payload{"verdict"}.getStr in ["lost_work", "stale_proof"]:
      inc result.lostWork
    let diff = payload{"diff"}.getStr(payload{"readable_diff"}.getStr(""))
    if diff.len > 0: result.diffs.add(diff)
    if payload{"verify"} != nil:
      result.checks.add(payload{"verify"})
    let err = payload{"error"}.getStr(payload{"message"}.getStr(""))
    if err.len > 0 and payload{"ok"}.getBool(true) == false:
      result.errors.add(err)
    if payload{"provider_attempt"} != nil:
      result.attempts.add(payload{"provider_attempt"})
    elif ev{"attempt_id"}.getStr.len > 0:
      result.attempts.add(%*{
        "attempt_id": ev{"attempt_id"}.getStr,
        "kind": kind
      })
