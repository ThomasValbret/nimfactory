## M12-R1b — content identity and explicit operator amendments of existing
## final-check tokens. No new proof authority, no semantic equivalence claim.
import std/[json, strutils, algorithm]
import ../contracts/[planning, canonical, validate]
import ./[types, objective_guard]

const
  ObjectiveAmendmentPrefix* = "objective-amendment:"
  ObjectiveAmendmentSchema* = "nimfactory.objective-amendment/0.1"

type ObjectiveAmendment* = object
  active*: bool
  ok*: bool
  reason*: string
  contract*: ObjectiveContract
  receipt*: JsonNode

proc sortedSet(items: seq[string]): seq[string] =
  for item in items:
    if item notin result: result.add(item)
  result.sort()

proc objectiveRequirementId*(projectId, check: string): string =
  "req-" & sha256Hex(canonicalJson(%*{
    "schema": "nimfactory.requirement-id/0.1",
    "project_id": projectId, "check_id": check}))

proc requirementsRevision(projectId, brief: string; contract: ObjectiveContract): string =
  "requirements-" & sha256Hex(canonicalJson(%*{
    "schema": "nimfactory.requirements-identity/0.1", "project_id": projectId,
    "brief": brief, "goal": contract.goal, "toolchain": contract.toolchain,
    "checks": sortedSet(contract.checks), "expected_files": sortedSet(contract.expectedFiles),
    "excluded_paths": sortedSet(contract.excludedPaths)}))

proc objectiveRequirementsRevision*(doc: ProjectDoc): string =
  if not hasObjectiveContract(doc.objectiveContract): return ""
  requirementsRevision(doc.projectId, doc.objective, doc.objectiveContract)

proc retiredObjectiveChecks*(doc: ProjectDoc): seq[string] =
  ## A later explicit amendment can re-authorize a previously retired token.
  for row in doc.objectiveAmendments:
    for old in row{"removed_checks"}.getElems:
      let value = old.getStr
      if value notin result: result.add(value)
    for added in row{"added_checks"}.getElems:
      let value = added.getStr
      var remaining: seq[string]
      for item in result:
        if item != value: remaining.add(item)
      result = remaining

proc prepareObjectiveAmendment*(doc: ProjectDoc; refinement, commandId: string;
                                 expectedVersion: bool; planVersion: int;
                                 standalone: bool): ObjectiveAmendment =
  ## This is invoked on the operator request, never on a model response or
  ## an implementer's free-text reason. The actual change commits only with
  ## the accepted revision, under its existing lease/version CAS.
  result.ok = true
  if not refinement.startsWith(ObjectiveAmendmentPrefix): return
  result.active = true
  result.ok = false
  if not standalone or commandId.strip().len == 0 or not expectedVersion or
     planVersion != doc.currentPlanVersion:
    result.reason = "explicit amendment requires standalone revise, command_id and current expected_plan_version"
    return
  if not hasExplicitObjectivePlan(doc) or not hasObjectiveContract(doc.objectiveContract):
    result.reason = "explicit objective contract required; legacy migration not implicit"
    return
  if doc.lastVerdict == "done" or doc.nextAction == "done" or
     doc.localDelivery{"seal"}.getStr in ["accepted", "delivered", "pushed"]:
    result.reason = "sealed project cannot be amended by this route"
    return
  try:
    let node = parseJsonStrict(refinement[ObjectiveAmendmentPrefix.len .. ^1])
    if node.kind != JObject:
      raise newException(ValueError, "amendment must be an object")
    const fields = ["schema", "expected_requirements_revision", "reason", "checks"]
    for key in node.keys:
      if key notin fields: raise newException(ValueError, "unknown amendment field: " & key)
    for key in fields:
      if not node.hasKey(key): raise newException(ValueError, "missing amendment field: " & key)
    if node{"schema"}.getStr != ObjectiveAmendmentSchema:
      raise newException(ValueError, "unsupported amendment schema")
    let before = objectiveRequirementsRevision(doc)
    if node{"expected_requirements_revision"}.getStr != before:
      raise newException(ValueError, "stale requirements revision")
    let reason = node{"reason"}.getStr
    if reason.strip().len == 0:
      raise newException(ValueError, "non-empty operator reason required")
    if node["checks"].kind != JArray:
      raise newException(ValueError, "checks must be an array")
    result.contract = doc.objectiveContract
    result.contract.checks = @[]
    for item in node["checks"]:
      if item.kind != JString or item.getStr.strip().len == 0 or
         item.getStr.strip() != item.getStr or item.getStr in result.contract.checks:
        raise newException(ValueError, "checks must contain unique trimmed non-empty tokens")
      result.contract.checks.add(item.getStr)
    validateObjectiveContract(result.contract)
    let after = requirementsRevision(doc.projectId, doc.objective, result.contract)
    if after == before: raise newException(ValueError, "amendment changes no requirements")
    var removed, added: seq[string]
    for item in doc.objectiveContract.checks:
      if item notin result.contract.checks: removed.add(item)
    for item in result.contract.checks:
      if item notin doc.objectiveContract.checks: added.add(item)
    # Expected files and exclusions are deliberately not amendable here.
    for path in doc.objectiveContract.expectedFiles:
      if ("file_exists:" & path) in removed:
        raise newException(ValueError, "expected file obligation cannot be removed by a check amendment: " & path)
    result.receipt = %*{
      "schema": "nimfactory.objective-amendment-receipt/0.1",
      "source": "operator_request", "command_id": commandId,
      "before_plan_version": planVersion, "after_plan_version": planVersion + 1,
      "before_revision": before, "after_revision": after,
      "reason": reason, "removed_checks": removed, "added_checks": added,
      "before_checks": doc.objectiveContract.checks, "after_checks": result.contract.checks}
    result.ok = true
  except CatchableError as e:
    result.reason = e.msg

proc conflictingRetiredCheck*(doc: ProjectDoc; amendment: ObjectiveAmendment;
                              contract: ObjectiveContract; steps: seq[ProjectStep]): string =
  var retired = retiredObjectiveChecks(doc)
  if amendment.active and amendment.ok:
    for old in amendment.receipt{"removed_checks"}.getElems:
      if old.getStr notin retired: retired.add(old.getStr)
    # Explicit re-authorization only.
    var remaining: seq[string]
    for item in retired:
      if item notin contract.checks: remaining.add(item)
    retired = remaining
  for item in retired:
    if item in contract.checks: return item
    for step in steps:
      if item in step.criteria: return item
