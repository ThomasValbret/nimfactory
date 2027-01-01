## D1 — inspect / preview / accept / deliver / rollback for a candidate tree.
## Domain-pure: std + contracts + tree_id / delivery / types. No SDK imports.

import std/[os, osproc, strutils, sequtils, tables, times, json, algorithm, tempfiles, streams]
import ../contracts/[local_delivery, errors, ids, ports, checks]
import ../artifacts/sha256
import ./[types, tree_id, delivery]

export local_delivery

type DeliveryCommitGate* = ref object
  ## Host-only admission, never model or envelope data.
  verify*: proc(doc: ProjectDoc; root: string): JsonNode {.closure.}
  compensated*: proc(root: string): bool {.closure.}

const DeliveryCommitOracleSchema* = "nimfactory.delivery-commit-oracle/0.1"

proc commitOracleProofValid*(proof: JsonNode; doc: ProjectDoc; root, hash: string): bool =
  if proof{"schema"}.getStr != DeliveryCommitOracleSchema or
      proof{"ok"} != %true or proof{"status"}.getStr != "passed" or
      proof{"project_id"}.getStr != doc.projectId or
      proof{"plan_version"}.getInt != doc.currentPlanVersion or
      doc.currentPlanVersion <= 0 or doc.acceptedTreeHash.len == 0 or
      proof{"candidate_tree_hash"}.getStr != doc.acceptedTreeHash or
      proof{"root"}.getStr != root or hash.len == 0 or
      proof{"tree_hash"}.getStr != hash or proof{"oracle_sha256"}.getStr.len != 64:
    return false
  try:
    let checked = checkResultFromJson(proof["check_result"])
    checked.kind == ckOracle and checked.status == csExecuted and
      checked.outcome == coPass and $checked.treeRef == "tree-sha256-" & hash and
      ($checked.observation).len > 0
  except CatchableError: false

proc utcNow*(): string =
  now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc gitCapture*(root: string; args: openArray[string]): tuple[exitCode: int; output: string] =
  var cmd = "git"
  for a in args:
    cmd.add(' ')
    cmd.add(quoteShell(a))
  let (outp, code) = execCmdEx(cmd, workingDir = root)
  (code, outp)

proc isGitRepo*(root: string): bool =
  gitCapture(root, ["rev-parse", "--is-inside-work-tree"]).exitCode == 0

proc fileContentHash(path: string): string =
  if not fileExists(path): return ""
  sha256Hex(readFile(path))

proc missionDeliveryBinding*(doc: ProjectDoc): JsonNode =
  ## Bind the inspected delta to the active acceptance policy, independently
  ## of preview success. The operator recipe must not be replaced by the delta.
  let reqs = buildActiveRequirements(doc)
  %*{"project_id": doc.projectId, "plan_version": doc.currentPlanVersion,
     "requirements_revision": reqs.requirementsRevision,
     "objective_hash": sha256Hex(doc.objective),
     "obligation_ids": finalObligationIds(doc),
     "recipe_hash": (if doc.cwd.len > 0: fileContentHash(doc.cwd / "recipe.json") else: "")}

proc hasMissionTreeProof(proof: JsonNode; treeRole: string): bool =
  ## Legacy preview-only receipts are never promoted to mission proofs.
  if proof.isNil or proof.kind != JObject or
     proof{"proof_scope"}.getStr != "mission_obligations" or
     proof{"tree_role"}.getStr != treeRole or
     not proof{"ok"}.getBool or not proof{"mission_verified"}.getBool:
    return false
  let binding = proof{"mission_binding"}
  let verdict = proof{"mission_verdict"}
  let hash = proof{"tree_hash"}.getStr
  let root = proof{"root"}.getStr
  let ids = binding{"obligation_ids"}
  if binding.isNil or binding.kind != JObject or binding{"project_id"}.getStr.len == 0 or
     ids.isNil or ids.kind != JArray or ids.len == 0 or
     verdict.isNil or verdict.kind != JObject or
     hash.len == 0 or root.len == 0 or
     not verdict{"ok"}.getBool or verdict{"decision"}.getStr != "seal" or
     verdict{"proof_freshness"}.getStr != "fresh" or
     verdict{"tree_hash"}.getStr != hash or verdict{"tree_ref"}.getStr != root or
     verdict{"plan_version"}.getInt != binding{"plan_version"}.getInt or
     verdict{"obligation_ids"} != binding{"obligation_ids"} or
     verdict{"evidence", "requirements", "requirements_revision"}.getStr !=
       binding{"requirements_revision"}.getStr or
     verdict{"evidence", "files_hash_after_checks"}.getStr != hash:
    return false
  try:
    let ledger = verdictLedgerFromJson(proof{"mission_ledger"})
    result = ledger.verdict == vdDone and ledger.planVersion == binding{"plan_version"}.getInt and
      $ledger.finalTree == "tree-sha256-" & hash and
      proof{"mission_ledger", "mandatory_check_ids"} == binding{"obligation_ids"} and
      evaluateDone(ledger).ok
  except CatchableError:
    result = false

proc hasMissionDestinationProof*(proof: JsonNode): bool =
  hasMissionTreeProof(proof, "destination")

proc collectRelFiles(root: string): seq[string] =
  if root.len == 0 or not dirExists(root): return @[]
  for path in walkDirRec(root):
    let rel = relativePath(path, root).replace('\\', '/')
    if fileExists(path) and not pathSkipped(rel):
      result.add(rel)
  result.sort(system.cmp)

proc linkObligations(path: string; obligations: seq[FinalObligation];
                     steps: seq[ProjectStep]): tuple[ids: seq[string]; stepId: string] =
  result.ids = @[]
  result.stepId = ""
  let norm = path.replace('\\', '/')
  for o in obligations:
    let oid = o.id.replace('\\', '/')
    if oid == norm or oid.endsWith("/" & norm) or norm.endsWith(oid) or
       oid.contains(norm) or ("file_exists:" & norm) == oid or
       ("file_created:" & norm) == oid or ("non_empty_file:" & norm) == oid:
      if oid notin result.ids:
        result.ids.add(o.id)
  for s in steps:
    for c in s.criteria:
      let cc = c.replace('\\', '/')
      if cc == norm or cc.contains(norm) or norm.contains(cc):
        result.stepId = s.id
        if c notin result.ids:
          result.ids.add(c)
    if not s.result.isNil:
      let tf = s.result{"change","target_file"}.getStr.replace('\\', '/')
      if tf.len > 0 and (tf == norm or norm.endsWith(tf)):
        result.stepId = s.id

proc buildMultifileDiff*(
    baseRoot, candidateRoot: string;
    obligations: seq[FinalObligation];
    steps: seq[ProjectStep]
): seq[DiffEntry] =
  var baseSet = initTable[string, string]()
  var candSet = initTable[string, string]()
  for rel in collectRelFiles(baseRoot):
    baseSet[rel] = fileContentHash(baseRoot / rel)
  for rel in collectRelFiles(candidateRoot):
    candSet[rel] = fileContentHash(candidateRoot / rel)
  var allPaths: seq[string] = @[]
  for k in baseSet.keys:
    if k notin allPaths: allPaths.add(k)
  for k in candSet.keys:
    if k notin allPaths: allPaths.add(k)
  allPaths.sort(system.cmp)
  for rel in allPaths:
    let before = if rel in baseSet: baseSet[rel] else: ""
    let after = if rel in candSet: candSet[rel] else: ""
    if before == after: continue
    let change =
      if before.len == 0: "create"
      elif after.len == 0: "delete"
      else: "modify"
    let linked = linkObligations(rel, obligations, steps)
    result.add(DiffEntry(
      path: rel,
      obligationIds: linked.ids,
      stepId: linked.stepId,
      change: change,
      beforeHash: before,
      afterHash: after
    ))

proc loadDeliveryState*(doc: ProjectDoc): LocalDeliveryState =
  if doc.localDelivery.isNil or doc.localDelivery.kind != JObject:
    return LocalDeliveryState(schema: LocalDeliverySchema, seal: ssNone)
  localDeliveryFromJson(doc.localDelivery)

proc storeDeliveryState*(doc: var ProjectDoc; state: LocalDeliveryState) =
  var s = state
  if s.schema.len == 0: s.schema = LocalDeliverySchema
  s.fingerprint = localDeliveryFingerprint(s)
  validateLocalDelivery(s)
  doc.localDelivery = localDeliveryToJson(s)

