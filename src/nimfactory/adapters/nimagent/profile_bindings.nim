## Candidate mapping for the pinned SDK adapter. No tool registration or
## provider calls: P2.1f.3 will enforce actual admission at execution.
import std/[json]
import ../../contracts/[agent_catalog_v1, agent_contract_v1]
import ../../agents/profile_catalog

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
