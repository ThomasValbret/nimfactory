## Normative v0.2 verification check specs, check results, expectations, and VerdictLedger.
## Enforces P1 (proof before verdict) at the contract layer.

import std/[json, strutils, tables]
import ./ids
import ./errors
import ./validate

const
  CheckSpecSchema* = "nimfactory.check-spec/0.2"
  CheckResultSchema* = "nimfactory.check-result/0.2"
  VerdictLedgerSchema* = "nimfactory.verdict-ledger/0.2"

type
  CheckStatus* = enum
    csExecuted = "executed"
    csFailed = "failed"
    csDeferred = "deferred"
    csNotExecuted = "not_executed"

  CheckKind* = enum
    ckCommand = "command"
    ckOracle = "oracle"
    ckStructural = "structural"

  CheckOutcome* = enum
    coPass = "pass"
    coFail = "fail"

  Expectation* = object
    hasExitCode*: bool
    exitCode*: int
    stdoutContains*: seq[string]
    stdoutAbsent*: seq[string]
    stderrContains*: seq[string]
    stderrAbsent*: seq[string]
    expectedArtifacts*: seq[string]
    customRule*: string

  CheckSpec* = object
    schema*: string
    checkId*: CheckId
    kind*: CheckKind
    cmd*: seq[string]
    oracleRef*: ArtifactRef
    structuralRule*: string
    expect*: Expectation
    mandatory*: bool
    timeoutMs*: int64

  CheckResult* = object
    schema*: string
    checkId*: CheckId
    kind*: CheckKind
    status*: CheckStatus
    outcome*: CheckOutcome
    treeRef*: TreeId
    observation*: ArtifactRef
    exitCode*: int
    ranAt*: int64
    diagnostic*: string

  VerdictDecision* = enum
    vdPending = "pending"
    vdBlocked = "blocked"
    vdFailed = "failed"
    vdDone = "done"

  VerdictLedger* = object
    schema*: string
    missionId*: MissionId
    planVersion*: int
    finalTree*: TreeId
    mandatoryCheckIds*: seq[CheckId]
    results*: seq[CheckResult]
    verdict*: VerdictDecision
    recordedAt*: int64

const
  ExpectationAllowedFields = [
    "has_exit_code", "exit_code",
    "stdout_contains", "stdout_absent",
    "stderr_contains", "stderr_absent",
    "expected_artifacts", "custom_rule"
  ]
  CheckSpecRequiredFields = [
    "schema", "check_id", "kind", "expect", "mandatory", "timeout_ms"
  ]
  CheckSpecAllowedFields = [
    "schema", "check_id", "kind", "cmd", "oracle_ref",
    "structural_rule", "expect", "mandatory", "timeout_ms"
  ]
  CheckResultRequiredFields = [
    "schema", "check_id", "kind", "status", "outcome",
    "tree_ref", "observation", "exit_code", "ran_at"
  ]
  CheckResultAllowedFields = [
    "schema", "check_id", "kind", "status", "outcome",
    "tree_ref", "observation", "exit_code", "ran_at", "diagnostic"
  ]
  VerdictLedgerRequiredFields = [
    "schema", "mission_id", "plan_version", "final_tree",
    "mandatory_check_ids", "results", "verdict", "recorded_at"
  ]
  VerdictLedgerAllowedFields = [
    "schema", "mission_id", "plan_version", "final_tree",
    "mandatory_check_ids", "results", "verdict", "recorded_at"
  ]

proc parseCheckStatus*(s: string): CheckStatus =
  case s
  of "executed": csExecuted
  of "failed": csFailed
  of "deferred": csDeferred
  of "not_executed": csNotExecuted
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown check status: " & s, phase = "checks")

proc parseCheckKind*(s: string): CheckKind =
  case s
  of "command": ckCommand
  of "oracle": ckOracle
  of "structural": ckStructural
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown check kind: " & s, phase = "checks")

proc parseCheckOutcome*(s: string): CheckOutcome =
  case s
  of "pass": coPass
  of "fail": coFail
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown check outcome: " & s, phase = "checks")

proc parseVerdictDecision*(s: string): VerdictDecision =
  case s
  of "pending": vdPending
  of "blocked": vdBlocked
  of "failed": vdFailed
  of "done": vdDone
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown verdict decision: " & s, phase = "checks")

proc hasAssertions*(e: Expectation): bool =
  e.hasExitCode or
    e.stdoutContains.len > 0 or
    e.stdoutAbsent.len > 0 or
    e.stderrContains.len > 0 or
    e.stderrAbsent.len > 0 or
    e.expectedArtifacts.len > 0 or
    e.customRule.strip().len > 0