proc inspectCandidateTree*(
    doc: ProjectDoc;
    candidateRoot: string;
    baseRoot = ""
): LocalDeliveryState =
  ## Inspect multifile diff; seal → inspected. Does not mutate files.
  let cand =
    if candidateRoot.len > 0: candidateRoot
    elif doc.acceptedTreeRef.len > 0: doc.acceptedTreeRef
    else: ""
  if cand.len == 0 or not dirExists(cand):
    raise newFactoryError(fecMissingRequiredInput,
      "candidate tree required for inspect", phase = "local_delivery")
  let base =
    if baseRoot.len > 0: baseRoot
    elif doc.cwd.len > 0: doc.cwd
    else: ""
  let reqs = buildActiveRequirements(doc)
  let candHash = treeFingerprint(cand)
  var diffBase = base
  let prior = loadDeliveryState(doc)
  if doc.deliveryBaseRef.len > 0:
    if base.len == 0 or doc.cwd.len == 0 or
       normalizedPath(absolutePath(base)) != normalizedPath(absolutePath(doc.cwd)):
      raise newFactoryError(fecValidationFailed, "destination differs from mission base", phase = "local_delivery")
    diffBase = doc.deliveryBaseRef
    var expected = doc.deliveryBaseHash
    if prior.seal == ssDelivered:
      diffBase = prior.candidateTreeRef
      expected = prior.candidateTreeHash
    if not dirExists(diffBase) or expected.len == 0 or treeFingerprint(diffBase) != expected:
      raise newFactoryError(fecValidationFailed, "recorded delivery base missing or changed", phase = "local_delivery")
  let baseHash = if diffBase.len > 0 and dirExists(diffBase): treeFingerprint(diffBase) else: ""
  let diffs = buildMultifileDiff(diffBase, cand, reqs.explicitObligations, doc.steps)
  result = LocalDeliveryState(
    schema: LocalDeliverySchema,
    candidateId: "cand-" & candHash[0 ..< min(12, candHash.len)],
    candidateTreeRef: absolutePath(cand),
    candidateTreeHash: candHash,
    baseTreeRef: (if base.len > 0: absolutePath(base) else: ""),
    baseTreeHash: baseHash,
    seal: ssInspected,
    inspectedAt: utcNow(),
    diffs: diffs,
    userProtections: %*{"diff_base_ref": diffBase, "diff_base_hash": baseHash,
                        "mission_binding": missionDeliveryBinding(doc)}
  )
  ## Preserve prior delivery tip if any.
  if prior.seal == ssDelivered:
    result.priorDeliveryHash = prior.candidateTreeHash
    result.priorDeliveryRef = prior.candidateTreeRef
    result.deliveredCommit = prior.deliveredCommit
    result.deliveredBranch = prior.deliveredBranch
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)

proc copyTreeFiltered(src, dst: string) =
  createDir(dst)
  for rel in collectRelFiles(src):
    let parent = parentDir(dst / rel)
    if parent.len > 0: createDir(parent)
    copyFile(src / rel, dst / rel)

proc captureDeliveryBase*(doc: var ProjectDoc) =
  ## Capture once before first workspace effect; never reconstruct a lost
  ## preimage from a mutable destination.
  if doc.deliveryBaseRef.len > 0: return
  if doc.cwd.len == 0 or not dirExists(doc.cwd):
    raise newFactoryError(fecMissingRequiredInput, "delivery base requires cwd", phase = "local_delivery")
  if isGitRepo(doc.cwd):
    let status = gitCapture(doc.cwd, ["status", "--porcelain", "-uall"])
    if status.exitCode != 0 or status.output.strip().len > 0:
      raise newFactoryError(fecValidationFailed, "automatic delivery requires a clean initial Git workspace", phase = "local_delivery")
  let base = createTempDir("nf-delivery-base-", "")
  try:
    let before = treeFingerprint(doc.cwd)
    copyTreeFiltered(doc.cwd, base)
    let hash = treeFingerprint(base)
    if hash != before or treeFingerprint(doc.cwd) != before:
      raise newFactoryError(fecValidationFailed, "workspace changed during base capture", phase = "local_delivery")
    doc.deliveryBaseRef = base
    doc.deliveryBaseHash = hash
  except CatchableError:
    removeDir(base)
    raise

proc requireIndependentOracle(oraclePath, root: string) =
  ## A candidate/destination must not supply its own acceptance oracle.
  ## Resolve existing paths so an external alias cannot name an internal file.
  if oraclePath.len == 0 or root.len == 0 or not fileExists(oraclePath) or not dirExists(root):
    return
  let oracle = normalizedPath(expandFilename(oraclePath))
  let base = normalizedPath(expandFilename(root))
  let prefix = if base.endsWith($DirSep): base else: base & $DirSep
  if oracle == base or oracle.startsWith(prefix):
    raise newFactoryError(fecValidationFailed,
      "preview oracle must be outside candidate and destination", phase = "local_delivery")

proc invalidatePreview(preview: var PreviewResult; reason: string) =
  preview.ok = false
  preview.oracleOk = false
  if preview.oracleOutput.len > 0: preview.oracleOutput.add(" | ")
  preview.oracleOutput.add(reason)

proc executeDeliveryCheck(
    runner, oraclePath, previewCommand, exampleInput: string
): PreviewResult =
  ## Run the declared checks on this exact root (candidate copy or destination).
  result.runnerDir = runner
  result.treeHashAtPreview = treeFingerprint(runner)
  result.exampleInput = exampleInput
  result.budgetMicroUsd = "0"
  let hasCmd = previewCommand.strip().len > 0
  let hasOracle = oraclePath.strip().len > 0
  let oracleBefore = if hasOracle: fileContentHash(oraclePath) else: ""
  if not hasCmd and not hasOracle:
    result.command = ""
    result.ok = false
    result.oracleOk = false
    result.oracleOutput = "empty preview: no preview_command and no oracle_path"
    result.exitCode = -1
    return
  ## CLI mission path: binary + example input → capture stdout.
  if hasCmd:
    result.command = previewCommand
    var cmd = previewCommand
    var inputDir = ""
    defer:
      if inputDir.len > 0: removeDir(inputDir)
    if exampleInput.len > 0:
      inputDir = createTempDir("nf-preview-input-", "")
      let inFile = inputDir / "input.txt"
      writeFile(inFile, exampleInput)
      cmd = cmd & " " & quoteShell(inFile)
    let (outp, code) = execCmdEx(cmd, workingDir = runner)
    result.stdoutText = outp
    result.exitCode = code
    result.ok = code == 0
  else:
    result.command = ""
    result.ok = true
  ## Independent oracle outside writable candidate (path given by caller).
  if hasOracle:
    if oracleBefore.len == 0 or fileContentHash(oraclePath) != oracleBefore:
      result.oracleOk = false
      result.oracleOutput = "oracle missing or changed before execution: " & oraclePath
      result.ok = false
    else:
      let (oOut, oCode) = execCmdEx(
        "python3 " & quoteShell(oraclePath) & " " & quoteShell(runner))
      result.oracleOutput = oOut.strip()
      result.oracleOk = oCode == 0 and oOut.strip() == "PASS"
      if not result.oracleOk:
        result.ok = false
  else:
    result.oracleOk = result.ok
  if result.treeHashAtPreview.len == 0 or treeFingerprint(runner) != result.treeHashAtPreview:
    invalidatePreview(result, "preview tree changed during verification")
  if hasOracle and fileContentHash(oraclePath) != oracleBefore:
    invalidatePreview(result, "oracle changed during verification")

proc runPreviewOracle*(
    candidateRoot, oraclePath, previewCommand, exampleInput: string
): PreviewResult =
  requireIndependentOracle(oraclePath, candidateRoot)
  let before = treeFingerprint(candidateRoot)
  let runner = createTempDir("nf-preview-", "")
  copyTreeFiltered(candidateRoot, runner)
  let copied = treeFingerprint(runner)
  if before.len == 0 or copied != before or treeFingerprint(candidateRoot) != before:
    return PreviewResult(ok: false, oracleOk: false, runnerDir: runner,
      treeHashAtPreview: copied, exitCode: -1, budgetMicroUsd: "0",
      oracleOutput: "preview snapshot identity mismatch before execution")
  result = executeDeliveryCheck(runner, oraclePath, previewCommand, exampleInput)
  if treeFingerprint(candidateRoot) != before:
    invalidatePreview(result, "candidate changed while preview was running")

