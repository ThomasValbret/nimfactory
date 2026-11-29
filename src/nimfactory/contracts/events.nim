## Normative v0.2 versioned RunEvent schema and normalization helpers.
## Pure contract module (zero SDK, SQLite, or HTTP imports).

import std/[json, strutils, times]
import ./errors
import ./validate

const
  EventSchema* = "nimfactory.event/0.2"
  EventRequiredFields = ["schema", "seq", "run_id", "kind", "ts"]
  EventAllowedFields* = [
    "schema", "seq", "run_id", "kind", "ts",
    "project_id", "command_id", "step_id", "plan_version",
    "epoch", "attempt_id", "payload"
  ]

type
  RunEvent* = object
    schema*: string
    seq*: int64
    runId*: string
    kind*: string
    ts*: string
    projectId*: string
    commandId*: string
    stepId*: string
    planVersion*: int
    hasPlanVersion*: bool
    epoch*: int
    hasEpoch*: bool
    attemptId*: string
    payload*: JsonNode

proc utcIsoNow*(): string =
  now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc isDigitsSlice(s: string; startIdx, endIdx: int): bool =
  if startIdx < 0 or endIdx > s.len or startIdx >= endIdx:
    return false
  for i in startIdx ..< endIdx:
    if s[i] notin {'0'..'9'}:
      return false
  true

proc isValidUtcIso8601*(ts: string): bool =
  if ts.len < 20 or ts != ts.strip():
    return false
  if ts[4] != '-' or ts[7] != '-' or ts[10] != 'T' or ts[13] != ':' or ts[16] != ':':
    return false
  if not isDigitsSlice(ts, 0, 4) or not isDigitsSlice(ts, 5, 7) or
     not isDigitsSlice(ts, 8, 10) or not isDigitsSlice(ts, 11, 13) or
     not isDigitsSlice(ts, 14, 16) or not isDigitsSlice(ts, 17, 19):
    return false
  let month = parseInt(ts[5..6])
  let day = parseInt(ts[8..9])
  let hour = parseInt(ts[11..12])
  let minute = parseInt(ts[14..15])
  let second = parseInt(ts[17..18])
  if month < 1 or month > 12 or day < 1 or day > 31 or
     hour < 0 or hour > 23 or minute < 0 or minute > 59 or
     second < 0 or second > 60:
    return false
  var idx = 19
  if idx < ts.len and ts[idx] == '.':
    inc idx
    let fracStart = idx
    while idx < ts.len and ts[idx] in {'0'..'9'}:
      inc idx
    if idx == fracStart:
      return false
  let tail = ts[idx .. ^1]
  tail == "Z" or tail == "+00:00" or tail == "-00:00"

proc runEventToJson*(e: RunEvent): JsonNode =
  result = %*{
    "schema": (if e.schema.len > 0: e.schema else: EventSchema),
    "seq": e.seq,
    "run_id": e.runId,
    "kind": e.kind,
    "ts": (if isValidUtcIso8601(e.ts): e.ts else: utcIsoNow())
  }
  if e.projectId.len > 0:
    result["project_id"] = %e.projectId
  if e.commandId.len > 0:
    result["command_id"] = %e.commandId
  if e.stepId.len > 0:
    result["step_id"] = %e.stepId
  if e.hasPlanVersion:
    result["plan_version"] = %e.planVersion
  if e.hasEpoch:
    result["epoch"] = %e.epoch
  if e.attemptId.len > 0:
    result["attempt_id"] = %e.attemptId
  if not e.payload.isNil and e.payload.kind == JObject:
    result["payload"] = e.payload

proc runEventFromJson*(node: JsonNode): RunEvent =
  requireObject(node, "event")
  rejectNonFiniteNumbers(node, "event")
  rejectUnknownKeys(node, EventAllowedFields, "event")
  for req in EventRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing event." & req, phase = "events")
  result.schema = requireTrimmedId(node, "schema", "event")
  acceptSchema(result.schema, EventSchema)
  result.seq = requireIntField(node, "seq", "event", minVal = 0)
  result.runId = requireTrimmedId(node, "run_id", "event")
  result.kind = requireTrimmedId(node, "kind", "event")
  result.ts = requireTrimmedId(node, "ts", "event")
  if not isValidUtcIso8601(result.ts):
    raise newFactoryError(fecValidationFailed,
      "event.ts must be UTC ISO-8601: " & result.ts, phase = "events")
  if node.hasKey("project_id"):
    result.projectId = requireTrimmedId(node, "project_id", "event")
  if node.hasKey("command_id"):
    result.commandId = requireTrimmedId(node, "command_id", "event")
  if node.hasKey("step_id"):
    result.stepId = requireTrimmedId(node, "step_id", "event")
  if node.hasKey("plan_version"):
    result.planVersion = int(requireIntField(node, "plan_version", "event", minVal = 0))
    result.hasPlanVersion = true
  if node.hasKey("epoch"):
    result.epoch = int(requireIntField(node, "epoch", "event", minVal = 0))
    result.hasEpoch = true
  if node.hasKey("attempt_id"):
    result.attemptId = requireTrimmedId(node, "attempt_id", "event")
  if node.hasKey("payload"):
    requireObject(node["payload"], "event.payload")
    result.payload = node["payload"]
  else:
    result.payload = newJObject()

