## Normative race receipt contract (nimfactory.race-receipt/0.1).
## Evaluation-useful projection of recorded events: recipe+version, replay IDs,
## diffs/checks/errors/attempts/envelopes, with observed/estimated/unknown costs
## kept separate. Pure std/* + contracts helpers only. Replay has no tool side effects.

import std/[json, strutils, tables, algorithm]
import ./ids
import ./errors
import ./validate
import ./canonical

const
  RaceReceiptSchema* = "nimfactory.race-receipt/0.1"
  QualTrackSchema* = "nimfactory.qual-track/0.1"

type
  CostBucket* = object
    observedMicroUsd*: string
    estimatedMicroUsd*: string
    unknownCount*: int
    calls*: int
    promptTokens*: int
    completionTokens*: int

  QualTrackMetrics* = object
    trackId*: string              ## A | B | C
    mode*: string                 ## json_patch | tooled | tooled_specialist
    oraclePass*: bool
    independentlyVerified*: bool
    firstResultKept*: bool
    interventions*: int
    resumes*: int
    lostWorkEvents*: int
    durationMs*: int64
    specialistCalls*: int
    specialistCostAttributed*: bool ## C: specialist cost folded into track total
    cost*: CostBucket
    toolCalls*: seq[JsonNode]
    diffs*: seq[string]
    checks*: seq[JsonNode]
    errors*: seq[string]
    attempts*: seq[JsonNode]
    envelopes*: seq[JsonNode]
    sessionScopes*: seq[string]
    stopReason*: string
    notes*: string

  RaceReceipt* = object
    schema*: string
    receiptId*: string
    recipeId*: string
    recipeVersion*: int
    projectId*: string
    runId*: string
    commandIds*: seq[string]
    attemptIds*: seq[string]
    envelopeIds*: seq[string]
    tracks*: seq[QualTrackMetrics]
    comparisonScope*: string
    simulatedProvider*: bool
    sideEffectsOnReplay*: bool ## must remain false
    fingerprint*: string
    provenance*: string

const
  CostBucketAllowed = [
    "observed_microusd", "estimated_microusd", "unknown_count",
    "calls", "prompt_tokens", "completion_tokens"
  ]
  QualTrackRequired = ["track_id", "mode"]
  QualTrackAllowed = [
    "track_id", "mode", "oracle_pass", "independently_verified",
    "first_result_kept", "interventions", "resumes", "lost_work_events",
    "duration_ms", "specialist_calls", "specialist_cost_attributed",
    "cost", "tool_calls", "diffs", "checks", "errors", "attempts",
    "envelopes", "session_scopes", "stop_reason", "notes"
  ]
  RaceReceiptRequired = [
    "schema", "receipt_id", "recipe_id", "recipe_version", "tracks"
  ]
  RaceReceiptAllowed = [
    "schema", "receipt_id", "recipe_id", "recipe_version", "project_id",
    "run_id", "command_ids", "attempt_ids", "envelope_ids", "tracks",
    "comparison_scope", "simulated_provider", "side_effects_on_replay",
    "fingerprint", "provenance"
  ]

proc emptyCostBucket*(): CostBucket =
  CostBucket(
    observedMicroUsd: "0",
    estimatedMicroUsd: "0",
    unknownCount: 0,
    calls: 0,
    promptTokens: 0,
    completionTokens: 0
  )

proc addMicro(a, b: string): string =
  let x = try: parseBiggestInt(a.strip()) except CatchableError: 0
  let y = try: parseBiggestInt(b.strip()) except CatchableError: 0
  $ (x + y)

proc mergeCost*(dst: var CostBucket; src: CostBucket) =
  dst.observedMicroUsd = addMicro(dst.observedMicroUsd, src.observedMicroUsd)
  dst.estimatedMicroUsd = addMicro(dst.estimatedMicroUsd, src.estimatedMicroUsd)
  dst.unknownCount += src.unknownCount
  dst.calls += src.calls
  dst.promptTokens += src.promptTokens
  dst.completionTokens += src.completionTokens

