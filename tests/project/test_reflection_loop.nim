## Unit & integration tests for bounded ReflectionLoop, anti-equivalence guard,
## selective proof retention (fixed-point closure), RevisionProposal formats,
## compile-vs-test repair routing, and topological step scheduling (0.00 EUR spend).

import std/[os, json, strutils, times]
import nimfactory/contracts/[ids, planning]
import nimfactory/project/[types, reflection, pipeline, store]
import nimfactory/application/[compose, project_command]
import ../helpers/mock_openai_server

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_refl_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

block unconfirmedWriteRequiresEvidence:
  var failed = ProjectStep(id: "build", status: ssPending, targetFiles: @["a.py","b.py"],
    criteria: @["file_exists:a.py","file_exists:b.py"], taskGoal: "write")
  let verification = %*{"ok":false,"check_results":[{"check_id":"file_exists:a.py",
    "status":"executed","outcome":"fail"}]}
  let reasons = %*["agent_not_completed","effect_not_confirmed"]
  let first = unconfirmedWriteEvidence(failed, verification, reasons, "base", "tree")
  doAssert first{"count"}.getInt == 1
  failed.result = %*{"verify":verification,"local_repair":{"write_failure":first}}
  var next = failed
  next.result = %*{"previous_write_failure":first}
  doAssert "workCreate" in revisionFeedback(failed, next, 1, "new method")
  let second = unconfirmedWriteEvidence(next, verification, reasons, "base", "tree")
  doAssert second{"count"}.getInt == 2
  doAssert unconfirmedWriteEvidence(next, verification, reasons, "base", "new"){"count"}.getInt == 1
  doAssert unconfirmedWriteEvidence(next, verification, reasons, "different", "tree"){"count"}.getInt == 1
  doAssert unconfirmedWriteEvidence(next, verification, %*["cost_unknown"], "base", "tree").len == 0
  failed.result["local_repair"]["write_failure"] = second
  var doc = ProjectDoc(revisePlanPending: true, revisePlanStepId:"build", steps: @[failed])
  next.taskGoal = "different wording"
  doAssert repeatedWriteGap(doc, @[next])
  next.id = "renamed"
  doAssert repeatedWriteGap(doc, @[next])
  var other = next
  next.targetFiles = @["a.py"]
  other.id = "part2"
  other.targetFiles = @["b.py"]
  other.dependsOn = @[next.id]
  doAssert not repeatedWriteGap(doc, @[next, other])
  echo "NF_REPEATED_WRITE_EVIDENCE_OK"

