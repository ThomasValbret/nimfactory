## Offline regression: collectControls / project status must not embed a nil
## JsonNode when a done step lacks provider_attempt (typed prep legacy path).
## Repro class: SIGSEGV in `$` / writeMachine on bank B after prep_1 done.

import std/[os, json, strutils, times, sequtils]
import nimfactory/application/compose
import nimfactory/project/[pipeline, store, types, verify, recipe, tree_id]

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_cc_nil_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

proc statusSerializes(storePath, projectId: string): JsonNode =
  let store = openProjectStore(storePath)
  defer: closeProjectStore(store)
  var req = defaultProjectRequest()
  req.storePath = storePath
  req.projectId = projectId
  let r = projectStatus(store, req)
  doAssert r.ok, r.message
  # Force full JSON walk — this is where a nil attempt used to SIGSEGV.
  let dumped = $r.report
  doAssert dumped.len > 0
  result = parseJson(dumped)

block typedPrepDoneWithoutProviderAttempt:
  ## Synthetic twin of bank B prep_1: ssDone, criteria present, no verify,
  ## no provider_attempt → legacy collectControls arm.
  let storePath = tmpPath("prep") & ".sqlite"
  let cwd = tmpPath("prep_cwd")
  createDir(cwd)
  writeFile(cwd / "AGENTS.md", "# fixture\n")
  var doc = newProjectDoc("cc_nil_prep", cwd, "typed prep status")
  doc.currentPlanVersion = 1
  doc.lastVerdict = "prep_done"
  doc.steps = @[ProjectStep(
    id: "prep_1",
    title: "Prep",
    status: ssDone,
    criteria: @["file_exists:AGENTS.md"],
    result: %*{
      "typed_kind": "prep",
      "deterministic": true,
      "agents_md_present": true
    }
  )]
  let store = openProjectStore(storePath)
  saveProject(store, doc)
  closeProjectStore(store)

  let report = statusSerializes(storePath, "cc_nil_prep")
  let exec = report{"controls_executed"}
  doAssert exec != nil and exec.kind == JArray and exec.len >= 1, $exec
  var sawPrep = false
  for n in exec:
    if n{"step_id"}.getStr == "prep_1":
      sawPrep = true
      doAssert n{"status"}.getStr in ["failed_legacy", "passed_legacy"], $n
      doAssert not n.hasKey("attempt"),
        "nil provider_attempt must omit attempt key, got: " & $n
      let limits = n{"receipt_limits"}.elems.mapIt(it.getStr)
      doAssert "pre_per_control_observations" in limits, $n
  doAssert sawPrep, $exec
  echo "typed_prep_done_without_provider_attempt: ok"

block legacyDoneWithProviderAttempt:
  ## Same legacy arm, but attempt present — must still be forwarded.
  let storePath = tmpPath("with_att") & ".sqlite"
  let cwd = tmpPath("with_att_cwd")
  createDir(cwd)
  var doc = newProjectDoc("cc_with_att", cwd, "legacy with attempt")
  doc.currentPlanVersion = 1
  doc.lastVerdict = "step_pass"
  let attempt = %*{
    "status": "completed",
    "route": "api",
    "attempt_id": "att-1"
  }
  doc.steps = @[ProjectStep(
    id: "coder_1",
    title: "Coder",
    status: ssDone,
    criteria: @["file_exists:synth.py"],
    result: %*{
      "provider_attempt": attempt
      # no verify.details.controls → legacy arm
    }
  )]
  let store = openProjectStore(storePath)
  saveProject(store, doc)
  closeProjectStore(store)

  let report = statusSerializes(storePath, "cc_with_att")
  let exec = report{"controls_executed"}
  doAssert exec != nil and exec.len >= 1, $exec
  var saw = false
  for n in exec:
    if n{"step_id"}.getStr == "coder_1":
      saw = true
      doAssert n.hasKey("attempt"), $n
      doAssert n{"attempt"}{"attempt_id"}.getStr == "att-1", $n
      doAssert n{"attempt"}{"status"}.getStr == "completed", $n
  doAssert saw, $exec
  echo "legacy_done_with_provider_attempt: ok"

block bankBStatusIfPresent:
  ## Optional live bank from paid D2 campaign (0€). Skip when absent.
  const bankB = "/tmp/m10_d2_gpt41_bank_20261203T154028Z/tracks/B/project.sqlite"
  const pid = "m10d2_gpt41_B"
  if fileExists(bankB):
    let report = statusSerializes(bankB, pid)
    doAssert report{"controls_executed"}.kind == JArray
    for n in report{"controls_executed"}:
      if n{"step_id"}.getStr == "prep_1":
        doAssert not n.hasKey("attempt"),
          "bank B prep_1 must omit nil attempt: " & $n
    echo "bank_b_status: ok"
  else:
    echo "bank_b_status: skipped (no bank at ", bankB, ")"

echo "ALL collect_controls_nil_attempt tests passed"

block retainedPresenceIdentity:
  let dir = tmpPath("r6_identity")
  createDir(dir)
  defer: removeDir(dir)
  writeFile(dir / "greet.md", "hello\n")
  writeFile(dir / "other.md", "other\n")
  let checked = verifyStepCriteria(tryLoadProjectRecipe(dir), dir, dir,
    @["file_exists:greet.md"])
  doAssert checked.ok, checked.message
  let receipt = verifyToJson(checked)
  doAssert proofCoversCriteria(receipt, @["file_exists"])
  doAssert not proofCoversCriteria(receipt, @["file_exists:other.md"])
  var doc = newProjectDoc("identity", dir, "presence")
  let hash = treeFingerprint(dir)
  doc.acceptedTreeRef = dir
  doc.acceptedTreeHash = hash
  doc.steps = @[ProjectStep(id: "first", status: ssDone, criteria: @["file_exists"],
    result: %*{"verify":receipt,"accepted_tree_ref":dir,"accepted_tree_hash":hash})]
  let projected = collectControls(doc)
  doAssert projected.executed.getElems.anyIt(it{"name"}.getStr == "file_exists" and
    it{"ok"}.getBool and it{"identity_alias"}.getBool and
    it{"proof_check_id"}.getStr == "file_exists:greet.md")
  doAssert not projected.executed.getElems.anyIt(it{"status"}.getStr == "absent")
  # No named-file substitution, even if a different step has the right proof.
  doc.steps[0].criteria = @["file_exists:greet.md"]
  doc.steps.add(ProjectStep(id: "second", status: ssDone,
    criteria: @["file_exists:other.md"], result: doc.steps[0].result.copy()))
  let missing = collectControls(doc)
  doAssert missing.executed.getElems.anyIt(it{"step_id"}.getStr == "second" and
    it{"name"}.getStr == "file_exists:other.md" and it{"status"}.getStr == "absent")
  # A label alone is insufficient to synthesize an alias.
  doc.steps.setLen(1)
  doc.steps[0].criteria = @["file_exists"]
  let wrong = receipt.copy()
  wrong["details"]["controls"][0]["observed_path"] = %"other.md"
  doc.steps[0].result["verify"] = wrong
  doAssert not proofCoversCriteria(wrong, @["file_exists"])
  doAssert collectControls(doc).executed.getElems.anyIt(it{"name"}.getStr == "file_exists" and
    it{"status"}.getStr == "absent")
  doc.steps[0].result["verify"] = receipt
  writeFile(dir / "greet.md", "changed\n")
  doAssert collectControls(doc).executed.getElems.anyIt(it{"name"}.getStr == "file_exists" and
    not it{"ok"}.getBool)
  echo "NF_R6_8_RETAINED_PRESENCE_IDENTITY_OK"
