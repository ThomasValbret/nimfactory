## Candidate mapping for the pinned SDK adapter. No tool registration or
## provider calls: P2.1f.3 will enforce actual admission at execution.
import std/[json, strutils, sequtils]
import ../../contracts/[agent_catalog_v1, agent_contract_v1, agent_capabilities, ids, ports, context]
import ../../agents/[profile_catalog, profile_lock]

proc proposedBinding(route, capability: string): string =
  case capability
  of "model.text":
    if route == "direct": return "BrokerPort.text"
    if route in ["coder.edit", "coder.create", "coder.verify", "specialist.ro"]:
      return "AgentBuilderPort.text"
  of "model.structured":
    if route in ["planner", "reviser"]: return "BrokerPort.structured"
  of "file.search":
    if route in ["coder.edit", "coder.create", "coder.verify", "specialist.ro"]:
      return "workSearch"
  of "file.read":
    if route in ["coder.edit", "coder.create", "coder.verify", "specialist.ro"]:
      return "workRead"
  of "file.edit":
    if route in ["coder.edit", "coder.create", "coder.verify"]: return "workEdit"
  of "file.create":
    if route == "coder.create": return "workCreate"
  of "machine.command":
    if route == "coder.verify": return "workCommand"
  of "memory.project.read":
    if route in ["coder.edit", "coder.create", "coder.verify", "specialist.ro"]:
      return "Factory.projectKnowledge/SDK.ContextContributor"
  of "skill.select":
    if route in ["coder.edit", "coder.create", "coder.verify", "specialist.ro"]:
      return "Factory.skillResolution/SDK.ContextContributor"
  else: discard
  ""

proc projectProfileBindingsV1*(composition: AgentCompositionV1): JsonNode =
  ## Inventory of candidate translations for this exact composition.
  ## No current availability, security or qualification claim is made.
  let preview = previewBuiltinAgentCompositionV1(composition)
  result = agentCatalogPreviewToJsonV1(preview)
  result["schema"] = %"nimfactory.agent-binding-preview/1.0"
  result["bindings"] = newJArray()
  result["unmapped_required"] = newJArray()
  result["unmapped_optional"] = newJArray()
  result["all_required_mapped"] = %false
  if not preview.envelopeCompatible or not preview.routeCandidate: return
  # Canonicalize request order through the existing composition codec.
  let request = parseAgentCompositionV1($agentCompositionToJsonV1(composition))
  for cap in request.capabilities:
    let binding = proposedBinding(preview.entry.route, cap.id)
    if binding.len > 0:
      result["bindings"].add(%*{"id": cap.id, "version": cap.version,
        "required": cap.required, "binding_candidate": binding})
    elif cap.required: result["unmapped_required"].add(%cap.id)
    else: result["unmapped_optional"].add(%cap.id)
  result["all_required_mapped"] = %(result["unmapped_required"].len == 0)

type NativeProfileAdmissionV1* = object
  ok*, profiled*: bool
  reason*: string
  limits*: AgentEnvelopeLimitsV1
  toolNames*: seq[string]
  receipt*: JsonNode