proc validateExpectation*(e: Expectation; path = "expect") =
  if not e.hasAssertions():
    raise newFactoryError(fecValidationFailed,
      path & " must specify at least one concrete assertion", phase = "checks")

proc validateCheckSpec*(s: CheckSpec) =
  acceptSchema(s.schema, CheckSpecSchema)
  if ($s.checkId).strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "check_spec.check_id must be non-empty", phase = "checks")
  if ($s.checkId) != ($s.checkId).strip():
    raise newFactoryError(fecValidationFailed,
      "check_spec.check_id must not have leading/trailing whitespace", phase = "checks")
  if s.timeoutMs < 0:
    raise newFactoryError(fecValidationFailed,
      "check_spec.timeout_ms must be >= 0", phase = "checks")
  case s.kind
  of ckCommand:
    if s.cmd.len == 0 or s.cmd[0].strip().len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        "command check_spec requires non-empty cmd", phase = "checks")
  of ckOracle:
    if ($s.oracleRef).strip().len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        "oracle check_spec requires non-empty oracle_ref", phase = "checks")
  of ckStructural:
    if s.structuralRule.strip().len == 0 and s.expect.customRule.strip().len == 0 and
       s.expect.expectedArtifacts.len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        "structural check_spec requires structural_rule, custom_rule, or expected_artifacts",
        phase = "checks")
  validateExpectation(s.expect, "check_spec.expect")

proc validateCheckResult*(r: CheckResult) =
  acceptSchema(r.schema, CheckResultSchema)
  let rawCid = $r.checkId
  if rawCid.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "check_result.check_id must be non-empty", phase = "checks")
  if rawCid != rawCid.strip():
    raise newFactoryError(fecValidationFailed,
      "check_result.check_id must not have leading/trailing whitespace",
      phase = "checks", refs = @[rawCid])
  if r.ranAt < 0:
    raise newFactoryError(fecValidationFailed,
      "check_result.ran_at must be >= 0", phase = "checks")
  if r.status != csExecuted and r.outcome == coPass:
    raise newFactoryError(fecValidationFailed,
      "check_result with status=" & $r.status & " cannot have outcome=pass",
      phase = "checks", refs = @[rawCid])
  let rawTree = $r.treeRef
  let rawObs = $r.observation
  if r.status == csExecuted:
    if rawTree.strip().len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        "executed check_result requires non-empty tree_ref",
        phase = "checks", refs = @[rawCid])
    if rawObs.strip().len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        "executed check_result requires non-empty observation artifact_ref",
        phase = "checks", refs = @[rawCid])
  if rawTree != rawTree.strip():
    raise newFactoryError(fecValidationFailed,
      "check_result.tree_ref must not have leading/trailing whitespace",
      phase = "checks", refs = @[rawCid, rawTree])
  if rawObs != rawObs.strip():
    raise newFactoryError(fecValidationFailed,
      "check_result.observation must not have leading/trailing whitespace",
      phase = "checks", refs = @[rawCid, rawObs])

proc evaluateDone*(ledger: VerdictLedger): tuple[ok: bool; reason: string] =
  let rawFinal = $ledger.finalTree
  if rawFinal.strip().len == 0:
    return (false, "final_tree is empty")
  if rawFinal != rawFinal.strip():
    return (false, "final_tree must not have leading/trailing whitespace")
  if ledger.mandatoryCheckIds.len == 0:
    return (false, "mandatory_check_ids is empty")
  var seenMandatory = initTable[string, bool]()
  for cid in ledger.mandatoryCheckIds:
    let k = $cid
    if k.strip().len == 0:
      return (false, "empty check_id in mandatory_check_ids")
    if k != k.strip():
      return (false, "whitespace-padded check_id in mandatory_check_ids: " & k)
    if k in seenMandatory:
      return (false, "duplicate check_id in mandatory_check_ids: " & k)
    seenMandatory[k] = true
  var byCheckOnFinal = initTable[string, CheckResult]()
  for r in ledger.results:
    if $r.treeRef == rawFinal:
      let cidStr = $r.checkId
      if cidStr != cidStr.strip() or cidStr.strip().len == 0:
        return (false, "invalid check_id on final_tree: " & cidStr)
      if r.status == csDeferred:
        return (false, "deferred check present on final_tree: " & cidStr)
      if cidStr in byCheckOnFinal:
        return (false, "duplicate check_id on final_tree: " & cidStr)
      byCheckOnFinal[cidStr] = r
  for cid in ledger.mandatoryCheckIds:
    let k = $cid
    if k notin byCheckOnFinal:
      return (false, "mandatory check missing result on final_tree: " & k)
    let res = byCheckOnFinal[k]
    if res.status != csExecuted:
      return (false, "mandatory check not executed on final_tree: " & k &
                     " (status=" & $res.status & ")")
    if res.outcome != coPass:
      return (false, "mandatory check did not pass on final_tree: " & k &
                     " (outcome=" & $res.outcome & ")")
    if ($res.observation).strip().len == 0:
      return (false, "mandatory check missing raw observation on final_tree: " & k)
  (true, "done")