proc previewCandidateTree*(
    state: LocalDeliveryState;
    oraclePath = "";
    previewCommand = "";
    exampleInput = ""
): LocalDeliveryState =
  ## Execute preview on exact candidate; seal → executed when oracle/command ok.
  if sealRank(state.seal) < sealRank(ssInspected):
    raise newFactoryError(fecValidationFailed,
      "preview requires inspected seal", phase = "local_delivery")
  let live = treeFingerprint(state.candidateTreeRef)
  if live != state.candidateTreeHash:
    raise newFactoryError(fecValidationFailed,
      "candidate diverged before preview (hash mismatch)", phase = "local_delivery")
  result = state
  let oracle = if oraclePath.strip().len > 0: absolutePath(oraclePath) else: ""
  requireIndependentOracle(oracle, state.candidateTreeRef)
  requireIndependentOracle(oracle, state.baseTreeRef)
  result.userProtections = if state.userProtections.isNil: newJObject() else: state.userProtections.copy()
  result.userProtections["preview_oracle_path"] = %oracle
  result.userProtections["preview_oracle_hash"] = %fileContentHash(oracle)
  result.userProtections["preview_proof_scope"] = %"preview_command_or_oracle"
  result.preview = runPreviewOracle(
    state.candidateTreeRef, oracle, previewCommand, exampleInput)
  if result.preview.treeHashAtPreview != state.candidateTreeHash:
    ## Runner copy must match candidate identity.
    raise newFactoryError(fecValidationFailed,
      "preview runner tree hash ≠ candidate", phase = "local_delivery")
  if treeFingerprint(state.candidateTreeRef) != live:
    invalidatePreview(result.preview, "candidate changed while preview was running")
  if oracle.len > 0 and fileContentHash(oracle) != result.userProtections{"preview_oracle_hash"}.getStr:
    invalidatePreview(result.preview, "oracle changed since preview was prepared")
  if result.preview.ok:
    result.seal = ssExecuted
    result.executedAt = utcNow()
  else:
    ## Keep inspected; record failed preview without advancing seal.
    result.seal = ssInspected
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)

proc acceptCandidateTree*(state: LocalDeliveryState): LocalDeliveryState =
  ## Accept exact candidate that was previewed. Refuse if modified since preview.
  if state.seal != ssExecuted:
    raise newFactoryError(fecValidationFailed,
      "accept requires executed seal (got " & $state.seal & ")",
      phase = "local_delivery")
  if state.preview.treeHashAtPreview.len == 0:
    raise newFactoryError(fecValidationFailed,
      "accept requires preview identity", phase = "local_delivery")
  let live = treeFingerprint(state.candidateTreeRef)
  if live != state.preview.treeHashAtPreview or live != state.candidateTreeHash:
    raise newFactoryError(fecValidationFailed,
      "candidate modified between preview and accept — refused",
      phase = "local_delivery")
  if not state.preview.ok:
    raise newFactoryError(fecValidationFailed,
      "cannot accept candidate with failed preview", phase = "local_delivery")
  result = state
  result.seal = ssAccepted
  result.acceptedAt = utcNow()
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)

proc captureUserProtections*(root: string): JsonNode =
  ## Record dirty/untracked paths so rollback can preserve user work.
  result = %*{"untracked": newJArray(), "modified": newJArray(), "root": root}
  if not isGitRepo(root):
    ## Non-git: protect anything outside managed snapshot by listing cwd extras later.
    return
  let st = gitCapture(root, ["status", "--porcelain", "-uall"])
  for line in st.output.splitLines():
    let t = line.strip()
    if t.len < 4: continue
    let path = t[3 .. ^1].strip()
    if path.len == 0: continue
    if t.startsWith("??"):
      result["untracked"].add(%path)
    else:
      result["modified"].add(%path)

proc deliveryError(message: string) {.noreturn.} =
  raise newFactoryError(fecValidationFailed, message, phase = "local_delivery")

proc checkedGit(root: string; args: openArray[string]): string =
  let r = gitCapture(root, args)
  if r.exitCode != 0:
    deliveryError("git " & args.join(" ") & " failed: " & r.output.strip())
  r.output.strip()

proc exactRoot(root: string): string =
  normalizedPath(absolutePath(root))

proc ensureGitRepo(root: string) =
  if not isGitRepo(root):
    discard checkedGit(root, ["init"])
    discard checkedGit(root, ["config", "user.email", "nimfactory@local"])
    discard checkedGit(root, ["config", "user.name", "nimfactory"])
  if exactRoot(checkedGit(root, ["rev-parse", "--show-toplevel"])) != exactRoot(root):
    deliveryError("delivery target must be the repository root")

proc currentHead(root: string): string =
  let r = gitCapture(root, ["rev-parse", "--verify", "HEAD"])
  if r.exitCode == 0: r.output.strip() else: ""

proc requireCleanIndex(root: string) =
  let r = gitCapture(root, ["diff", "--cached", "--quiet", "--"])
  if r.exitCode != 0:
    deliveryError("delivery requires an empty staged diff; user index left unchanged")

proc selectDeliveryBranch(root, branchName: string) =
  discard checkedGit(root, ["check-ref-format", "--branch", branchName])
  let current = checkedGit(root, ["symbolic-ref", "--short", "HEAD"])
  if current == branchName: return
  let existing = gitCapture(root, ["rev-parse", "--verify", "refs/heads/" & branchName])
  if existing.exitCode == 0:
    if currentHead(root) != existing.output.strip():
      deliveryError("delivery branch already exists at another commit; refusing reset")
    discard checkedGit(root, ["checkout", branchName])
  else:
    discard checkedGit(root, ["checkout", "-b", branchName])

proc managedDiffs(state: LocalDeliveryState): seq[DiffEntry] =
  for d in state.diffs:
    if d.change == "delete" and d.obligationIds.len == 0 and d.stepId.len == 0:
      continue
    if d.change notin ["create", "modify", "delete"]:
      deliveryError("unknown delivery delta kind: " & d.change)
    if result.anyIt(it.path == d.path):
      deliveryError("duplicate delivery path: " & d.path)
    result.add(d)

proc safeFile(root, rel: string): string =
  ## Refuse aliases, path traversal, excluded metadata and symlink components.
  if rel.len == 0 or rel.isAbsolute or '\\' in rel or pathSkipped(rel):
    deliveryError("unsafe delivery path: " & rel)
  result = root
  if symlinkExists(result): deliveryError("symlink delivery root refused")
  let parts = rel.split('/')
  for i, part in parts:
    if part in ["", ".", ".."] or '\0' in part:
      deliveryError("unsafe delivery path: " & rel)
    result = result / part
    if symlinkExists(result):
      deliveryError("symlink delivery path refused: " & rel)
    if i < parts.high and fileExists(result):
      deliveryError("file blocks delivery directory: " & rel)
  if dirExists(result):
    deliveryError("directory blocks delivery file: " & rel)

proc detectDeliveryConflicts*(
    state: LocalDeliveryState;
    targetRoot: string
): seq[string] =
  for d in managedDiffs(state):
    let current = fileContentHash(safeFile(targetRoot, d.path))
    ## Require the inspected preimage, including absence. An owner deletion
    ## must not silently become a create, and an ambiguous retry is refused.
    if current != d.beforeHash:
      result.add(d.path)

proc backupDelta(root: string; diffs: seq[DiffEntry]): string =
  ## Durable, outside the served tree (also works in a linked Git worktree).
  let gitDir = checkedGit(root, ["rev-parse", "--absolute-git-dir"])
  let parent = gitDir / "nimfactory-delivery"
  createDir(parent)
  result = createTempDir("before-", "", parent)
  for d in diffs:
    let src = safeFile(root, d.path)
    if fileContentHash(src) != d.beforeHash:
      deliveryError("delivery conflict while capturing preimage: " & d.path)
    if d.beforeHash.len > 0:
      let dest = result / d.path
      createDir(parentDir(dest))
      copyFile(src, dest)
      setFilePermissions(dest, getFilePermissions(src))

proc observeDeliveryGit(root: string): JsonNode =
  ## Distinguish an unborn repository from no repository; never initialize
  ## during inspection. Read status without Git's optional index writes.
  let present = dirExists(root) and isGitRepo(root)
  result = %*{"git_present": present, "head": "", "branch": "", "index_clean": true}
  if present:
    result["head"] = %currentHead(root)
    let br = gitCapture(root, ["symbolic-ref", "--short", "HEAD"])
    result["branch"] = %(if br.exitCode == 0: br.output.strip() else: "")
    let staged = gitCapture(root, ["--no-optional-locks", "diff", "--cached", "--quiet", "--"])
    result["index_clean"] = %(staged.exitCode == 0)

proc regularDeliveryHash(path: string): string =
  if symlinkExists(path) or dirExists(path):
    deliveryError("nonregular recovery file: " & path)
  if not fileExists(path): return ""
  let info = getFileInfo(path, followSymlink = false)
  if info.kind != pcFile or info.isSpecial:
    deliveryError("nonregular recovery file: " & path)
  fileContentHash(path)

proc permissionToken(path: string): string =
  if fileExists(path): $getFilePermissions(path) else: ""

