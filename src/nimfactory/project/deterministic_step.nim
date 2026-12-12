## M12-R4a: bounded deterministic verification node, no agent.
import std/[json, os, strutils]
import ../contracts/[command_cases, checks, ids, ports, host_constraints]
import ./[types, recipe, verify, tree_id, objective_admission]

proc deterministicStepError*(step: ProjectStep; loaded: LoadedRecipe): string =
  if not isDeterministicVerification(step): return ""
  if step.assignedRole != "verifier" or step.assignedTo.len > 0 or
     step.targetFiles.len > 0 or step.agentProfile != nil:
    return "deterministic_verify requires verifier role, no assigned agent, write scope or agent profile"
  if step.criteria.len == 0:
    return "deterministic_verify requires explicit controls"
  if loaded.error.len > 0: return "invalid host recipe: " & loaded.error
  var seen: seq[string]
  for token in step.criteria:
    if token in seen: return "duplicate deterministic control: " & token
    seen.add(token)
    let err = criterionAdmissionError(token, loaded, step.criteria)
    if err.len > 0: return err & ": " & token
    if isCommandCase(token) or isHostConstraint(token) or token.startsWith("file_exists:"): continue
    if loaded.found:
      if token in recipeCheckIds(loaded.recipe) or
         (token in ["build","compile"] and loaded.recipe.build.len > 0):
        continue
    return "deterministic_verify requires named file_exists, command_case or a host recipe check: " & token
  ""

proc copyVerificationTree*(src, dst: string) =
  # Never follow links; only ordinary files and directories enter this copy.
  createDir(dst)
  for kind, path in walkDir(src):
    let name = path.extractFilename
    if pathSkipped(name): continue
    let dest = dst / name
    case kind
    of pcDir: copyVerificationTree(path, dest)
    of pcFile:
      copyFile(path, dest)
      setFilePermissions(dest, getFilePermissions(path))
    of pcLinkToFile, pcLinkToDir:
      raise newException(ValueError, "symlink in verification source: " & path)

proc verifyDeterministicStep*(doc: ProjectDoc; step: ProjectStep;
                              source, scratch: string;
                              runner: CheckRunnerPort = nil;
                              artifactStore: ArtifactStore = nil): ProjectVerifyResult =
  let loaded = tryLoadProjectRecipe(doc.cwd)
  result.kind = "deterministic_verify"
  result.compileExit = -1
  result.details = newJObject()
  let err = deterministicStepError(step, loaded)
  if err.len > 0:
    result.message = err
    return
  if not dirExists(source):
    result.message = "verification source missing"
    return
  let root = normalizedPath(absolutePath(source))
  let target = normalizedPath(absolutePath(scratch))
  if target == root or target.startsWith(root & $DirSep):
    result.message = "verification copy would be inside source"
    return
  let before = treeFingerprint(source)
  if before.len == 0 or
     (doc.acceptedTreeRef.len > 0 and
      (source != doc.acceptedTreeRef or before != doc.acceptedTreeHash)):
    result.message = "accepted source is stale or missing"
    return
  try:
    copyVerificationTree(source, scratch)
    if treeFingerprint(scratch) != before:
      result.message = "verification copy identity mismatch"
      return
    result = verifyStepCriteria(loaded, scratch, doc.cwd, step.criteria,
      finalStep = false, runner = runner, artifactStore = artifactStore)
    if result.details.isNil: result.details = newJObject()
    result.details["verification_source_hash"] = %before
    result.details["verification_copy_hash"] = %treeFingerprint(scratch)
    result.details["verification_source_after_hash"] = %treeFingerprint(source)
    if treeFingerprint(scratch) != before or treeFingerprint(source) != before:
      result.ok = false
      result.message = "verification mutated the source or its copy"
      return
    let expectedTree = treeId("tree-sha256-" & before)
    if result.treeId != expectedTree:
      result.ok = false
      result.message = "verification tree identity mismatch"
      return
    for proof in result.checkResults:
      if proof.treeRef != expectedTree or ($proof.observation).len == 0:
        result.ok = false
        result.message = "verification proof identity mismatch"
        return
    if result.ok and not proofCoversCriteria(verifyToJson(result), step.criteria):
      result.ok = false
      result.message = "verification receipt does not cover every declared control"
  except CatchableError as e:
    result.ok = false
    result.message = "deterministic verification: " & e.msg
