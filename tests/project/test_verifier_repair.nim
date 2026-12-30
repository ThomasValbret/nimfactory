## Real deterministic checks plus pure transition and persistence counterexamples.
import std/[json, os, strutils, tables, tempfiles, unittest]
import nimfactory/contracts/[checks, ids, planning, plan_result]
import nimfactory/project/[types, verify, recipe, tree_id, deterministic_step, verifier_repair]

const Brief = "Create hello.py that prints bonjour and verify its exact output."
proc fixture(root: string): tuple[doc: ProjectDoc, verification: ProjectVerifyResult] =
  let source = root / "source"
  createDir(source)
  writeFile(source / "hello.py", "print('wrong')\n")
  let wire = %*{"schema":CompactPlanWireSchema, "summary":Brief,
    "check_catalog":{"file":"file_exists:hello.py",
      "run":{"argv":["python3","hello.py"],"exit_code":0,"stdout_exact":"bonjour\n"}},
    "objective_contract":{"checks":["@check:file","@check:run"],
      "expected_files":["hello.py"],"excluded_paths":[]},
    "steps":[{"id":"write","title":"Write hello.py","assigned_role":"coder",
      "target_files":["hello.py"],"depends_on":[],"postconditions":["@check:file"]},
      {"id":"verify","title":"Verify output","assigned_role":"verifier",
       "execution_mode":"deterministic_verify","depends_on":["write"],"postconditions":["@check:run"]}]}
  let raw = normalizePlanWire(wire, brief=Brief)
  var steps: seq[ProjectStep]
  for item in raw["steps"]:
    var s = stepFromJson(item)
    s.mandateKey = "mandate-" & s.id
    steps.add(s)
  var doc = ProjectDoc(kind:"project_mission", projectId:"repair-test", cwd:source,
    objective:Brief, currentPlanVersion:1, steps:steps, mandates:newJObject(),
    acceptedTreeRef:source, acceptedTreeHash:treeFingerprint(source), acceptedStepId:"write",
    reflectionPolicy:defaultReflectionPolicy(),
    objectiveContract:objectiveContractFromJson(raw["objective_contract"]))
  doc.mandatoryCheckIds = doc.objectiveContract.checks
  for s in steps:
    doc.mandates[s.mandateKey] = raw["mandate_sketch"].copy()
    doc.mandates[s.mandateKey]["plan_version"] = %1
  doc.planVersions = @[PlanVersion(version:1, summary:Brief, steps:steps, raw:raw)]
  let written = verifyStepCriteria(tryLoadProjectRecipe(source), source, source, steps[0].criteria)
  doAssert written.ok
  doc.steps[0].status = ssDone
  doc.steps[0].result = %*{"verify":verifyToJson(written),
    "accepted_tree_ref":source,"accepted_tree_hash":doc.acceptedTreeHash}
  let v = verifyDeterministicStep(doc, steps[1], source, root / "check")
  doAssert not v.ok
  doAssert v.details["deterministic_recovery"]["revision_candidate"].getBool
  doc.steps[1].status = ssBlocked
  doc.steps[1].result = %*{"verify":verifyToJson(v),"deterministic":true}
  doc.lastVerdict = "deterministic_verify_failed"
  doc.nextAction = "revise"
  (doc, v)

proc propose(doc: ProjectDoc; v: ProjectVerifyResult; enabled=true): VerifierRepairProposal =
  proposeVerifierRepair(doc, "verify", v, doc.acceptedTreeHash, enabled, "json_patch")

