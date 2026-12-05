## Declarative metadata only. Executable bindings remain in the adapter/SDK.
import std/[algorithm, json, strutils, tables]
import ./canonical

const CapabilityReceiptSchema* = "nimfactory.agent-capability-resolution/0.1"

type
  CapabilityKind* = enum
    ckTool, ckSkill, ckProvider, ckModality, ckAgent
  CapabilityEffect* = enum
    ceRead, ceWrite, ceExecute, ceNetwork, ceDangerous
  CapabilityDescriptor* = object
    id*, version*, origin*, revision*, scope*: string
    kind*: CapabilityKind
    effects*: set[CapabilityEffect]
    prerequisites*: seq[string]
    available*: bool
    unavailableReason*: string
  CapabilityRequest* = object
    id*: string
    required*: bool
    version*: string ## empty = host version; nonempty = exact match
  CapabilityPolicy* = object
    restricted*: bool
    allowedEffects*: set[CapabilityEffect]
  CapabilityDecision* = object
    request*: CapabilityRequest
    descriptor*: CapabilityDescriptor
    admitted*: bool
    reason*: string
  CapabilityResolution* = object
    ok*: bool
    degraded*: bool
    decisions*: seq[CapabilityDecision]

proc resolveCapabilities*(catalog: openArray[CapabilityDescriptor];
    requests: openArray[CapabilityRequest]; policy: CapabilityPolicy): CapabilityResolution =
  ## No prerequisite is granted implicitly. Dependencies must themselves have
  ## been explicitly requested and admitted. Cycles cannot bootstrap authority.
  var byId = initTable[string, CapabilityDescriptor]()
  var ambiguous: seq[string] = @[]
  for cap in catalog:
    if cap.id in byId:
      ambiguous.add(cap.id)
    else:
      byId[cap.id] = cap
  var wanted = initTable[string, CapabilityRequest]()
  var conflicts: seq[string] = @[]
  for req in requests:
    if req.id in wanted:
      var previous = wanted[req.id]
      previous.required = previous.required or req.required
      if previous.version.len > 0 and req.version.len > 0 and previous.version != req.version:
        conflicts.add(req.id)
        if req.version < previous.version: previous.version = req.version
      elif previous.version.len == 0:
        previous.version = req.version
      wanted[req.id] = previous
    else:
      wanted[req.id] = req
  var ids: seq[string] = @[]
  for id in wanted.keys: ids.add(id)
  ids.sort()
  var accepted: seq[string] = @[]
  for id in ids:
    let req = wanted[id]
    var decision = CapabilityDecision(request: req)
    if id.startsWith("skill:"): decision.descriptor.kind = ckSkill
    elif id.startsWith("provider:"): decision.descriptor.kind = ckProvider
    elif id.startsWith("modality:"): decision.descriptor.kind = ckModality
    elif id.startsWith("agent:"): decision.descriptor.kind = ckAgent
    if id in conflicts:
      decision.reason = "conflicting_versions"
    elif id.len == 0 or id != id.strip():
      decision.reason = "invalid_capability_id"
    elif id in ambiguous:
      decision.reason = "ambiguous_binding"
    elif id notin byId:
      decision.reason = "binding_missing"
    else:
      decision.descriptor = byId[id]
      let cap = decision.descriptor
      if not cap.available:
        decision.reason = if cap.unavailableReason.len > 0: cap.unavailableReason else: "unavailable"
      elif req.version.len > 0 and req.version != cap.version:
        decision.reason = "version_mismatch"
      elif policy.restricted and (cap.effects - policy.allowedEffects) != {}:
        decision.reason = "effect_not_authorized"
      else:
        decision.reason = "prerequisite_pending"
    result.decisions.add(decision)
  var progress = true
  while progress:
    progress = false
    for decision in result.decisions.mitems:
      if decision.reason != "prerequisite_pending": continue
      var ready = true
      for dep in decision.descriptor.prerequisites:
        if dep notin accepted:
          ready = false
          break
      if ready:
        decision.admitted = true
        decision.reason = "admitted"
        accepted.add(decision.request.id)
        progress = true
  result.ok = true
  for decision in result.decisions.mitems:
    if decision.reason == "prerequisite_pending":
      decision.reason = "prerequisite_not_admitted"
    if not decision.admitted:
      if decision.request.required: result.ok = false
      else: result.degraded = true

proc capabilityResolutionToJson*(r: CapabilityResolution): JsonNode =
  var decisions = newJArray()
  for d in r.decisions:
    var effects = newJArray()
    for e in d.descriptor.effects: effects.add(%($e))
    decisions.add(%*{"id": d.request.id, "required": d.request.required,
      "requested_version": d.request.version, "admitted": d.admitted,
      "reason": d.reason, "kind": $d.descriptor.kind,
      "version": d.descriptor.version, "origin": d.descriptor.origin,
      "revision": d.descriptor.revision, "scope": d.descriptor.scope,
      "effects": effects, "prerequisites": d.descriptor.prerequisites})
  result = %*{"schema": CapabilityReceiptSchema, "ok": r.ok,
    "degraded": r.degraded, "decisions": decisions}

proc sealCapabilityReceipt*(node: JsonNode): JsonNode =
  result = node.copy()
  if result.hasKey("fingerprint"): result.delete("fingerprint")
  result["fingerprint"] = %sha256Hex(canonicalJson(result))

proc candidateWriteAllowed*(path: string; allowed, excluded: openArray[string]): bool =
  ## Additional host-side check. The SDK still validates actual filesystem
  ## identity, path confinement, revisions and symlinks.
  let rel = path.replace('\\', '/')
  if rel.len == 0 or rel != rel.strip() or rel.startsWith("/") or
      ':' in rel or '\0' in rel:
    return false
  for component in rel.split('/'):
    if component.len == 0 or component in [".", ".."]:
      return false
  for ex in excluded:
    let e = ex.strip().replace('\\', '/').strip(chars = {'/'})
    if e.len > 0 and (rel == e or rel.startsWith(e & "/")):
      return false
  if allowed.len == 0: return true
  for a in allowed:
    let p = a.strip().replace('\\', '/').strip(chars = {'/'})
    if p.len > 0 and (rel == p or rel.startsWith(p & "/")):
      return true
  false
