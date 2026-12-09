## Direct routes share the same catalogue; no SDK import, no second broker.
import std/[json, strutils]
import ../contracts/[ports, agent_contract_v1, agent_catalog_v1]
import ./profile_catalog
import ./profile_lock
import ../context/assembler

const DirectProfileVersionV1* = "1.1.0"

proc directProfileForRoleV1*(role: string): string =
  case role.strip.toLowerAscii
  of "planner", "ask": "planner"
  of "reviser", "revise": "reviser"
  else: "direct"

proc directInputEstimateV1*(req: BrokerRequest): int =
  # Same deterministic heuristic used by the existing Factory context assembler.
  # Include fixed framing allowance; never claim an exact provider token count.
  estimateTokens(req.systemPrompt) + estimateTokens(req.userPrompt) + 32

proc validateDirectRequestV1*(req: BrokerRequest): tuple[ok: bool, reason: string, receipt: JsonNode] =
  result.receipt = %*{"schema": "nimfactory.direct-profile-admission/1.0",
    "admitted": false, "homologated": false, "broker_invoked": false,
    "input_estimate": directInputEstimateV1(req), "input_accounting": "estimated"}
  template refuse(msg: string) =
    result.reason = msg
    result.receipt["reason"] = %result.reason
    return
  var c: AgentCompositionV1
  try:
    if req.directComposition.isNil: refuse("direct_composition_missing")
    c = parseAgentCompositionV1($req.directComposition)
  except CatchableError as e:
    refuse("invalid_direct_composition: " & e.msg)
  result.receipt["profile_id"] = %c.profileId
  result.receipt["profile_version"] = %c.profileVersion
  if c.profileId notin ["direct", "planner", "reviser"]:
    refuse("not_a_direct_route")
  let p = previewBuiltinAgentCompositionV1(c)
  if not p.envelopeCompatible or not p.routeCandidate: refuse(p.reason)
  if c.executionMode != "direct" or c.limits.maxInferences != 1 or c.limits.maxToolCalls != 0:
    refuse("direct_execution_shape_mismatch")
  if req.messages.len > 0 or (not req.toolsSchema.isNil and req.toolsSchema.kind != JNull):
    refuse("direct_route_cannot_have_tools_or_alternate_messages")
  if c.capabilities.len != 1 or not c.capabilities[0].required or
      c.capabilities[0].id != (if c.profileId == "direct": "model.text" else: "model.structured"):
    refuse("direct_capability_shape_mismatch")
  if req.attemptId != c.instanceId or req.budgetScope != c.budgetScope:
    refuse("direct_identity_mismatch")
  if req.binding.maxTokens != c.limits.maxOutputTokens or req.options.maxRetries != 0 or
      int64(req.options.timeoutMs) != c.limits.timeoutMs:
    refuse("direct_request_limits_mismatch")
  if req.options.forceJson != (c.profileId != "direct"):
    refuse("direct_result_mode_mismatch")
  if directInputEstimateV1(req) > c.limits.maxInputTokens:
    refuse("direct_input_budget_exceeded")
  result.receipt["composition"] = agentCompositionToJsonV1(c)
  result.receipt["catalog_fingerprint"] = %p.catalogFingerprint
  result.receipt["profile_fingerprint"] = %p.profileFingerprint
  let compatibility = checkProfileCompatibilityV1(c, p.catalogFingerprint, p.profileFingerprint)
  result.receipt["compatibility_lock"] = compatibility.receipt
  if not compatibility.ok: refuse(compatibility.reason)
  result.receipt["admitted"] = %true
  result.receipt["reason"] = %"direct_envelope_admitted_pending_qualification"
  result.receipt["result_validation"] = %"downstream_domain_parser"
  result.ok = true

proc prepareDirectRequestV1*(req: var BrokerRequest; profileId, mandateRef: string):
    tuple[ok: bool, reason: string, receipt: JsonNode] =
  let found = lookupBuiltinAgentProfileV1(profileId, DirectProfileVersionV1)
  if not found.found or profileId notin ["direct", "planner", "reviser"]:
    return (false, "profile_not_found", %*{"schema": "nimfactory.direct-profile-admission/1.0",
      "admitted": false, "homologated": false, "broker_invoked": false, "reason": "profile_not_found"})
  let p = found.entry.profile
  var c = AgentCompositionV1(profileId: p.id, profileVersion: p.version,
    instanceId: req.attemptId, mandateRef: mandateRef, budgetScope: req.budgetScope,
    executionMode: p.executionMode, lifecycle: p.lifecycle, resultSchema: p.resultSchema,
    capabilities: p.requiredCapabilities, allowedEffects: {}, limits: p.limits)
  # Requested output is explicit; reject exceeding the profile, never silently clamp.
  c.limits.maxOutputTokens = req.binding.maxTokens
  req.options.maxRetries = 0
  req.options.timeoutMs = int(c.limits.timeoutMs)
  req.options.forceJson = profileId != "direct"
  req.directComposition = agentCompositionToJsonV1(c)
  validateDirectRequestV1(req)
