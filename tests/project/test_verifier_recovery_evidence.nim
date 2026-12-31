## Native checks, durable observations, and adversarial receipt boundaries.
## No provider, no inference, no changes to historical oracles.
import std/[json, os, strutils, tempfiles, unittest]
import nimfactory/contracts/[checks, ids, ports]
import nimfactory/adapters/checks
import nimfactory/artifacts/store
import nimfactory/project/[types, verify, tree_id, reflection, deterministic_step, verifier_recovery, verifier_repair_scope]

proc commandToken(): string =
  "command_case:" & $(%*{"schema":"nimfactory.command-case/0.1",
    "argv":["python3","hello.py"],"exit_code":0,
    "stdout_exact":"bonjour\n","timeout_ms":5000})

proc verifier(): ProjectStep =
  ProjectStep(id:"verify", assignedRole:"verifier",
    executionMode:"deterministic_verify", criteria: @[commandToken()])

proc document(source: string): ProjectDoc =
  ProjectDoc(projectId:"verifier-evidence", cwd:source, currentPlanVersion:1,
    acceptedTreeRef:source, acceptedTreeHash:treeFingerprint(source))

proc evidence(v: ProjectVerifyResult): JsonNode =
  v.details["deterministic_recovery"]

proc requireIntegrityHold(v: ProjectVerifyResult) =
  check not v.ok
  let directive = checkRecoveryDirective(v)
  check directive["category"].getStr == "integrity"
  check directive["hold"].getBool
  check not directive["recheck_allowed"].getBool
  check not directive["automatic_model_retry"].getBool
  check not evidence(v)["revision_candidate"].getBool
  check not evidence(v)["integrity_verified"].getBool
  var hostRefusal = false
  for cr in v.checkResults:
    if $cr.checkId == "deterministic_verify_integrity":
      hostRefusal = true
      check cr.schema == CheckResultSchema
      check cr.status == csFailed
      check cr.outcome == coFail
      check ($cr.observation).len == 0
      check cr.exitCode == -1
  check hostRefusal

type FaultRunner = ref object of CheckRunnerPort
  inner: CheckRunnerPort
  mode, source: string
  calls: int
  observed: CheckResult

method readObservation(r: FaultRunner; id: ArtifactRef): string =
  r.inner.readObservation(id)

method runCheck(r: FaultRunner; spec: CheckSpec; treeDir: string;
                treeId: TreeId): CheckResult =
  inc r.calls
  result = r.inner.runCheck(spec, treeDir, treeId)
  r.observed = result
  case r.mode
  of "mutate_copy": writeFile(treeDir / "unexpected.txt", "mutation")
  of "mutate_source": writeFile(r.source / "unexpected.txt", "mutation")
  of "foreign_proof": result.treeRef = ids.treeId("tree-sha256-" & repeat('b', 64))
  of "missing_observation": result.observation = artifactRef("")
  else: discard

proc failed(): ProjectVerifyResult =
  let hash = repeat('a', 64)
  ProjectVerifyResult(ok:false, treeId:treeId("tree-sha256-" & hash), details:newJObject(),
    checkResults: @[CheckResult(schema:CheckResultSchema, checkId:checkId(commandToken()),
      kind:ckCommand, status:csExecuted, outcome:coFail,
      treeRef:treeId("tree-sha256-" & hash), observation:artifactRef("art-sha256-" & repeat('c', 64)),
      diagnostic:"behavior: private-diagnostic-sentinel", exitCode:1)])