proc validateVerdictLedger*(ledger: VerdictLedger) =
  acceptSchema(ledger.schema, VerdictLedgerSchema)
  if ($ledger.missionId).strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "verdict_ledger.mission_id must be non-empty", phase = "checks")
  if ($ledger.missionId) != ($ledger.missionId).strip():
    raise newFactoryError(fecValidationFailed,
      "verdict_ledger.mission_id must not have leading/trailing whitespace", phase = "checks")
  if ledger.planVersion < 0:
    raise newFactoryError(fecValidationFailed,
      "verdict_ledger.plan_version must be >= 0", phase = "checks")
  if ledger.recordedAt < 0:
    raise newFactoryError(fecValidationFailed,
      "verdict_ledger.recorded_at must be >= 0", phase = "checks")
  for cid in ledger.mandatoryCheckIds:
    if ($cid).strip().len == 0:
      raise newFactoryError(fecValidationFailed,
        "verdict_ledger.mandatory_check_ids cannot contain empty check_id",
        phase = "checks")
    if ($cid) != ($cid).strip():
      raise newFactoryError(fecValidationFailed,
        "verdict_ledger.mandatory_check_ids cannot contain whitespace-padded check_id",
        phase = "checks")
  for r in ledger.results:
    validateCheckResult(r)
  if ledger.verdict == vdDone:
    let eval = evaluateDone(ledger)
    if not eval.ok:
      raise newFactoryError(fecCheckFailed,
        "verdict=done violates P1 done rule: " & eval.reason,
        phase = "checks", refs = @[$ledger.missionId, $ledger.finalTree])

proc expectationToJson*(e: Expectation): JsonNode =
  result = %*{
    "has_exit_code": e.hasExitCode,
    "exit_code": e.exitCode,
    "stdout_contains": e.stdoutContains,
    "stdout_absent": e.stdoutAbsent,
    "stderr_contains": e.stderrContains,
    "stderr_absent": e.stderrAbsent,
    "expected_artifacts": e.expectedArtifacts,
    "custom_rule": e.customRule
  }

proc expectationFromJson*(node: JsonNode; path = "expect"): Expectation =
  requireObject(node, path)
  rejectUnknownKeys(node, ExpectationAllowedFields, path)
  if node.hasKey("has_exit_code"):
    result.hasExitCode = requireBoolField(node, "has_exit_code", path)
  elif node.hasKey("exit_code"):
    result.hasExitCode = true
  if node.hasKey("exit_code"):
    result.exitCode = int(requireIntField(node, "exit_code", path))
  elif result.hasExitCode:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".has_exit_code=true requires exit_code", phase = "validate")
  if node.hasKey("stdout_contains"):
    result.stdoutContains = requireStringSeqField(node, "stdout_contains", path)
  if node.hasKey("stdout_absent"):
    result.stdoutAbsent = requireStringSeqField(node, "stdout_absent", path)
  if node.hasKey("stderr_contains"):
    result.stderrContains = requireStringSeqField(node, "stderr_contains", path)
  if node.hasKey("stderr_absent"):
    result.stderrAbsent = requireStringSeqField(node, "stderr_absent", path)
  if node.hasKey("expected_artifacts"):
    result.expectedArtifacts = requireStringSeqField(node, "expected_artifacts", path)
  if node.hasKey("custom_rule"):
    requireField(node, "custom_rule", {JString}, path)
    result.customRule = node["custom_rule"].getStr()
  validateExpectation(result, path)

proc checkSpecToJson*(s: CheckSpec): JsonNode =
  result = %*{
    "schema": s.schema,
    "check_id": $s.checkId,
    "kind": $s.kind,
    "cmd": s.cmd,
    "oracle_ref": $s.oracleRef,
    "structural_rule": s.structuralRule,
    "expect": expectationToJson(s.expect),
    "mandatory": s.mandatory,
    "timeout_ms": s.timeoutMs
  }

