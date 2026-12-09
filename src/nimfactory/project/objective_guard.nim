## M12-R1a: mission-level evidence sufficiency guard.
## No new verifier or proof authority. Structural checks are still valid for
## individual steps and documentary deliverables. Scope: explicit planner
## contracts for code missions. Legacy synthesized contracts need migration.
import std/[json, os, strutils]
import ../contracts/[planning, checks, ids, command_cases]
import ./[types, verify, recipe]

proc hasExplicitObjectivePlan*(doc: ProjectDoc): bool =
  for plan in doc.planVersions:
    if plan.raw.isNil: continue
    let direct = plan.raw{"objective_contract"}
    let nested = plan.raw{"mandate_sketch", "objective_contract"}
    if (not direct.isNil and direct.kind == JObject) or
       (not nested.isNil and nested.kind == JObject):
      return true

proc codePath(path: string): bool =
  splitFile(path).ext.toLowerAscii in [".py", ".nim", ".go", ".js", ".mjs", ".cjs",
    ".ts", ".tsx", ".jsx", ".c", ".h", ".cpp", ".hpp", ".rs", ".java", ".kt",
    ".rb", ".php", ".sh", ".cs", ".swift", ".lua", ".zig"]

proc codeObjective*(doc: ProjectDoc): bool =
  if doc.objective.strip().len == 0 or not hasExplicitObjectivePlan(doc):
    return false
  for path in doc.objectiveContract.expectedFiles:
    if codePath(path): return true
  for step in doc.steps:
    for path in step.targetFiles:
      if codePath(path): return true
  # The host examines both the user brief and the declared toolchain. A
  # planner cannot evade the gate simply by dropping its expected files.
  let words = (doc.objective & " " & doc.objectiveContract.toolchain).toLowerAscii.split(
    {' ', '\t', '\r', '\n', ',', ';', ':', '(', ')', '[', ']', '"', '\'', '`'})
  for word in words:
    if codePath(word.strip(chars = {'.', '!', '?'})) or
       word in ["python", "python3", "nim", "golang", "javascript", "typescript",
                "node", "node.js", "rust", "java", "kotlin", "c++", "ruby", "php",
                "swift", "lua", "zig"]:
      return true

proc objectiveBehavioralGap*(doc: ProjectDoc; verified: ProjectVerifyResult;
                             requiredIds: seq[string]): string =
  ## Only real, mandatory CheckResult receipts on the verified tree count.
  ## Do not use the reconstructed delivery ledger (historically normalizes
  ## structural kinds to command). Do not count bare generic program_runs.
  if not verified.ok or not codeObjective(doc): return ""
  let loaded = tryLoadProjectRecipe(doc.cwd)
  for cr in verified.checkResults:
    let id = $cr.checkId
    if id notin requiredIds or cr.status != csExecuted or cr.outcome != coPass or
       ($cr.observation).len == 0 or ($cr.treeRef).len == 0 or
       $cr.treeRef != $verified.treeId:
      continue
    if cr.kind == ckOracle: return ""
    if cr.kind != ckCommand: continue
    if isCommandCase(id):
      let parsed = parseCommandCase(id)
      if parsed.ok and parsed.behavioral: return ""
      continue
    let rule = stdoutRuleFromCriterion(id)
    if rule.kind in ["exact", "contains"] and rule.expected.len > 0: return ""
    if cliCaseFromCriterion(id).ok: return ""
    # Preserve the pre-existing operator recipe route. A host-supplied test
    # or run command is an explicit acceptance policy, not a model-created
    # check token. This is not a guarantee of semantic adequacy of the recipe.
    if loaded.found:
      if id == "program_runs" and loaded.recipe.run.len > 0: return ""
      for spec in loaded.recipe.checks:
        if $spec.checkId == id and spec.kind == ckCommand and
           id notin ["build", "compile", "program_runs"] and
           spec.cmd.len > 0 and spec.cmd != loaded.recipe.build:
          return ""
  "behavioral_proof_required: explicit code mission has no passed mandatory " &
    "behavioral check; structural presence, compilation and generic zero-exit " &
    "smoke are not sufficient for objective_met/done"
