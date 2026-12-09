## Compiled in strict mode by CI after independent evidence verification.
import std/json
import nimfactory/agents/[profile_lock, direct_profile, profile_catalog]
import nimfactory/contracts/[agent_contract_v1, agent_catalog_v1, ports]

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
    req.binding.maxTokens = changed.limits.maxOutputTokens + 1
    doAssert not validateDirectRequestV1(req).ok
echo "PROFILE_LOCK_STRICT_OK profiles=8"
