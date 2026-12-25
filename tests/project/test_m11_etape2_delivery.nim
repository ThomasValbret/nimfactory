## M11 Étape 2 — preview seal, owner conflicts, delivery_policy materialize.
## Offline only.

import std/[os, json, strutils, tempfiles, osproc, times]
when defined(posix): import std/posix
import nimfactory/contracts/[ports, local_delivery]
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/[pipeline, types, local_delivery, product_commands, store,
  tree_id]
import nimfactory/runtime/journal/run_store

proc fixtureOracle(): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "m10_lotd" / "oracle_hello.py"

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m11_etape2 assertion failed: " & msg)

proc baseReq(storePath, cwd, pid: string): ProjectRequest =
  result = defaultProjectRequest()
  result.storePath = storePath
  result.projectId = pid
  result.cwd = cwd
  result.route = "api"
  result.artifactDir = cwd / "art"
  createDir(result.artifactDir)

proc writeCandidate(root: string; body = "Hello Lot D\n") =
  createDir(root)
  createDir(root / "src")
  writeFile(root / "hello.txt", body)
  writeFile(root / "src" / "app.py", "print('Hello')\n")

proc createProject(storePath, cwd, pid: string; policy = "build_and_verify"): ProjectReport =
  var req = baseReq(storePath, cwd, pid)
  req.deliveryPolicy = policy
  executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-create-" & pid,
    kind: CreateProjectCommand,
    projectId: pid,
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: %*{
      "cwd": cwd,
      "objective": "Livrer hello.txt",
      "delivery_policy": policy
    }
  ), req)

# ---------------------------------------------------------------------------
# 2.1 Empty preview does not advance seal
# ---------------------------------------------------------------------------
proc testEmptyPreviewKeepsInspected() =
  let tmp = createTempDir("nf-m11e2-empty-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  writeFile(cwd / "README.md", "user\n")
  writeCandidate(cand)
  check(createProject(storePath, cwd, "e2empty").ok, "create")

  var req = baseReq(storePath, cwd, "e2empty")
  req.candidateTreeRef = cand
  let insp = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e2-insp",
    kind: InspectCandidateCommand, projectId: "e2empty",
    payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
  ), req)
  check(insp.ok, "inspect")
  check(insp.report{"seal"}.getStr == "inspected", "seal inspected")

  let empty = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e2-empty-prev",
    kind: PreviewCandidateCommand, projectId: "e2empty",
    payload: %*{"cwd": cwd}
  ), req)
  check(not empty.ok, "empty preview not ok")
  check(empty.report{"seal"}.getStr == "inspected",
    "seal stays inspected got=" & empty.report{"seal"}.getStr)
  check("empty preview" in empty.message.toLowerAscii or
        empty.verdict == "preview_failed", "empty motif: " & empty.message)

  ## Mutate between inspect and real preview → refuse.
  writeFile(cand / "hello.txt", "MUTATED\n")
  copyFile(fixtureOracle(), tmp / "oracle_hello.py")
  req.oraclePath = tmp / "oracle_hello.py"
  let diverge = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e2-div",
    kind: PreviewCandidateCommand, projectId: "e2empty",
    payload: %*{"cwd": cwd, "oracle_path": req.oraclePath}
  ), req)
  check(not diverge.ok, "diverged preview refused")
  check("diverged" in diverge.message.toLowerAscii or
        "mismatch" in diverge.message.toLowerAscii or
        diverge.verdict == "refused", "diverge motif: " & diverge.message)

# ---------------------------------------------------------------------------
# 2.1 / 2.2 Identity guards across accept→deliver + owner conflict
# ---------------------------------------------------------------------------
proc testConflictAndIdentityGuards() =
  let tmp = createTempDir("nf-m11e2-conf-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  writeFile(cwd / "hello.txt", "owner edit before delivery\n")
  writeCandidate(cand, "Hello Lot D\n")
  copyFile(fixtureOracle(), tmp / "oracle_hello.py")
  check(createProject(storePath, cwd, "e2conf").ok, "create")

  var req = baseReq(storePath, cwd, "e2conf")
  req.oraclePath = tmp / "oracle_hello.py"
  req.candidateTreeRef = cand

  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-i",
    kind: InspectCandidateCommand, projectId: "e2conf",
    payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
  ), req)
  let prev = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-p",
    kind: PreviewCandidateCommand, projectId: "e2conf",
    payload: %*{"cwd": cwd, "oracle_path": req.oraclePath}
  ), req)
  check(prev.ok, "preview: " & prev.message)
  let acc = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-a",
    kind: AcceptCandidateCommand, projectId: "e2conf",
    payload: %*{"cwd": cwd}
  ), req)
  check(acc.ok, "accept")

  ## Owner-modified overlapping hello.txt (differs from base and candidate).
  writeFile(cwd / "hello.txt", "owner concurrent edit\n")
  let conflict = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-d",
    kind: DeliverLocalCommand, projectId: "e2conf",
    payload: %*{"cwd": cwd, "delivery_branch": "nf/delivery"}
  ), req)
  check(not conflict.ok, "conflict refused")
  check("conflict" in conflict.message.toLowerAscii, "conflict motif: " & conflict.message)
  check(readFile(cwd / "hello.txt") == "owner concurrent edit\n",
    "owner file preserved")
  check(readFile(cand / "hello.txt") == "Hello Lot D\n", "candidate preserved")