proc costFromAccounting*(
    kind, microUsd: string;
    calls = 1;
    promptTokens = 0;
    completionTokens = 0
): CostBucket =
  ## Separate observed / estimated / unknown — unknown is never zeroed away.
  result = emptyCostBucket()
  result.calls = calls
  result.promptTokens = promptTokens
  result.completionTokens = completionTokens
  let k = kind.strip().toLowerAscii()
  let m = if microUsd.strip().len > 0: microUsd.strip() else: "0"
  case k
  of "reported", "observed":
    result.observedMicroUsd = m
  of "estimated":
    result.estimatedMicroUsd = m
  of "unknown":
    result.unknownCount = max(1, calls)
  else:
    if m == "unknown" or m.len == 0:
      result.unknownCount = max(1, calls)
    else:
      result.estimatedMicroUsd = m

proc costBucketToJson*(c: CostBucket): JsonNode =
  %*{
    "observed_microusd": c.observedMicroUsd,
    "estimated_microusd": c.estimatedMicroUsd,
    "unknown_count": c.unknownCount,
    "calls": c.calls,
    "prompt_tokens": c.promptTokens,
    "completion_tokens": c.completionTokens
  }

proc costBucketFromJson*(node: JsonNode; path = "cost"): CostBucket =
  if node.isNil or node.kind != JObject:
    return emptyCostBucket()
  rejectUnknownKeys(node, CostBucketAllowed, path)
  result.observedMicroUsd = node{"observed_microusd"}.getStr("0")
  result.estimatedMicroUsd = node{"estimated_microusd"}.getStr("0")
  result.unknownCount = node{"unknown_count"}.getInt(0)
  result.calls = node{"calls"}.getInt(0)
  result.promptTokens = node{"prompt_tokens"}.getInt(0)
  result.completionTokens = node{"completion_tokens"}.getInt(0)

proc qualTrackToJson*(t: QualTrackMetrics): JsonNode =
  var tools = newJArray()
  for x in t.toolCalls: tools.add(x)
  var diffs = newJArray()
  for d in t.diffs: diffs.add(%d)
  var checks = newJArray()
  for c in t.checks: checks.add(c)
  var errors = newJArray()
  for e in t.errors: errors.add(%e)
  var attempts = newJArray()
  for a in t.attempts: attempts.add(a)
  var envelopes = newJArray()
  for e in t.envelopes: envelopes.add(e)
  var scopes = newJArray()
  for s in t.sessionScopes: scopes.add(%s)
  result = %*{
    "track_id": t.trackId,
    "mode": t.mode,
    "oracle_pass": t.oraclePass,
    "independently_verified": t.independentlyVerified,
    "first_result_kept": t.firstResultKept,
    "interventions": t.interventions,
    "resumes": t.resumes,
    "lost_work_events": t.lostWorkEvents,
    "duration_ms": t.durationMs,
    "specialist_calls": t.specialistCalls,
    "specialist_cost_attributed": t.specialistCostAttributed,
    "cost": costBucketToJson(t.cost),
    "tool_calls": tools,
    "diffs": diffs,
    "checks": checks,
    "errors": errors,
    "attempts": attempts,
    "envelopes": envelopes,
    "session_scopes": scopes,
    "stop_reason": t.stopReason,
    "notes": t.notes
  }

proc qualTrackFromJson*(node: JsonNode; path = "track"): QualTrackMetrics =
  requireObject(node, path)
  rejectUnknownKeys(node, QualTrackAllowed, path)
  for req in QualTrackRequired:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "race_receipt")
  result.trackId = requireTrimmedId(node, "track_id", path)
  result.mode = requireNonEmptyString(node, "mode", path)
  result.oraclePass = node{"oracle_pass"}.getBool(false)
  result.independentlyVerified = node{"independently_verified"}.getBool(false)
  result.firstResultKept = node{"first_result_kept"}.getBool(true)
  result.interventions = node{"interventions"}.getInt(0)
  result.resumes = node{"resumes"}.getInt(0)
  result.lostWorkEvents = node{"lost_work_events"}.getInt(0)
  result.durationMs = node{"duration_ms"}.getBiggestInt(0)
  result.specialistCalls = node{"specialist_calls"}.getInt(0)
  result.specialistCostAttributed = node{"specialist_cost_attributed"}.getBool(false)
  if node.hasKey("cost"):
    result.cost = costBucketFromJson(node["cost"], path & ".cost")
  else:
    result.cost = emptyCostBucket()
  if node{"tool_calls"}.kind == JArray:
    for t in node["tool_calls"]: result.toolCalls.add(t)
  if node{"diffs"}.kind == JArray:
    for d in node["diffs"]: result.diffs.add(d.getStr)
  if node{"checks"}.kind == JArray:
    for c in node["checks"]: result.checks.add(c)
  if node{"errors"}.kind == JArray:
    for e in node["errors"]: result.errors.add(e.getStr)
  if node{"attempts"}.kind == JArray:
    for a in node["attempts"]: result.attempts.add(a)
  if node{"envelopes"}.kind == JArray:
    for e in node["envelopes"]: result.envelopes.add(e)
  if node{"session_scopes"}.kind == JArray:
    for s in node["session_scopes"]: result.sessionScopes.add(s.getStr)
  result.stopReason = node{"stop_reason"}.getStr("")
  result.notes = node{"notes"}.getStr("")

