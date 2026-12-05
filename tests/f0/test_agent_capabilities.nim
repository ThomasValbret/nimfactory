import std/json
import nimfactory/contracts/agent_capabilities

let readCap = CapabilityDescriptor(id: "tool:read", kind: ckTool, version: "1",
  origin: "host", revision: "rev", effects: {ceRead}, available: true)
let writeCap = CapabilityDescriptor(id: "tool:write", kind: ckTool, version: "2",
  effects: {ceWrite}, prerequisites: @["tool:read"], available: true)
let readOnly = CapabilityPolicy(restricted: true, allowedEffects: {ceRead})
let writer = CapabilityPolicy(restricted: true, allowedEffects: {ceRead, ceWrite})
let r = CapabilityRequest(id: "tool:read", required: true)
let w = CapabilityRequest(id: "tool:write", required: true)
let opt = CapabilityRequest(id: "skill:missing", required: false)

block deterministicResolution:
  let a = resolveCapabilities([readCap, writeCap], [w, r, opt], writer)
  let b = resolveCapabilities([writeCap, readCap], [opt, r, w], writer)
  doAssert a.ok and a.degraded
  doAssert capabilityResolutionToJson(a) == capabilityResolutionToJson(b)
  doAssert sealCapabilityReceipt(capabilityResolutionToJson(a)) ==
    sealCapabilityReceipt(capabilityResolutionToJson(b))

block prerequisiteAndPermission:
  let missing = resolveCapabilities([readCap, writeCap], [w], writer)
  doAssert not missing.ok and missing.decisions[0].reason == "prerequisite_not_admitted"
  let denied = resolveCapabilities([readCap, writeCap], [r, w], readOnly)
  doAssert not denied.ok and denied.decisions[1].reason == "effect_not_authorized"
  let versioned = resolveCapabilities([readCap],
    [CapabilityRequest(id: "tool:read", required: true, version: "2")], readOnly)
  doAssert not versioned.ok and versioned.decisions[0].reason == "version_mismatch"
  let ambiguous = resolveCapabilities([readCap, readCap], [r], readOnly)
  doAssert not ambiguous.ok and ambiguous.decisions[0].reason == "ambiguous_binding"
  let conflict = resolveCapabilities([readCap],
    [CapabilityRequest(id: "tool:read", version: "1"), CapabilityRequest(id: "tool:read", version: "2", required: true)], readOnly)
  doAssert not conflict.ok and conflict.decisions[0].reason == "conflicting_versions"
  var cyclic = readCap
  cyclic.prerequisites = @["tool:write"]
  let cycle = resolveCapabilities([cyclic, writeCap], [r, w], writer)
  doAssert not cycle.ok
  for d in cycle.decisions: doAssert not d.admitted
  let required = resolveCapabilities([readCap], [opt, CapabilityRequest(id: opt.id, required: true)], readOnly)
  doAssert not required.ok

echo "agent_capabilities: ok"
