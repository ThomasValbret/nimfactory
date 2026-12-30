## Evidence projection for a possible verifier-failure revision.
## This is neither a retry authorization nor a replacement for CheckRunner,
## RunStore, BudgetLedger, or checkRecoveryDirective.
import std/[json, strutils]
import ../contracts/[checks, ids, command_cases]
import ../contracts/canonical
import ../artifacts/sha256
import ./[types, verify, reflection]

const DeterministicRecoverySchema* = "nimfactory.deterministic-recovery/0.1"

proc isHash(value: string): bool =
  if value.len != 64: return false
  for c in value:
    if c notin {'0'..'9', 'a'..'f'}: return false
  true

proc deterministicRecoveryEvidence*(doc: ProjectDoc; step: ProjectStep;
    verification: ProjectVerifyResult; sourceHash: string;
    integrityVerified: bool): JsonNode =
  ## Fail closed: only a complete, stable, accepted tree with an executed
  ## behavioral command failure may be presented for operator review.
  ## Original controls and observations remain in the native verify receipt.
  let directive = checkRecoveryDirective(verification)
  var reason = "unproven_failure"
  var candidate = false
  var failures = 0
  var observed = newJArray()
  var seen: seq[string]
  var complete = step.criteria.len > 0 and verification.checkResults.len == step.criteria.len
  var behavioralOnly = true
  let expectedTree = "tree-sha256-" & sourceHash
  for token in step.criteria:
    if token in seen: complete = false
    seen.add(token)
  seen.setLen(0)
  for cr in verification.checkResults:
    let token = $cr.checkId
    if cr.schema != CheckResultSchema or token notin step.criteria or token in seen or cr.status != csExecuted or
        $cr.treeRef != expectedTree or ($cr.observation).len == 0:
      complete = false
    seen.add(token)
    observed.add(checkResultToJson(cr))
    if cr.outcome != coPass or cr.status != csExecuted:
      inc failures
      if cr.status != csExecuted or cr.outcome != coFail or cr.kind != ckCommand or
          not isCommandCase(token) or not cr.diagnostic.startsWith("behavior:"):
        behavioralOnly = false
  if verification.ok:
    reason = "verified_success"
  elif directive{"hold"}.getBool:
    reason = "check_hold"
  elif not integrityVerified or not isHash(sourceHash) or
      $verification.treeId != expectedTree:
    reason = "integrity_unproven"
  elif doc.currentPlanVersion < 1 or doc.acceptedTreeRef.len == 0 or
      doc.acceptedTreeHash != sourceHash:
    reason = "source_not_accepted"
  elif not isDeterministicVerification(step) or step.assignedRole != "verifier" or
      step.assignedTo.len > 0 or step.targetFiles.len > 0 or step.agentProfile != nil:
    reason = "invalid_verifier"
  elif not complete:
    reason = "receipt_set_incomplete"
  elif failures == 0:
    reason = "unproven_failure"
  elif not behavioralOnly:
    reason = "non_behavioral_failure"
  else:
    candidate = true
    reason = "executed_behavior_failure"
  # Hash the complete binding, not a model's explanation. No raw diagnostics,
  # command arguments, output, or source paths enter the new projection.
  let binding = %*{"schema":DeterministicRecoverySchema,
    "project_id":doc.projectId, "plan_version":doc.currentPlanVersion,
    "step_id":step.id, "source_hash":sourceHash, "criteria":step.criteria,
    "observations":observed, "integrity_verified":integrityVerified,
    "recorded_ok":verification.ok, "reason":reason}
  result = %*{"schema":DeterministicRecoverySchema,
    "plan_version":doc.currentPlanVersion, "step_id":step.id,
    "source_hash":(if isHash(sourceHash): sourceHash else: ""),
    "controls_sha256":sha256Hex(canonicalJson(%step.criteria)),
    "evidence_sha256":sha256Hex(canonicalJson(binding)),
    "integrity_verified":integrityVerified,
    "revision_candidate":candidate, "reason":reason,
    "check_category":directive{"category"}.getStr,
    "observed_checks":verification.checkResults.len, "failed_checks":failures,
    "automatic_model_retry":false, "qualification_claim":false}