proc beginDeliveryEffect*(journal: DeliveryEffectJournal; operation, root, branch: string;
                          state: LocalDeliveryState; diffs: seq[DiffEntry];
                          commitOracleRequired = false) =
  if journal.isNil: return
  if not journal.record.isNil:
    deliveryError("delivery journal already used; no duplicate effect")
  let before = treeFingerprint(root)
  if before.len == 0:
    deliveryError("delivery recovery requires an existing destination")
  var intent = %*{
    "phase": "intent", "operation": operation, "target_root": exactRoot(root),
    "recovery_version": 1,
    "destination_before_hash": before, "git_before": observeDeliveryGit(root),
    "requested_branch": branch, "candidate_tree_ref": state.candidateTreeRef,
    "candidate_tree_hash": state.candidateTreeHash,
    "delivery_state_before": localDeliveryToJson(state),
    "managed_delta": diffs.mapIt(diffEntryToJson(it)), "prepared_at": utcNow()
  }
  if commitOracleRequired: intent["transactional_oracle_required"] = %true
  checkpointDeliveryEffect(journal, intent)

proc advanceDeliveryEffect(journal: DeliveryEffectJournal; phase: string;
                           detail: JsonNode = nil) =
  if journal.isNil: return
  if journal.record.isNil: deliveryError("delivery journal intent missing")
  let next = journal.record.copy()
  next["phase"] = %phase
  if not detail.isNil:
    for k, v in detail: next[k] = v
  checkpointDeliveryEffect(journal, next)

proc deliveryRecoveryObservation*(doc: ProjectDoc): JsonNode =
  ## This is inspection, not authorization to retry or rollback.
  if not deliveryRecoveryRequired(doc): return newJNull()
  let record = doc.deliveryEffect
  result = %*{"required": true, "effect": record,
    "automatic_relaunch": false, "preimage_matches": false}
  let root = record{"target_root"}.getStr
  if root.len == 0 or not dirExists(root): return
  try:
    let live = treeFingerprint(root)
    let git = observeDeliveryGit(root)
    result["current_tree_hash"] = %live
    result["current_git"] = git
    let baseline = record{"git_before"}
    let matched = live.len > 0 and live == record{"destination_before_hash"}.getStr and
      baseline == git and git{"index_clean"}.getBool
    result["preimage_matches"] = %matched
    let backup = record{"backup_ref"}.getStr
    if backup.len > 0:
      result["backup_matches"] = %(dirExists(backup) and
        treeFingerprint(backup) == record{"backup_hash"}.getStr)
  except CatchableError as e:
    result["inspection_error"] = %e.msg

proc applyDelta(root, desired, backup, message: string;
                diffs: seq[DiffEntry];
                verifyDestination: proc() {.closure.} = nil;
                journal: DeliveryEffectJournal = nil;
                verifyCompensation: proc(root: string): bool {.closure.} = nil): string =
  ## Check all preimages and sources before first write. Never stage unrelated
  ## files. The backup survives failures for explicit recovery.
  requireCleanIndex(root)
  let head = currentHead(root)
  for d in diffs:
    if fileContentHash(safeFile(root, d.path)) != d.beforeHash:
      deliveryError("delivery conflict before apply: " & d.path)
    if fileContentHash(safeFile(backup, d.path)) != d.beforeHash:
      deliveryError("delivery backup mismatch: " & d.path)
    if d.afterHash.len > 0 and
       fileContentHash(safeFile(desired, d.path)) != d.afterHash:
      deliveryError("delivery source mismatch: " & d.path)
    if d.afterHash.len == 0 and
       gitCapture(root, ["--literal-pathspecs", "ls-files", "--error-unmatch", "--", d.path]).exitCode != 0:
      deliveryError("refusing deletion of an untracked path: " & d.path)
  let beforeTree = if journal.isNil: "" else: treeFingerprint(root)
  let gitBeforeDelta = if journal.isNil: newJNull() else: observeDeliveryGit(root)
  var modes = newJObject()
  if not journal.isNil:
    for d in diffs:
      let dest = safeFile(root, d.path)
      let saved = safeFile(backup, d.path)
      let source = safeFile(desired, d.path)
      if regularDeliveryHash(dest) != d.beforeHash or
         regularDeliveryHash(saved) != d.beforeHash or
         regularDeliveryHash(source) != d.afterHash:
        deliveryError("nonregular or changed recovery input: " & d.path)
      if permissionToken(dest) != permissionToken(saved):
        deliveryError("backup mode differs from preimage: " & d.path)
      modes[d.path] = %*{"before": permissionToken(saved), "after": permissionToken(source)}
  advanceDeliveryEffect(journal, "delta_ready", %*{
    "backup_ref": backup, "backup_hash": treeFingerprint(backup),
    "delta_before_hash": beforeTree, "git_before_delta": gitBeforeDelta,
    "managed_modes": modes, "applied_count": 0})
  var paths: seq[string] = @[]
  var applied: seq[DiffEntry] = @[]
  var stagingStarted = false
  try:
    advanceDeliveryEffect(journal, "applying")
    for d in diffs:
      let dest = safeFile(root, d.path)
      if fileContentHash(dest) != d.beforeHash or
         (not journal.isNil and permissionToken(dest) != modes{d.path,"before"}.getStr):
        deliveryError("delivery conflict during apply: " & d.path)
      applied.add(d)
      if d.afterHash.len == 0:
        removeFile(dest)
      else:
        createDir(parentDir(dest))
        let source = safeFile(desired, d.path)
        if not journal.isNil and (regularDeliveryHash(source) != d.afterHash or
           permissionToken(source) != modes{d.path,"after"}.getStr):
          deliveryError("delivery source changed during apply: " & d.path)
        copyFile(source, dest)
        setFilePermissions(dest, getFilePermissions(source))
      if fileContentHash(dest) != d.afterHash or
         (not journal.isNil and permissionToken(dest) != modes{d.path,"after"}.getStr):
        deliveryError("delivery postimage mismatch: " & d.path)
      paths.add(d.path)
      advanceDeliveryEffect(journal, "applying", %*{"applied_count": applied.len})
    if verifyDestination != nil:
      advanceDeliveryEffect(journal, "verifying")
      verifyDestination()
      for d in diffs:
        if fileContentHash(safeFile(root, d.path)) != d.afterHash:
          deliveryError("destination check altered managed path: " & d.path)
    if currentHead(root) != head:
      deliveryError("HEAD changed during delivery")
    requireCleanIndex(root)
    advanceDeliveryEffect(journal, "staging")
    if paths.len > 0:
      stagingStarted = true
      discard checkedGit(root, @["--literal-pathspecs", "add", "-A", "--"] & paths)
    ## --only scopes the commit even if another actor stages unrelated work.
    let commitMessage = if journal.isNil: message
      else: message & "\n\nNF-Delivery-Effect: " & sha256Hex(journal.effectId)
    var args = @["--literal-pathspecs", "commit", "--only", "--allow-empty", "-m", commitMessage]
    if paths.len > 0: args.add(@["--"] & paths)
    let expectedTree = if journal.isNil: "" else: checkedGit(root, ["write-tree"])
    advanceDeliveryEffect(journal, "commit_ready", %*{
      "destination_after_hash": treeFingerprint(root),
      "expected_commit_tree": expectedTree, "commit_message": commitMessage})
    discard checkedGit(root, args)
    result = checkedGit(root, ["rev-parse", "HEAD"])
    advanceDeliveryEffect(journal, "git_committed", %*{"observed_commit": result})
  except CatchableError as e:
    ## Do not reset a branch or overwrite a concurrent external edit. For
    ## recoverable failures undo only our own effects; retain backup otherwise.
    if currentHead(root) != head:
      deliveryError("delivery outcome uncertain; inspect HEAD and backup " & backup & ": " & e.msg)
    var uncertain = false
    for d in applied:
      try:
        let dest = safeFile(root, d.path)
        let live = fileContentHash(dest)
        if live == d.beforeHash and (journal.isNil or
           permissionToken(dest) == modes{d.path,"before"}.getStr): continue
        if live != d.afterHash or (not journal.isNil and
           permissionToken(dest) != modes{d.path,"after"}.getStr):
          uncertain = true
          continue
        if d.beforeHash.len == 0:
          if fileExists(dest): removeFile(dest)
        else:
          createDir(parentDir(dest))
          let source = safeFile(backup, d.path)
          copyFile(source, dest)
          setFilePermissions(dest, getFilePermissions(source))
      except CatchableError:
        uncertain = true
    if stagingStarted:
      let reset = if head.len > 0:
        gitCapture(root, @["--literal-pathspecs", "reset", head, "--"] & paths)
      else:
        gitCapture(root, @["--literal-pathspecs", "rm", "--cached", "-f", "--ignore-unmatch", "--"] & paths)
      if reset.exitCode != 0: uncertain = true
    if not journal.isNil:
      # No success is inferred from a prefix of restored managed paths.
      # Require the entire observed pre-delta tree, head, branch and index.
      try:
        for d in diffs:
          if permissionToken(safeFile(root, d.path)) != modes{d.path,"before"}.getStr:
            uncertain = true
        if not uncertain and beforeTree.len > 0 and treeFingerprint(root) == beforeTree and
           observeDeliveryGit(root) == gitBeforeDelta and gitBeforeDelta{"index_clean"}.getBool and
           (verifyCompensation.isNil or verifyCompensation(root)):
          advanceDeliveryEffect(journal, "compensated", %*{
            "failure": e.msg, "compensated_tree_hash": beforeTree})
        else:
          uncertain = true
      except CatchableError:
        uncertain = true
    deliveryError((if uncertain: "delivery recovery uncertain; " else: "delivery refused; ") &
      "backup=" & backup & ": " & e.msg)

