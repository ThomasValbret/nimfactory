## Strict outer JSON for profiled plan/revision responses. Reuse the existing
## RevisionProposal codec and domain DAG validator; this is not a second plan.
import std/[json, strutils]
import ./[validate, errors]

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
