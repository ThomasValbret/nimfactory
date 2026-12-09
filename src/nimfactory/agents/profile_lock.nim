## Optional strict build gate. The existing qualification run stays in candidate
## mode; no report may promote itself to production homologation.
import std/[json, os, strutils]
import ../contracts/[agent_contract_v1, canonical, validate]

const nimfactoryProfileEvidence {.strdefine.} = ""
const nimagentSrc {.strdefine.} = "vendor/NimAgentLibrary/src"
const nimgraphSrc {.strdefine.} = "vendor/nimgraph/src"
const ProfileLockEnabledV1* = nimfactoryProfileEvidence.len > 0

when ProfileLockEnabledV1:
  const root = currentSourcePath().parentDir / "../../.."
  static:
    doAssert nimagentSrc == "vendor/NimAgentLibrary/src", "strict lock forbids SDK path override"
    doAssert nimgraphSrc == "vendor/nimgraph/src", "strict lock forbids graph path override"
  const checked = gorgeEx("python3 " & quoteShell(root / "scripts/verify_profile_lock.py") &
    " --stdout --evidence " & quoteShell(nimfactoryProfileEvidence))
  static:
    doAssert checked.exitCode == 0, "profile compatibility lock verification failed: " & checked.output
  const embeddedLock = checked.output
else:
  const embeddedLock = ""

proc profileLockEvidenceV1*(): JsonNode =
  if not ProfileLockEnabledV1: return newJNull()
  parseJsonStrict(embeddedLock)

proc checkProfileCompatibilityV1*(composition: AgentCompositionV1;
    catalogFingerprint, profileFingerprint: string): tuple[ok: bool, reason: string, receipt: JsonNode] =
  result.receipt = %*{"schema": "nimfactory.profile-lock-admission/1.0",
    "mode": (if ProfileLockEnabledV1: "strict_offline" else: "candidate"),
    "matched": false, "homologated": false}
  template refuse(msg: string) =
    result.reason = msg
    result.receipt["reason"] = %msg
    return
  if not ProfileLockEnabledV1:
    result.ok = true
    result.reason = "candidate_unlocked"
    result.receipt["reason"] = %result.reason
    return
  try:
    let lock = profileLockEvidenceV1()
    if lock{"schema"}.getStr != "nimfactory.profile-compatibility-lock/1.0" or
        lock{"scope"}.getStr != "exact_offline_witness_shape_only" or lock{"homologated"}.getBool:
      refuse("profile_lock_invalid")
    let unsigned = lock.copy()
    let fingerprint = unsigned{"fingerprint"}.getStr
    unsigned.delete("fingerprint")
    if fingerprint != sha256Hex(canonicalJson(unsigned)): refuse("profile_lock_fingerprint_mismatch")
    result.receipt["lock_fingerprint"] = %fingerprint
    result.receipt["factory_sha"] = lock["identity"]["factory_sha"]
    if lock{"catalog_fingerprint"}.getStr != catalogFingerprint:
      refuse("profile_lock_catalog_mismatch")
    let shape = agentCompositionToJsonV1(composition)
    for field in ["instance_id", "mandate_ref", "budget_scope"]:
      shape.delete(field)
    for row in lock["profiles"]:
      if row{"profile_id"}.getStr != composition.profileId or
          row{"profile_version"}.getStr != composition.profileVersion: continue
      if row{"profile_fingerprint"}.getStr != profileFingerprint:
        refuse("profile_lock_profile_mismatch")
      if canonicalJson(row["shape"]) != canonicalJson(shape):
        refuse("profile_lock_shape_unqualified")
      result.receipt["witness_sha256"] = row["witness_sha256"]
      result.receipt["remaining_limits"] = row["remaining_limits"]
      result.receipt["matched"] = %true
      result.receipt["reason"] = %"offline_witness_shape_matched"
      result.reason = "offline_witness_shape_matched"
      result.ok = true
      return
    refuse("profile_lock_profile_unqualified")
  except CatchableError:
    refuse("profile_lock_invalid")
