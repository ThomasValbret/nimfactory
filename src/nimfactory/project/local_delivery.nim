## D1 — inspect / preview / accept / deliver / rollback for a candidate tree.
## Domain-pure: std + contracts + tree_id / delivery / types. No SDK imports.

import std/[os, osproc, strutils, sequtils, tables, times, json, algorithm, tempfiles]
import ../contracts/[local_delivery, errors, ids]
import ../artifacts/sha256
import ./[types, tree_id, delivery]

export local_delivery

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
  let baseHash = if base.len > 0 and dirExists(base): treeFingerprint(base) else: ""
  let diffs = buildMultifileDiff(base, cand, reqs.explicitObligations, doc.steps)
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
    userProtections: newJObject()
  )
  ## Preserve prior delivery tip if any.
  let prior = loadDeliveryState(doc)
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

proc runPreviewOracle*(
    candidateRoot, oraclePath, previewCommand, exampleInput: string
): PreviewResult =
  ## Temporary runner: exact candidate copy + optional CLI binary + oracle.
  ## Empty preview (no command and no oracle) stays inspection — does not prove
  ## execution (M11 §2.1).
  let runner = createTempDir("nf-preview-", "")
  copyTreeFiltered(candidateRoot, runner)
  result.runnerDir = runner
  result.treeHashAtPreview = treeFingerprint(runner)
  result.exampleInput = exampleInput
  result.budgetMicroUsd = "0"
  let hasCmd = previewCommand.strip().len > 0
  let hasOracle = oraclePath.strip().len > 0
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
    if exampleInput.len > 0:
      let inFile = runner / ".nf_preview_input.txt"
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
    if not fileExists(oraclePath):
      result.oracleOk = false
      result.oracleOutput = "oracle missing: " & oraclePath
      result.ok = false
    else:
      let (oOut, oCode) = execCmdEx(
        "python3 " & quoteShell(oraclePath) & " " & quoteShell(runner))
      result.oracleOutput = oOut.strip()
      result.oracleOk = oCode == 0 and ("PASS" in oOut)
      if not result.oracleOk:
        result.ok = false
  else:
    result.oracleOk = result.ok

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
  result.preview = runPreviewOracle(
    state.candidateTreeRef, oraclePath, previewCommand, exampleInput)
  if result.preview.treeHashAtPreview != state.candidateTreeHash:
    ## Runner copy must match candidate identity.
    raise newFactoryError(fecValidationFailed,
      "preview runner tree hash ≠ candidate", phase = "local_delivery")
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

proc ensureGitRepo(root: string) =
  if isGitRepo(root): return
  discard gitCapture(root, ["init"])
  discard gitCapture(root, ["config", "user.email", "nimfactory@local"])
  discard gitCapture(root, ["config", "user.name", "nimfactory"])

proc detectDeliveryConflicts*(
    state: LocalDeliveryState;
    targetRoot: string
): seq[string] =
  ## Paths where the owner modified a file covered by the delivery delta.
  ## Preserve owner file + candidate; refuse before effect (M11 §2.2).
  result = @[]
  for d in state.diffs:
    let dest = targetRoot / d.path
    let current = fileContentHash(dest)
    case d.change
    of "create":
      ## Owner already created a different file at the same path.
      if current.len > 0 and current != d.afterHash:
        result.add(d.path)
    of "modify":
      ## Current matches base → clean overwrite; matches candidate → idempotent;
      ## otherwise owner edit conflicts with delta.
      if current.len > 0 and current != d.beforeHash and current != d.afterHash:
        result.add(d.path)
    of "delete":
      if current.len > 0 and current != d.beforeHash:
        result.add(d.path)
    else:
      if current.len > 0 and current != d.beforeHash and current != d.afterHash:
        result.add(d.path)

proc deliverLocalTree*(
    state: LocalDeliveryState;
    targetRoot: string;
    branchName = "nf/delivery"
): LocalDeliveryState =
  ## Explicit local delivery under controlled Git. Requires accepted seal.
  if state.seal != ssAccepted:
    raise newFactoryError(fecValidationFailed,
      "deliver requires accepted seal", phase = "local_delivery")
  if targetRoot.len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "delivery target required", phase = "local_delivery")
  ## Identity guard before effect.
  let liveCand = treeFingerprint(state.candidateTreeRef)
  if liveCand != state.candidateTreeHash:
    raise newFactoryError(fecValidationFailed,
      "candidate modified between accept and deliver — refused",
      phase = "local_delivery")
  let conflicts = detectDeliveryConflicts(state, targetRoot)
  if conflicts.len > 0:
    raise newFactoryError(fecValidationFailed,
      "delivery conflict on owner-modified paths: " & conflicts.join(", "),
      phase = "local_delivery")
  createDir(targetRoot)
  let protections = captureUserProtections(targetRoot)
  ## Apply candidate files (creates/modifies). Managed deletes from the approved
  ## delta only when the target still matches the inspected base hash.
  for rel in collectRelFiles(state.candidateTreeRef):
    let dest = targetRoot / rel
    let parent = parentDir(dest)
    if parent.len > 0: createDir(parent)
    copyFile(state.candidateTreeRef / rel, dest)
  ## Managed deletes only: obligation-linked or step-linked paths. Never wipe
  ## owner-only files that merely appear as cwd↔candidate absences.
  for d in state.diffs:
    if d.change != "delete": continue
    if d.obligationIds.len == 0 and d.stepId.len == 0: continue
    let dest = targetRoot / d.path
    if not fileExists(dest): continue
    if fileContentHash(dest) == d.beforeHash:
      removeFile(dest)

  ensureGitRepo(targetRoot)
  let br = if branchName.len > 0: branchName else: "nf/delivery"
  discard gitCapture(targetRoot, ["checkout", "-B", br])
  discard gitCapture(targetRoot, ["add", "-A"])
  let msg = "nf-local-delivery " & state.candidateId & " " & state.candidateTreeHash
  let commit = gitCapture(targetRoot, ["commit", "--allow-empty", "-m", msg])
  if commit.exitCode != 0 and "nothing to commit" notin commit.output:
    raise newFactoryError(fecValidationFailed,
      "git commit failed: " & commit.output.strip(), phase = "local_delivery")
  let rev = gitCapture(targetRoot, ["rev-parse", "HEAD"])
  result = state
  result.seal = ssDelivered
  result.deliveredAt = utcNow()
  result.deliveredCommit = rev.output.strip()
  result.deliveredBranch = br
  result.userProtections = protections
  ## Prior tip for rollback = previous delivered or base.
  if result.priorDeliveryRef.len == 0 and state.baseTreeRef.len > 0:
    result.priorDeliveryRef = state.baseTreeRef
    result.priorDeliveryHash = state.baseTreeHash
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)