block adaptiveModeIsHostBound:
  let criteria = @["file_exists:a.py"]
  let contract = ObjectiveContract(schema: ObjectiveContractSchema, goal: "write a.py",
    expectedFiles: @["a.py"], checks: criteria, toolchain: "python")
  let raw = %*{"objective_contract":objectiveContractToJson(contract),
    "mandate_sketch":{"goal":"write a.py","files_likely":["a.py"]}}
  let verification = %*{"ok":false,"check_results":[{"check_id":"file_exists:a.py",
    "status":"executed","outcome":"fail"}]}
  var step = ProjectStep(id:"build", title:"write", status:ssPending, executionMode:"tooled",
    targetFiles: @["a.py"], criteria:criteria, taskGoal:"write a.py", mandateKey:"m")
  let evidence = unconfirmedWriteEvidence(step, verification, %*["effect_not_confirmed"], "base", "tree", "absent")
  step.result = %*{"verify":verification,"local_repair":{"write_failure":evidence}}
  var doc = ProjectDoc(objective:"write a.py", objectiveContract:contract, currentPlanVersion:1,
    revisePlanPending:true, revisePlanStepId:"build", revisePlanAtVersion:1,
    steps: @[step], mandates: %*{"m":{"goal":"write a.py"}},
    planVersions: @[PlanVersion(version:1, raw:raw)])
  let delta = %*{"schema":StrategyRevisionSchema,"plan_version":1,"step_id":"build",
    "task_goal":"Create a.py with the required implementation","change_notes":"use a different writer"}
  doAssert adaptivePatchTarget(doc, "adaptive") == "build"
  doAssert adaptivePatchTarget(doc, "tooled") == ""
  doAssert adaptivePatchTarget(doc, "json_patch") == ""
  let fixed = parseRevisionInput($delta, doc, profiled=true, allowStrategy=true)
  let adapted = parseRevisionInput($delta, doc, profiled=true, allowStrategy=true, adaptiveMode=true)
  doAssert fixed.ok and adapted.ok
  doAssert fixed.planNode["steps"][0]["execution_mode"].getStr == "tooled"
  doAssert adapted.planNode["steps"][0]["execution_mode"].getStr == "json_patch"
  doAssert adapted.planNode["steps"][0]["target_files"] == fixed.planNode["steps"][0]["target_files"]
  doAssert adapted.planNode["steps"][0]["postconditions"] == fixed.planNode["steps"][0]["postconditions"]
  doAssert adapted.planNode["objective_contract"] == fixed.planNode["objective_contract"]
  var patched = step
  patched.executionMode = "json_patch"
  doAssert not stepUsesNativeCoder(patched, nil, "adaptive")
  doAssert stepUsesNativeCoder(patched, nil, "tooled")
  doAssert stepUsesNativeCoder(ProjectStep(), nil, "adaptive")
  doAssert revisionFeedback(step, patched, 1, "changed", adaptivePatch=true).len > 0
  doAssert revisionFeedback(step, patched, 1, "changed").len == 0
  doc.steps[0].result["local_repair"]["write_failure"]["effect_status"] = %"indeterminate"
  doAssert adaptivePatchTarget(doc, "adaptive") == ""
  doc.steps[0].result["local_repair"]["write_failure"]["effect_status"] = %"absent"
  doc.steps[0].result["provider_attempt"] = %*{"status":"unknown"}
  doAssert adaptivePatchTarget(doc, "adaptive") == ""
  doc.steps[0].result.delete("provider_attempt")
  doc.steps[0].agentProfile = %*{"required_skills":["special"]}
  doAssert adaptivePatchTarget(doc, "adaptive") == ""
  doc.steps[0].agentProfile = nil
  doc.steps[0].targetFiles.add("b.py")
  doAssert adaptivePatchTarget(doc, "adaptive") == ""
  echo "NF_ADAPTIVE_MODE_BOUND_OK"

block revisionStrategyIndependentOfTransport:
  let base = ProjectStep(id: "fix", title: "Calculate", taskGoal: "Calculate the average",
    criteria: @["a", "b"], targetFiles: @["main.py"], status: ssPending)
  let extra = ProjectStep(id: "next", title: "Publish", dependsOn: @["fix"], criteria: @["c"])
  var d = ProjectDoc(revisePlanPending: true, revisePlanStepId: "fix",
    revisePlanReason: "verification failed")
  for hybrid in [false, true]:
    proc judge(next, tail: ProjectStep): ReflectionGuardOutcome =
      checkEquivalenceAndBounds(d, hybrid, @[base, extra], @[next, tail],
        %*{"summary":"original"}, %*{"change_notes":"different!"})
    var changed = base
    changed.taskGoal = "Sort values and average the two middle elements"
    doAssert judge(changed, extra).allowed, "the attempted strategy may change with fixed checks"
    d.identicalReviseCount = 1
    doAssert not judge(changed, extra).allowed, "bounded retry"
    d.identicalReviseCount = 0
    var cosmetic = base
    cosmetic.title = "Renamed"
    cosmetic.criteria = @["b","a"]
    cosmetic.taskGoal = "  CALCULATE the   average! "
    doAssert not judge(cosmetic, extra).allowed
    cosmetic.id = "renamed"
    var moved = extra
    moved.dependsOn = @["renamed"]
    doAssert not judge(cosmetic, moved).allowed, "renamed nodes cannot establish progress"
    moved.criteria.add("unrelated")
    doAssert not judge(cosmetic, moved).allowed, "renamed node and unrelated changes"
    moved = extra
    moved.criteria.add("unrelated")
    doAssert not judge(base, moved).allowed, "unrelated changes cannot justify a retry"
    doAssert not checkEquivalenceAndBounds(d, hybrid, @[base,extra], @[extra,base], nil,nil).allowed
    var tested = base
    tested.result = %*{"verify":{"check_results":[{"check_id":"b","status":"executed","outcome":"fail"}]}}
    changed.criteria = @["a"]
    let dropped = checkEquivalenceAndBounds(d, hybrid, @[tested,extra], @[changed,extra], nil,nil)
    doAssert not dropped.allowed and dropped.detail == "failed_check_removed"
    moved = extra
    moved.criteria.add("b")
    doAssert checkEquivalenceAndBounds(d, hybrid, @[tested,extra], @[changed,moved], nil,nil).allowed
  echo "NF_REVISION_STRATEGY_OK"

