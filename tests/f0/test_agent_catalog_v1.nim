import std/[json, os, strutils]
import nimfactory/contracts/[agent_catalog_v1, agent_contract_v1, agent_capabilities]
import nimfactory/agents/profile_catalog
import nimfactory/adapters/nimagent/profile_bindings

const fixture = currentSourcePath().parentDir.parentDir / "fixtures" / "agent_contract_v1"
const rawProfiles = staticRead(fixture / "profiles.json")
const rawComposition = staticRead(fixture / "composition.json")
let catalog = builtinAgentCatalogV1()
let originals = parseJson(rawProfiles)
doAssert catalog.entries.len == 26 and originals.len == 16
var candidates, planned = 0
for original in originals:
  let p = parseAgentProfileV1($original)
  let found = lookupBuiltinAgentProfileV1(p.id, p.version)
  doAssert found.found, p.id
  doAssert agentProfileFingerprintV1(found.entry.profile) == agentProfileFingerprintV1(p)
  doAssert found.entry.blockers.len > 0
  if found.entry.state == "route_candidate": inc candidates
  else:
    doAssert found.entry.state == "planned" and found.entry.route.len == 0
    inc planned
doAssert candidates == 7 and planned == 9 # historic v1.0 entries unchanged
var migrationVersions = 0
for entry in catalog.entries:
  if entry.profile.version == "1.1.0":
    inc migrationVersions
    doAssert entry.state == "route_candidate"
    if entry.profile.id.startsWith("coder."):
      doAssert entry.profile.limits.maxInferences == 16
      doAssert entry.profile.limits.maxOutputTokens == 32768
doAssert migrationVersions == 7
for id in ["direct", "planner", "reviser"]:
  let previous = lookupBuiltinAgentProfileV1(id, "1.1.0")
  let extended = lookupBuiltinAgentProfileV1(id, "1.2.0")
  doAssert previous.found and extended.found
  doAssert previous.entry.profile.limits.timeoutMs == 120000
  doAssert extended.entry.profile.limits.timeoutMs == 300000
  doAssert extended.entry.state == "route_candidate"
  doAssert "extended_loopback_timeout_requires_qualification" in extended.entry.blockers
doAssert not lookupBuiltinAgentProfileV1("coder.edit", "").found
doAssert not lookupBuiltinAgentProfileV1("coder.edit", "9.0.0").found
doAssert not lookupBuiltinAgentProfileV1("coder", "1.0.0").found
doAssert agentCatalogFingerprintV1(catalog).len == 64
let wire = agentCatalogToJsonV1(catalog)
let roundTrip = parseAgentCatalogV1($wire)
doAssert agentCatalogToJsonV1(roundTrip) == wire

proc rejected(j: JsonNode): bool =
  try: discard parseAgentCatalogV1($j)
  except CatchableError: return true

block strictCatalog:
  var j = wire.copy()
  j["entries"].add(j["entries"][0].copy())
  doAssert rejected(j)
  j = wire.copy()
  j["entries"][0]["state"] = %"homologated"
  doAssert rejected(j)
  j = wire.copy()
  j["entries"][0]["blockers"] = newJArray()
  doAssert rejected(j)
  j = wire.copy()
  j["entries"][0]["untrusted_field"] = %true
  doAssert rejected(j)
  j = wire.copy()
  j["schema"] = %"nimfactory.agent-catalog/2.0"
  doAssert rejected(j)
  j = wire.copy()
  for item in j["entries"]:
    if item["state"].getStr == "planned":
      item["route"] = %"direct"
      break
  doAssert rejected(j)
  j = wire.copy()
  var reversed = newJArray()
  for i in countdown(j["entries"].len - 1, 0): reversed.add(j["entries"][i])
  j["entries"] = reversed
  doAssert agentCatalogFingerprintV1(parseAgentCatalogV1($j)) == agentCatalogFingerprintV1(catalog)

block inspectWithoutAuthority:
  let comp = parseAgentCompositionV1(rawComposition)
  let preview = previewBuiltinAgentCompositionV1(comp)
  doAssert preview.envelopeCompatible and preview.routeCandidate
  doAssert preview.reason == "qualification_required"
  let view = projectProfileBindingsV1(comp)
  doAssert view["all_required_mapped"].getBool
  doAssert not view["execution_authorized"].getBool
  doAssert "workRead" in $view["bindings"] and "workEdit" in $view["bindings"]
  doAssert "workCommand" notin $view["bindings"] and "workCreate" notin $view["bindings"]
  var unknown = comp
  unknown.profileVersion = "latest"
  doAssert previewBuiltinAgentCompositionV1(unknown).reason == "profile_not_found"
  var escalated = comp
  escalated.capabilities.add(CapabilityRequest(id: "file.create", version: "1"))
  let refused = projectProfileBindingsV1(escalated)
  doAssert not refused["envelope_compatible"].getBool
  doAssert refused["bindings"].len == 0
  var higher = comp
  higher.limits.maxInferences = 999
  doAssert previewBuiltinAgentCompositionV1(higher).reason == "limit_escalation"

proc compositionFor(entry: AgentCatalogEntryV1): AgentCompositionV1 =
  let p = entry.profile
  AgentCompositionV1(profileId: p.id, profileVersion: p.version,
    instanceId: "instance", mandateRef: "mandate", budgetScope: "project/agent",
    executionMode: p.executionMode, lifecycle: p.lifecycle, resultSchema: p.resultSchema,
    capabilities: p.requiredCapabilities & p.optionalCapabilities,
    allowedEffects: p.allowedEffects, limits: p.limits)

block mappingAllProfiles:
  for entry in catalog.entries:
    let c = compositionFor(entry)
    let view = projectProfileBindingsV1(c)
    doAssert view["envelope_compatible"].getBool, $view
    doAssert not view["execution_authorized"].getBool
    if entry.state == "planned":
      doAssert not view["route_candidate"].getBool
      doAssert view["bindings"].len == 0 and not view["all_required_mapped"].getBool
    else:
      doAssert view["all_required_mapped"].getBool, $view
      if entry.profile.id in ["direct", "planner", "reviser"]:
        doAssert "memory.project.read" in $view["unmapped_optional"]
        doAssert "skill.select" in $view["unmapped_optional"]
      if entry.profile.id == "coder.create":
        doAssert "workCreate" in $view["bindings"] and "workCommand" notin $view["bindings"]
      if entry.profile.id == "coder.verify":
        doAssert "workCommand" in $view["bindings"] and "workCreate" notin $view["bindings"]
      if entry.profile.id == "specialist.ro":
        doAssert "workEdit" notin $view["bindings"] and "workCommand" notin $view["bindings"]
  doAssert chooseCoderProfileV1(false, false).profileId == "coder.edit"
  doAssert chooseCoderProfileV1(false, false).version == "1.1.0"
  doAssert chooseCoderProfileV1(false, true).profileId == "coder.verify"
  doAssert chooseCoderProfileV1(true, false).profileId == "coder.create"
  let mixed = chooseCoderProfileV1(true, true)
  doAssert mixed.profileId == "coder.create" and mixed.unavailableOptionalCapability == "machine.command"

echo "agent_catalog_v1: ok"