proc verifyMissionTree(doc: ProjectDoc; root, expectedHash: string;
                       binding: JsonNode; treeRole: string;
                       runner: CheckRunnerPort; artifactStore: ArtifactStore): JsonNode =
  if binding.isNil or missionDeliveryBinding(doc) != binding:
    deliveryError("mission recipe or requirements changed during delivery")
  if expectedHash.len == 0 or treeFingerprint(root) != expectedHash:
    deliveryError(treeRole & " tree changed before mission verification")
  let dv = runFinalChecksOnFrozen(doc, exactRoot(root), runner = runner,
    artifactStore = artifactStore, proofHash = expectedHash)
  if sealBlockedByObligations(dv):
    deliveryError(treeRole & " mission verification failed: " & dv.reason)
  if treeFingerprint(root) != expectedHash or missionDeliveryBinding(doc) != binding:
    deliveryError(treeRole & " mission identity changed during verification")
  result = %*{
    "ok": true, "root": exactRoot(root), "tree_hash": expectedHash,
    "proof_scope": "mission_obligations", "tree_role": treeRole,
    "mission_verified": true, "mission_binding": binding,
    "mission_verdict": publishDeliveryVerdict(dv),
    "mission_ledger": verdictLedgerToJson(dv.ledger), "verified_at": utcNow()
  }
  if not hasMissionTreeProof(result, treeRole):
    deliveryError(treeRole & " mission proof does not cover its active contract")

proc deliveredReceipt(state: LocalDeliveryState; root, branch, commit, backup, backupHash: string;
                      protections, proof: JsonNode): LocalDeliveryState =
  var info = protections.copy()
  info["destination_proof"] = proof
  let binding = state.userProtections{"mission_binding"}
  let candidateProof = state.userProtections{"candidate_mission_proof"}
  if not binding.isNil: info["mission_binding"] = binding
  if not candidateProof.isNil: info["candidate_mission_proof"] = candidateProof
  for name in ["diff_base_ref", "diff_base_hash", "preview_oracle_path", "preview_oracle_hash"]:
    info[name] = %state.userProtections{name}.getStr
  result = state
  result.seal = ssDelivered
  result.deliveredAt = utcNow()
  result.deliveredCommit = commit
  result.deliveredBranch = branch
  result.userProtections = info
  result.priorDeliveryRef = backup
  result.priorDeliveryHash = backupHash
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)

proc rolledBackReceipt(state: LocalDeliveryState; root: string): LocalDeliveryState =
  result = state
  result.seal = ssInspected
  result.preview = default(PreviewResult)
  result.executedAt = ""
  result.acceptedAt = ""
  result.deliveredCommit = ""
  result.deliveredAt = ""
  result.priorDeliveryRef = ""
  result.priorDeliveryHash = ""
  result.userProtections = captureUserProtections(root)
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)

proc deliverLocalTree*(
    state: LocalDeliveryState;
    targetRoot: string;
    branchName = "nf/delivery";
    missionDoc: ProjectDoc = ProjectDoc();
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil;
    journal: DeliveryEffectJournal = nil;
    commitGate: DeliveryCommitGate = nil
): LocalDeliveryState =
  if state.seal != ssAccepted:
    deliveryError("deliver requires accepted seal")
  if targetRoot.len == 0 or state.baseTreeRef.len == 0 or
     exactRoot(targetRoot) != exactRoot(state.baseTreeRef):
    deliveryError("delivery target must match inspected destination")
  if exactRoot(targetRoot) == exactRoot(state.candidateTreeRef):
    deliveryError("candidate and delivery destination must be distinct")
  if treeFingerprint(state.candidateTreeRef) != state.candidateTreeHash:
    deliveryError("candidate modified between accept and deliver — refused")
  let binding = state.userProtections{"mission_binding"}
  let boundObligations = binding{"obligation_ids"}.getElems
  let missionIds = finalObligationIds(missionDoc)
  let hasMission = missionDoc.projectId.len > 0 and missionIds.len > 0
  if boundObligations.len > 0 and not hasMission:
    deliveryError("mission-bound delivery requires the active project contract")
  if missionDoc.projectId.len > 0 and missionDoc.currentPlanVersion > 0 and not hasMission:
    deliveryError("planned mission has no final obligations to verify")
  if hasMission:
    if missionDoc.cwd.len == 0 or exactRoot(missionDoc.cwd) != exactRoot(targetRoot):
      deliveryError("mission destination differs from project cwd")
    if binding.isNil or binding != missionDeliveryBinding(missionDoc):
      deliveryError("delivery requirements or recipe changed since inspection; inspect again")
  let oracle = state.userProtections{"preview_oracle_path"}.getStr
  let oracleHash = state.userProtections{"preview_oracle_hash"}.getStr
  if oracle.len > 0 and (oracleHash.len == 0 or fileContentHash(oracle) != oracleHash):
    deliveryError("preview oracle missing or changed")
  let hasPreview = oracle.len > 0 or state.preview.command.strip().len > 0
  let candidateProof = state.userProtections{"candidate_mission_proof"}
  if hasPreview:
    if not state.preview.ok or state.preview.treeHashAtPreview != state.candidateTreeHash:
      deliveryError("delivery preview proof missing or stale")
  elif not hasMission or not hasMissionTreeProof(candidateProof, "candidate") or
       candidateProof{"root"}.getStr != exactRoot(state.candidateTreeRef) or
       candidateProof{"tree_hash"}.getStr != state.candidateTreeHash or
       candidateProof{"mission_binding"} != binding:
    deliveryError("delivery requires a recorded preview or verified candidate mission")
  requireIndependentOracle(oracle, state.candidateTreeRef)
  requireIndependentOracle(oracle, targetRoot)
  let conflicts = detectDeliveryConflicts(state, targetRoot)
  if conflicts.len > 0:
    deliveryError("delivery conflict on owner-modified paths: " & conflicts.join(", "))
  let diffs = managedDiffs(state)
  let br = if branchName.len > 0: branchName else: "nf/delivery"
  # Refuse a known dirty index before opening a journal or changing Git.
  if isGitRepo(targetRoot): requireCleanIndex(targetRoot)
  # Guarded transactions must start in their existing delivery branch.
  # Compensation may undo our file delta, not a branch switch or repo init.
  if not commitGate.isNil:
    if journal.isNil or not hasMission or commitGate.verify.isNil or
        commitGate.compensated.isNil or not isGitRepo(targetRoot) or
        checkedGit(targetRoot, ["symbolic-ref", "--short", "HEAD"]) != br:
      deliveryError("transactional oracle requires a journal and existing delivery branch")
  beginDeliveryEffect(journal, "deliver", targetRoot, br, state, diffs,
    commitOracleRequired = not commitGate.isNil)
  createDir(targetRoot)
  ensureGitRepo(targetRoot)
  requireCleanIndex(targetRoot)
  selectDeliveryBranch(targetRoot, br)
  let backup = backupDelta(targetRoot, diffs)
  let backupHash = treeFingerprint(backup)
  var protections = captureUserProtections(targetRoot)
  protections["rollback_version"] = %1
  protections["delivery_target"] = %exactRoot(targetRoot)
  protections["managed_delta"] = %diffs.mapIt(diffEntryToJson(it))
  advanceDeliveryEffect(journal, "intent", %*{"prepared_protections": protections})
  var destinationProof: JsonNode
  let verifyDestination: proc() {.closure.} = proc() =
    let live = treeFingerprint(targetRoot)
    destinationProof = %*{
      "ok": false, "root": exactRoot(targetRoot), "tree_hash": live,
      "proof_scope": "none", "tree_role": "destination",
      "preview_verified": false, "mission_verified": false,
      "candidate_tree_hash": state.candidateTreeHash
    }
    if hasPreview:
      if oracle.len > 0 and fileContentHash(oracle) != oracleHash:
        deliveryError("preview oracle changed before destination check")
      let proof = executeDeliveryCheck(targetRoot, oracle, state.preview.command, state.preview.exampleInput)
      if not proof.ok:
        deliveryError("destination verification failed: " & proof.oracleOutput & " " & proof.stdoutText)
      if treeFingerprint(targetRoot) != live or live != proof.treeHashAtPreview:
        deliveryError("destination changed during verification")
      destinationProof["ok"] = %true
      destinationProof["proof_scope"] = %"preview_command_or_oracle"
      destinationProof["preview_verified"] = %true
      destinationProof["oracle_path"] = %oracle
      destinationProof["oracle_hash"] = %oracleHash
      destinationProof["oracle_output"] = %proof.oracleOutput
      destinationProof["stdout"] = %proof.stdoutText
      destinationProof["exit_code"] = %proof.exitCode
      destinationProof["verified_at"] = %utcNow()
    if hasMission:
      # Verify the materialized destination, including owner files preserved
      # by the delta. Never reuse the candidate's ledger or its tree hash.
      let proof = verifyMissionTree(missionDoc, targetRoot, live, binding,
        "destination", runner, artifactStore)
      for k, v in proof: destinationProof[k] = v
    if not commitGate.isNil:
      var gate: JsonNode
      try:
        gate = commitGate.verify(missionDoc, targetRoot)
      except CatchableError: discard
      if gate{"schema"}.getStr != DeliveryCommitOracleSchema or
          (gate{"ok"} != %false and not commitOracleProofValid(gate, missionDoc, targetRoot, live)):
        gate = %*{"schema":DeliveryCommitOracleSchema,"ok":false,
          "status":"integrity_refused","reason":"receipt_invalid","root":targetRoot,
          "project_id":missionDoc.projectId,"plan_version":missionDoc.currentPlanVersion,
          "tree_hash":live,"candidate_tree_hash":state.candidateTreeHash}
      # Journal the refusal too, before throwing into managed-delta compensation.
      advanceDeliveryEffect(journal, "verifying", %*{"transactional_oracle":gate})
      if not commitOracleProofValid(gate, missionDoc, targetRoot, live) or
          treeFingerprint(targetRoot) != live:
        deliveryError("independent transactional oracle refused destination")
      destinationProof["transactional_oracle_required"] = %true
      destinationProof["transactional_oracle"] = gate
    if treeFingerprint(state.candidateTreeRef) != state.candidateTreeHash or
       (oracle.len > 0 and fileContentHash(oracle) != oracleHash):
      deliveryError("candidate or preview oracle changed during delivery")
    advanceDeliveryEffect(journal, "verified", %*{"destination_proof": destinationProof})
  let compensation: proc(root: string): bool {.closure.} =
    if commitGate.isNil: nil else: commitGate.compensated
  let commit = applyDelta(targetRoot, state.candidateTreeRef, backup,
    "nf-local-delivery " & state.candidateId & " " & state.candidateTreeHash,
    diffs, verifyDestination, journal = journal, verifyCompensation = compensation)
  if destinationProof{"tree_hash"}.getStr != treeFingerprint(targetRoot) or
     (oracle.len > 0 and fileContentHash(oracle) != oracleHash) or
     (hasMission and missionDeliveryBinding(missionDoc) != binding) or
     (not commitGate.isNil and not commitOracleProofValid(
       destinationProof{"transactional_oracle"}, missionDoc, targetRoot,
       destinationProof{"tree_hash"}.getStr)):
    destinationProof["ok"] = %false
  result = deliveredReceipt(state, targetRoot, br, commit, backup, backupHash,
    protections, destinationProof)

