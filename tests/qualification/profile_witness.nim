## Qualification-only witness. No runtime permission or certification is issued.
import std/json
import nimfactory/contracts/[agent_contract_v1, agent_catalog_v1]
import nimfactory/agents/profile_catalog

proc emitProfileWitness*(profileId, version: string; receipt, observations: JsonNode) =
  doAssert receipt != nil and receipt{"admitted"}.getBool
  doAssert not receipt{"homologated"}.getBool
  doAssert receipt{"profile_id"}.getStr == profileId
  doAssert receipt{"profile_version"}.getStr == version
  let found = lookupBuiltinAgentProfileV1(profileId, version)
  doAssert found.found and found.entry.state == "route_candidate"
  let catalog = builtinAgentCatalogV1()
  doAssert receipt{"catalog_fingerprint"}.getStr == agentCatalogFingerprintV1(catalog)
  doAssert receipt{"profile_fingerprint"}.getStr == agentProfileFingerprintV1(found.entry.profile)
  let c = parseAgentCompositionV1($receipt["composition"])
  doAssert admitAgentCompositionV1(found.entry.profile, c).len == 0
  doAssert observations.kind == JObject and observations.len > 0
  echo "NF_PROFILE_WITNESS " & $(%*{
    "profile_id": profileId, "profile_version": version,
    "profile_fingerprint": receipt["profile_fingerprint"],
    "catalog_fingerprint": receipt["catalog_fingerprint"],
    "composition": receipt["composition"],
    "observations": observations})
