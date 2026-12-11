## Strict outer JSON for profiled plan/revision responses. Reuse the existing
## RevisionProposal codec and domain DAG validator; this is not a second plan.
import std/[json, strutils]
import ./[validate, errors, command_cases, canonical]

proc parseProfiledPlanObject*(raw: string): JsonNode =
  ## A single JSON object, optionally wrapped in a single JSON code fence.
  ## No silent first-object selection, duplicate keys, or discarded prose.
  var body = raw.strip()
  if body.startsWith("```"):
    let newline = body.find('\n')
    if newline < 0 or body[0 ..< newline].strip().toLowerAscii notin ["```", "```json"] or
        not body.endsWith("```"):
      raise newFactoryError(fecInvalidJson, "invalid plan result fence", phase = "planning")
    body = body[newline + 1 ..< body.len - 3].strip()
  result = parseJsonStrict(body)
  requireObject(result, "plan result")

proc collectCheckArray(arrays: var seq[JsonNode]; owner: JsonNode; field: string) =
  if not owner.isNil and owner.kind == JObject:
    let a = owner{field}
    if not a.isNil and a.kind == JArray: arrays.add(a)

proc normalizePlanWire*(wire: JsonNode; prior: seq[string] = @[]): JsonNode =
  ## Lossless wire adapter only. No repair of malformed or missing expectations.
  ## Retain existing token identity for equivalent objects, particularly revisions.
  if wire.isNil or wire.kind != JObject: return wire
  result = wire.copy()
  var arrays: seq[JsonNode]
  collectCheckArray(arrays, result, "final_criteria")
  collectCheckArray(arrays, result{"objective_contract"}, "checks")
  collectCheckArray(arrays, result{"mandate_sketch", "objective_contract"}, "checks")
  for step in result{"steps"}.getElems:
    for field in ["criteria", "postconditions"]: collectCheckArray(arrays, step, field)
  for change in ["added", "modified"]:
    for step in result{"plan_delta", change}.getElems:
      for field in ["criteria", "postconditions"]: collectCheckArray(arrays, step, field)
  var known = prior
  for a in arrays:
    for item in a:
      if item.kind == JString and isCommandCase(item.getStr): known.add(item.getStr)
  for a in arrays:
    for i in 0 ..< a.len:
      let item = a[i]
      if item.kind != JObject: continue
      var token = CommandCasePrefix & canonicalJson(item)
      let parsed = parseCommandCase(token)
      if not parsed.ok:
        raise newFactoryError(fecValidationFailed, "invalid command_case object: " & parsed.reason,
                              phase = "planning")
      for old in known:
        if isCommandCase(old):
          let previous = parseCommandCase(old)
          if previous.ok and canonicalJson(previous.payload) == canonicalJson(parsed.payload):
            token = old
            break
      a.elems[i] = %token
