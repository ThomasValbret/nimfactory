## Central production catalogue, SDK-free and embedded.
import ../contracts/[agent_catalog_v1, agent_contract_v1]
import ./profile_catalog_data

proc builtinAgentCatalogV1*(): AgentCatalogV1 =
  ## Return fresh validated metadata, so consumers cannot mutate global authority.
  parseAgentCatalogV1(BuiltinAgentCatalogJsonV1)

proc lookupBuiltinAgentProfileV1*(id, version: string):
    tuple[found: bool, entry: AgentCatalogEntryV1] =
  lookupAgentProfileV1(builtinAgentCatalogV1(), id, version)

proc previewBuiltinAgentCompositionV1*(composition: AgentCompositionV1): AgentCatalogPreviewV1 =
  previewAgentCompositionV1(builtinAgentCatalogV1(), composition)

proc chooseCoderProfileV1*(needsCreate, wantsApprovedCommand: bool):
    tuple[profileId, version, unavailableOptionalCapability: string] =
  ## The existing SDK creation route cannot host workCommand. Do not select
  ## a wider profile or silently claim that the command is available.
  # Explicit migration version; historical 1.0.0 envelopes are immutable.
  result.version = "1.1.0"
  if needsCreate:
    result.profileId = "coder.create"
    if wantsApprovedCommand: result.unavailableOptionalCapability = "machine.command"
  elif wantsApprovedCommand: result.profileId = "coder.verify"
  else: result.profileId = "coder.edit"
