## Translate the existing SDK tool bindings to declarative metadata. No
## execution registry here; only AgentOptions owns the assembled registry.
import std/[json, os, strutils, tables]
import nimagent
import ../../contracts/[agent_capabilities, agent_skills, ids, ports, canonical]

const VendorManifest = staticRead(currentSourcePath().parentDir / "../../../../SOURCE_REVISION")

proc sdkRevision(): string =
  for line in VendorManifest.splitLines():
    if line.startsWith("NimAgentLibrary="): return line["NimAgentLibrary=".len .. ^1]

proc describeTool*(tool: Tool; scope: string): CapabilityDescriptor =
  let p = tool.permissions
  result = CapabilityDescriptor(id: "tool:" & tool.name, kind: ckTool,
    version: "0.5.1", origin: (if tool.owner.len > 0: tool.owner else: "host_binding"),
    revision: sdkRevision(), scope: scope, available: true)
  if tool.permissionsInferred or p == {}:
    result.available = false
    result.unavailableReason = "explicit_permissions_required"
  elif {tpReadOnly, tpWriteOnly} <= p or {tpNetwork, tpNoNetwork} <= p or
       {tpSafe, tpDangerous} <= p:
    result.available = false
    result.unavailableReason = "conflicting_permissions"
  elif (tool.mandatoryConfirmation or tpRequiresConfirmation in p or tpDangerous in p) and
       tool.securityLevel == secNone:
    result.available = false
    result.unavailableReason = "confirmation_security_disabled"
  if tool.action == nil and tool.contextualAction == nil and tool.preparedAction == nil:
    result.available = false
    result.unavailableReason = "native_binding_missing"
  if tpReadOnly in p: result.effects.incl(ceRead)
  if tpWriteOnly in p: result.effects.incl(ceWrite)
  if tpNetwork in p or tpNoNetwork notin p and tool.name != "workCommand":
    result.effects.incl(ceNetwork)
  if tpDangerous in p: result.effects.incl(ceDangerous)
  # SDK workCommand has intentionally narrow argv bindings but its permissions
  # alone do not describe execution; conservatively classify it explicitly.
  if tpShell in p or tool.name == "workCommand" or
     (tpReadOnly notin p and tpWriteOnly notin p):
    result.effects.incl(ceExecute)

proc resolveAgentBinding*(registered: Table[string, Tool]; spec: AgentSpec;
    scope: string): tuple[resolution: CapabilityResolution, tools: seq[Tool], skills: seq[FactorySkill], receipt: JsonNode] =
  var catalog: seq[CapabilityDescriptor] = @[]
  for _, tool in registered:
    catalog.add(describeTool(tool, scope))
  let providerId = "provider:" & (if spec.binding.provider.len > 0: spec.binding.provider else: "broker")
  catalog.add(CapabilityDescriptor(id: providerId, kind: ckProvider, version: "0.5.1",
    origin: "BrokerPort", revision: sdkRevision(), scope: spec.budgetScope, available: true))
  catalog.add(CapabilityDescriptor(id: "modality:text", kind: ckModality, version: "1",
    origin: "Factory broker message codec", revision: sdkRevision(), available: true))
  let skills = factorySkills()
  for skill in skills: catalog.add(skillDescriptor(skill))
  var requests = @[CapabilityRequest(id: providerId, required: true),
    CapabilityRequest(id: "modality:text", required: true)]
  for t in spec.tools:
    requests.add(CapabilityRequest(id: "tool:" & ($t).strip(), required: true))
  for t in spec.optionalTools:
    requests.add(CapabilityRequest(id: "tool:" & ($t).strip(), required: false))
  for req in spec.capabilityRequests:
    # Only the explicit tool lists above grant access to native tools.
    # An auxiliary request cannot smuggle an additional tool into the assembly.
    if req.id.startsWith("tool:"):
      requests.add(CapabilityRequest(id: "ungranted:" & req.id,
        required: req.required, version: req.version))
    else:
      requests.add(req)
  result.resolution = resolveCapabilities(catalog, requests, spec.capabilityPolicy)
  for decision in result.resolution.decisions:
    if decision.admitted and decision.descriptor.kind == ckTool:
      let name = decision.request.id["tool:".len .. ^1]
      result.tools.add(registered[name])
    elif decision.admitted and decision.descriptor.kind == ckSkill:
      for skill in skills:
        if "skill:" & skill.id == decision.request.id:
          result.skills.add(skill)
  var selected = newJArray()
  for tool in result.tools: selected.add(%tool.name)
  result.receipt = capabilityResolutionToJson(result.resolution)
  result.receipt["role"] = %($spec.roleId)
  result.receipt["mandate"] = %($spec.mandate)
  result.receipt["budget_scope"] = %spec.budgetScope
  result.receipt["provider"] = %spec.binding.provider
  result.receipt["model"] = %spec.binding.model
  result.receipt["provider_verified_live"] = %false
  result.receipt["sdk_revision"] = %sdkRevision()
  result.receipt["scope"] = %scope
  result.receipt["excluded_paths"] = %spec.excludedPaths
  result.receipt["max_steps"] = %(if spec.limits.maxSteps > 0: spec.limits.maxSteps else: 8)
  result.receipt["max_tokens"] = %spec.limits.maxTokens
  result.receipt["timeout_ms"] = %spec.limits.timeoutMs
  result.receipt["selected_tools"] = selected
  var selectedSkills = newJArray()
  for skill in result.skills:
    selectedSkills.add(%*{"id": skill.id, "version": skill.version,
      "revision": skillDescriptor(skill).revision})
  result.receipt["selected_skills"] = selectedSkills
  result.receipt["agent_kind"] = %(if result.tools.len > 0: "tooled" else: "direct")
  result.receipt["assembled"] = %false
