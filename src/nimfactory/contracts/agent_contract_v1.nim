## Consumer contract: no SDK types, transport, executable tools or scheduling.
## A profile is a maximum envelope; a composition request can only narrow it.
## Admission below is necessary but never sufficient for execution.
import std/[algorithm, json, strutils]
import ./[agent_capabilities, canonical, errors, validate]

const
  AgentProfileContractSchema* = "nimfactory.agent-profile/1.0"
  AgentCompositionSchema* = "nimfactory.agent-composition/1.0"
  AgentContractVersion* = "1.0"
  AgentLifecycleModes* = ["fresh", "checkpoint", "durable_session"]
  AgentExecutionModes* = ["direct", "react", "procedure", "state_machine"]
  AgentCapabilityVocabulary* = [
    "model.text", "model.structured", "model.vision", "model.audio",
    "file.search", "file.read", "file.edit", "file.create", "file.move", "file.delete",
    "workspace.inspect", "machine.command", "machine.process", "machine.desktop.observe",
    "machine.desktop.act", "browser.read", "browser.act", "browser.download", "browser.upload",
    "network.fetch", "research.search", "research.evidence",
    "document.read", "document.extract", "document.create",
    "memory.project.read", "memory.session.read", "memory.session.checkpoint",
    "memory.candidate.propose", "memory.semantic.retrieve",
    "skill.select", "skill.compose", "skill.activate", "mcp.invoke",
    "agent.delegate", "agent.message", "agent.collect",
    "reflection.critique", "reflection.compare", "reflection.repair", "reflection.plan",
    "state.transition", "state.checkpoint", "state.resume",
    "human.request", "evidence.report", "artifact.propose", "git.inspect", "git.propose"]

type
  AgentEnvelopeLimitsV1* = object
    maxInferences*, maxToolCalls*, maxInputTokens*, maxOutputTokens*: int
    maxChildDepth*, maxChildren*, maxMessages*, maxReflectionRounds*, maxTransitions*: int
    timeoutMs*: int64
  AgentProfileContractV1* = object
    id*, version*, executionMode*, lifecycle*, resultSchema*: string
    requiredCapabilities*, optionalCapabilities*: seq[CapabilityRequest]
    allowedEffects*: set[CapabilityEffect]
    limits*: AgentEnvelopeLimitsV1
  AgentCompositionV1* = object
    profileId*, profileVersion*, instanceId*, mandateRef*, budgetScope*: string
    executionMode*, lifecycle*, resultSchema*: string
    capabilities*: seq[CapabilityRequest]
    allowedEffects*: set[CapabilityEffect]
    limits*: AgentEnvelopeLimitsV1

proc invalid(msg: string) {.noreturn.} =
  raise newFactoryError(fecValidationFailed, msg, phase = "agent_contract_v1")

proc knownAgentCapability*(id: string): bool =
  id in AgentCapabilityVocabulary

proc capabilityMinimumEffects*(id: string): set[CapabilityEffect] =
  ## Lower bound only. Native descriptors can require stricter permissions.
  case id
  of "file.search", "file.read", "workspace.inspect", "document.read",
      "document.extract", "git.inspect", "machine.desktop.observe",
      "memory.project.read", "memory.session.read", "memory.semantic.retrieve":
    {ceRead}
  of "file.edit", "file.create", "document.create": {ceWrite}
  of "file.move", "file.delete": {ceWrite, ceDangerous}
  of "machine.command", "machine.process": {ceExecute}
  of "machine.desktop.act": {ceExecute, ceDangerous}
  of "browser.read", "network.fetch", "research.search": {ceNetwork, ceRead}
  of "browser.download": {ceNetwork, ceRead, ceWrite}
  of "browser.act", "browser.upload": {ceNetwork, ceDangerous}
  of "mcp.invoke": {ceDangerous} # Actual MCP binding declares its effects separately.
  else: {}

proc parseEffects(node: JsonNode): set[CapabilityEffect] =
  for effect in requireStringSeqField(node, "allowed_effects"):
    var found = false
    for e in CapabilityEffect:
      if $e == effect:
        if e in result: invalid("duplicate effect: " & effect)
        result.incl(e)
        found = true
    if not found: invalid("unknown effect: " & effect)