proc materializeDeliverLocalOnSuccess*(
    doc: var ProjectDoc;
    oraclePath = "";
    previewCommand = "";
    exampleInput = "";
    deliveryBranch = "nf/delivery";
    targetRoot = ""
): tuple[ok: bool; state: LocalDeliveryState; message: string; seal: string] =
  ## After mission closure under deliver_local_on_success: inspect → preview →
  ## accept → deliver into the mandated destination (cwd by default).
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
  if oraclePath.strip().len == 0 and previewCommand.strip().len == 0:
    return (false, LocalDeliveryState(schema: LocalDeliverySchema, seal: ssNone),
            "deliver_local_on_success requires oracle_path or preview_command",
            "none")
  try:
    var state = inspectCandidateTree(doc, cand, target)
    state = previewCandidateTree(state, oraclePath, previewCommand, exampleInput)
    if state.seal != ssExecuted:
      storeDeliveryState(doc, state)
      return (false, state,
              "preview failed before materialize: " & state.preview.oracleOutput,
              $state.seal)
    state = acceptCandidateTree(state)
    doc.acceptedTreeRef = state.candidateTreeRef
    doc.acceptedTreeHash = state.candidateTreeHash
    state = deliverLocalTree(state, target, deliveryBranch)
    storeDeliveryState(doc, state)
    doc.lastVerdict = "delivered_local"
    doc.nextAction = "status"
    return (true, state, "materialized to " & target, $state.seal)
  except FactoryError as e:
    let st = loadDeliveryState(doc)
    return (false, st, e.msg, $st.seal)

proc branchAdvancedPastDelivery*(
    targetRoot: string;
    deliveredCommit: string
): bool =
  ## True when HEAD moved beyond the delivery commit (new commits on branch).
  if deliveredCommit.len == 0 or not isGitRepo(targetRoot):
    return false
  let head = gitCapture(targetRoot, ["rev-parse", "HEAD"]).output.strip()
  if head == deliveredCommit:
    return false
  let ancestor = gitCapture(targetRoot,
    ["merge-base", "--is-ancestor", deliveredCommit, head])
  ## Advanced if delivery is ancestor of HEAD but not equal.
  ancestor.exitCode == 0 and head != deliveredCommit

proc rollbackLocalDelivery*(
    state: LocalDeliveryState;
    targetRoot: string;
    force = false
): LocalDeliveryState =
  ## Rollback to prior delivery proof. Protects user untracked/dirty files.
  ## Advanced branch → refuse unless remitted (force=false → remittance verdict).
  if state.seal != ssDelivered:
    raise newFactoryError(fecValidationFailed,
      "rollback requires delivered seal", phase = "local_delivery")
  if state.priorDeliveryRef.len == 0 or not dirExists(state.priorDeliveryRef):
    raise newFactoryError(fecValidationFailed,
      "no prior delivery proof to roll back to", phase = "local_delivery")
  if branchAdvancedPastDelivery(targetRoot, state.deliveredCommit) and not force:
    raise newFactoryError(fecValidationFailed,
      "branch advanced past delivery — refuse rollback; remit to verification",
      phase = "local_delivery")

  let protections = captureUserProtections(targetRoot)
  var protectedBodies = initTable[string, string]()
  let prot =
    if state.userProtections.isNil: protections else: state.userProtections
  for arrName in ["untracked", "modified"]:
    let arr = prot{arrName}
    if arr != nil and arr.kind == JArray:
      for p in arr:
        let rel = p.getStr
        let abs = targetRoot / rel
        if fileExists(abs):
          protectedBodies[rel] = readFile(abs)

  ## Restore prior tree files into target.
  for rel in collectRelFiles(targetRoot):
    if rel in protectedBodies: continue
    let abs = targetRoot / rel
    if fileExists(abs): removeFile(abs)
  for rel in collectRelFiles(state.priorDeliveryRef):
    if rel in protectedBodies: continue
    let dest = targetRoot / rel
    let parent = parentDir(dest)
    if parent.len > 0: createDir(parent)
    copyFile(state.priorDeliveryRef / rel, dest)
  for rel, body in protectedBodies:
    let dest = targetRoot / rel
    let parent = parentDir(dest)
    if parent.len > 0: createDir(parent)
    writeFile(dest, body)

  result = state
  result.seal = ssAccepted          ## remitted: no longer delivered tip
  result.candidateTreeRef = state.priorDeliveryRef
  result.candidateTreeHash = state.priorDeliveryHash
  result.deliveredCommit = ""
  result.deliveredAt = ""
  result.userProtections = protections
  result.fingerprint = localDeliveryFingerprint(result)
  validateLocalDelivery(result)
