import std/[json, strutils, os]
import nimfactory/contracts/[agent_contract_v1, agent_capabilities]

const fixture = currentSourcePath().parentDir.parentDir / "fixtures" / "agent_contract_v1"
const rawProfiles = staticRead(fixture / "profiles.json")
const rawComposition = staticRead(fixture / "composition.json")
let profiles = parseJson(rawProfiles)
var profile: AgentProfileContractV1
for node in profiles:
  let parsed = parseAgentProfileV1($node)
  doAssert agentProfileFingerprintV1(parsed).len == 64
  doAssert agentProfileToJsonV1(parseAgentProfileV1($agentProfileToJsonV1(parsed))) ==
    agentProfileToJsonV1(parsed)
  if parsed.id == "coder.edit": profile = parsed
doAssert profiles.len == 16 and profile.id == "coder.edit"
let comp = parseAgentCompositionV1(rawComposition)
doAssert admitAgentCompositionV1(profile, comp).len == 0
doAssert agentCompositionToJsonV1(parseAgentCompositionV1($agentCompositionToJsonV1(comp))) ==
  agentCompositionToJsonV1(comp)

proc profileRejected(node: JsonNode): bool =
  try: discard parseAgentProfileV1($node)
  except CatchableError: return true
proc compositionRejected(node: JsonNode): bool =
  try: discard parseAgentCompositionV1($node)
  except CatchableError: return true

block strictSchema:
  var j = agentProfileToJsonV1(profile)
  j["surprise"] = %true
  doAssert profileRejected(j)
  j = agentProfileToJsonV1(profile)
  j["schema"] = %"nimfactory.agent-profile/2.0"
  doAssert profileRejected(j)
  j = agentProfileToJsonV1(profile)
  j["required_capabilities"].add(%*{"id":"workRead","version":"1","required":true})
  doAssert profileRejected(j)
  j = agentProfileToJsonV1(profile)
  j["required_capabilities"][0]["version"] = %"999"
  doAssert profileRejected(j)
  var duplicateRejected = false
  try: discard parseAgentCompositionV1(rawComposition.replace("\"instance_id\":", "\"instance_id\":\"other\",\"instance_id\":"))
  except CatchableError: duplicateRejected = true
  doAssert duplicateRejected

block authorityCannotGrow:
  var j = agentCompositionToJsonV1(comp)
  j["limits"]["max_inferences"] = %99
  doAssert admitAgentCompositionV1(profile, parseAgentCompositionV1($j)) == "limit_escalation"
  j = agentCompositionToJsonV1(comp)
  j["allowed_effects"].add(%"ceNetwork")
  doAssert admitAgentCompositionV1(profile, parseAgentCompositionV1($j)) == "effect_escalation"
  j = agentCompositionToJsonV1(comp)
  j["capabilities"].add(%*{"id":"browser.read","version":"1","required":false})
  doAssert compositionRejected(j)
  j["allowed_effects"].add(%"ceNetwork")
  doAssert admitAgentCompositionV1(profile, parseAgentCompositionV1($j)) == "effect_escalation"
  j = agentCompositionToJsonV1(comp)
  j["capabilities"].add(%*{"id":"file.create","version":"1","required":false})
  doAssert "capability_outside_profile" in admitAgentCompositionV1(profile, parseAgentCompositionV1($j))
  j = agentCompositionToJsonV1(comp)
  j["capabilities"][0]["required"] = %false
  doAssert "required_capability_missing" in admitAgentCompositionV1(profile, parseAgentCompositionV1($j))

block futureCapabilitiesAreBounded:
  for node in profiles:
    var j = node.copy()
    case j["id"].getStr
    of "coordinator":
      j["limits"]["max_child_depth"] = %0
      doAssert profileRejected(j)
      j = node.copy()
      j["limits"]["max_messages"] = %0
      doAssert profileRejected(j)
    of "procedure":
      j["limits"]["max_transitions"] = %0
      doAssert profileRejected(j)
      j = node.copy()
      var kept = newJArray()
      for cap in j["required_capabilities"]:
        if cap["id"].getStr == "state.transition":
          var optional = cap.copy()
          optional["required"] = %false
          j["optional_capabilities"].add(optional)
        else: kept.add(cap)
      j["required_capabilities"] = kept
      doAssert profileRejected(j)
    of "reviewer":
      j["limits"]["max_reflection_rounds"] = %0
      doAssert profileRejected(j)
    of "browser.qa":
      j["allowed_effects"] = %*["ceRead","ceNetwork","ceWrite"]
      doAssert profileRejected(j)
    of "longrun":
      j["required_capabilities"] = %*[{"id":"model.text","version":"1","required":true}]
      doAssert profileRejected(j)
    else: discard

echo "agent_contract_v1: ok"