proc runEventFromJsonStrict*(raw: string): RunEvent =
  runEventFromJson(parseJsonStrict(raw))

proc normalizeRunEvent*(runId: string; seqNo: int64; raw: JsonNode): JsonNode =
  ## Normalize any raw or legacy event node into a valid nimfactory.event/0.2 JSON object.
  let rawObj =
    if not raw.isNil and raw.kind == JObject: raw
    else: newJObject()
  let rid =
    if runId.strip().len > 0: runId.strip()
    elif rawObj.hasKey("run_id") and rawObj["run_id"].kind == JString and rawObj["run_id"].getStr("").strip().len > 0:
      rawObj["run_id"].getStr("").strip()
    else: "unknown"
  let seqVal =
    if seqNo >= 0: seqNo
    elif rawObj.hasKey("seq") and rawObj["seq"].kind == JInt and rawObj["seq"].getBiggestInt() >= 0:
      rawObj["seq"].getBiggestInt()
    else: 0'i64
  let kindVal =
    if rawObj.hasKey("kind") and rawObj["kind"].kind == JString and rawObj["kind"].getStr("").strip().len > 0:
      rawObj["kind"].getStr("").strip()
    else:
      "event"
  let tsVal =
    if rawObj.hasKey("ts") and rawObj["ts"].kind == JString and isValidUtcIso8601(rawObj["ts"].getStr("")):
      rawObj["ts"].getStr("")
    else:
      utcIsoNow()

  var payloadObj =
    if rawObj.hasKey("payload") and rawObj["payload"].kind == JObject:
      rawObj["payload"].copy()
    else:
      newJObject()

  var ev = RunEvent(
    schema: EventSchema,
    seq: seqVal,
    runId: rid,
    kind: kindVal,
    ts: tsVal
  )

  template tryLiftTrimmed(fieldName: string; dst: var string) =
    if rawObj.hasKey(fieldName):
      let node = rawObj[fieldName]
      if node.kind == JString:
        let s = node.getStr("")
        if s.strip().len > 0 and s == s.strip():
          dst = s
        elif not payloadObj.hasKey(fieldName):
          payloadObj[fieldName] = node.copy()
      elif not payloadObj.hasKey(fieldName):
        payloadObj[fieldName] = node.copy()

  tryLiftTrimmed("project_id", ev.projectId)
  if ev.projectId.len == 0 and rid.startsWith("project:") and rid.len > 8:
    let derived = rid[8 .. ^1]
    if derived.strip().len > 0 and derived == derived.strip():
      ev.projectId = derived
  tryLiftTrimmed("command_id", ev.commandId)
  tryLiftTrimmed("step_id", ev.stepId)
  tryLiftTrimmed("attempt_id", ev.attemptId)

  if rawObj.hasKey("plan_version"):
    let node = rawObj["plan_version"]
    if node.kind == JInt and node.getBiggestInt() >= 0 and node.getBiggestInt() <= high(int).int64:
      ev.planVersion = int(node.getBiggestInt())
      ev.hasPlanVersion = true
    elif not payloadObj.hasKey("plan_version"):
      payloadObj["plan_version"] = node.copy()

  if rawObj.hasKey("epoch"):
    let node = rawObj["epoch"]
    if node.kind == JInt and node.getBiggestInt() >= 0 and node.getBiggestInt() <= high(int).int64:
      ev.epoch = int(node.getBiggestInt())
      ev.hasEpoch = true
    elif not payloadObj.hasKey("epoch"):
      payloadObj["epoch"] = node.copy()

  for k, v in rawObj.pairs:
    if k in EventAllowedFields:
      continue
    if k == "ts" and v.kind == JString and v.getStr("") == tsVal:
      continue
    if not payloadObj.hasKey(k):
      payloadObj[k] = v.copy()

  if payloadObj.len > 0 or (rawObj.hasKey("payload") and rawObj["payload"].kind == JObject):
    ev.payload = payloadObj
  else:
    ev.payload = nil

  result = runEventToJson(ev)