proc deliveryProjection*(doc: ProjectDoc): JsonNode =
  ## One projection for CLI, Studio and public command reports. An accepted
  ## candidate is never proof of the current destination.
  let state = doc.localDelivery
  let proof = state{"user_protections", "destination_proof"}
  let root = proof{"root"}.getStr
  let hash = proof{"tree_hash"}.getStr
  let sameCandidate = doc.acceptedTreeHash.len > 0 and
    state{"candidate_tree_hash"}.getStr == doc.acceptedTreeHash
  let sealed = state{"seal"}.getStr == "delivered" and sameCandidate
  var fresh = false
  if sealed and proof{"ok"}.getBool and root.len > 0 and hash.len > 0:
    try: fresh = dirExists(root) and treeFingerprint(root) == hash
    except CatchableError: fresh = false
  let scope = proof{"proof_scope"}.getStr("legacy_preview_or_unknown")
  var missionFresh = false
  if fresh and hasMissionDestinationProof(proof):
    try:
      missionFresh = proof{"mission_binding"} == missionDeliveryBinding(doc) and
        proof{"candidate_tree_hash"}.getStr == doc.acceptedTreeHash and
        doc.cwd.len > 0 and exactRoot(doc.cwd) == exactRoot(root)
      if proof{"transactional_oracle_required"}.getBool or
          doc.deliveryEffect{"transactional_oracle_required"}.getBool:
        missionFresh = missionFresh and
          proof{"transactional_oracle_required"} == %true and
          commitOracleProofValid(proof{"transactional_oracle"}, doc, root, hash) and
          proof{"transactional_oracle"} == doc.deliveryEffect{"transactional_oracle"}
    except CatchableError:
      missionFresh = false
  let status =
    if missionFresh: "delivered_local"
    elif fresh and scope != "mission_obligations": "delivered_preview_only"
    elif sealed: "delivery_stale"
    elif doc.lastVerdict == "delivery_pending": "delivery_pending"
    elif doc.acceptedTreeRef.len > 0: "candidate_only"
    else: "not_ready"
  result = %*{
    "delivery_status": status,
    "candidate_only": (doc.acceptedTreeRef.len > 0 and not fresh),
    "materialized_local": fresh,
    "destination_tree": (if sealed: root else: ""),
    "destination_hash": (if sealed: hash else: ""),
    "destination_verified": missionFresh,
    "destination_preview_verified": (fresh and
      (scope != "mission_obligations" or proof{"preview_verified"}.getBool)),
    "destination_proof_scope": (if sealed: scope else: "none")
  }
  if sealed and proof != nil:
    result["destination_proof"] = proof
  if deliveryRecoveryRequired(doc):
    result["delivery_status"] = %"delivery_reconciliation_required"
    result["destination_verified"] = %false
    result["destination_preview_verified"] = %false
    result["materialized_local"] = %false
    # Keep Studio's read model free of Git subprocesses. Explicit status
    # and reconciliation perform the full observational comparison.
    result["delivery_recovery"] = %*{"required": true, "effect": doc.deliveryEffect,
      "automatic_relaunch": false, "preimage_matches": newJNull()}

proc materializeDeliverLocalOnSuccess*(
    doc: var ProjectDoc;
    oraclePath = "";
    previewCommand = "";
    exampleInput = "";
    deliveryBranch = "nf/delivery";
    targetRoot = "";
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil;
    journal: DeliveryEffectJournal = nil;
    commitGate: DeliveryCommitGate = nil
): tuple[ok: bool; state: LocalDeliveryState; message: string; seal: string] =
  ## After mission closure: inspect → optional preview or candidate mission
  ## verification → accept → verify mission on the materialized destination.
  if deliveryRecoveryRequired(doc):
    return (false, loadDeliveryState(doc), "delivery reconciliation required; no automatic replay", "unknown")
  let cand =
    if doc.acceptedTreeRef.len > 0: doc.acceptedTreeRef
    else: ""
  if cand.len == 0 or not dirExists(cand):
    return (false, LocalDeliveryState(schema: LocalDeliverySchema, seal: ssNone),
            "no accepted candidate to materialize", "none")
  let target = if targetRoot.len > 0: targetRoot else: doc.cwd
  if target.len == 0:
    return (false, LocalDeliveryState(schema: LocalDeliverySchema, seal: ssNone),
            "delivery destination (cwd) required", "none")
  if finalObligationIds(doc).len == 0:
    return (false, LocalDeliveryState(schema: LocalDeliverySchema, seal: ssNone),
            "deliver_local_on_success requires final mission obligations; preview is insufficient",
            "none")
  try:
    let prior = loadDeliveryState(doc)
    if prior.seal == ssDelivered and prior.candidateTreeHash == doc.acceptedTreeHash:
      if deliveryProjection(doc){"destination_verified"}.getBool and
         prior.userProtections{"destination_proof", "root"}.getStr == exactRoot(target) and
         (commitGate.isNil or prior.userProtections{"destination_proof","transactional_oracle_required"} == %true):
        doc.lastVerdict = "delivered_local"
        doc.nextAction = "status"
        return (true, prior, "existing delivery receipt still matches destination", $prior.seal)
      return (false, prior, "previous delivery does not match destination; inspect explicitly", $prior.seal)
    if doc.deliveryBaseRef.len == 0:
      return (false, prior, "no pre-effect delivery base; inspect and accept explicitly", $prior.seal)
    if doc.acceptedTreeHash.len == 0 or treeFingerprint(cand) != doc.acceptedTreeHash:
      return (false, prior, "accepted candidate proof stale", $prior.seal)
    var state = inspectCandidateTree(doc, cand, target)
    if oraclePath.strip().len > 0 or previewCommand.strip().len > 0:
      state = previewCandidateTree(state, oraclePath, previewCommand, exampleInput)
      if state.seal != ssExecuted:
        storeDeliveryState(doc, state)
        return (false, state,
                "preview failed before materialize: " & state.preview.oracleOutput,
                $state.seal)
      state = acceptCandidateTree(state)
    else:
      # A planned mission can be accepted by its own executed obligations;
      # no fabricated preview success or extra user command is required.
      let binding = state.userProtections{"mission_binding"}
      let proof = verifyMissionTree(doc, cand, state.candidateTreeHash,
        binding, "candidate", runner, artifactStore)
      state.userProtections["candidate_mission_proof"] = proof
      state.userProtections["acceptance_scope"] = %"mission_obligations"
      state.seal = ssAccepted
      state.executedAt = utcNow()
      state.acceptedAt = state.executedAt
      state.fingerprint = localDeliveryFingerprint(state)
    storeDeliveryState(doc, state)
    state = deliverLocalTree(state, target, deliveryBranch,
      missionDoc = doc, runner = runner, artifactStore = artifactStore, journal = journal,
      commitGate = commitGate)
    storeDeliveryState(doc, state)
    # Prepare the completed record in memory for proof projection. The caller
    # still owns the atomic final journal/document commit; on refusal restore
    # the pending record. No durable hold is independently cleared here.
    if not commitGate.isNil: finishDeliveryEffect(doc, journal, true)
    if not deliveryProjection(doc){"destination_verified"}.getBool:
      if not commitGate.isNil: finishDeliveryEffect(doc, journal, false)
      return (false, state, "destination or mission proof changed after verification; inspect explicitly", $state.seal)
    doc.lastVerdict = "delivered_local"
    doc.nextAction = "status"
    return (true, state, "materialized to " & target, $state.seal)
  except CatchableError as e:
    let st = loadDeliveryState(doc)
    return (false, st, e.msg, $st.seal)