# 1. Fixed-point selective proof retention across reverse-ordered [C, B, A] chain.
block fixedPointProofRetention:
  let oldSteps = @[
    ProjectStep(id: "C", title: "C", dependsOn: @["B"], status: ssDone,
      criteria: @["chk-c"], result: %*{"verify": {"ok": true, "controls": [{"name": "chk-c", "ok": true}]}}),
    ProjectStep(id: "B", title: "B", dependsOn: @["A"], status: ssDone,
      criteria: @["chk-b"], result: %*{"verify": {"ok": true, "controls": [{"name": "chk-b", "ok": true}]}}),
    ProjectStep(id: "A", title: "A", dependsOn: @[], status: ssDone,
      criteria: @["chk-a"], result: %*{"verify": {"ok": true, "controls": [{"name": "chk-a", "ok": true}]}}),
    ProjectStep(id: "D", title: "D", dependsOn: @[], status: ssDone,
      criteria: @["chk-d"], result: %*{"verify": {"ok": true, "controls": [{"name": "chk-d", "ok": true}]}}),
    ProjectStep(id: "E", title: "E", dependsOn: @[], status: ssDone,
      criteria: @["chk-e"], result: %*{"verify": {"ok": true, "controls": [{"name": "chk-e", "ok": true}]}})
  ]
  # Invalidate A via RevisionProposal.invalidates AND remove E.
  var nextSteps = @[
    ProjectStep(id: "C", title: "C", dependsOn: @["B"], status: ssPending, criteria: @["chk-c"]),
    ProjectStep(id: "B", title: "B", dependsOn: @["A"], status: ssPending, criteria: @["chk-b"]),
    ProjectStep(id: "A", title: "A", dependsOn: @[], status: ssPending, criteria: @["chk-a"]),
    ProjectStep(id: "D", title: "D", dependsOn: @[], status: ssPending, criteria: @["chk-d"])
  ]
  let ret = applySelectiveProofRetention(oldSteps, nextSteps, @["A"])
  doAssert nextSteps[0].status == ssPending, "C must be transitively dropped"
  doAssert nextSteps[1].status == ssPending, "B must be transitively dropped"
  doAssert nextSteps[2].status == ssPending, "A must be dropped by invalidates"
  doAssert nextSteps[3].status == ssDone, "D is independent and must stay done"

  var keptIds: seq[string] = @[]
  for k in ret.kept: keptIds.add(k{"id"}.getStr)
  var droppedIds: seq[string] = @[]
  for d in ret.dropped: droppedIds.add(d{"id"}.getStr)
  doAssert keptIds == @["D"], $keptIds
  doAssert "A" in droppedIds and "B" in droppedIds and "C" in droppedIds and "E" in droppedIds, $droppedIds
  for kid in keptIds:
    doAssert kid notin droppedIds, "kept and dropped must be strictly disjoint"
  echo "reflection_fixed_point_retention: ok"

# 2. Anti-equivalent-revision guard: blocks 2nd consecutive equivalent revise when
# revisePlanPending == false (E2E_T3_FA4_FA5_010), while allowing 1 semantic-changing revise.
block antiEquivalentGuard:
  let ws = tmpPath("ws_equiv")
  let art = tmpPath("art_equiv")
  let storePath = tmpPath("store_equiv") & ".sqlite"
  createDir(ws / "src")
  createDir(art)
  defer:
    if dirExists(ws): removeDir(ws)
    if dirExists(art): removeDir(art)
    if fileExists(storePath): removeFile(storePath)

  writeFile(ws / "src" / "app.py", "def ok(): return 1\n")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  let eqData = parseJson(readFile("tests/e2e/fixtures/tier3_4/mock_llm/equivalent_revise_loop.json"))
  for item in eqData["queue"]:
    srv.enqueue(ruleMatch(@[], $item["content"]))

  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "equiv_test"
    req.cwd = ws
    req.objective = "Implement feature"
    req.route = "api"
    req.artifactDir = art
    doAssert projectAsk(req).ok

    var r1 = req
    r1.refinement = "Identical plan revision"
    let rev1 = projectRevise(r1)
    doAssert rev1.ok, rev1.message

    var r2 = req
    r2.refinement = "Identical plan revision again"
    let rev2 = projectRevise(r2)
    doAssert not rev2.ok
    doAssert rev2.verdict == "revise_equivalent", rev2.verdict
    doAssert rev2.doc.currentPlanVersion == 2
  echo "reflection_anti_equivalent_guard: ok"