proc admitNativeProfileV1*(spec: AgentSpec; actual: CapabilityResolution): NativeProfileAdmissionV1 =
  ## The native resolver remains the authority for actual tool metadata and
  ## prerequisites. This is the additional catalogue envelope check.
  result.receipt = %*{"schema": "nimfactory.native-profile-admission/1.0",
    "admitted": false, "profiled": false, "homologated": false,
    "profile_id": spec.profileId, "profile_version": spec.profileVersion,
    "instance_id": spec.instanceId, "reason": "unprofiled_custom_agent"}
  template refuse(reasonText: string) =
    result.reason = reasonText
    result.receipt["reason"] = %result.reason
    return
  if spec.profileId.len == 0 and spec.profileVersion.len == 0 and spec.instanceId.len == 0:
    # Preserve the library-facing custom-tool port, not a production route.
    # An explicit limit must never be silently ignored.
    if ProfileLockEnabledV1: refuse("profile_lock_unprofiled_agent")
    if spec.limits.maxToolCalls != 0: refuse("unprofiled_tool_limit_unsupported")
    result.ok = true
    result.reason = "unprofiled_custom_agent"
    return
  result.profiled = true
  result.receipt["profiled"] = %true
  let found = lookupBuiltinAgentProfileV1(spec.profileId, spec.profileVersion)
  if not found.found: refuse("profile_not_found")
  let p = found.entry.profile
  if found.entry.state != "route_candidate" or found.entry.route notin
      ["coder.edit", "coder.create", "coder.verify", "specialist.ro"]:
    refuse("native_route_unavailable")
  if spec.instanceId.strip.len == 0 or ($spec.mandate).strip.len == 0 or spec.budgetScope.strip.len == 0:
    refuse("profile_identity_or_mandate_missing")
  if not spec.capabilityPolicy.restricted:
    refuse("unrestricted_profile_policy")
  if not actual.ok: refuse("native_resolution_failed")
  let maxOut =
    if spec.limits.maxTokens > 0 and spec.binding.maxTokens > 0:
      min(spec.limits.maxTokens, spec.binding.maxTokens)
    elif spec.limits.maxTokens > 0: spec.limits.maxTokens
    else: spec.binding.maxTokens
  if maxOut <= 0 or spec.limits.maxSteps <= 0 or spec.limits.timeoutMs <= 0:
    refuse("explicit_limits_required")
  let reserve = max(512, max(spec.context.outputReserveTokens, maxOut))
  let inputLimit = if spec.context.maxInputTokens > 0: spec.context.maxInputTokens - reserve else: p.limits.maxInputTokens
  var composition = AgentCompositionV1(profileId: p.id, profileVersion: p.version,
    instanceId: spec.instanceId, mandateRef: $spec.mandate, budgetScope: spec.budgetScope,
    executionMode: p.executionMode, lifecycle: p.lifecycle, resultSchema: p.resultSchema,
    allowedEffects: spec.capabilityPolicy.allowedEffects, limits: p.limits)
  composition.limits.maxInferences = spec.limits.maxSteps
  if spec.limits.maxToolCalls < 0: refuse("invalid_tool_call_limit")
  if spec.limits.maxToolCalls > 0:
    composition.limits.maxToolCalls = spec.limits.maxToolCalls
  composition.limits.maxInputTokens = inputLimit
  composition.limits.maxOutputTokens = maxOut
  composition.limits.timeoutMs = spec.limits.timeoutMs
  composition.capabilities.add(CapabilityRequest(id: "model.text", version: "1", required: true))
  let allowed = p.requiredCapabilities & p.optionalCapabilities
  for d in actual.decisions:
    if not d.admitted or d.descriptor.kind != ckTool: continue
    let name = d.request.id["tool:".len .. ^1]
    var logical = ""
    for cap in allowed:
      if proposedBinding(found.entry.route, cap.id) == name:
        logical = cap.id
        break
    if logical.len == 0: refuse("native_tool_outside_profile: " & name)
    if (d.descriptor.effects - spec.capabilityPolicy.allowedEffects) != {}:
      refuse("native_effect_outside_profile: " & name)
    result.toolNames.add(name)
    composition.capabilities.add(CapabilityRequest(id: logical, version: "1", required: d.request.required))
  # Context contributions are optional unless the native resolver required a
  # particular skill. No tools are added because of a logical declaration.
  # The same eligibility as knowledgeContributors; a mere fragment is not a memory binding.
  if spec.knowledgeFragments.anyIt(it.kind == fkMemory and it.content.len > 0 and ($it.contentRef).len > 0):
    composition.capabilities.add(CapabilityRequest(id: "memory.project.read", version: "1"))
  var skillSelected = false
  var skillRequired = false
  for d in actual.decisions:
    if d.admitted and d.descriptor.kind == ckSkill:
      skillSelected = true
      skillRequired = skillRequired or d.request.required
  if skillSelected:
    composition.capabilities.add(CapabilityRequest(id: "skill.select", version: "1", required: skillRequired))
  let denied = admitAgentCompositionV1(p, composition)
  if denied.len > 0: refuse(denied)
  let projection = projectProfileBindingsV1(composition)
  if not projection{"all_required_mapped"}.getBool: refuse("required_binding_unmapped")
  result.limits = composition.limits
  result.receipt["composition"] = agentCompositionToJsonV1(composition)
  result.receipt["catalog_fingerprint"] = projection["catalog_fingerprint"]
  result.receipt["profile_fingerprint"] = projection["profile_fingerprint"]
  result.receipt["native_tools"] = %result.toolNames
  let compatibility = checkProfileCompatibilityV1(composition,
    projection["catalog_fingerprint"].getStr, projection["profile_fingerprint"].getStr)
  result.receipt["compatibility_lock"] = compatibility.receipt
  if not compatibility.ok: refuse(compatibility.reason)
  result.receipt["admitted"] = %true
  result.receipt["reason"] = %"native_envelope_admitted_pending_qualification"
  result.ok = true
  result.reason = "native_envelope_admitted_pending_qualification"