suite "deterministic verifier recovery evidence":
  test "executed behavior failure is reviewable but never authorizes a retry":
    let root = createTempDir("nf-verifier-evidence-", "")
    defer: removeDir(root)
    let source = root / "source"
    createDir(source)
    writeFile(source / "hello.py", "print('wrong')\n")
    let doc = document(source)
    let v = verifyDeterministicStep(doc, verifier(), source, root / "copy")
    check not v.ok
    check v.checkResults.len == 1
    check v.checkResults[0].status == csExecuted
    check v.checkResults[0].outcome == coFail
    check ($v.checkResults[0].observation).len > 0
    check evidence(v)["revision_candidate"].getBool
    check evidence(v)["integrity_verified"].getBool
    check evidence(v)["reason"].getStr == "executed_behavior_failure"
    check not evidence(v)["automatic_model_retry"].getBool
    check not evidence(v)["qualification_claim"].getBool
    check treeFingerprint(source) == doc.acceptedTreeHash
    check not doc.revisePlanPending
    check doc.currentPlanVersion == 1
    check verifyToJson(v)["details"]["deterministic_recovery"] == evidence(v)

  test "success remains success and creates no recovery authorization":
    let root = createTempDir("nf-verifier-success-", "")
    defer: removeDir(root)
    createDir(root / "source")
    writeFile(root / "source/hello.py", "print('bonjour')\n")
    let doc = document(root / "source")
    let v = verifyDeterministicStep(doc, verifier(), doc.cwd, root / "copy")
    check v.ok
    check evidence(v)["reason"].getStr == "verified_success"
    check not evidence(v)["revision_candidate"].getBool
    check checkRecoveryDirective(v)["category"].getStr == "none"

  test "a stale accepted source is an integrity hold before any check":
    let root = createTempDir("nf-verifier-stale-", "")
    defer: removeDir(root)
    createDir(root / "source")
    writeFile(root / "source/hello.py", "print('bonjour')\n")
    let doc = document(root / "source")
    writeFile(doc.cwd / "hello.py", "print('changed')\n")
    let store = newDirectoryArtifactStore(root / "observations")
    let runner = FaultRunner(inner:newCheckRunner(store))
    let v = verifyDeterministicStep(doc, verifier(), doc.cwd, root / "copy", runner=runner)
    requireIntegrityHold(v)
    check v.details["verification_guard"]["code"].getStr == "source_stale"
    check runner.calls == 0
    check not dirExists(root / "copy")

  test "both directions of source and scratch overlap are refused before copying":
    let root = createTempDir("nf-verifier-overlap-", "")
    defer: removeDir(root)
    createDir(root / "source")
    writeFile(root / "source/hello.py", "print('bonjour')\n")
    let doc = document(root / "source")
    for target in [doc.cwd, doc.cwd / "nested", root]:
      let v = verifyDeterministicStep(doc, verifier(), doc.cwd, target)
      requireIntegrityHold(v)
      check v.details["verification_guard"]["code"].getStr == "copy_overlap"
      check treeFingerprint(doc.cwd) == doc.acceptedTreeHash

  test "missing source and invalid definitions do not become code repair signals":
    let root = createTempDir("nf-verifier-admission-", "")
    defer: removeDir(root)
    let missing = verifyDeterministicStep(ProjectDoc(cwd:root), verifier(),
      root / "missing", root / "copy")
    requireIntegrityHold(missing)
    check missing.details["verification_guard"]["code"].getStr == "source_missing"
    var step = verifier()
    step.targetFiles = @["hello.py"]
    let invalid = verifyDeterministicStep(ProjectDoc(cwd:root), step, root, root / "copy")
    requireIntegrityHold(invalid)
    check invalid.details["verification_guard"]["code"].getStr == "invalid_definition"

  test "source links cannot produce a recovery candidate":
    let root = createTempDir("nf-verifier-link-", "")
    defer: removeDir(root)
    createDir(root / "source")
    writeFile(root / "outside.py", "print('bonjour')\n")
    createSymlink(root / "outside.py", root / "source/hello.py")
    let v = verifyDeterministicStep(ProjectDoc(cwd:root / "source"), verifier(),
      root / "source", root / "copy")
    requireIntegrityHold(v)
    check readFile(root / "outside.py") == "print('bonjour')\n"

  test "post-check mutations and invalid proof bindings keep the original receipt":
    for mode in ["mutate_copy", "mutate_source", "foreign_proof", "missing_observation"]:
      checkpoint("fault mode: " & mode)
      let root = createTempDir("nf-verifier-fault-", "")
      defer: removeDir(root)
      createDir(root / "source")
      writeFile(root / "source/hello.py", "print('bonjour')\n")
      let doc = document(root / "source")
      let store = newDirectoryArtifactStore(root / "observations")
      let runner = FaultRunner(inner:newCheckRunner(store), mode:mode, source:doc.cwd)
      let v = verifyDeterministicStep(doc, verifier(), doc.cwd, root / "copy",
        runner=runner, artifactStore=store)
      requireIntegrityHold(v)
      check runner.calls == 1
      check runner.observed.status == csExecuted
      check runner.observed.outcome == coPass
      check ($runner.observed.observation).len > 0
      let raw = parseJson(store.read(runner.observed.observation))
      check raw["spawn_ok"].getBool
      check raw["exit_code"].getInt == 0
      check raw["stdout"].getStr == "bonjour\n"
      check not proofCoversCriteria(verifyToJson(v), verifier().criteria)
      let serialized = parseJson($verifyToJson(v))
      check serialized["details"]["deterministic_recovery"] == evidence(v)
      let archived = v.details{"invalidated_check_results"}
      if mode == "mutate_copy":
        # verifyStepCriteria archives receipts when the checked tree changes.
        # Keeping an executed pass in checkResults would restore stale proof.
        check not v.details["tree_identity"]["valid"].getBool
        check v.details["verification_guard"]["code"].getStr == "tree_mutated"
        check v.details["verification_copy_hash"].getStr != doc.acceptedTreeHash
        check v.checkResults.len == 1
        check $v.checkResults[0].checkId == "deterministic_verify_integrity"
        require not archived.isNil and archived.kind == JArray
        require archived.len == 1
        check archived[0] == checkResultToJson(runner.observed)
        check serialized["details"]["invalidated_check_results"] == archived
        # Even a misleading success flag cannot make archived observations
        # satisfy a control: only the active receipt set is considered.
        var misleading = serialized.copy()
        misleading["ok"] = %true
        check not proofCoversCriteria(misleading, verifier().criteria)
      else:
        check v.details["tree_identity"]["valid"].getBool
        check archived.isNil
        require v.checkResults.len == 2
        check $v.checkResults[0].checkId == commandToken()
        check $v.checkResults[1].checkId == "deterministic_verify_integrity"
        if mode == "mutate_source":
          check v.details["verification_guard"]["code"].getStr == "tree_mutated"
          check checkResultToJson(v.checkResults[0]) == checkResultToJson(runner.observed)
          check treeFingerprint(doc.cwd) != doc.acceptedTreeHash
        else:
          check v.details["verification_guard"]["code"].getStr == "proof_identity"
          check v.checkResults[0].status == csFailed
          check v.checkResults[0].outcome == coFail
          if mode == "foreign_proof":
            check $v.checkResults[0].treeRef == "tree-sha256-" & repeat('b', 64)
            check v.checkResults[0].observation == runner.observed.observation
          else:
            check ($v.checkResults[0].observation).len == 0
      if mode != "mutate_source": check treeFingerprint(doc.cwd) == doc.acceptedTreeHash