# 3. ReflectionLoop on reflection_repair_sequence.json: Python unittest failure
# routes to autoRevise (NOT compileRepair), accepts hybrid RevisionProposal,
# carries failure receipt in revise prompt, and completes in 4 LLM calls.
block reflectionRepairSequenceLoop:
  let ws = tmpPath("ws_refl_seq")
  let art = tmpPath("art_refl_seq")
  let storePath = tmpPath("store_refl_seq") & ".sqlite"
  createDir(ws / "src")
  createDir(ws / "tests")
  createDir(art)
  defer:
    if dirExists(ws): removeDir(ws)
    if dirExists(art): removeDir(art)
    if fileExists(storePath): removeFile(storePath)

  writeFile(ws / "recipe.json", """
{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.py.calc",
  "detect": {"files": ["src/calc.py", "tests/test_calc.py"], "language": "python"},
  "build": ["python3", "-m", "compileall", "-q", "src"],
  "run": [],
  "checks": [
    {
      "schema": "nimfactory.check-spec/0.2",
      "check_id": "chk-py-unittest",
      "kind": "command",
      "cmd": ["python3", "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"],
      "expect": {"has_exit_code": true, "exit_code": 0},
      "mandatory": true,
      "timeout_ms": 10000
    }
  ],
  "env": {"PYTHONDONTWRITEBYTECODE": "1"}
}
""")
  writeFile(ws / "src" / "calc.py", "def add(a, b):\n    return 0\n")
  writeFile(ws / "tests" / "test_calc.py",
    "import unittest\nfrom src.calc import add\nclass T(unittest.TestCase):\n    def test_add(self): self.assertEqual(add(2, 3), 5)\n")

  let srv = startMockOpenAiServer()
  defer: srv.stop()
  let seqData = parseJson(readFile("tests/e2e/fixtures/tier3_4/mock_llm/reflection_repair_sequence.json"))
  for idx, item in seqData["queue"].getElems():
    var body = item["content"].copy()
    if idx == 3:
      # Failed verify leaves acceptedTreeRef untouched (sourceRoot still has `return 0`),
      # so the post-revise step patches from the pristine/accepted tree.
      body["edits"][0]["oldText"] = %"def add(a, b):\n    return 0"
    srv.enqueue(ruleMatch(@[], $body))

  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "refl_seq"
    req.cwd = ws
    req.objective = "Implement calculator"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("wt_refl_seq")
    defer:
      if dirExists(req.worktree): removeDir(req.worktree)

    let runRes = projectRun(req)
    doAssert runRes.ok, runRes.verdict & ": " & runRes.message
    doAssert runRes.verdict == "done"
    doAssert runRes.providerCallsThisCommand == 4, "expected 4 LLM calls, got " & $runRes.providerCallsThisCommand
    doAssert runRes.doc.reflectionAttempts == 0, "reflectionAttempts must reset on ssDone"
  echo "reflection_repair_sequence_loop: ok"