proc checkSpecFromJson*(node: JsonNode): CheckSpec =
  requireObject(node, "check_spec")
  rejectUnknownKeys(node, CheckSpecAllowedFields, "check_spec")
  for req in CheckSpecRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing check_spec." & req, phase = "checks")
  result.schema = requireNonEmptyString(node, "schema", "check_spec")
  result.checkId = checkId(requireNonEmptyString(node, "check_id", "check_spec"))
  result.kind = parseCheckKind(requireNonEmptyString(node, "kind", "check_spec"))
  if node.hasKey("cmd"):
    result.cmd = requireStringSeqField(node, "cmd", "check_spec")
  if node.hasKey("oracle_ref"):
    requireField(node, "oracle_ref", {JString}, "check_spec")
    result.oracleRef = artifactRef(node["oracle_ref"].getStr())
  if node.hasKey("structural_rule"):
    requireField(node, "structural_rule", {JString}, "check_spec")
    result.structuralRule = node["structural_rule"].getStr()
  result.expect = expectationFromJson(node["expect"], "check_spec.expect")
  result.mandatory = requireBoolField(node, "mandatory", "check_spec")
  result.timeoutMs = requireIntField(node, "timeout_ms", "check_spec", minVal = 0)
  validateCheckSpec(result)

proc checkSpecFromJsonStrict*(raw: string): CheckSpec =
  checkSpecFromJson(parseJsonStrict(raw))

proc checkResultToJson*(r: CheckResult): JsonNode =
  result = %*{
    "schema": r.schema,
    "check_id": $r.checkId,
    "kind": $r.kind,
    "status": $r.status,
    "outcome": $r.outcome,
    "tree_ref": $r.treeRef,
    "observation": $r.observation,
    "exit_code": r.exitCode,
    "ran_at": r.ranAt,
    "diagnostic": r.diagnostic
  }

proc checkResultFromJson*(node: JsonNode; path = "check_result"): CheckResult =
  requireObject(node, path)
  rejectUnknownKeys(node, CheckResultAllowedFields, path)
  for req in CheckResultRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "checks")
  result.schema = requireNonEmptyString(node, "schema", path)
  result.checkId = checkId(requireNonEmptyString(node, "check_id", path))
  result.kind = parseCheckKind(requireNonEmptyString(node, "kind", path))
  result.status = parseCheckStatus(requireNonEmptyString(node, "status", path))
  result.outcome = parseCheckOutcome(requireNonEmptyString(node, "outcome", path))
  requireField(node, "tree_ref", {JString}, path)
  result.treeRef = treeId(node["tree_ref"].getStr())
  requireField(node, "observation", {JString}, path)
  result.observation = artifactRef(node["observation"].getStr())
  result.exitCode = int(requireIntField(node, "exit_code", path))
  result.ranAt = requireIntField(node, "ran_at", path, minVal = 0)
  if node.hasKey("diagnostic"):
    requireField(node, "diagnostic", {JString}, path)
    result.diagnostic = node["diagnostic"].getStr()
  validateCheckResult(result)

proc checkResultFromJsonStrict*(raw: string): CheckResult =
  checkResultFromJson(parseJsonStrict(raw))

proc verdictLedgerToJson*(v: VerdictLedger): JsonNode =
  var mandatoryArr = newJArray()
  for cid in v.mandatoryCheckIds:
    mandatoryArr.add(%($cid))
  var resultsArr = newJArray()
  for r in v.results:
    resultsArr.add(checkResultToJson(r))
  result = %*{
    "schema": v.schema,
    "mission_id": $v.missionId,
    "plan_version": v.planVersion,
    "final_tree": $v.finalTree,
    "mandatory_check_ids": mandatoryArr,
    "results": resultsArr,
    "verdict": $v.verdict,
    "recorded_at": v.recordedAt
  }

proc verdictLedgerFromJson*(node: JsonNode): VerdictLedger =
  requireObject(node, "verdict_ledger")
  rejectUnknownKeys(node, VerdictLedgerAllowedFields, "verdict_ledger")
  for req in VerdictLedgerRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing verdict_ledger." & req, phase = "checks")
  result.schema = requireNonEmptyString(node, "schema", "verdict_ledger")
  result.missionId = missionId(requireNonEmptyString(node, "mission_id", "verdict_ledger"))
  result.planVersion = int(requireIntField(node, "plan_version", "verdict_ledger", minVal = 0))
  requireField(node, "final_tree", {JString}, "verdict_ledger")
  result.finalTree = treeId(node["final_tree"].getStr())
  for cid in requireStringSeqField(node, "mandatory_check_ids", "verdict_ledger"):
    result.mandatoryCheckIds.add(checkId(cid))
  requireField(node, "results", {JArray}, "verdict_ledger")
  for idx, item in node["results"].getElems():
    result.results.add(checkResultFromJson(item, "verdict_ledger.results[" & $idx & "]"))
  result.verdict = parseVerdictDecision(requireNonEmptyString(node, "verdict", "verdict_ledger"))
  result.recordedAt = requireIntField(node, "recorded_at", "verdict_ledger", minVal = 0)
  validateVerdictLedger(result)

proc verdictLedgerFromJsonStrict*(raw: string): VerdictLedger =
  verdictLedgerFromJson(parseJsonStrict(raw))
