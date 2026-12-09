## Compiled in strict mode by CI after independent evidence verification.
import std/json
import nimfactory/agents/[profile_lock, direct_profile, profile_catalog]
import nimfactory/contracts/[agent_contract_v1, agent_catalog_v1, agent_capabilities, ids, ports]
import nimfactory/adapters/nimagent/profile_bindings

doAssert ProfileLockEnabledV1
let lock = profileLockEvidenceV1()
doAssert lock["profiles"].len == 8 and not lock["homologated"].getBool
let catalogFp = agentCatalogFingerprintV1(builtinAgentCatalogV1())
for row in lock["profiles"]:
  let node = row["shape"].copy()
  node["instance_id"] = %"new-instance"
  node["mandate_ref"] = %"new-mandate"
  node["budget_scope"] = %"default/new"
  let c = parseAgentCompositionV1($node)
  let fp = row["profile_fingerprint"].getStr
  let accepted = checkProfileCompatibilityV1(c, catalogFp, fp)
  doAssert accepted.ok and accepted.receipt{"matched"}.getBool, accepted.reason
  doAssert not accepted.receipt{"homologated"}.getBool
  doAssert not checkProfileCompatibilityV1(c, "other-catalog", fp).ok
  doAssert not checkProfileCompatibilityV1(c, catalogFp, "other-profile").ok
  var changed = c
  inc changed.limits.maxOutputTokens
  doAssert not checkProfileCompatibilityV1(changed, catalogFp, fp).ok
  changed = c
  changed.profileVersion = "latest"
  doAssert not checkProfileCompatibilityV1(changed, catalogFp, fp).ok
  if c.profileId in ["direct", "planner", "reviser"]:
    var req = BrokerRequest(binding: ModelBinding(provider: "openai", model: "fixture",
      maxTokens: c.limits.maxOutputTokens), systemPrompt: "fixture", userPrompt: "test",
      attemptId: c.instanceId, budgetScope: c.budgetScope,
      directComposition: agentCompositionToJsonV1(c),
      options: BrokerRequestOptions(timeoutMs: int(c.limits.timeoutMs),
        maxRetries: 0, forceJson: c.profileId != "direct"))
    let admitted = validateDirectRequestV1(req)
    doAssert admitted.ok and admitted.receipt{"compatibility_lock", "matched"}.getBool, admitted.reason
    inc req.binding.maxTokens
    doAssert not validateDirectRequestV1(req).ok
    req.binding.maxTokens = c.limits.maxOutputTokens
    var wider = c
    inc wider.limits.maxOutputTokens
    req.binding.maxTokens = wider.limits.maxOutputTokens
    req.directComposition = agentCompositionToJsonV1(wider)
    let denied = validateDirectRequestV1(req)
    doAssert not denied.ok and denied.reason == "profile_lock_shape_unqualified", denied.reason
  else:
    # Exercise the native admission entry point with the real logical mapping.
    var spec = AgentSpec(roleId: roleId("fixture"), profileId: c.profileId,
      profileVersion: c.profileVersion, instanceId: c.instanceId,
      mandate: mandateRef(c.mandateRef), budgetScope: c.budgetScope,
      binding: ModelBinding(provider: "openai", model: "fixture", maxTokens: c.limits.maxOutputTokens),
      capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: c.allowedEffects),
      limits: RunLimits(maxSteps: c.limits.maxInferences, maxTokens: c.limits.maxOutputTokens,
        maxToolCalls: c.limits.maxToolCalls, timeoutMs: c.limits.timeoutMs))
    var actual = CapabilityResolution(ok: true)
    for cap in c.capabilities:
      var tool = ""
      var effects: set[CapabilityEffect] = {}
      case cap.id
      of "file.search": tool = "workSearch"; effects = {ceRead}
      of "file.read": tool = "workRead"; effects = {ceRead}
      of "file.edit": tool = "workEdit"; effects = {ceWrite}
      of "file.create": tool = "workCreate"; effects = {ceWrite}
      of "machine.command": tool = "workCommand"; effects = {ceExecute}
      else: discard
      if tool.len > 0:
        actual.decisions.add(CapabilityDecision(admitted: true,
          request: CapabilityRequest(id: "tool:" & tool, required: cap.required),
          descriptor: CapabilityDescriptor(kind: ckTool, effects: effects)))
    let native = admitNativeProfileV1(spec, actual)
    doAssert native.ok and native.receipt{"compatibility_lock", "matched"}.getBool, native.reason
    inc spec.limits.maxTokens
    spec.binding.maxTokens = spec.limits.maxTokens
    let denied = admitNativeProfileV1(spec, actual)
    doAssert not denied.ok and denied.reason == "profile_lock_shape_unqualified", denied.reason
echo "PROFILE_LOCK_STRICT_OK profiles=8"