proc branchAdvancedPastDelivery*(
    targetRoot: string;
    deliveredCommit: string
): bool =
  ## Any different HEAD is unsafe, including divergent history.
  deliveredCommit.len == 0 or not isGitRepo(targetRoot) or
    currentHead(targetRoot) != deliveredCommit

proc rollbackLocalDelivery*(
    state: LocalDeliveryState;
    targetRoot: string;
    force = false;
    journal: DeliveryEffectJournal = nil
): LocalDeliveryState =
  if state.seal != ssDelivered:
    deliveryError("rollback requires delivered seal")
  if state.userProtections{"rollback_version"}.getInt != 1 or
     state.userProtections{"delivery_target"}.getStr != exactRoot(targetRoot):
    deliveryError("rollback requires a versioned preimage for this destination")
  if state.priorDeliveryRef.len == 0 or
     not dirExists(state.priorDeliveryRef) or
     exactRoot(state.priorDeliveryRef) == exactRoot(targetRoot) or
     treeFingerprint(state.priorDeliveryRef) != state.priorDeliveryHash:
    deliveryError("rollback preimage missing or changed")
  ## Force cannot authorize overwriting a divergent history or dirty path.
  discard force
  if branchAdvancedPastDelivery(targetRoot, state.deliveredCommit) or
     checkedGit(targetRoot, ["symbolic-ref", "--short", "HEAD"]) != state.deliveredBranch:
    deliveryError("branch advanced or changed; remit to verification")
  requireCleanIndex(targetRoot)
  var inverse: seq[DiffEntry] = @[]
  for n in state.userProtections{"managed_delta"}.getElems:
    let d = diffEntryFromJson(n)
    var rev = d
    rev.beforeHash = d.afterHash
    rev.afterHash = d.beforeHash
    rev.change = if rev.afterHash.len == 0: "delete"
                 elif rev.beforeHash.len == 0: "create"
                 else: "modify"
    if fileContentHash(safeFile(targetRoot, rev.path)) != rev.beforeHash:
      deliveryError("rollback conflict on owner-modified path: " & rev.path)
    inverse.add(rev)
  beginDeliveryEffect(journal, "rollback", targetRoot, state.deliveredBranch, state, inverse)
  let backup = backupDelta(targetRoot, inverse)
  discard applyDelta(targetRoot, state.priorDeliveryRef, backup,
    "nf-local-rollback " & state.deliveredCommit, inverse, journal = journal)
  result = rolledBackReceipt(state, targetRoot)



# Recovery never replays an oracle, provider call, Git commit or checkout.
type RecoveryInputs = object
  record: JsonNode
  state: LocalDeliveryState
  root, backup, beforeHash: string
  beforeGit: JsonNode
  diffs: seq[DiffEntry]
  modes: JsonNode

proc recoveryInputs(doc: ProjectDoc): RecoveryInputs =
  let rec = doc.deliveryEffect
  if not deliveryRecoveryRequired(doc) or rec{"schema"}.getStr != "nimfactory.delivery-effect/0.1" or
     rec{"recovery_version"}.getInt != 1 or rec{"project_id"}.getStr != doc.projectId or
     rec{"plan_version"}.getInt(-1) != doc.currentPlanVersion or
     rec{"operation"}.getStr notin ["deliver", "rollback"]:
    deliveryError("journal lacks supported recovery identity")
  result.record = rec
  result.root = rec{"target_root"}.getStr
  result.backup = rec{"backup_ref"}.getStr
  result.beforeHash = rec{"delta_before_hash"}.getStr
  result.beforeGit = rec{"git_before_delta"}
  if result.root.len == 0 or doc.cwd.len == 0 or exactRoot(doc.cwd) != exactRoot(result.root) or
     not dirExists(result.root) or symlinkExists(result.root) or
     result.beforeHash.len == 0 or not result.beforeGit{"git_present"}.getBool or
     not result.beforeGit{"index_clean"}.getBool:
    deliveryError("journal destination or Git baseline missing")
  if exactRoot(checkedGit(result.root, ["rev-parse", "--show-toplevel"])) != exactRoot(result.root):
    deliveryError("recovery requires the original repository root")
  let gitDir = checkedGit(result.root, ["rev-parse", "--absolute-git-dir"])
  let backupParent = exactRoot(gitDir / "nimfactory-delivery")
  if result.backup.len == 0 or exactRoot(parentDir(result.backup)) != backupParent or
     symlinkExists(backupParent) or symlinkExists(result.backup) or
     not dirExists(result.backup) or rec{"backup_hash"}.getStr.len == 0 or
     treeFingerprint(result.backup) != rec{"backup_hash"}.getStr:
    deliveryError("recorded recovery backup missing, aliased or changed")
  result.state = localDeliveryFromJson(rec{"delivery_state_before"})
  validateLocalDelivery(result.state)
  if result.state.fingerprint.len == 0 or
     localDeliveryFingerprint(result.state) != result.state.fingerprint or
     result.state.candidateTreeHash != rec{"candidate_tree_hash"}.getStr or
     result.state.candidateTreeRef != rec{"candidate_tree_ref"}.getStr:
    deliveryError("recorded delivery state identity changed")
  let delta = rec{"managed_delta"}
  result.modes = rec{"managed_modes"}
  if delta.isNil or delta.kind != JArray or result.modes.isNil or result.modes.kind != JObject:
    deliveryError("recovery delta or mode evidence missing")
  for item in delta:
    let d = diffEntryFromJson(item)
    if result.diffs.anyIt(it.path == d.path) or d.change notin ["create","modify","delete"]:
      deliveryError("invalid recovery delta")
    let saved = safeFile(result.backup, d.path)
    let mode = result.modes{d.path}
    if mode.isNil or regularDeliveryHash(saved) != d.beforeHash or
       permissionToken(saved) != mode{"before"}.getStr:
      deliveryError("recovery backup preimage changed: " & d.path)
    result.diffs.add(d)
  if rec{"operation"}.getStr == "deliver":
    if result.state.seal != ssAccepted or
       %managedDiffs(result.state).mapIt(diffEntryToJson(it)) != delta:
      deliveryError("recorded delivery delta does not match inspected candidate")
  else:
    if result.state.seal != ssDelivered or result.state.deliveredCommit != result.beforeGit{"head"}.getStr:
      deliveryError("rollback baseline differs from prior delivery")
    var expected = newJArray()
    for item in result.state.userProtections{"managed_delta"}.getElems:
      let d = diffEntryFromJson(item)
      var inv = d
      inv.beforeHash = d.afterHash
      inv.afterHash = d.beforeHash
      inv.change = if inv.afterHash.len == 0: "delete"
                   elif inv.beforeHash.len == 0: "create" else: "modify"
      expected.add(diffEntryToJson(inv))
    if expected != delta: deliveryError("rollback inverse delta mismatch")