proc effectsJson(effects: set[CapabilityEffect]): JsonNode =
  result = newJArray()
  for e in effects: result.add(%($e))

proc parseLimits(node: JsonNode): AgentEnvelopeLimitsV1 =
  requireObject(node, "limits")
  rejectUnknownKeys(node, ["max_inferences", "max_tool_calls", "max_input_tokens",
    "max_output_tokens", "max_child_depth", "max_children", "max_messages",
    "max_reflection_rounds", "max_transitions", "timeout_ms"], "limits")
  result.maxInferences = int(requireIntField(node, "max_inferences", minVal = 1, maxVal = 100000))
  result.maxToolCalls = int(requireIntField(node, "max_tool_calls", minVal = 0, maxVal = 100000))
  result.maxInputTokens = int(requireIntField(node, "max_input_tokens", minVal = 1, maxVal = 100000000))
  result.maxOutputTokens = int(requireIntField(node, "max_output_tokens", minVal = 1, maxVal = 100000000))
  result.maxChildDepth = int(requireIntField(node, "max_child_depth", minVal = 0, maxVal = 100000))
  result.maxChildren = int(requireIntField(node, "max_children", minVal = 0, maxVal = 100000))
  result.maxMessages = int(requireIntField(node, "max_messages", minVal = 0, maxVal = 100000))
  result.maxReflectionRounds = int(requireIntField(node, "max_reflection_rounds", minVal = 0, maxVal = 100000))
  result.maxTransitions = int(requireIntField(node, "max_transitions", minVal = 0, maxVal = 100000))
  result.timeoutMs = requireIntField(node, "timeout_ms", minVal = 1, maxVal = 9007199254740991'i64)

proc limitsJson(l: AgentEnvelopeLimitsV1): JsonNode =
  %*{"max_inferences": l.maxInferences, "max_tool_calls": l.maxToolCalls,
    "max_input_tokens": l.maxInputTokens, "max_output_tokens": l.maxOutputTokens,
    "max_child_depth": l.maxChildDepth, "max_children": l.maxChildren,
    "max_messages": l.maxMessages, "max_reflection_rounds": l.maxReflectionRounds,
    "max_transitions": l.maxTransitions, "timeout_ms": l.timeoutMs}

proc parseCapabilities(node: JsonNode; field: string): seq[CapabilityRequest] =
  requireField(node, field, {JArray})
  for item in node[field]:
    requireObject(item, field)
    rejectUnknownKeys(item, ["id", "version", "required"], field)
    let id = requireTrimmedId(item, "id")
    if not knownAgentCapability(id): invalid("unknown logical capability: " & id)
    for existing in result:
      if existing.id == id: invalid("duplicate capability: " & id)
    let version = requireTrimmedId(item, "version")
    if version != "1": invalid("unsupported capability version: " & id & "/" & version)
    result.add(CapabilityRequest(id: id,
      version: version, required: requireBoolField(item, "required")))
  result.sort(proc(a, b: CapabilityRequest): int = cmp(a.id, b.id))

proc capabilityJson(caps: seq[CapabilityRequest]): JsonNode =
  var sorted: seq[CapabilityRequest] = @[]
  for c in caps: sorted.add(c)
  sorted.sort(proc(a,b: CapabilityRequest): int = cmp(a.id,b.id))
  result = newJArray()
  for c in sorted:
    result.add(%*{"id": c.id, "version": c.version, "required": c.required})

proc hasCapability(caps: openArray[CapabilityRequest]; id: string): bool =
  for c in caps:
    if c.id == id: return true

proc hasRequiredCapability(caps: openArray[CapabilityRequest]; id: string): bool =
  for c in caps:
    if c.id == id and c.required: return true

proc checkEnvelope(mode, lifecycle: string; caps: seq[CapabilityRequest];
    effects: set[CapabilityEffect]; l: AgentEnvelopeLimitsV1) =
  if mode notin AgentExecutionModes: invalid("unknown execution mode")
  if lifecycle notin AgentLifecycleModes: invalid("unknown lifecycle")
  for c in caps:
    if (capabilityMinimumEffects(c.id) - effects) != {}:
      invalid("effect outside envelope: " & c.id)
  if hasCapability(caps, "agent.delegate") != (l.maxChildDepth > 0 and l.maxChildren > 0) or
      (not hasCapability(caps, "agent.delegate") and (l.maxChildDepth > 0 or l.maxChildren > 0)):
    invalid("delegation must have explicit depth and child ceilings")
  if (hasCapability(caps, "agent.message") or hasCapability(caps, "agent.collect")) and l.maxMessages == 0:
    invalid("agent communication requires a message ceiling")
  if l.maxMessages > 0 and not (hasCapability(caps, "agent.message") or hasCapability(caps, "agent.collect")):
    invalid("message ceiling without communication capability")
  var reflective = false
  for c in caps:
    if c.id.startsWith("reflection."): reflective = true
  if reflective != (l.maxReflectionRounds > 0): invalid("reflection requires an explicit round ceiling")
  if mode in ["procedure", "state_machine"] and
      (not hasRequiredCapability(caps, "state.transition") or l.maxTransitions == 0):
    invalid("procedure/state_machine requires bounded transitions")
  if hasCapability(caps, "state.transition") != (l.maxTransitions > 0):
    invalid("transition capability and limit must agree")
  if lifecycle == "durable_session" and not hasRequiredCapability(caps, "memory.session.checkpoint"):
    invalid("durable session requires checkpoint capability")
  if lifecycle == "checkpoint" and not hasRequiredCapability(caps, "state.checkpoint"):
    invalid("checkpoint lifecycle requires state checkpoint capability")
  if mode == "direct":
    for c in caps:
      if c.id notin ["model.text", "model.structured", "model.vision", "model.audio",
          "memory.project.read", "memory.session.read", "memory.semantic.retrieve",
          "skill.select", "evidence.report", "artifact.propose"]:
        invalid("capability incompatible with direct execution: " & c.id)
  if mode == "direct" and (l.maxInferences != 1 or l.maxToolCalls != 0 or
      l.maxChildren != 0 or l.maxTransitions != 0 or l.maxReflectionRounds != 0):
    invalid("direct execution cannot contain loops or effects")

proc parseAgentProfileV1*(raw: string): AgentProfileContractV1 =
  let j = parseJsonStrict(raw)
  requireObject(j, "agent_profile")
  rejectUnknownKeys(j, ["schema", "id", "version", "contract", "execution_mode",
    "lifecycle", "result_schema", "required_capabilities", "optional_capabilities",
    "allowed_effects", "limits"], "agent_profile")
  acceptSchema(requireTrimmedId(j, "schema"), AgentProfileContractSchema)
  acceptSchema(requireTrimmedId(j, "contract"), AgentContractVersion)
  result.id = requireTrimmedId(j, "id")
  result.version = requireTrimmedId(j, "version")
  result.executionMode = requireTrimmedId(j, "execution_mode")
  result.lifecycle = requireTrimmedId(j, "lifecycle")
  result.resultSchema = requireTrimmedId(j, "result_schema")
  result.requiredCapabilities = parseCapabilities(j, "required_capabilities")
  result.optionalCapabilities = parseCapabilities(j, "optional_capabilities")
  for c in result.requiredCapabilities:
    if not c.required: invalid("required capability marked optional: " & c.id)
  for c in result.optionalCapabilities:
    if c.required or hasCapability(result.requiredCapabilities, c.id):
      invalid("optional capability marked required or duplicated: " & c.id)
  result.allowedEffects = parseEffects(j)
  requireField(j, "limits", {JObject})
  result.limits = parseLimits(j["limits"])
  checkEnvelope(result.executionMode, result.lifecycle,
    result.requiredCapabilities & result.optionalCapabilities, result.allowedEffects, result.limits)

proc agentProfileToJsonV1*(p: AgentProfileContractV1): JsonNode =
  %*{"schema": AgentProfileContractSchema, "contract": AgentContractVersion,
    "id": p.id, "version": p.version, "execution_mode": p.executionMode,
    "lifecycle": p.lifecycle, "result_schema": p.resultSchema,
    "required_capabilities": capabilityJson(p.requiredCapabilities),
    "optional_capabilities": capabilityJson(p.optionalCapabilities),
    "allowed_effects": effectsJson(p.allowedEffects), "limits": limitsJson(p.limits)}

proc agentProfileFingerprintV1*(p: AgentProfileContractV1): string =
  canonical.sha256Hex(canonicalJson(agentProfileToJsonV1(p)))

proc parseAgentCompositionV1*(raw: string): AgentCompositionV1 =
  let j = parseJsonStrict(raw)
  requireObject(j, "agent_composition")
  rejectUnknownKeys(j, ["schema", "profile_id", "profile_version", "instance_id",
    "mandate_ref", "budget_scope", "execution_mode", "lifecycle", "result_schema",
    "capabilities", "allowed_effects", "limits"], "agent_composition")
  acceptSchema(requireTrimmedId(j, "schema"), AgentCompositionSchema)
  result.profileId = requireTrimmedId(j, "profile_id")
  result.profileVersion = requireTrimmedId(j, "profile_version")
  result.instanceId = requireTrimmedId(j, "instance_id")
  result.mandateRef = requireTrimmedId(j, "mandate_ref")
  result.budgetScope = requireTrimmedId(j, "budget_scope")
  result.executionMode = requireTrimmedId(j, "execution_mode")
  result.lifecycle = requireTrimmedId(j, "lifecycle")
  result.resultSchema = requireTrimmedId(j, "result_schema")
  result.capabilities = parseCapabilities(j, "capabilities")
  result.allowedEffects = parseEffects(j)
  requireField(j, "limits", {JObject})
  result.limits = parseLimits(j["limits"])
  checkEnvelope(result.executionMode, result.lifecycle, result.capabilities, result.allowedEffects, result.limits)

proc agentCompositionToJsonV1*(c: AgentCompositionV1): JsonNode =
  %*{"schema": AgentCompositionSchema, "profile_id": c.profileId,
    "profile_version": c.profileVersion, "instance_id": c.instanceId,
    "mandate_ref": c.mandateRef, "budget_scope": c.budgetScope,
    "execution_mode": c.executionMode, "lifecycle": c.lifecycle,
    "result_schema": c.resultSchema, "capabilities": capabilityJson(c.capabilities),
    "allowed_effects": effectsJson(c.allowedEffects), "limits": limitsJson(c.limits)}

proc limitsWithin(c, p: AgentEnvelopeLimitsV1): bool =
  c.maxInferences <= p.maxInferences and c.maxToolCalls <= p.maxToolCalls and
    c.maxInputTokens <= p.maxInputTokens and c.maxOutputTokens <= p.maxOutputTokens and
    c.maxChildDepth <= p.maxChildDepth and c.maxChildren <= p.maxChildren and
    c.maxMessages <= p.maxMessages and c.maxReflectionRounds <= p.maxReflectionRounds and
    c.maxTransitions <= p.maxTransitions and c.timeoutMs <= p.timeoutMs

proc admitAgentCompositionV1*(profile: AgentProfileContractV1;
    composition: AgentCompositionV1): string =
  ## Empty means the composition fits the profile envelope, NOT that any
  ## binding is available or homologated. Host must resolve capabilities,
  ## intersect actual mandate/budget/scopes, and check qualification separately.
  var p: AgentProfileContractV1
  var c: AgentCompositionV1
  try:
    p = parseAgentProfileV1($agentProfileToJsonV1(profile))
    c = parseAgentCompositionV1($agentCompositionToJsonV1(composition))
  except CatchableError as e: return "invalid_contract: " & e.msg
  if c.profileId != p.id or c.profileVersion != p.version: return "profile_identity_mismatch"
  if c.executionMode != p.executionMode or c.lifecycle != p.lifecycle or c.resultSchema != p.resultSchema:
    return "profile_semantics_mismatch"
  if (c.allowedEffects - p.allowedEffects) != {}: return "effect_escalation"
  if not limitsWithin(c.limits, p.limits): return "limit_escalation"
  for required in p.requiredCapabilities:
    var found = false
    for req in c.capabilities:
      if req.id == required.id and req.version == required.version and req.required: found = true
    if not found: return "required_capability_missing: " & required.id
  let allowed = p.requiredCapabilities & p.optionalCapabilities
  for req in c.capabilities:
    var found = false
    for cap in allowed:
      if req.id == cap.id and req.version == cap.version: found = true
    if not found: return "capability_outside_profile: " & req.id
  ""