# ---------------------------------------------------------------------------
# 2.3 Policy build_and_verify vs deliver_local_on_success
# ---------------------------------------------------------------------------
proc testDeliveryPolicyMaterialize() =
  let tmp = createTempDir("nf-m11e2-pol-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  writeCandidate(cand, "Hello Lot D\n")
  copyFile(fixtureOracle(), tmp / "oracle_hello.py")

  ## build_and_verify: inspect/preview/accept leaves cwd without hello from cand.
  check(createProject(storePath, cwd, "e2bv", "build_and_verify").ok, "create bv")
  var req = baseReq(storePath, cwd, "e2bv")
  req.deliveryPolicy = "build_and_verify"
  req.oraclePath = tmp / "oracle_hello.py"
  req.candidateTreeRef = cand
  ## Simulate closed mission with accepted tip (no auto materialize).
  let st = newSqliteRunStore(storePath)
  var loaded = loadProject(st, "e2bv")
  check(loaded.ok, "load bv")
  var doc = loaded.doc
  doc.acceptedTreeRef = cand
  doc.acceptedTreeHash = treeFingerprint(cand)
  doc.lastVerdict = "done"
  doc.nextAction = "done"
  applyDeliveryPolicyToDoc(doc, "build_and_verify")
  let matBv = maybeMaterializeAfterDone(doc, req)
  check(matBv.isNil, "build_and_verify skips materialize")
  check(not fileExists(cwd / "hello.txt"), "cwd not materialized under bv")

  ## deliver_local_on_success: materialize into cwd.
  check(createProject(storePath, cwd, "e2dl", "deliver_local_on_success").ok, "create dl")
  var req2 = baseReq(storePath, cwd, "e2dl")
  req2.deliveryPolicy = "deliver_local_on_success"
  req2.oraclePath = tmp / "oracle_hello.py"
  req2.candidateTreeRef = cand
  var loaded2 = loadProject(st, "e2dl")
  check(loaded2.ok, "load dl")
  var doc2 = loaded2.doc
  # A simulated closed mission must have explicit acceptance obligations.
  doc2.mandatoryCheckIds = @["file_exists:hello.txt", "file_exists:src/app.py", "stdout_exact:Hello"]
  doc2.acceptedTreeRef = cand
  doc2.acceptedTreeHash = treeFingerprint(cand)
  doc2.lastVerdict = "done"
  doc2.nextAction = "done"
  applyDeliveryPolicyToDoc(doc2, "deliver_local_on_success")
  captureDeliveryBase(doc2)
  defer: removeDir(doc2.deliveryBaseRef)
  let mat = maybeMaterializeAfterDone(doc2, req2)
  check(mat != nil, "materialize node")
  check(mat{"ok"}.getBool, "materialize ok: " & mat{"message"}.getStr)
  check(fileExists(cwd / "hello.txt"), "hello in cwd")
  check(readFile(cwd / "hello.txt") == "Hello Lot D\n", "content")
  check(doc2.lastVerdict == "delivered_local", "verdict delivered_local")
  check(loadDeliveryState(doc2).seal == ssDelivered, "seal delivered")
  check(deliveryProjection(doc2){"destination_verified"}.getBool, "destination verified in receipt")
  check(deliveryProjection(doc2){"destination_proof_scope"}.getStr == "mission_obligations", "mission scope")
  check(deliveryProjection(doc2){"destination_proof", "mission_ledger", "mandatory_check_ids"}.len == 3, "all mandatory checks")
  let replayMat = maybeMaterializeAfterDone(doc2, req2)
  check(replayMat{"ok"}.getBool and replayMat{"delivered_commit"} == mat{"delivered_commit"}, "delivery replay is idempotent")

  ## Oracle on destination after materialize.
  let (oOut, oCode) = execCmdEx(
    "python3 " & quoteShell(tmp / "oracle_hello.py") & " " & quoteShell(cwd))
  check(oCode == 0 and "PASS" in oOut, "oracle on destination: " & oOut)

  ## Blocked mission: no materialization effect.
  var docBlocked = doc2
  docBlocked.lastVerdict = "blocked"
  docBlocked.nextAction = "revise"
  docBlocked.localDelivery = nil
  let beforeBlocked = readFile(cwd / "hello.txt")
  let matBlocked = maybeMaterializeAfterDone(docBlocked, req2)
  check(matBlocked.isNil, "blocked skips materialize")
  check(readFile(cwd / "hello.txt") == beforeBlocked, "blocked leaves cwd")

  ## No preview and no final obligations → deferred, no cwd wipe.
  var docNoOracle = doc2
  docNoOracle.lastVerdict = "done"
  docNoOracle.localDelivery = nil
  docNoOracle.mandatoryCheckIds = @[]
  let cand2 = tmp / "candidate2"
  writeCandidate(cand2, "Hello OTHER\n")
  docNoOracle.acceptedTreeRef = cand2
  docNoOracle.acceptedTreeHash = treeFingerprint(cand2)
  var reqNo = req2
  reqNo.oraclePath = ""
  reqNo.previewCommand = ""
  let matNo = maybeMaterializeAfterDone(docNoOracle, reqNo)
  check(matNo != nil and not matNo{"ok"}.getBool, "no obligations deferred")
  check(docNoOracle.lastVerdict == "delivery_pending", "no false done when delivery fails")
  check("final mission obligations" in matNo{"message"}.getStr, "deferred motif")
  check(readFile(cwd / "hello.txt") == beforeBlocked, "cwd unchanged without proof")

# ---------------------------------------------------------------------------
# Policy parsing + view projection
# ---------------------------------------------------------------------------
proc testPolicyParseAndView() =
  check($parseDeliveryPolicy("build_and_verify") == "build_and_verify", "bv")
  check($parseDeliveryPolicy("deliver_local_on_success") == "deliver_local_on_success", "dl")
  check($parseDeliveryPolicy("") == "build_and_verify", "default")
  let tmp = createTempDir("nf-m11e2-view-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  check(createProject(storePath, cwd, "e2view", "deliver_local_on_success").ok, "create")
  let view = readProjectView(storePath, "e2view")
  check(view{"delivery_policy"}.getStr == "deliver_local_on_success", "view policy")


proc testManagedDeliveryAndFirstRollback() =
  let tmp = createTempDir("nf-m12-delivery-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  createDir(cand)
  writeFile(cwd / "unchanged.txt", "base")
  writeFile(cand / "unchanged.txt", "base")
  writeFile(cand / "app.txt", "candidate")
  var doc = newProjectDoc("m12-first", cwd, "create app")
  var state = inspectCandidateTree(doc, cand, cwd)
  state = previewCandidateTree(state, previewCommand = "python3 -c 'print(1)'")
  state = acceptCandidateTree(state)
  # Owner changes outside the accepted delta must never be copied or staged.
  writeFile(cwd / "unchanged.txt", "owner edit")
  writeFile(cwd / "notes.txt", "owner notes")
  let delivered = deliverLocalTree(state, cwd)
  check(readFile(cwd / "unchanged.txt") == "owner edit", "unrelated edit preserved")
  check(readFile(cwd / "notes.txt") == "owner notes", "untracked preserved")
  let changed = gitCapture(cwd, ["show", "--format=", "--name-only", "HEAD"])
  check(changed.exitCode == 0 and changed.output.strip() == "app.txt",
    "only managed path committed: " & changed.output)
  check(delivered.priorDeliveryRef != cwd, "distinct rollback preimage")
  writeFile(cwd / "later.txt", "created after delivery")
  writeFile(cwd / "app.txt", "owner edit after delivery")
  var refused = false
  try: discard rollbackLocalDelivery(delivered, cwd)
  except CatchableError: refused = true
  check(refused and readFile(cwd / "app.txt") == "owner edit after delivery",
    "rollback refuses modified managed path")
  writeFile(cwd / "app.txt", "candidate")
  let rolled = rollbackLocalDelivery(delivered, cwd)
  check(not fileExists(cwd / "app.txt"), "first delivery creation reverted")
  check(readFile(cwd / "later.txt") == "created after delivery", "new user file survives")
  check(readFile(cwd / "unchanged.txt") == "owner edit", "user modification survives rollback")
  check(rolled.seal == ssInspected, "rollback cannot assert a new acceptance")
  check(gitCapture(cwd, ["status", "--short"]).output.contains("?? later.txt"),
    "later file remains untracked")

proc testDeletionAndStagedRefused() =
  let tmp = createTempDir("nf-m12-conflict-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  createDir(cand)
  writeFile(cwd / "app.txt", "old")
  writeFile(cand / "app.txt", "new")
  var doc = newProjectDoc("m12-conflict", cwd, "modify app")
  var state = inspectCandidateTree(doc, cand, cwd)
  state = acceptCandidateTree(previewCandidateTree(state, previewCommand = "python3 -c 'print(1)'"))
  removeFile(cwd / "app.txt")
  var refused = false
  try: discard deliverLocalTree(state, cwd)
  except CatchableError: refused = true
  check(refused and not fileExists(cwd / "app.txt"), "owner deletion not recreated")
  writeFile(cwd / "app.txt", "old")
  check(gitCapture(cwd, ["init"]).exitCode == 0, "init")
  writeFile(cwd / "staged.txt", "user")
  check(gitCapture(cwd, ["add", "staged.txt"]).exitCode == 0, "stage owner file")
  refused = false
  try: discard deliverLocalTree(state, cwd)
  except CatchableError: refused = true
  check(refused and readFile(cwd / "app.txt") == "old", "staged index refusal before effect")
  check(gitCapture(cwd, ["diff", "--cached", "--name-only"]).output.strip() == "staged.txt",
    "owner staged index unchanged")


proc testBranchCollisionAndCommitFailure() =
  let tmp = createTempDir("nf-m12-git-failure-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  createDir(cand)
  check(gitCapture(cwd, ["init"]).exitCode == 0, "init")
  check(gitCapture(cwd, ["config", "user.email", "test@local"]).exitCode == 0, "email")
  check(gitCapture(cwd, ["config", "user.name", "test"]).exitCode == 0, "name")
  check(gitCapture(cwd, ["checkout", "-b", "owner"]).exitCode == 0, "owner branch")
  writeFile(cwd / "base.txt", "base")
  writeFile(cand / "base.txt", "base")
  writeFile(cand / "app.txt", "candidate")
  check(gitCapture(cwd, ["add", "base.txt"]).exitCode == 0, "stage base")
  check(gitCapture(cwd, ["commit", "-m", "base"]).exitCode == 0, "base commit")
  check(gitCapture(cwd, ["branch", "nf/delivery"]).exitCode == 0, "existing delivery branch")
  let oldTip = gitCapture(cwd, ["rev-parse", "nf/delivery"]).output.strip()
  check(gitCapture(cwd, ["commit", "--allow-empty", "-m", "owner advance"]).exitCode == 0,
    "advance owner")
  var doc = newProjectDoc("m12-git", cwd, "create app")
  var state = inspectCandidateTree(doc, cand, cwd)
  state = acceptCandidateTree(previewCandidateTree(state, previewCommand = "python3 -c 'print(1)'"))
  var refused = false
  try: discard deliverLocalTree(state, cwd)
  except CatchableError: refused = true
  check(refused and not fileExists(cwd / "app.txt"), "divergent branch refusal before writes")
  check(gitCapture(cwd, ["rev-parse", "nf/delivery"]).output.strip() == oldTip,
    "existing branch never reset")
  check(gitCapture(cwd, ["symbolic-ref", "--short", "HEAD"]).output.strip() == "owner",
    "owner branch unchanged")
  let head = gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip()
  let hookDir = tmp / "hooks"
  createDir(hookDir)
  let hook = hookDir / "pre-commit"
  writeFile(hook, "#!/bin/sh\nexit 1\n")
  setFilePermissions(hook, {fpUserRead, fpUserWrite, fpUserExec})
  check(gitCapture(cwd, ["config", "core.hooksPath", hookDir]).exitCode == 0, "hook")
  refused = false
  try: discard deliverLocalTree(state, cwd, "nf/other")
  except CatchableError: refused = true
  check(refused, "commit failure must refuse")
  check(not fileExists(cwd / "app.txt"), "failed commit compensated")
  check(readFile(cwd / "base.txt") == "base", "base preserved")
  check(gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip() == head, "HEAD unchanged")
  check(gitCapture(cwd, ["diff", "--cached", "--name-only"]).output.strip().len == 0,
    "failed delivery staging compensated")

proc testDestinationFailureAndBaseConflict() =
  let tmp = createTempDir("nf-m12-p03-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "destination"
  let cand = tmp / "candidate"
  createDir(cwd)
  createDir(cand)
  writeFile(cwd / "app.txt", "original")
  writeFile(cand / "app.txt", "changed")
  var doc = newProjectDoc("p03", cwd, "change app")
  doc.mandatoryCheckIds = @["file_exists:app.txt"]
  doc.deliveryPolicy = "deliver_local_on_success"
  captureDeliveryBase(doc)
  defer: removeDir(doc.deliveryBaseRef)
  doc.acceptedTreeRef = cand
  doc.acceptedTreeHash = treeFingerprint(cand)
  doc.lastVerdict = "done"
  var req = defaultProjectRequest()
  req.cwd = cwd
  req.deliveryPolicy = doc.deliveryPolicy
  req.oraclePath = tmp / "oracle.py"
  writeFile(req.oraclePath, "from pathlib import Path\nimport sys\np=Path(sys.argv[1])\nprint('NOT PASS' if p.name == 'destination' else 'PASS')\n")
  let failed = maybeMaterializeAfterDone(doc, req)
  check(failed != nil and not failed{"ok"}.getBool, "negative destination oracle refused")
  check(doc.lastVerdict == "delivery_pending", "destination failure is pending")
  check(readFile(cwd / "app.txt") == "original", "failed destination check compensated")
  check(not deliveryProjection(doc){"destination_verified"}.getBool, "no false destination proof")
  writeFile(req.oraclePath, "print('PASS')\n")
  writeFile(cwd / "app.txt", "owner edit before inspection")
  let conflict = maybeMaterializeAfterDone(doc, req)
  check(not conflict{"ok"}.getBool, "initial base conflict refuses delivery")
  check(readFile(cwd / "app.txt") == "owner edit before inspection", "owner edit preserved")
  writeFile(cwd / "app.txt", "original")
  let done = maybeMaterializeAfterDone(doc, req)
  check(done{"ok"}.getBool and readFile(cwd / "app.txt") == "changed", "safe retry delivers")
  check(deliveryProjection(doc){"materialized_local"}.getBool, "real receipt")
  var prep = ProjectReport(ok: true, verdict: "delivered_local", doc: doc,
    report: reportBase("run", doc))
  prep.report["proof_tree_ref"] = %cand
  prep.report["proof_tree_hash"] = %doc.acceptedTreeHash
  prep.report["delivered_tree"] = %cwd
  prep.report["delivered_tree_kind"] = %"destination"
  prep.report["materialization"] = done
  prep.report["max_workflow_steps"] = %1
  prep.report["max_agent_iterations"] = %6
  let receipt = buildGenericReceipt(RunCommand, req, prep, false)
  for k in ["delivery_status", "candidate_only", "materialized_local",
            "destination_tree", "destination_hash", "destination_verified",
            "destination_proof", "destination_preview_verified", "destination_proof_scope",
            "delivered_tree_kind", "materialization",
            "max_workflow_steps", "max_agent_iterations"]:
    check(receipt.hasKey(k) and receipt[k] == prep.report[k], "public receipt preserves " & k)
  let replay = reportFromReceipt(receipt)
  check(replay.report{"current_destination_verified"}.getBool, "fresh historical destination")
  check(replay.report{"proof_tree_ref"}.getStr == cand, "replay keeps candidate proof")
  writeFile(cwd / "app.txt", "owner edit after delivery")
  let staleReplay = reportFromReceipt(receipt)
  check(staleReplay.report{"destination_verified"}.getBool, "historical receipt preserved")
  check(not staleReplay.report{"current_destination_verified"}.getBool, "replay detects destination drift")
  check(deliveryProjection(doc){"delivery_status"}.getStr == "delivery_stale", "destination drift detected")

proc testPreviewTreeIdentity() =
  let tmp = createTempDir("nf-lot2b1-preview-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "destination"
  let cand = tmp / "candidate"
  createDir(cwd)
  writeCandidate(cand)
  let doc = newProjectDoc("lot2b1-preview", cwd, "inspect candidate")
  let inspected = inspectCandidateTree(doc, cand, cwd)
  let oracle = tmp / "oracle.py"
  # This is an offline, disposable fixture. PASS alone is insufficient if
  # the observed preview copy differs after the oracle finishes.
  writeFile(oracle, "from pathlib import Path\nimport sys\n" &
    "p=Path(sys.argv[1])/'drift-marker.txt'\np.write_text('fixture\\n')\nprint('PASS')\n")
  let failed = previewCandidateTree(inspected, oraclePath = oracle)
  check(not failed.preview.ok and not failed.preview.oracleOk, "mutating PASS refused")
  check(failed.seal == ssInspected, "no executed seal on a changed preview")
  check("tree changed" in failed.preview.oracleOutput, "identity diagnostic retained")
  check(not fileExists(cand / "drift-marker.txt"), "original candidate unchanged")
  check(treeFingerprint(cand) == inspected.candidateTreeHash, "original fingerprint")
  defer:
    if dirExists(failed.preview.runnerDir): removeDir(failed.preview.runnerDir)
  var refused = false
  try: discard acceptCandidateTree(failed)
  except CatchableError: refused = true
  check(refused, "cannot accept failed preview")
  writeFile(oracle, "print('PASS')\n")
  let good = previewCandidateTree(inspected, oraclePath = oracle)
  check(good.preview.ok and good.seal == ssExecuted, "stable preview passes")
  defer:
    if dirExists(good.preview.runnerDir): removeDir(good.preview.runnerDir)
  check(good.userProtections{"preview_proof_scope"}.getStr == "preview_command_or_oracle",
    "preview does not claim all mission obligations")
  writeFile(cand / "self_oracle.py", "print('PASS')\n")
  let selfInspected = inspectCandidateTree(doc, cand, cwd)
  refused = false
  try: discard previewCandidateTree(selfInspected, oraclePath = cand / "self_oracle.py")
  except CatchableError: refused = true
  check(refused, "candidate-supplied oracle refused")
  writeFile(cwd / "self_oracle.py", "print('PASS')\n")
  refused = false
  try: discard previewCandidateTree(selfInspected, oraclePath = cwd / "self_oracle.py")
  except CatchableError: refused = true
  check(refused, "destination-supplied oracle refused")
  echo "NF_LOT2B1_PREVIEW_TREE_IDENTITY_OK"

proc testMissionProofOnActualDestination() =
  let tmp = createTempDir("nf-lot2b2-destination-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "destination"
  let cand = tmp / "candidate"
  createDir(cwd)
  createDir(cand)
  writeFile(cwd / "app.py", "print('old')\n")
  writeFile(cand / "app.py", "from pathlib import Path\nprint('wrong' if Path('owner-mode.txt').exists() else 'expected')\n")
  check(gitCapture(cwd, ["init"]).exitCode == 0, "init")
  check(gitCapture(cwd, ["config", "user.email", "test@example.com"]).exitCode == 0, "email")
  check(gitCapture(cwd, ["config", "user.name", "test"]).exitCode == 0, "name")
  check(gitCapture(cwd, ["add", "app.py"]).exitCode == 0, "stage")
  check(gitCapture(cwd, ["commit", "-m", "base"]).exitCode == 0, "base commit")
  let initialHead = gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip()
  var doc = newProjectDoc("lot2b2-destination", cwd, "produce expected output")
  doc.currentPlanVersion = 1
  doc.mandatoryCheckIds = @["file_exists:app.py", "stdout_exact:expected"]
  doc.deliveryPolicy = "deliver_local_on_success"
  captureDeliveryBase(doc)
  defer: removeDir(doc.deliveryBaseRef)
  doc.acceptedTreeRef = cand
  doc.acceptedTreeHash = treeFingerprint(cand)
  doc.lastVerdict = "done"
  # Candidate meets its checks; a new owner file affects the actual
  # destination without belonging to the candidate's managed delta.
  writeFile(cwd / "owner-mode.txt", "owner work\n")
  let oracle = tmp / "preview.py"
  writeFile(oracle, "print('PASS')\n")
  var req = defaultProjectRequest()
  req.cwd = cwd
  req.deliveryPolicy = doc.deliveryPolicy
  req.oraclePath = oracle
  let failed = maybeMaterializeAfterDone(doc, req)
  check(failed != nil and not failed{"ok"}.getBool, "preview PASS cannot bypass mission")
  check("destination mission verification failed" in failed{"message"}.getStr, "actual final check ran")
  check(doc.lastVerdict == "delivery_pending", "no false delivery")
  check(readFile(cwd / "app.py") == "print('old')\n", "managed delta compensated")
  check(readFile(cwd / "owner-mode.txt") == "owner work\n", "owner file preserved")
  check(gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip() == initialHead, "no commit on failure")
  check(not deliveryProjection(doc){"destination_verified"}.getBool, "no positive proof")
  # Explicitly resolve the owner-side test precondition and retry.
  removeFile(cwd / "owner-mode.txt")
  let delivered = maybeMaterializeAfterDone(doc, req)
  check(delivered{"ok"}.getBool, "mission delivery: " & delivered{"message"}.getStr)
  let projection = deliveryProjection(doc)
  let proof = projection{"destination_proof"}
  check(projection{"destination_verified"}.getBool, "mission verified")
  check(hasMissionDestinationProof(proof), "ledger independently validated")
  check(proof{"mission_verdict", "tree_ref"}.getStr == cwd, "real destination executed")
  check(proof{"mission_ledger", "final_tree"}.getStr == "tree-sha256-" & treeFingerprint(cwd), "exact destination hash")
  check(proof{"mission_binding", "plan_version"}.getInt == 1, "plan bound")
  # The same bytes must not carry a positive verdict into a new plan.
  var amended = doc
  inc amended.currentPlanVersion
  amended.mandatoryCheckIds.add("stdout_exact:changed")
  check(not deliveryProjection(amended){"destination_verified"}.getBool, "new plan invalidates proof")
  check(deliveryProjection(amended){"delivery_status"}.getStr == "delivery_stale", "stale policy")
  # A new command with old receipt must not replay an old successful delivery.
  let replay = maybeMaterializeAfterDone(amended, req)
  check(not replay{"ok"}.getBool, "old delivered seal not accepted for new obligations")
  echo "NF_LOT2B2_ACTUAL_DESTINATION_MISSION_OK"

proc testPreviewOnlyNeverMissionVerified() =
  let tmp = createTempDir("nf-lot2b2-preview-only-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "destination"
  let cand = tmp / "candidate"
  createDir(cwd)
  writeCandidate(cand)
  var doc = newProjectDoc("lot2b2-preview", cwd, "manual preview")
  doc.acceptedTreeRef = cand
  doc.acceptedTreeHash = treeFingerprint(cand)
  doc.lastVerdict = "done"
  doc.deliveryPolicy = "deliver_local_on_success"
  captureDeliveryBase(doc)
  defer: removeDir(doc.deliveryBaseRef)
  var req = defaultProjectRequest()
  req.cwd = cwd
  req.previewCommand = "python3 -c 'print(1)'"
  req.deliveryPolicy = doc.deliveryPolicy
  let refused = maybeMaterializeAfterDone(doc, req)
  check(not refused{"ok"}.getBool and not fileExists(cwd / "hello.txt"), "automatic requires obligations")
  let inspected = inspectCandidateTree(doc, cand, cwd)
  let accepted = acceptCandidateTree(previewCandidateTree(inspected, previewCommand = req.previewCommand))
  let delivered = deliverLocalTree(accepted, cwd, missionDoc = doc)
  storeDeliveryState(doc, delivered)
  let projection = deliveryProjection(doc)
  check(fileExists(cwd / "hello.txt"), "manual preview delivery materialized")
  check(projection{"materialized_local"}.getBool and projection{"destination_preview_verified"}.getBool, "preview evidence")
  check(not projection{"destination_verified"}.getBool, "preview does not prove mission")
  check(projection{"delivery_status"}.getStr == "delivered_preview_only", "preview scope")
  let legacy = %*{
    "ok": true, "verdict": "delivered", "project_id": doc.projectId,
    "destination_tree": cwd, "destination_hash": treeFingerprint(cwd),
    "destination_verified": true, "destination_proof": {
      "ok": true, "root": cwd, "tree_hash": treeFingerprint(cwd),
      "candidate_tree_hash": doc.acceptedTreeHash
    }
  }
  let replay = reportFromReceipt(legacy)
  check(replay.report{"destination_verified"}.getBool, "historical field preserved")
  check(replay.report{"current_destination_preview_verified"}.getBool, "legacy preview still matches")
  check(not replay.report{"current_destination_verified"}.getBool, "legacy receipt not promoted")
  echo "NF_LOT2B2_PREVIEW_ONLY_NOT_MISSION_OK"

proc testAutonomousDeliveryWithoutPreview() =
  let tmp = createTempDir("nf-lot2b2-no-preview-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "destination"
  let cand = tmp / "candidate"
  createDir(cwd)
  createDir(cand)
  writeFile(cand / "app.py", "print('wrong')\n")
  var doc = newProjectDoc("lot2b2-no-preview", cwd, "produce expected")
  doc.mandatoryCheckIds = @["file_exists:app.py", "stdout_exact:expected"]
  doc.deliveryPolicy = "deliver_local_on_success"
  captureDeliveryBase(doc)
  defer: removeDir(doc.deliveryBaseRef)
  doc.acceptedTreeRef = cand
  doc.acceptedTreeHash = treeFingerprint(cand)
  doc.lastVerdict = "done"
  var req = defaultProjectRequest()
  req.cwd = cwd
  req.deliveryPolicy = doc.deliveryPolicy
  let bad = maybeMaterializeAfterDone(doc, req)
  check(not bad{"ok"}.getBool, "candidate mission fails without preview")
  check("candidate mission verification failed" in bad{"message"}.getStr, "candidate checked")
  check(not fileExists(cwd / "app.py"), "candidate failure has no delivery effect")
  writeFile(cand / "app.py", "print('expected')\n")
  doc.acceptedTreeHash = treeFingerprint(cand)
  let good = maybeMaterializeAfterDone(doc, req)
  check(good{"ok"}.getBool, "autonomous delivery: " & good{"message"}.getStr)
  let projection = deliveryProjection(doc)
  check(projection{"destination_verified"}.getBool, "mission verified")
  check(not projection{"destination_preview_verified"}.getBool, "no fabricated preview")
  check(not projection{"destination_proof"}.hasKey("oracle_output"), "no fabricated oracle")
  check(doc.localDelivery{"user_protections", "candidate_mission_proof", "tree_role"}.getStr == "candidate",
    "candidate proof retained separately")
  check(projection{"destination_proof", "tree_role"}.getStr == "destination", "destination proof")
  check(readFile(cwd / "app.py") == "print('expected')\n", "delivered content")
  echo "NF_LOT2B2_AUTONOMOUS_DELIVERY_NO_PREVIEW_OK"

proc testDurableDeliveryEffectBarrier() =
  let tmp = createTempDir("nf-lot2b3-intent-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "destination"
  let cand = tmp / "candidate"
  let db = tmp / "store.sqlite"
  createDir(cwd)
  createDir(cand)
  writeFile(cwd / "app.txt", "before")
  writeFile(cand / "app.txt", "after")
  var doc = newProjectDoc("lot2b3-intent", cwd, "manual delivery")
  doc.acceptedTreeRef = cand
  doc.acceptedTreeHash = treeFingerprint(cand)
  let accepted = acceptCandidateTree(previewCandidateTree(
    inspectCandidateTree(doc, cand, cwd), previewCommand = "python3 -c 'print(1)'"))
  storeDeliveryState(doc, accepted)
  let st = newSqliteRunStore(db)
  saveProject(st, doc)
  let key = runActivationKey(doc.projectId)
  let acq = st.acquire(key, 30_000, "delivery-test")
  let journal = newDeliveryEffectJournal(st, doc.projectId, doc.currentPlanVersion,
    key, acq.lease, "delivery-before-crash")
  # Simulate the durable pre-effect boundary and a partial external write
  # followed by process loss, not a returned success or a second invocation.
  beginDeliveryEffect(journal, "deliver", cwd, "nf/delivery", accepted, accepted.diffs)
  check(loadProject(st, doc.projectId).doc.deliveryEffect{"phase"}.getStr == "intent",
    "journal committed before first write")
  writeFile(cwd / "app.txt", "partial effect")
  st.release(key, acq.lease, aoUnknown)
  st.close()
  let reopened = newSqliteRunStore(db)
  defer: reopened.close()
  var req = defaultProjectRequest()
  req.projectId = doc.projectId
  req.cwd = cwd
  let loaded = loadProject(reopened, doc.projectId).doc
  check(deliveryRecoveryRequired(loaded), "durable hold on reopen")
  let observation = deliveryRecoveryObservation(loaded)
  check(not observation{"preimage_matches"}.getBool, "partial effect observed")
  let resumed = projectResume(reopened, req)
  check(resumed.verdict == "delivery_reconciliation_required", "resume refuses replay")
  let run = projectRun(reopened, req)
  check(run.verdict == "delivery_reconciliation_required" and run.providerCallsThisCommand == 0,
    "run refuses replay")
  let repeated = projectDeliverLocal(reopened, req)
  check(not repeated.ok and repeated.verdict == "delivery_reconciliation_required", "deliver refuses replay")
  check(readFile(cwd / "app.txt") == "partial effect", "no second write")
  # A stale project snapshot may not erase the durable intent even with
  # a fresh lease. Nor may another lease claim that the effect completed.
  let fresh = reopened.acquire(key, 30_000, "other")
  var refused = false
  try: commitProjectDoc(reopened, doc, key, fresh.lease, doc.currentPlanVersion)
  except CatchableError: refused = true
  check(refused, "stale state cannot erase pending effect")
  var fake = loaded
  fake.deliveryEffect = loaded.deliveryEffect.copy()
  fake.deliveryEffect["phase"] = %"completed"
  refused = false
  try: commitProjectDoc(reopened, fake, key, fresh.lease, doc.currentPlanVersion)
  except CatchableError: refused = true
  check(refused, "different lease cannot complete unknown effect")
  reopened.release(key, fresh.lease, aoReleased)
  refused = false
  try: saveProject(reopened, doc)
  except CatchableError: refused = true
  check(refused, "generic state replacement cannot erase the journal")
  let unsafe = projectReconcileDelivery(reopened, req)
  check(not unsafe.ok and deliveryRecoveryRequired(loadProject(reopened, doc.projectId).doc),
    "explicit reconciliation refuses a partial effect")
  # The operator restores the actual preimage, then requests reconciliation.
  writeFile(cwd / "app.txt", "before")
  let reconciled = executeCommand(reopened, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "reconcile-preimage",
    kind: ReconcileDeliveryCommand, projectId: doc.projectId, payload: newJObject()), req)
  check(reconciled.ok and reconciled.verdict == "delivery_preimage_reconciled",
    "explicit reconciliation of observed preimage: " & reconciled.message)
  let after = loadProject(reopened, doc.projectId).doc
  check(not deliveryRecoveryRequired(after), "hold released by durable acknowledgement")
  check(after.deliveryEffect{"phase"}.getStr == "reconciled_preimage", "intent retained")
  check(after.deliveryEffect{"reconciliation","preimage_matches"}.getBool, "evidence retained")
  check(readFile(cwd / "app.txt") == "before", "reconciliation itself writes no project file")
  check(not deliveryProjection(after){"destination_verified"}.getBool, "no invented mission proof")
  echo "NF_LOT2B3_DURABLE_DELIVERY_BARRIER_OK"

proc testLegacyResumeDoesNotRepeatUnknown() =
  let tmp = createTempDir("nf-lot2b3-legacy-", "")
  defer: removeDir(tmp)
  let cwd = tmp / "source"
  createDir(cwd)
  var doc = newProjectDoc("lot2b3-legacy", cwd, "make app")
  doc.currentPlanVersion = 1
  doc.nextAction = "retry_step"
  doc.steps = @[ProjectStep(id: "s1", status: ssInterrupted,
    executionMode: "json_patch", result: %*{"provider_attempt":{"status":"unknown"}})]
  let st = newSqliteRunStore(tmp / "store.sqlite")
  defer: st.close()
  saveProject(st, doc)
  var req = defaultProjectRequest()
  req.projectId = doc.projectId
  req.cwd = cwd
  req.coderMode = "json_patch"
  req.resumeAndRun = true
  let viaCommand = executeCommand(st, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "legacy-resume", kind: ResumeCommand,
    projectId: doc.projectId, payload: %*{"execute":true}), req)
  check(viaCommand.verdict == "interrupted" and viaCommand.providerCallsThisCommand == 0,
    "public resume must not run a legacy unknown attempt")
  check(not viaCommand.report{"resume","automatic_relaunch"}.getBool(true), "explicit-only resume")
  let viaWorker = performProjectCommand(st, ResumeCommand, req)
  check(viaWorker.verdict == "interrupted" and viaWorker.providerCallsThisCommand == 0,
    "worker resume must not run a legacy unknown attempt")
  let viaRun = projectRun(st, req)
  check(viaRun.verdict == "reconciliation_required" and viaRun.providerCallsThisCommand == 0,
    "run must not repeat a legacy unknown attempt")
  check(loadProject(st, doc.projectId).doc.steps[0].result{"provider_attempt","status"}.getStr == "unknown",
    "unknown effect retained")
  echo "NF_LOT2B3_LEGACY_RESUME_BARRIER_OK"

when defined(posix):
  proc crashDeliveryChild() =
    # Test-only failure injection around the production journal callback.
    # SIGKILL prevents the usual exception compensation and final receipt.
    let db = paramStr(2)
    let pid = paramStr(3)
    let operation = paramStr(4)
    let cut = paramStr(5)
    let st = newSqliteRunStore(db)
    let loaded = loadProject(st, pid)
    check(loaded.ok, "child project loaded")
    let doc = loaded.doc
    let key = runActivationKey(pid)
    let acq = st.acquire(key, 5_000, "crash-child")
    check(acq.kind == aqAcquired, "child lease acquired")
    let journal = newDeliveryEffectJournal(st, pid, doc.currentPlanVersion,
      key, acq.lease, "real-crash-" & operation & "-" & cut)
    let persist = journal.persist
    journal.persist = proc(record: JsonNode) =
      check(st.heartbeat(key, acq.lease, 5_000), "child lease renewed")
      # Before the git_committed checkpoint, Git has actually returned a
      # successful commit. Its durable predecessor is commit_ready.
      if cut == "after_commit" and record{"phase"}.getStr == "git_committed":
        discard posix.kill(posix.getpid(), SIGKILL)
        quit(97)
      persist(record)
      if cut == "first_write" and record{"phase"}.getStr == "applying" and
         record{"applied_count"}.getInt == 1:
        discard posix.kill(posix.getpid(), SIGKILL)
        quit(98)
    if operation == "deliver":
      discard deliverLocalTree(loadDeliveryState(doc), doc.cwd,
        missionDoc = doc, journal = journal)
    else:
      discard rollbackLocalDelivery(loadDeliveryState(doc), doc.cwd, journal = journal)
    quit(99) # failure injection not reached

  proc crashRecoveryFixture(operation, cut: string) =
    let tmp = createTempDir("nf-lot2b3b-crash-", "")
    defer: removeDir(tmp)
    let cwd = tmp / "destination"
    let cand = tmp / "candidate"
    let db = tmp / "store.sqlite"
    let pid = "real-crash"
    createDir(cwd)
    createDir(cand)
    writeFile(cwd / "a.txt", "old a")
    writeFile(cwd / "b.txt", "old b")
    writeFile(cand / "a.txt", "new a")
    writeFile(cand / "b.txt", "new b")
    check(gitCapture(cwd, ["init"]).exitCode == 0, "init")
    check(gitCapture(cwd, ["config", "user.email", "test@example.com"]).exitCode == 0, "email")
    check(gitCapture(cwd, ["config", "user.name", "test"]).exitCode == 0, "name")
    check(gitCapture(cwd, ["add", "-A"]).exitCode == 0, "stage baseline")
    check(gitCapture(cwd, ["commit", "-m", "baseline"]).exitCode == 0, "baseline commit")
    var doc = newProjectDoc(pid, cwd, "two files")
    doc.mandatoryCheckIds = @["file_exists:a.txt", "file_exists:b.txt"]
    doc.acceptedTreeRef = cand
    doc.acceptedTreeHash = treeFingerprint(cand)
    let accepted = acceptCandidateTree(previewCandidateTree(
      inspectCandidateTree(doc, cand, cwd), previewCommand = "python3 -c 'print(1)'"))
    storeDeliveryState(doc, accepted)
    # A user file outside the delta is included in the observed destination
    # fingerprint, but neither staged nor overwritten.
    writeFile(cwd / "owner.txt", "owner work")
    var req = defaultProjectRequest()
    req.storePath = db
    req.projectId = pid
    req.cwd = cwd
    block prepare:
      let st = newSqliteRunStore(db)
      saveProject(st, doc)
      if operation == "rollback":
        let delivered = projectDeliverLocal(st, req)
        check(delivered.ok, "initial delivery: " & delivered.message)
        doc = delivered.doc
        check(deliveryProjection(doc){"destination_verified"}.getBool, "initial mission proof")
      st.close()
    let beforeHead = gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip()
    let beforeTree = treeFingerprint(cwd)
    let child = startProcess(getAppFilename(),
      args = @["--nf-delivery-crash-child", db, pid, operation, cut],
      options = {poParentStreams})
    let code = child.waitForExit()
    child.close()
    # Nim osproc on POSIX reports 128+signal for a killed child.
    check(code == 128 + int(SIGKILL) or code == -int(SIGKILL),
      "actual SIGKILL expected, observed " & $code)
    let st = newSqliteRunStore(db)
    defer: st.close()
    let interrupted = loadProject(st, pid).doc
    let record = interrupted.deliveryEffect
    check(deliveryRecoveryRequired(interrupted), "crash left durable hold")
    let lease = st.peekLease(runActivationKey(pid))
    if lease.active:
      let remaining = lease.lease.expiresAt - int64(epochTime() * 1000)
      sleep(max(0, int(remaining)) + 150)
    check(not st.peekLease(runActivationKey(pid)).active, "expired child lease")
    let blocked = projectRun(st, req)
    check(blocked.verdict == "delivery_reconciliation_required" and
      blocked.providerCallsThisCommand == 0, "run must not repeat interrupted effect")
    let headAfterCrash = gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip()
    if cut == "after_commit":
      check(record{"phase"}.getStr == "commit_ready", "lost post-commit checkpoint")
      check(record{"observed_commit"}.getStr.len == 0, "no fictional recorded commit")
      check(headAfterCrash != beforeHead, "Git actually committed")
      check(record{"expected_commit_tree"}.getStr.len > 0, "expected Git tree persisted")
      # Drift outside delta prevents adoption; no repair by rerunning the
      # preview or the commit.
      writeFile(cwd / "owner.txt", "owner edited")
      let drift = projectReconcileDelivery(st, req)
      check(not drift.ok and deliveryRecoveryRequired(loadProject(st, pid).doc),
        "drift refuses commit adoption")
      check(readFile(cwd / "owner.txt") == "owner edited", "owner edit preserved")
      writeFile(cwd / "owner.txt", "owner work")
      let recovered = executeCommand(st, CommandEnvelope(
        schema: CommandEnvelopeSchema, kind: ReconcileDeliveryCommand,
        commandId: "adopt-existing-commit", projectId: pid, payload: newJObject()), req)
      check(recovered.ok and recovered.verdict == "delivery_commit_reconciled",
        "commit reconciliation: " & recovered.message)
      let after = loadProject(st, pid).doc
      check(after.deliveryEffect{"phase"}.getStr == "reconciled_commit", "terminal receipt")
      check(after.deliveryEffect{"reconciliation","commit"}.getStr == headAfterCrash, "actual commit recorded")
      check(not deliveryRecoveryRequired(after), "hold resolved")
      check(gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip() == headAfterCrash, "no second commit")
      if operation == "deliver":
        check(loadDeliveryState(after).deliveredCommit == headAfterCrash, "delivery receipt restored")
        check(deliveryProjection(after){"destination_verified"}.getBool, "mission proof retained")
        check(readFile(cwd / "a.txt") == "new a" and readFile(cwd / "b.txt") == "new b", "delivered files")
        let rolled = projectRollbackLocal(st, req)
        check(rolled.ok, "recovered receipt retains usable rollback: " & rolled.message)
        check(readFile(cwd / "a.txt") == "old a", "rollback works after adoption")
      else:
        check(after.lastVerdict == "rolled_back" and after.acceptedTreeRef.len == 0, "rollback receipt restored")
        check(not deliveryProjection(after){"destination_verified"}.getBool, "rollback not mission verified")
        check(readFile(cwd / "a.txt") == "old a" and readFile(cwd / "b.txt") == "old b", "rolled back files")
    else:
      check(record{"phase"}.getStr == "applying" and record{"applied_count"}.getInt == 1, "partial checkpoint")
      check(headAfterCrash == beforeHead, "no commit before crash")
      let partialA = readFile(cwd / "a.txt")
      let partialB = readFile(cwd / "b.txt")
      if operation == "deliver":
        check(partialA == "new a" and partialB == "old b", "real partial delivery")
      else:
        check(partialA == "old a" and partialB == "new b", "real partial rollback")
      let notCommit = projectReconcileDelivery(st, req)
      check(not notCommit.ok, "inspection alone cannot adopt partial delta")
      writeFile(cwd / "owner.txt", "owner edited")
      let outside = projectRestoreDelivery(st, req)
      check(not outside.ok and readFile(cwd / "a.txt") == partialA, "outside-delta change refuses before writes")
      writeFile(cwd / "owner.txt", "owner work")
      writeFile(cwd / "a.txt", "third state")
      let third = projectRestoreDelivery(st, req)
      check(not third.ok and readFile(cwd / "a.txt") == "third state", "unknown managed state preserved")
      writeFile(cwd / "a.txt", partialA)
      let restored = executeCommand(st, CommandEnvelope(
        schema: CommandEnvelopeSchema, kind: RestoreDeliveryCommand,
        commandId: "restore-partial-delta", projectId: pid, payload: newJObject()), req)
      check(restored.ok and restored.verdict == "delivery_delta_restored", "partial restore: " & restored.message)
      let after = loadProject(st, pid).doc
      check(after.deliveryEffect{"phase"}.getStr == "reconciled_delta", "restoration recorded")
      check(not deliveryRecoveryRequired(after), "hold resolved")
      check(treeFingerprint(cwd) == beforeTree, "exact observed preimage restored")
      check(gitCapture(cwd, ["rev-parse", "HEAD"]).output.strip() == beforeHead, "no commit or reset")
      check(gitCapture(cwd, ["diff", "--cached", "--quiet", "--"]).exitCode == 0, "index clean")
    check(readFile(cwd / "owner.txt") == "owner work", "owner file preserved")
    echo "NF_LOT2B3B_SIGKILL_" & operation & "_" & cut & "_OK"

when isMainModule:
  when defined(posix):
    if paramCount() == 5 and paramStr(1) == "--nf-delivery-crash-child":
      crashDeliveryChild()
      quit(99)
    for operation in ["deliver", "rollback"]:
      for cut in ["first_write", "after_commit"]:
        crashRecoveryFixture(operation, cut)
  testLegacyResumeDoesNotRepeatUnknown()
  testDurableDeliveryEffectBarrier()
  testAutonomousDeliveryWithoutPreview()
  testMissionProofOnActualDestination()
  testPreviewOnlyNeverMissionVerified()
  testPreviewTreeIdentity()
  testDestinationFailureAndBaseConflict()
  testBranchCollisionAndCommitFailure()
  testManagedDeliveryAndFirstRollback()
  testDeletionAndStagedRefused()
  testEmptyPreviewKeepsInspected()
  echo "e2_empty_preview: ok"
  testConflictAndIdentityGuards()
  echo "e2_conflict_identity: ok"
  testDeliveryPolicyMaterialize()
  echo "e2_delivery_policy: ok"
  testPolicyParseAndView()
  echo "e2_policy_view: ok"
  echo "ALL test_m11_etape2_delivery PASSED"