# 4. Canonical RevisionProposal (plan_delta + invalidates) + bounded exhaustion + out-of-order DAG.
block canonicalDeltaExhaustionAndTopoDag:
  let ws = tmpPath("ws_canon")
  let art = tmpPath("art_canon")
  let storePath = tmpPath("store_canon") & ".sqlite"
  createDir(ws / "src")
  createDir(art)
  defer:
    if dirExists(ws): removeDir(ws)
    if dirExists(art): removeDir(art)
    if fileExists(storePath): removeFile(storePath)

  writeFile(ws / "src" / "a.py", "A = 0\n")
  writeFile(ws / "src" / "b.py", "B = 0\n")

  let srv = startMockOpenAiServer()
  defer: srv.stop()
  # Out-of-order DAG: step_b declared BEFORE step_a even though step_b depends_on step_a
  srv.enqueue(ruleMatch(@["Tu proposes un plan pour une mission logicielle NimFactory"], $(%*{
    "summary": "Out-of-order DAG",
    "hypothesis": "",
    "optional_question": "",
    "final_criteria": ["file_exists:src/b.py"],
    "steps": [
      {"id": "step_b", "title": "Write B", "depends_on": ["step_a"], "postconditions": ["file_exists:src/b.py"]},
      {"id": "step_a", "title": "Write A", "depends_on": [], "postconditions": ["file_exists:src/a.py"]}
    ],
    "mandate_sketch": {"goal": "Write A then B", "constraints": [], "files_likely": ["src/a.py", "src/b.py"]}
  })))
  srv.enqueue(ruleMatch(@["Étape: Write A"], $(%*{
    "target_file": "src/a.py",
    "decision": "write_a",
    "edits": [{"oldText": "A = 0", "newText": "A = 1"}]
  })))
  srv.enqueue(ruleMatch(@["Étape: Write B"], $(%*{
    "target_file": "src/b.py",
    "decision": "write_b",
    "edits": [{"oldText": "B = 0", "newText": "B = 2"}]
  })))

  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "topo_dag"
    req.cwd = ws
    req.objective = "Run out-of-order DAG"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("wt_topo")
    defer:
      if dirExists(req.worktree): removeDir(req.worktree)

    let runRes = projectRun(req)
    doAssert runRes.ok, runRes.verdict & ": " & runRes.message
    doAssert runRes.verdict == "done"

  # Test bounded exhaustion with reaBlock and zero provider calls once exhausted
  let exhStorePath = tmpPath("store_exh") & ".sqlite"
  defer:
    if fileExists(exhStorePath): removeFile(exhStorePath)
  srv.enqueue(ruleMatch(@["Tu proposes un plan pour une mission logicielle NimFactory"], $(%*{
    "summary": "Exhaust test plan",
    "hypothesis": "",
    "optional_question": "",
    "final_criteria": ["file_exists:src/a.py"],
    "steps": [
      {"id": "step_a", "title": "Write A", "depends_on": [], "postconditions": ["file_exists:src/a.py"]}
    ],
    "mandate_sketch": {"goal": "Test exhaust", "constraints": [], "files_likely": ["src/a.py"]}
  })))
  withMockOpenAiEnv(srv):
    var reqAsk = defaultProjectRequest()
    reqAsk.storePath = exhStorePath
    reqAsk.projectId = "exh_proj"
    reqAsk.cwd = ws
    reqAsk.objective = "Test reflection exhaustion"
    reqAsk.route = "api"
    reqAsk.artifactDir = art
    doAssert projectAsk(reqAsk).ok

  let store = openProjectStore(exhStorePath)
  var doc = loadProject(store, "exh_proj").doc
  doc.revisePlanPending = true
  doc.revisePlanReason = "Test exhaustion"
  doc.reflectionAttempts = 2
  doc.reflectionPolicy = ReflectionPolicy(maxIdenticalRevises: 1, maxAttempts: 2, onExhausted: reaBlock)
  saveProject(store, doc)
  closeProjectStore(store)

  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = exhStorePath
    req.projectId = "exh_proj"
    req.cwd = ws
    req.route = "api"
    req.refinement = "Try after exhaustion"
    let exh = projectRevise(req)
    doAssert not exh.ok
    doAssert exh.verdict == "reflection_exhausted", exh.verdict
    doAssert exh.providerCallsThisCommand == 0

  # Test canonical RevisionProposal parsing
  let canonRaw = $(%*{
    "schema": "nimfactory.revision-proposal/0.2",
    "revision_id": "rev-42",
    "motivation": "Add verification step",
    "plan_delta": {
      "added": [{"id": "step_c", "title": "Write C", "depends_on": ["step_b"], "postconditions": ["file_exists:src/b.py"]}],
      "modified": [],
      "removed": []
    },
    "invalidates": ["step_b"],
    "progress_claim": "Adds step_c and invalidates step_b"
  })
  let topoStore = openProjectStore(storePath)
  let topoDoc = loadProject(topoStore, "topo_dag").doc
  closeProjectStore(topoStore)
  let parsedCanon = parseRevisionInput(canonRaw, topoDoc)
  doAssert parsedCanon.ok, parsedCanon.err
  doAssert parsedCanon.isCanonical
  doAssert parsedCanon.invalidates == @["step_b"]
  doAssert parsedCanon.planNode{"steps"}.len == 3
  echo "reflection_canonical_and_topo: ok"

echo "test_reflection_loop: ok"