suite "recovery evidence fail-closed projection":
  let hash = repeat('a', 64)
  let step = verifier()
  let doc = ProjectDoc(projectId:"p", currentPlanVersion:1,
    acceptedTreeRef:"/private/source", acceptedTreeHash:hash)

  test "missing duplicate extra and nonexecuted receipts never qualify":
    for mode in ["missing", "duplicate", "extra", "not_executed", "deferred", "foreign_tree", "no_observation", "all_pass", "schema"]:
      var v = failed()
      case mode
      of "missing": v.checkResults.setLen(0)
      of "duplicate", "extra":
        v.checkResults.add(v.checkResults[0])
        if mode == "extra": v.checkResults[1].checkId = checkId("unexpected")
      of "not_executed": v.checkResults[0].status = csNotExecuted
      of "deferred": v.checkResults[0].status = csDeferred
      of "foreign_tree": v.checkResults[0].treeRef = treeId("wrong-tree")
      of "no_observation": v.checkResults[0].observation = artifactRef("")
      of "all_pass": v.checkResults[0].outcome = coPass
      of "schema": v.checkResults[0].schema = "unknown/99"
      else: discard
      let e = deterministicRecoveryEvidence(doc, step, v, hash, true)
      check not e["revision_candidate"].getBool
      check not e["automatic_model_retry"].getBool

  test "configuration timeout integrity and compile failures are not behavioral repair candidates":
    for prefix in ["config:", "spawn:", "timeout:", "integrity:", "compile:"]:
      var v = failed()
      v.checkResults[0].diagnostic = prefix & " private-diagnostic-sentinel"
      let e = deterministicRecoveryEvidence(doc, step, v, hash, true)
      check not e["revision_candidate"].getBool
      check e["check_category"] == checkRecoveryDirective(v)["category"]

  test "accepted identity and completed integrity validation are required":
    check not deterministicRecoveryEvidence(doc, step, failed(), hash, false)["revision_candidate"].getBool
    var other = doc
    other.acceptedTreeHash = repeat('b', 64)
    check not deterministicRecoveryEvidence(other, step, failed(), hash, true)["revision_candidate"].getBool
    other = doc
    other.acceptedTreeRef = ""
    check not deterministicRecoveryEvidence(other, step, failed(), hash, true)["revision_candidate"].getBool
    var writable = step
    writable.targetFiles = @["hello.py"]
    check not deterministicRecoveryEvidence(doc, writable, failed(), hash, true)["revision_candidate"].getBool

  test "fingerprint is stable and bound to plan controls observations and source":
    let v = failed()
    let original = deterministicRecoveryEvidence(doc, step, v, hash, true)
    check original == deterministicRecoveryEvidence(doc, step, v, hash, true)
    check original["revision_candidate"].getBool
    check original["evidence_sha256"].getStr.len == 64
    for mode in ["version", "step", "control", "observation", "source", "diagnostic", "kind"]:
      var d = doc
      var s = step
      var changed = failed()
      var h = hash
      case mode
      of "version": inc d.currentPlanVersion
      of "step": s.id = "another-step"
      of "control": s.criteria = @[commandToken(), "file_exists:hello.py"]
      of "observation": changed.checkResults[0].observation = artifactRef("different-observation")
      of "source": h = repeat('b', 64)
      of "diagnostic": changed.checkResults[0].diagnostic = "behavior: another observation"
      of "kind": changed.checkResults[0].kind = ckStructural
      else: discard
      check deterministicRecoveryEvidence(d, s, changed, h, true)["evidence_sha256"] != original["evidence_sha256"]
    check "private-diagnostic-sentinel" notin $original
    check "/private/source" notin $original
    check commandToken() notin $original

