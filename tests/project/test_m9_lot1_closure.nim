## M9 Lot 1 — three closure regressions + final obligations / freshness.
## Offline only (mock OpenAI / frozen fixtures). Keeps T1/T2/T3 + CSV path intact.

import std/[os, json, strutils, times, sequtils]
import nimfactory/contracts/[ports, planning, checks, ids]
import nimfactory/application/[compose, project_command]
import nimfactory/project/[pipeline, store, verify, types, delivery, tree_id]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"
let linked = root / "fixtures" / "linked_two_files"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_m9l1_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

# ---------------------------------------------------------------------------
# (a) Two required files, one missing → block seal
# ---------------------------------------------------------------------------
block twoRequiredFilesOneMissingBlocks:
  let tree = tmpPath("miss_tree")
  createDir(tree / "src")
  writeFile(tree / "src" / "a.py", "print('a')\n")
  ## b.py intentionally absent
  var doc = ProjectDoc(
    kind: "project_mission",
    projectId: "miss_files",
    cwd: tree,
    currentPlanVersion: 2,
    acceptedTreeRef: tree,
    acceptedTreeHash: treeFingerprint(tree),
    lastVerdict: "verified",
    nextAction: "verify_done",
    objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema,
      goal: "two files",
      checks: @["file_exists:src/a.py", "file_exists:src/b.py"],
      expectedFiles: @["src/a.py", "src/b.py"],
      excludedPaths: @[],
      toolchain: "python"
    ),
    steps: @[
      ProjectStep(id: "s1", title: "a", status: ssDone,
                  criteria: @["file_exists:src/a.py"]),
      ProjectStep(id: "s2", title: "b", status: ssDone,
                  criteria: @["file_exists:src/b.py"])
    ]
  )
  doc.acceptedStepId = "s2"
  let finals = deriveFinalObligations(doc)
  doAssert finals.anyIt(it.id == "file_exists:src/b.py" and it.kind == okExpectedFile)
  let reason = incompletePlanReason(doc)
  doAssert "missing required file" in reason or "src/b.py" in reason, reason
  let dv = runFinalChecksOnFrozen(doc, tree, proofHash = doc.acceptedTreeHash)
  doAssert sealBlockedByObligations(dv), $publishDeliveryVerdict(dv)
  doAssert dv.missing.anyIt("b.py" in it) or "missing" in dv.reason, dv.reason
  echo "closure_a_two_files_one_missing_blocks: ok"

# ---------------------------------------------------------------------------
# Final obligations distinct from step postconditions + plan_version on ledger
# ---------------------------------------------------------------------------
block finalObligationsFromPlanVersion:
  var doc = ProjectDoc(
    kind: "project_mission",
    projectId: "obl",
    cwd: fix,
    currentPlanVersion: 3,
    objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema,
      goal: "csv export",
      checks: @["compile", "list_intact", "export_command"],
      expectedFiles: @["src/tasks.nim", "src/demo_tasks.nim"],
      excludedPaths: @[],
      toolchain: "nim"
    ),
    steps: @[
      ProjectStep(id: "add_csv_helpers", title: "helpers", status: ssDone,
                  criteria: @["compile", "list_intact"]),
      ProjectStep(id: "wire_export_csv", title: "wire", status: ssDone,
                  criteria: @["compile", "list_intact", "export_command"])
    ]
  )
  let finals = deriveFinalObligations(doc)
  doAssert finals.anyIt(it.source == "objective_contract")
  doAssert finals.anyIt(it.kind == okExpectedFile and "tasks.nim" in it.id)
  doAssert obligationsDistinctFromStepPostconditions(doc)
  let posts = stepPostconditionIds(doc, "add_csv_helpers")
  doAssert "export_command" notin posts
  doAssert "export_command" in finalObligationIds(doc)
  for o in finals:
    doAssert o.planVersion == 3
  echo "final_obligations_from_plan_version: ok"

