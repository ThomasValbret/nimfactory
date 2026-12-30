## M12-R4a: bounded deterministic verification node, no agent.
import std/[json, os, strutils]
import ../contracts/[command_cases, checks, ids, ports, host_constraints]
import ./[types, recipe, verify, tree_id, objective_admission, verifier_recovery]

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

proc refuseVerification(v: var ProjectVerifyResult; code, message: string;
                        sourceHash = "") =
  ## A host guard refusal is not an executed behavioral failure. Preserve
  ## every original check receipt and let the existing recovery classifier
  ## impose its integrity hold. No fabricated observation or passed check.
  v.ok = false
  v.message = message
  if v.details.isNil: v.details = newJObject()
  v.details["verification_guard"] = %*{"code":code}
  v.checkResults.add(CheckResult(
    schema:CheckResultSchema, checkId:checkId("deterministic_verify_integrity"), kind:ckStructural,
    status:csFailed, outcome:coFail, exitCode: -1,
    treeRef:treeId(if sourceHash.len > 0: "tree-sha256-" & sourceHash else: ""),
    diagnostic:"integrity:deterministic_verify:" & code))

proc verifyDeterministicStep*(doc: ProjectDoc; step: ProjectStep;
                              source, scratch: string;
                              runner: CheckRunnerPort = nil;
                              artifactStore: ArtifactStore = nil): ProjectVerifyResult =
  result.kind = "deterministic_verify"
  result.compileExit = -1
  result.details = newJObject()
  var before = ""
  var integrityVerified = false
  defer:
    if result.details.isNil: result.details = newJObject()
    result.details["deterministic_recovery"] = deterministicRecoveryEvidence(
      doc, step, result, before, integrityVerified)
  try:
    let loaded = tryLoadProjectRecipe(doc.cwd)
    let err = deterministicStepError(step, loaded)
    if err.len > 0 or not isDeterministicVerification(step):
      refuseVerification(result, "invalid_definition",
        if err.len > 0: err else: "deterministic verification mode required")
      return
    if not dirExists(source):
      refuseVerification(result, "source_missing", "verification source missing")
      return
    let root = normalizedPath(absolutePath(source))
    let target = normalizedPath(absolutePath(scratch))
    if target == root or target.startsWith(root & $DirSep) or root.startsWith(target & $DirSep):
      refuseVerification(result, "copy_overlap", "verification copy and source overlap")
      return
    before = treeFingerprint(source)
    if before.len == 0 or
       (doc.acceptedTreeRef.len > 0 and
        (source != doc.acceptedTreeRef or before != doc.acceptedTreeHash)):
      refuseVerification(result, "source_stale", "accepted source is stale or missing", before)
      return
    copyVerificationTree(source, scratch)
    if treeFingerprint(scratch) != before:
      refuseVerification(result, "copy_identity", "verification copy identity mismatch", before)
      return
    result = verifyStepCriteria(loaded, scratch, doc.cwd, step.criteria,
      finalStep = false, runner = runner, artifactStore = artifactStore)
    if result.details.isNil: result.details = newJObject()
    let copyAfter = treeFingerprint(scratch)
    let sourceAfter = treeFingerprint(source)
    result.details["verification_source_hash"] = %before
    result.details["verification_copy_hash"] = %copyAfter
    result.details["verification_source_after_hash"] = %sourceAfter
    if copyAfter != before or sourceAfter != before:
      refuseVerification(result, "tree_mutated", "verification mutated the source or its copy", before)
      return
    let expectedTree = treeId("tree-sha256-" & before)
    if result.treeId != expectedTree:
      refuseVerification(result, "tree_identity", "verification tree identity mismatch", before)
      return
    for proof in result.checkResults:
      if proof.treeRef != expectedTree or ($proof.observation).len == 0:
        refuseVerification(result, "proof_identity", "verification proof identity mismatch", before)
        return
    if result.ok and not proofCoversCriteria(verifyToJson(result), step.criteria):
      refuseVerification(result, "proof_coverage", "verification receipt does not cover every declared control", before)
      return
    integrityVerified = true
  except CatchableError as e:
    refuseVerification(result, "verification_exception", "deterministic verification: " & e.msg, before)