suite "single persistent verifier repair":
  test "real behavioral failure schedules one unchanged graph and keeps all evidence":
    let root = createTempDir("nf-vrepair-", "")
    defer: removeDir(root)
    let (doc, v) = fixture(root)
    let original = docToJson(doc).copy()
    let p = propose(doc, v)
    require p.ok
    check p.doc.currentPlanVersion == 2
    check p.doc.planVersions.len == 2
    check p.doc.reflectionAttempts == doc.reflectionAttempts + 1
    check docToJson(doc) == original
    check p.doc.acceptedTreeRef == doc.acceptedTreeRef
    check p.doc.acceptedTreeHash == doc.acceptedTreeHash
    check treeFingerprint(doc.acceptedTreeRef) == doc.acceptedTreeHash
    check readFile(doc.cwd / "hello.py") == "print('wrong')\n"
    check p.doc.objective == doc.objective
    check p.doc.mandatoryCheckIds == doc.mandatoryCheckIds
    check objectiveContractToJson(p.doc.objectiveContract) == objectiveContractToJson(doc.objectiveContract)
    for i, old in doc.steps:
      let s = p.doc.steps[i]
      check s.status == ssPending
      check s.criteria == old.criteria
      check s.dependsOn == old.dependsOn
      check s.targetFiles == old.targetFiles
      check s.executionMode == old.executionMode
      check s.agentProfile == old.agentProfile
      check s.assignedRole == old.assignedRole
      check s.assignedTo == old.assignedTo
      var copied = p.doc.mandates[s.mandateKey].copy()
      copied.delete("plan_version")
      var before = doc.mandates[old.mandateKey].copy()
      before.delete("plan_version")
      check copied == before
    check p.doc.steps[0].result["revision_feedback"].getStr.len > 0
    check "wrong" in p.doc.steps[0].result["revision_feedback"].getStr
    check "<untrusted_data" in p.doc.steps[0].result["revision_feedback"].getStr
    check p.doc.steps[1].result.len == 0
    check p.receipt["original_verification"] == verifyToJson(v)
    check p.receipt["original_steps"][0] == stepToJson(doc.steps[0])
    check p.receipt["attempts"].getInt == 1
    check p.receipt["provider_calls_at_scheduling"].getInt == 0
    check not p.receipt["qualification_claim"].getBool
    check verifierRepairRunGuard(p.doc, true, "json_patch") == ""

  test "authorization is explicit and every persisted slot prevents a second cycle":
    let root = createTempDir("nf-vrepair-slot-", "")
    defer: removeDir(root)
    let (doc, v) = fixture(root)
    check not propose(doc, v, false).ok
    for record in [newJObject(), %false, %"invalid", %*{"attempts":0}]:
      var changed = docFromJson(docToJson(doc).copy())
      changed.verifierRepair = record
      changed = docFromJson(docToJson(changed).copy())
      check verifierRepairConsumed(changed)
      check not propose(changed, v).ok
      check verifierRepairRunGuard(changed, true, "json_patch") == "verifier_repair_state_invalid"
    let p = propose(doc, v)
    require p.ok
    let restored = docFromJson(parseJson($docToJson(p.doc)))
    check restored.verifierRepair == p.receipt
    check not propose(restored, v).ok
    var later = restored
    inc later.currentPlanVersion
    check not propose(later, v).ok

  test "operator boundaries unknown costs and reflection ceilings remain blocking":
    let root = createTempDir("nf-vrepair-boundaries-", "")
    defer: removeDir(root)
    let (doc, v) = fixture(root)
    for mode in ["paused","pause","abort","confirm","human","typed","revise","exhausted","unknown","cost","reflection"]:
      checkpoint(mode)
      var changed = docFromJson(docToJson(doc).copy())
      case mode
      of "paused": changed.paused = true
      of "pause": changed.pauseRequested = true
      of "abort": changed.aborted = true
      of "confirm": changed.pendingConfirmations = @[%*{"id":"gate"}]
      of "human": changed.pendingHumanGates = @[%*{"id":"gate"}]
      of "typed": changed.typedRecipe = newJObject()
      of "revise": changed.revisePlanPending = true
      of "exhausted": changed.recoveryExhausted = true
      of "unknown": changed.steps[0].result["provider_attempt"] = %*{"status":"unknown"}
      of "cost": changed.usageByRole["coder"] = UsageRollup(calls:1, costKnown:false)
      of "reflection": changed.reflectionAttempts = 100000
      else: discard
      check not propose(changed, v).ok

  test "stale source changed verification and forged projection cannot authorize repair":
    let root = createTempDir("nf-vrepair-proof-", "")
    defer: removeDir(root)
    let (doc, v) = fixture(root)
    check not proposeVerifierRepair(doc,"verify",v,repeat('b',64),true,"json_patch").ok
    for mode in ["stored","tree","observation","projection","status","success"]:
      checkpoint(mode)
      var changed = docFromJson(docToJson(doc).copy())
      var bad = v
      bad.details = v.details.copy()
      bad.checkResults = @[]
      for cr in v.checkResults: bad.checkResults.add(cr)
      case mode
      of "stored": changed.steps[1].result["verify"]["message"] = %"different"
      of "tree": bad.checkResults[0].treeRef = treeId("foreign")
      of "observation": bad.checkResults[0].observation = artifactRef("")
      of "projection": bad.details["deterministic_recovery"]["revision_candidate"] = %false
      of "status": bad.checkResults[0].status = csNotExecuted
      of "success": bad.ok = true
      else: discard
      if mode != "stored": changed.steps[1].result["verify"] = verifyToJson(bad)
      check not propose(changed, bad).ok

  test "only the current direct writer of the failing entry may be reopened":
    let root = createTempDir("nf-vrepair-scope-", "")
    defer: removeDir(root)
    let (doc, v) = fixture(root)
    for mode in ["owner","role","scope","done","snapshot","dependency","mandate"]:
      checkpoint(mode)
      var changed = docFromJson(docToJson(doc).copy())
      case mode
      of "owner": changed.acceptedStepId = "other"
      of "role": changed.steps[0].assignedRole = "verifier"
      of "scope": changed.steps[0].targetFiles = @["other.py"]
      of "done": changed.steps[0].status = ssPending
      of "snapshot": changed.steps[0].result["accepted_tree_hash"] = %repeat('b',64)
      of "dependency": changed.steps[1].dependsOn.add("other")
      of "mandate": changed.mandates.delete(changed.steps[0].mandateKey)
      else: discard
      check not propose(changed, v).ok

  test "shared mandates are copied once without altering their permissions":
    let root = createTempDir("nf-vrepair-mandate-", "")
    defer: removeDir(root)
    var (doc, v) = fixture(root)
    doc.steps[1].mandateKey = doc.steps[0].mandateKey
    let p = propose(doc, v)
    require p.ok
    check p.doc.steps[0].mandateKey == p.doc.steps[1].mandateKey
    check doc.mandates[doc.steps[0].mandateKey] == p.doc.mandates[doc.steps[0].mandateKey]

  test "resume cannot change mode scope or replay an observed failed attempt":
    let root = createTempDir("nf-vrepair-resume-", "")
    defer: removeDir(root)
    let (doc, v) = fixture(root)
    let p = propose(doc, v)
    require p.ok
    check verifierRepairRunGuard(p.doc,false,"json_patch") == "verifier_repair_authorization_required"
    check verifierRepairRunGuard(p.doc,true,"tooled") == "verifier_repair_authorization_required"
    for mode in ["scope","mandate","failed","attempt","revision"]:
      checkpoint(mode)
      var changed = docFromJson(docToJson(p.doc).copy())
      case mode
      of "scope": changed.steps[0].targetFiles.add("outside.py")
      of "mandate": changed.mandates[changed.steps[0].mandateKey]["goal"] = %"changed"
      of "failed": changed.steps[1].status = ssBlocked
      of "attempt": changed.steps[0].result["provider_attempt"] = %*{"status":"finished"}
      of "revision": changed.revisePlanPending = true
      else: discard
      check verifierRepairRunGuard(changed,true,"json_patch").len > 0
