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

proc evaluationUsefulProjection(track: TrackObservationInput): QualTrackMetrics =
  ## Keep only evaluation-useful fields; respect declared session scopes.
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
    notes: track.notes,
    cost: emptyCostBucket()
  )
  ## Coder cost
  var coder = costFromAccounting(
    track.coderAccountingKind, track.coderCostMicroUsd,
    calls = max(0, track.calls - track.specialistCalls),
    promptTokens = track.promptTokens,
    completionTokens = track.completionTokens)
  mergeCost(result.cost, coder)
  ## Specialist cost attributed to full C (or any track that called specialist)
  if track.specialistCalls > 0:
    var spec = costFromAccounting(
      track.specialistAccountingKind, track.specialistCostMicroUsd,
      calls = track.specialistCalls)
    mergeCost(result.cost, spec)
    result.specialistCostAttributed = true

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