proc raceReceiptToJson*(r: RaceReceipt): JsonNode =
  var cmds = newJArray()
  for c in r.commandIds: cmds.add(%c)
  var attempts = newJArray()
  for a in r.attemptIds: attempts.add(%a)
  var envs = newJArray()
  for e in r.envelopeIds: envs.add(%e)
  var tracks = newJArray()
  for t in r.tracks: tracks.add(qualTrackToJson(t))
  result = %*{
    "schema": (if r.schema.len > 0: r.schema else: RaceReceiptSchema),
    "receipt_id": r.receiptId,
    "recipe_id": r.recipeId,
    "recipe_version": r.recipeVersion,
    "project_id": r.projectId,
    "run_id": r.runId,
    "command_ids": cmds,
    "attempt_ids": attempts,
    "envelope_ids": envs,
    "tracks": tracks,
    "comparison_scope": r.comparisonScope,
    "simulated_provider": r.simulatedProvider,
    "side_effects_on_replay": r.sideEffectsOnReplay,
    "fingerprint": r.fingerprint,
    "provenance": r.provenance
  }

proc raceReceiptFromJson*(node: JsonNode; path = "race_receipt"): RaceReceipt =
  requireObject(node, path)
  rejectUnknownKeys(node, RaceReceiptAllowed, path)
  for req in RaceReceiptRequired:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "race_receipt")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, RaceReceiptSchema)
  result.receiptId = requireTrimmedId(node, "receipt_id", path)
  result.recipeId = requireTrimmedId(node, "recipe_id", path)
  result.recipeVersion = int(requireIntField(node, "recipe_version", path, minVal = 1))
  result.projectId = node{"project_id"}.getStr("")
  result.runId = node{"run_id"}.getStr("")
  if node{"command_ids"}.kind == JArray:
    for c in node["command_ids"]: result.commandIds.add(c.getStr)
  if node{"attempt_ids"}.kind == JArray:
    for a in node["attempt_ids"]: result.attemptIds.add(a.getStr)
  if node{"envelope_ids"}.kind == JArray:
    for e in node["envelope_ids"]: result.envelopeIds.add(e.getStr)
  requireField(node, "tracks", {JArray}, path)
  for idx, t in node["tracks"].getElems:
    result.tracks.add(qualTrackFromJson(t, path & ".tracks[" & $idx & "]"))
  result.comparisonScope = node{"comparison_scope"}.getStr("")
  result.simulatedProvider = node{"simulated_provider"}.getBool(true)
  result.sideEffectsOnReplay = node{"side_effects_on_replay"}.getBool(false)
  result.fingerprint = node{"fingerprint"}.getStr("")
  result.provenance = node{"provenance"}.getStr("")

proc raceReceiptFingerprint*(r: RaceReceipt): string =
  var copy = r
  copy.fingerprint = ""
  sha256Hex(canonicalJson(raceReceiptToJson(copy)))

proc validateRaceReceipt*(r: RaceReceipt; path = "race_receipt") =
  acceptSchema(r.schema, RaceReceiptSchema)
  if r.receiptId.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".receipt_id required", phase = "race_receipt")
  if r.recipeId.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".recipe_id required", phase = "race_receipt")
  if r.recipeVersion < 1:
    raise newFactoryError(fecValidationFailed,
      path & ".recipe_version must be >= 1", phase = "race_receipt")
  if r.tracks.len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".tracks must be non-empty", phase = "race_receipt")
  if r.sideEffectsOnReplay:
    raise newFactoryError(fecValidationFailed,
      path & ".side_effects_on_replay must be false (trace replay is inert)",
      phase = "race_receipt")