proc rawGit(root: string; args: seq[string]): tuple[ok: bool; output: string] =
  let child = startProcess("git", workingDir = root, args = args,
    options = {poUsePath, poStdErrToStdOut})
  defer: child.close()
  result.output = child.outputStream.readAll()
  result.ok = child.waitForExit() == 0

proc recoverCommittedDelivery*(doc: ProjectDoc): tuple[state: LocalDeliveryState; observation: JsonNode] =
  let x = recoveryInputs(doc)
  let rec = x.record
  if rec{"phase"}.getStr notin ["commit_ready", "git_committed"]:
    deliveryError("no recorded commit boundary")
  let git = observeDeliveryGit(x.root)
  let head = git{"head"}.getStr
  let parent = x.beforeGit{"head"}.getStr
  if head.len == 0 or head == parent or not git{"index_clean"}.getBool or
     git{"branch"}.getStr != rec{"requested_branch"}.getStr or
     git{"branch"}.getStr != x.beforeGit{"branch"}.getStr or
     (rec{"observed_commit"}.getStr.len > 0 and rec{"observed_commit"}.getStr != head):
    deliveryError("commit or Git state not attributable to recorded effect")
  let lineage = checkedGit(x.root, ["rev-list", "--parents", "-n", "1", head])
  let expectedLineage = if parent.len > 0: head & " " & parent else: head
  let committedTree = checkedGit(x.root, ["rev-parse", head & "^{tree}"])
  let message = checkedGit(x.root, ["show", "-s", "--format=%B", head])
  let live = treeFingerprint(x.root)
  if lineage != expectedLineage or rec{"expected_commit_tree"}.getStr.len == 0 or
     committedTree != rec{"expected_commit_tree"}.getStr or
     message != rec{"commit_message"}.getStr or
     not message.endsWith("NF-Delivery-Effect: " & sha256Hex(rec{"effect_id"}.getStr)) or
     live.len == 0 or live != rec{"destination_after_hash"}.getStr:
    deliveryError("commit ancestry, tree, nonce or destination differs")
  let changed = rawGit(x.root, @["diff-tree", "--root", "--no-commit-id",
    "--name-only", "--no-renames", "-r", "-z", head])
  if not changed.ok: deliveryError("cannot inspect committed delta")
  for path in changed.output.split('\0'):
    if path.len > 0 and not x.diffs.anyIt(it.path == path):
      deliveryError("commit contains path outside recorded delta: " & path)
  for d in x.diffs:
    let dest = safeFile(x.root, d.path)
    if regularDeliveryHash(dest) != d.afterHash or
       permissionToken(dest) != x.modes{d.path,"after"}.getStr:
      deliveryError("committed postimage changed: " & d.path)
    let blob = rawGit(x.root, @["cat-file", "blob", head & ":" & d.path])
    if d.afterHash.len == 0:
      if blob.ok: deliveryError("committed deletion missing: " & d.path)
    elif not blob.ok or sha256Hex(blob.output) != d.afterHash:
      deliveryError("committed bytes differ from recorded postimage: " & d.path)
  if rec{"operation"}.getStr == "deliver":
    let proof = rec{"destination_proof"}
    let protections = rec{"prepared_protections"}
    let oracle = x.state.userProtections{"preview_oracle_path"}.getStr
    if proof.isNil or not proof{"ok"}.getBool or proof{"root"}.getStr != exactRoot(x.root) or
       proof{"tree_hash"}.getStr != live or
       proof{"candidate_tree_hash"}.getStr != x.state.candidateTreeHash or
       doc.acceptedTreeHash != x.state.candidateTreeHash or
       treeFingerprint(x.state.candidateTreeRef) != x.state.candidateTreeHash or
       (oracle.len > 0 and fileContentHash(oracle) != x.state.userProtections{"preview_oracle_hash"}.getStr) or
       protections.isNil or protections{"rollback_version"}.getInt != 1 or
       protections{"delivery_target"}.getStr != exactRoot(x.root) or
       protections{"managed_delta"} != rec{"managed_delta"}:
      deliveryError("destination proof, candidate or rollback metadata missing or stale")
    if rec{"transactional_oracle_required"}.getBool:
      # Never promote a mission-only proof of a guarded commit.
      if proof{"transactional_oracle_required"} != %true or
          proof{"transactional_oracle"} != rec{"transactional_oracle"} or
          not commitOracleProofValid(rec{"transactional_oracle"}, doc, exactRoot(x.root), live):
        deliveryError("transactional oracle proof missing or stale")
    if finalObligationIds(doc).len > 0:
      if not hasMissionDestinationProof(proof) or proof{"mission_binding"} != missionDeliveryBinding(doc):
        deliveryError("active mission proof no longer matches")
    elif doc.currentPlanVersion > 0 or proof{"proof_scope"}.getStr != "preview_command_or_oracle" or
         not proof{"preview_verified"}.getBool:
      deliveryError("no valid manual preview receipt")
    result.state = deliveredReceipt(x.state, x.root, git{"branch"}.getStr, head,
      x.backup, rec{"backup_hash"}.getStr, protections, proof)
  else:
    result.state = rolledBackReceipt(x.state, x.root)
  if observeDeliveryGit(x.root) != git or treeFingerprint(x.root) != live:
    deliveryError("destination changed during commit reconciliation")
  result.observation = %*{"commit": head, "parent": parent,
    "commit_tree": committedTree, "commit_message": message,
    "current_tree_hash": live, "current_git": git, "backup_hash": rec{"backup_hash"},
    "operation": rec{"operation"}, "receipt_fingerprint": result.state.fingerprint}

proc partialRecoveryObservation(x: RecoveryInputs): JsonNode =
  if x.record{"phase"}.getStr notin ["delta_ready", "applying", "restoring_preimage"]:
    deliveryError("partial restore limited to the pre-staging apply boundary")
  if treeFingerprint(x.backup) != x.record{"backup_hash"}.getStr:
    deliveryError("recovery backup changed during restore")
  let git = observeDeliveryGit(x.root)
  if git != x.beforeGit or not git{"index_clean"}.getBool:
    deliveryError("Git branch, HEAD or index changed; refuse restoration")
  var overlay = initTable[string, string]()
  var paths = newJArray()
  for d in x.diffs:
    let dest = safeFile(x.root, d.path)
    let hash = regularDeliveryHash(dest)
    let mode = permissionToken(dest)
    let before = hash == d.beforeHash and mode == x.modes{d.path,"before"}.getStr
    let after = hash == d.afterHash and mode == x.modes{d.path,"after"}.getStr
    if not before and not after:
      deliveryError("unrecognized owner/partial file state: " & d.path)
    overlay[d.path] = if d.beforeHash.len == 0: "" else: safeFile(x.backup, d.path)
    if not before: paths.add(%d.path)
  let projected = treeFingerprintOverlay(x.root, overlay)
  if projected != x.beforeHash:
    deliveryError("outside-delta content changed; refusing partial restore")
  %*{"virtual_preimage_hash": projected, "current_tree_hash": treeFingerprint(x.root),
     "current_git": git, "backup_hash": x.record{"backup_hash"}, "restore_paths": paths}

proc restoreInterruptedDelta*(doc: ProjectDoc;
    authorize: proc(observation: JsonNode) {.closure.};
    fence: proc() {.closure.}): JsonNode =
  let x = recoveryInputs(doc)
  let before = partialRecoveryObservation(x)
  if authorize.isNil or fence.isNil: deliveryError("restore requires a durable recovery lease")
  authorize(before)
  for d in x.diffs:
    fence()
    # Full preflight is repeated before each write. No third state, no owner
    # changes outside the delta, no index modification.
    let observed = partialRecoveryObservation(x)
    let dest = safeFile(x.root, d.path)
    if not observed{"restore_paths"}.getElems.anyIt(it.getStr == d.path): continue
    if d.beforeHash.len == 0:
      removeFile(dest)
    else:
      let source = safeFile(x.backup, d.path)
      if regularDeliveryHash(source) != d.beforeHash or
         permissionToken(source) != x.modes{d.path,"before"}.getStr:
        deliveryError("recovery preimage changed before copy: " & d.path)
      createDir(parentDir(dest))
      copyFile(source, dest)
      setFilePermissions(dest, getFilePermissions(source))
    if regularDeliveryHash(dest) != d.beforeHash or
       permissionToken(dest) != x.modes{d.path,"before"}.getStr:
      deliveryError("restore postimage mismatch: " & d.path)
  fence()
  result = partialRecoveryObservation(x)
  if result{"restore_paths"}.len != 0 or result{"current_tree_hash"}.getStr != x.beforeHash:
    deliveryError("restored tree does not match recorded preimage")
  result["preimage_matches"] = %true