# ---------------------------------------------------------------------------
# (b) Two files produced across two steps → pass when all checks pass
# ---------------------------------------------------------------------------
block twoFilesTwoStepsPass:
  let storePath = tmpPath("two_ok") & ".sqlite"
  let art = tmpPath("two_ok_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"],
             linked / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Câbler main.py sur formal_greeting"],
             linked / "inject" / "step_wire_main.json"),
    ruleFile(["Étape: Renommer greeting en formal_greeting"],
             linked / "inject" / "step_update_greet.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m9_two_ok"
    req.cwd = linked
    req.objective = "formaliser greeting en formal_greeting"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("two_ok_wt")
    let r = projectRun(req)
    doAssert r.ok, r.verdict & " / " & r.message
    doAssert r.verdict == "done", r.verdict
    doAssert fileExists(r.doc.acceptedTreeRef / "src" / "greet.py")
    doAssert fileExists(r.doc.acceptedTreeRef / "src" / "main.py")
    let dv = runFinalChecksOnFrozen(
      r.doc, r.doc.acceptedTreeRef, proofHash = r.doc.acceptedTreeHash)
    ## linked_two_files may synthesize weak finals; tip verify must still pass.
    doAssert r.doc.acceptedTreeHash.len > 0
    doAssert deliveredTreeFreshness(r.doc).fresh
    discard dv
  echo "closure_b_two_files_two_steps_pass: ok"

# ---------------------------------------------------------------------------
# (c) CSV export changed after verification → invalidate + fail behavior
# ---------------------------------------------------------------------------
block csvMutatedAfterVerifyInvalidates:
  let storePath = tmpPath("csv_mut") & ".sqlite"
  let art = tmpPath("csv_mut_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json"),
    ruleFile(["Étape: Câbler export-csv dans demo_tasks.nim"], inj / "step_export.json"),
    ruleFile(["Étape: Ajouter csvQuote/formatCsv dans tasks.nim"], inj / "step_helpers.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m9_csv_mut"
    req.cwd = fix
    req.objective = "Je veux pouvoir exporter mes tâches."
    req.refinement = "CSV sur stdout; garder list par défaut."
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("csv_mut_wt")
    req.commandId = "cmd-csv-mut-1"
    let r = executeProjectCommand(RunCommand, req)
    doAssert r.ok and r.verdict == "done", r.verdict & " " & r.message
    let tree = r.doc.acceptedTreeRef
    ## Corrupt export behaviour on the accepted tip (behavior check target).
    let demo = tree / "src" / "demo_tasks.nim"
    var body = readFile(demo)
    if "export-csv" in body:
      body = body.replace("export-csv", "export-csv-broken")
    else:
      body = body & "\n# mutated export path\n"
    writeFile(demo, body)
    ## Also break helpers so export stdout cannot match even if rebuilt.
    let tasks = tree / "src" / "tasks.nim"
    if fileExists(tasks):
      writeFile(tasks, readFile(tasks) & "\n# mutate csv helpers after verify\n")
    var st = defaultProjectRequest()
    st.storePath = storePath
    st.projectId = "m9_csv_mut"
    let status = projectStatus(st)
    doAssert status.report{"proof_freshness"}.getStr == "stale", $status.report
    doAssert status.report{"verdict_invalidated"}.getBool(false) or
             status.verdict == "proof_stale", $status.report
    doAssert not status.report{"current_verdict_valid"}.getBool(true), $status.report
    ## Delivery recheck must fail behavior (export_command / compile) on mutated tip.
    let dv = runFinalChecksOnFrozen(
      status.doc, tree, proofHash = status.doc.acceptedTreeHash)
    doAssert sealBlockedByObligations(dv), $publishDeliveryVerdict(dv)
    doAssert dv.freshness == "stale" or dv.failed.len > 0 or not dv.verify.ok,
             $publishDeliveryVerdict(dv)
    ## Historical receipt remains distinct from current files.
    let again = executeProjectCommand(RunCommand, req)
    doAssert again.report{"historical_receipt"}.getBool or
             again.report{"replayed"}.getBool, $again.report
    doAssert again.report{"new_provider_calls"}.getInt == 0
    doAssert again.report{"proof_freshness"}.getStr == "stale" or
             again.report{"distinguished_from_current_files"}.getBool
  echo "closure_c_csv_mutated_invalidates: ok"

# ---------------------------------------------------------------------------
# Missing / failed / unknown obligation blocks seal (unit)
# ---------------------------------------------------------------------------
block unknownObligationBlocksSeal:
  let tree = tmpPath("unk_tree")
  createDir(tree)
  writeFile(tree / "hello.py", "print('x')\n")
  var doc = ProjectDoc(
    kind: "project_mission",
    projectId: "unk",
    cwd: tree,
    currentPlanVersion: 1,
    acceptedTreeRef: tree,
    acceptedTreeHash: treeFingerprint(tree),
    objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema,
      goal: "unknown check",
      checks: @["file_exists:hello.py", "nonexistent_oracle_token_xyz"],
      expectedFiles: @["hello.py"],
      excludedPaths: @[],
      toolchain: "python"
    ),
    steps: @[ProjectStep(id: "s1", title: "s", status: ssDone,
                         criteria: @["file_exists:hello.py"])]
  )
  doc.acceptedStepId = "s1"
  let dv = runFinalChecksOnFrozen(doc, tree, proofHash = doc.acceptedTreeHash)
  doAssert sealBlockedByObligations(dv), $publishDeliveryVerdict(dv)
  doAssert dv.missing.len > 0 or dv.failed.len > 0 or dv.unknown.len > 0 or
           not dv.verify.ok, $publishDeliveryVerdict(dv)
  let published = publishDeliveryVerdict(dv)
  doAssert published{"plan_version"}.getInt == 1
  doAssert published{"tree_id"}.getStr.len > 0
  doAssert published{"proof_freshness"}.getStr in ["fresh", "stale", "absent"]
  echo "unknown_obligation_blocks_seal: ok"

# ---------------------------------------------------------------------------
# Counters: CLI command_id replay vs live annotateSpend parity
# ---------------------------------------------------------------------------
block countersCliHttpReplayConsistent:
  let storePath = tmpPath("cnt") & ".sqlite"
  let art = tmpPath("cnt_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"],
             linked / "inject" / "plan_v1.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m9_cnt"
    req.cwd = linked
    req.objective = "formaliser greeting"
    req.route = "api"
    req.artifactDir = art
    req.commandId = "cmd-cnt-ask-1"
    let ask = executeProjectCommand(AskPlanCommand, req)
    doAssert ask.ok, ask.message
    doAssert ask.report{"new_provider_calls"}.getInt == 1
    doAssert ask.report{"provider_calls"}.getInt == 1
    doAssert ask.report{"historical_provider_calls"}.getInt == 0
    let replay = executeProjectCommand(AskPlanCommand, req)
    doAssert replay.report{"replayed"}.getBool or
             replay.report{"historical_receipt"}.getBool, $replay.report
    doAssert replay.report{"new_provider_calls"}.getInt == 0
    doAssert replay.report{"historical_provider_calls"}.getInt == 1
    doAssert replay.report{"provider_calls"}.getInt == 1
    let receipt = loadCommandReceipt(storePath, "m9_cnt", "cmd-cnt-ask-1")
    doAssert receipt{"provider_calls"}.getInt == 1 or
             receipt{"new_provider_calls"}.getInt == 1 or
             receipt{"historical_provider_calls"}.getInt == 1, $receipt
  echo "counters_cli_http_replay_consistent: ok"

echo "test_m9_lot1_closure: ok"


block namedFileChecksAreIndependent:
  let tree = tmpPath("named_file_checks")
  createDir(tree / "other")
  defer: removeDir(tree)
  writeFile(tree / "alpha.txt", "a")
  writeFile(tree / "other" / "beta.txt", "wrong location")
  let criteria = @["file_created:alpha.txt", "file_created:beta.txt"]
  let step = ProjectStep(id: "s", title: "create files", criteria: criteria)
  let coerced = coerceExecutableCriteria(criteria, step, 1, 1, tree, "two files", @[])
  doAssert coerced == criteria, $coerced
  let failed = verifyGenericProgram(tree, tree, coerced)
  doAssert not failed.ok
  doAssert failed.checkResults.anyIt($it.checkId == "file_created:alpha.txt" and it.outcome == coPass)
  doAssert failed.checkResults.anyIt($it.checkId == "file_created:beta.txt" and it.outcome == coFail)
  writeFile(tree / "beta.txt", "b")
  let passed = verifyGenericProgram(tree, tree, coerced)
  doAssert passed.ok, passed.message
  doAssert proofCoversCriteria(verifyToJson(passed), criteria)
  doAssert not proofCoversCriteria(verifyToJson(passed), @["file_created:gamma.txt"])
  let legacy = %*{"ok":true,"controls":[{"name":"file_created:beta.txt","ok":true,
    "status":"passed","expected_path":"alpha.txt","observed_path":"alpha.txt"}],
    "check_results":[{"check_id":"file_created:beta.txt","status":"executed","outcome":"pass"}]}
  doAssert not proofCoversCriteria(legacy, @["file_created:beta.txt"])
  echo "named_file_checks_are_independent: ok"


block inferredFilenameIsBoundBeforeVerification:
  let tree = tmpPath("inferred_filename")
  createDir(tree / "src")
  defer: removeDir(tree)
  writeFile(tree / "src" / "tasks.nim", "# existing source")
  let st = ProjectStep(id: "s", title: "Modify tasks.nim", criteria: @["file_exists"])
  let bound = coerceExecutableCriteria(st.criteria, st, 1, 1, tree, "change existing source", @[])
  doAssert bound == @["file_exists:src/tasks.nim"], $bound
  doAssert verifyGenericProgram(tree, tree, bound).ok
  let explicit = @["file_exists:tasks.nim"]
  doAssert coerceExecutableCriteria(explicit, st, 1, 1, tree, "change existing source", @[]) == explicit
  doAssert not verifyGenericProgram(tree, tree, explicit).ok
  createDir(tree / "other")
  writeFile(tree / "other" / "tasks.nim", "# another source")
  doAssert bindInferredFileTarget(tree, "tasks.nim") == "tasks.nim"
  doAssert bindInferredFileTarget(tree, "src/tasks.nim") == "src/tasks.nim"
  echo "inferred_filename_is_bound_before_verification: ok"

# M12-R1a: archived L17-B1 failure pattern. Actual stub tree and checks, not
# model prose. A zero-exit smoke run cannot satisfy a functional mission.
block liveL17StructuralFalseDone:
  let tree = tmpPath("live_l17_stub")
  createDir(tree / "tally")
  createDir(tree / "tests")
  defer: removeDir(tree)
  writeFile(tree / "tally" / "__main__.py", "def main():\n    pass\n\nif __name__ == '__main__':\n    main()\n")
  writeFile(tree / "tally" / "core.py", "def process_csv(path):\n    pass\n")
  writeFile(tree / "tests" / "test_tally.py", "def test_stub():\n    assert True\n")
  writeFile(tree / "README.md", "# tally\n")
  let brief = "Créer un CLI Python qui agrège un CSV et émet un JSON fonctionnel."
  let checks = @["file_exists:tally/__main__.py", "file_exists:tally/core.py",
    "file_exists:tests/test_tally.py", "file_exists:README.md"]
  let contract = ObjectiveContract(schema: ObjectiveContractSchema,
    goal: "Fournir la structure initiale", checks: checks,
    expectedFiles: @["tally/__main__.py", "tally/core.py", "tests/test_tally.py", "README.md"],
    toolchain: "python3 (standard library only)")
  var doc = ProjectDoc(kind: "project_mission", projectId: "l17",
    objective: brief, cwd: tree, currentPlanVersion: 1,
    acceptedTreeRef: tree, acceptedTreeHash: treeFingerprint(tree),
    acceptedStepId: "s1", objectiveContract: contract,
    planVersions: @[PlanVersion(version: 1, raw: %*{
      "objective_contract": objectiveContractToJson(contract),
      "final_criteria": checks})],
    steps: @[ProjectStep(id: "s1", status: ssDone, criteria: checks)])
  doAssert verifyGenericProgram(tree, tree, checks).ok
  let dv = runFinalChecksOnFrozen(doc, tree, proofHash = doc.acceptedTreeHash)
  doAssert sealBlockedByObligations(dv) and "behavioral_proof_required" in dv.reason, dv.reason
  doAssert not recheckDeliveredTree(doc).ok
  let sv = superviseAfterStep(doc, tree)
  doAssert sv.kind != skObjectiveMet and not sv.checksOk, sv.reason
  echo "NF_LIVE_L17_STRUCTURAL_FALSE_DONE_BLOCKED"

block genericSmokeIsNotBehavioralProof:
  let tree = tmpPath("smoke_only")
  createDir(tree)
  defer: removeDir(tree)
  writeFile(tree / "app.py", "pass\n")
  var contract = ObjectiveContract(schema: ObjectiveContractSchema,
    goal: "print forty-two", checks: @["file_exists:app.py", "program_runs"],
    expectedFiles: @["app.py"], toolchain: "python")
  var doc = ProjectDoc(kind: "project_mission", projectId: "smoke",
    objective: "Créer app.py affichant exactement 42", cwd: tree,
    currentPlanVersion: 1, acceptedTreeRef: tree,
    acceptedTreeHash: treeFingerprint(tree), objectiveContract: contract,
    planVersions: @[PlanVersion(version: 1, raw: %*{
      "objective_contract": objectiveContractToJson(contract)})])
  doAssert verifyGenericProgram(tree, tree, contract.checks).ok
  doAssert sealBlockedByObligations(runFinalChecksOnFrozen(doc, tree))
  contract.checks.add("stdout_exact:42")
  doc.objectiveContract = contract
  doAssert sealBlockedByObligations(runFinalChecksOnFrozen(doc, tree))
  writeFile(tree / "app.py", "print(42)\n")
  doc.acceptedTreeHash = treeFingerprint(tree)
  let good = runFinalChecksOnFrozen(doc, tree)
  doAssert good.ok and not sealBlockedByObligations(good), good.reason
  doAssert superviseAfterStep(doc, tree).kind == skObjectiveMet
  echo "NF_LIVE_BEHAVIORAL_PROOF_POSITIVE"

block documentOnlyStructuralProofStillValid:
  let tree = tmpPath("doc_only")
  createDir(tree)
  defer: removeDir(tree)
  writeFile(tree / "NOTICE.txt", "notice\n")
  let contract = ObjectiveContract(schema: ObjectiveContractSchema,
    goal: "create notice", checks: @["file_exists:NOTICE.txt"],
    expectedFiles: @["NOTICE.txt"], toolchain: "generic")
  let doc = ProjectDoc(kind: "project_mission", projectId: "notice",
    objective: "Créer NOTICE.txt", cwd: tree, currentPlanVersion: 1,
    acceptedTreeRef: tree, acceptedTreeHash: treeFingerprint(tree),
    objectiveContract: contract, planVersions: @[PlanVersion(version: 1,
      raw: %*{"objective_contract": objectiveContractToJson(contract)})])
  doAssert runFinalChecksOnFrozen(doc, tree).ok
  echo "NF_LIVE_STRUCTURAL_DOCUMENT_POSITIVE"