echo "NF_DETERMINISTIC_RECOVERY_EVIDENCE_OK automatic_retries=0 inference_spend=0"

suite "bounded verifier source cone":
  test "completed transitive writers are visible but protected files are not writable":
    let root = createTempDir("nf-verifier-scope-", "")
    defer: removeDir(root)
    let source = root / "source"
    createDir(source)
    writeFile(source / "helper.py", "def message(): return 'wrong'\n")
    writeFile(source / "hello.py", "from helper import message\nprint(message())\n")
    writeFile(source / "test_helper.py", "raise RuntimeError('test is not a target')\n")
    writeFile(source / "alien.py", "print('not a dependency')\n")
    writeFile(source / "audit.py", "raise RuntimeError('unittest sentinel')\n")
    writeFile(source / "sample.py", "print('fixture sentinel')\n")
    var doc = document(source)
    let helper = ProjectStep(id:"helper", status:ssDone, assignedRole:"coder",
      targetFiles: @["helper.py","test_helper.py","audit.py","sample.py"], mandateKey:"helper")
    let entry = ProjectStep(id:"entry", status:ssDone, assignedRole:"coder",
      targetFiles: @["hello.py"], mandateKey:"entry", dependsOn: @["helper"])
    let alien = ProjectStep(id:"alien", status:ssDone, assignedRole:"coder",
      targetFiles: @["alien.py"], mandateKey:"alien")
    var step = verifier()
    step.dependsOn = @["entry"]
    doc.steps = @[helper, entry, alien, step]
    doc.objectiveContract.expectedFiles = @["helper.py","hello.py","test_helper.py","alien.py","audit.py","sample.py"]
    doc.objectiveContract.checks = @[
      "command_case:" & $(%*{"schema":"nimfactory.command-case/0.1",
        "argv":["python3","-m","unittest","audit.py"],"exit_code":0,"timeout_ms":5000}),
      "command_case:" & $(%*{"schema":"nimfactory.command-case/0.1",
        "argv":["python3","hello.py","sample.py"],"exit_code":0,"stdout_exact":"bonjour\n",
        "fixture_paths":["sample.py"],"timeout_ms":5000})]
    doc.mandates = %*{"helper":{"goal":"module"},"entry":{"goal":"entry"},"alien":{"goal":"other"}}
    let checked = verifyDeterministicStep(doc, step, source, root / "copy")
    require not checked.ok
    let scope = buildVerifierRepairScope(doc, step, checked, source)
    require scope.context.ok
    check scope.targets == @["hello.py","helper.py"]
    check scope.context.userPrompt.contains("def message()")
    check not scope.context.userPrompt.contains("test is not a target")
    check not scope.context.userPrompt.contains("not a dependency")
    check not scope.context.userPrompt.contains("unittest sentinel")
    check not scope.context.userPrompt.contains("fixture sentinel")
    check treeFingerprint(source) == doc.acceptedTreeHash

    # A fixture cannot be smuggled into a repair just because its writer
    # declared it as an output. A second owner makes the entry ambiguous.
    doc.objectiveContract.excludedPaths = @["helper.py"]
    let narrow = buildVerifierRepairScope(doc, step, checked, source)
    check narrow.context.ok and narrow.targets == @["hello.py"]
    doc.objectiveContract.excludedPaths = @[]
    doc.steps[2].targetFiles = @["hello.py"]
    let ambiguous = buildVerifierRepairScope(doc, step, checked, source)
    check not ambiguous.context.ok and ambiguous.reason == "scope_entry_unowned"
    doc.steps[2].targetFiles = @["alien.py"]
    doc.steps[0].status = ssPending
    let unfinished = buildVerifierRepairScope(doc, step, checked, source)
    check not unfinished.context.ok and unfinished.reason == "scope_graph_invalid"
    doc.steps[0].status = ssDone
    doc.steps[0].dependsOn = @["entry"]
    let cyclic = buildVerifierRepairScope(doc, step, checked, source)
    check not cyclic.context.ok and cyclic.reason == "scope_graph_invalid"
