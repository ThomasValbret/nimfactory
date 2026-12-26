## M12-R3a: deterministic admission of declared explicit objective checks.
## A coverage map is a routing receipt, never execution proof or proof that
## the model extracted all natural-language requirements.
import std/[json, strutils]
import ../contracts/[planning, checks, command_cases, ids, host_constraints]
import ./[types, recipe, verify, tree_id, objective_guard, objective_requirements]

proc safeCheckPath(path: string): bool =
  path == path.strip() and not isUnsafeRelativePath(path) and not pathSkipped(path)

proc criterionAdmissionError*(token: string; loaded: LoadedRecipe;
                              universe: seq[string]): string =
  if token.len == 0 or token != token.strip():
    return "non-canonical check token"
  if isCommandCase(token):
    return commandCaseError(token)
  if isHostConstraint(token):
    let parsed = parseHostConstraint(token)
    return if parsed.ok: "" else: parsed.reason
  if loaded.found and token in recipeCheckIds(loaded.recipe):
    return ""
  let fileRule = fileTargetFromCriterion(token)
  if fileRule.kind != "none":
    if token in ["file_exists", "file_created"]: return ""
    if not safeCheckPath(fileRule.path) or token != fileRule.name or
       not token.startsWith(if fileRule.kind == "exists": "file_exists:" else: "file_created:"):
      return "invalid file check path or token"
    return ""
  if token in ["build", "compile"]:
    if loaded.found and loaded.recipe.build.len > 0: return ""
    return "build/compile requires a host recipe"
  if token == "program_runs": return ""
  let stdoutRule = stdoutRuleFromCriterion(token)
  if stdoutRule.kind != "none":
    if stdoutRule.kind == "missing_expectation" or stdoutRule.expected.len == 0:
      return "missing concrete stdout expectation"
    if token == "stdout_bonjour" or token.startsWith("stdout_exact:") or
       token.startsWith("stdout_contains:"): return ""
    return "non-canonical stdout token"
  if token.startsWith("cli_case:"):
    if cliCaseFromCriterion(token).ok: return ""
    return "invalid cli_case; use command_case for exact arguments"
  if token == "cli_cases":
    for other in universe:
      if cliCaseFromCriterion(other).ok: return ""
    if loaded.found:
      for other in recipeCheckIds(loaded.recipe):
        if cliCaseFromCriterion(other).ok: return ""
    return "cli_cases has no concrete case"
  "unknown or unsupported check token"

proc potentiallyBehavioral*(token: string; loaded: LoadedRecipe): bool =
  if isCommandCase(token):
    let c = parseCommandCase(token)
    return c.ok and c.behavioral
  let sr = stdoutRuleFromCriterion(token)
  if sr.kind in ["exact", "contains"] and sr.expected.len > 0: return true
  if cliCaseFromCriterion(token).ok: return true
  if loaded.found:
    if token == "program_runs" and loaded.recipe.run.len > 0: return true
    for spec in loaded.recipe.checks:
      if $spec.checkId != token: continue
      if spec.kind == ckOracle: return true
      if spec.kind == ckCommand and token notin ["build", "compile", "program_runs"] and
         spec.cmd.len > 0 and spec.cmd != loaded.recipe.build: return true

proc admitObjectivePlan*(raw: JsonNode; contract: ObjectiveContract;
                         steps: seq[ProjectStep]; cwd, projectId, brief: string;
                         allowFinalReplacement = false):
                         tuple[ok: bool, err: string, receipt: JsonNode] =
  let loaded = tryLoadProjectRecipe(cwd)
  var obligations = contract.checks
  for path in contract.expectedFiles:
    let token = "file_exists:" & path
    if token notin obligations: obligations.add(token)
  var rows = newJArray()
  result.receipt = %*{"schema": "nimfactory.objective-admission/0.1",
    "admitted": false, "scope": "declared_checks_only",
    "semantic_coverage": "not_established", "requirements": rows}
  template reject(detail, reason: string) =
    result.receipt["detail"] = %detail
    result.err = reason
    result.receipt["reason"] = %reason
    return
  if loaded.error.len > 0: reject("invalid_recipe", "invalid host recipe: " & loaded.error)
  var seen: seq[string]
  for token in contract.checks:
    if token in seen: reject("duplicate_check", "duplicate objective check: " & token)
    seen.add(token)
  for token in obligations:
    let err = criterionAdmissionError(token, loaded, obligations)
    if err.len > 0: reject("invalid_objective_check", "objective check " & token & ": " & err)
    var stepIds: seq[string]
    for step in steps:
      if token in step.criteria: stepIds.add(step.id)
    rows.add(%*{"requirement_id": objectiveRequirementId(projectId, token),
      "check_id": token, "step_ids": stepIds, "mission_check": true,
      "potentially_behavioral": potentiallyBehavioral(token, loaded)})
  let finalCriteria = raw{"final_criteria"}
  if finalCriteria != nil:
    if finalCriteria.kind != JArray: reject("invalid_final_criteria", "final_criteria must be an array")
    for item in finalCriteria:
      if item.kind != JString: reject("invalid_final_criteria", "final_criteria must contain check strings")
      let token = item.getStr
      let err = criterionAdmissionError(token, loaded, obligations)
      if err.len > 0: reject("invalid_final_criteria", "final_criteria " & token & ": " & err)
      if not allowFinalReplacement and token notin obligations:
        reject("final_not_in_objective", "final criterion not present in the active objective: " & token)
  # Inspect both raw fields, before their coercion can erase unknown tokens.
  for step in raw{"steps"}.getElems:
    for field in ["criteria", "postconditions"]:
      var universe = obligations
      for item in step{field}.getElems:
        if item.kind == JString: universe.add(item.getStr)
      for item in step{field}.getElems:
        if item.kind != JString: reject("invalid_step_check", "step criterion must be a string")
        let err = criterionAdmissionError(item.getStr, loaded, universe)
        if err.len > 0:
          reject("invalid_step_check", "step " & step{"id"}.getStr & ": " & item.getStr & ": " & err)
  let doc = ProjectDoc(objective: brief, objectiveContract: contract, steps: steps,
    planVersions: @[PlanVersion(version: 1, raw: %*{"objective_contract": objectiveContractToJson(contract)})])
  if codeObjective(doc):
    var behavioral = false
    for token in contract.checks:
      if potentiallyBehavioral(token, loaded): behavioral = true
    if not behavioral:
      reject("missing_behavior", "behavioral_check_required: explicit code objective needs a concrete behavioral check")
  result.ok = true
  result.receipt["admitted"] = %true
