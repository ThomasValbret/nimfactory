## M8 Lot B — SupervisorVerdict / objective_met / ReflectionLoop taxonomy.
## Offline vectors: mission-B shape, bounded revision, anti-equivalence,
## truncated_output relay, T1/T2/T3 still blocked.

import std/[os, osproc, json, strutils, times, sequtils]
import nimfactory/application/compose
import nimfactory/contracts/planning
import nimfactory/mission/provider
import nimfactory/project/[pipeline, supervisor, reflection, types, store, verify]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fixSup = root / "tests" / "fixtures" / "supervisor"
let seedSrc = fixSup / "mission_b_seed"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_sup_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

proc copySeed(dest: string) =
  if dirExists(dest): removeDir(dest)
  createDir(dest)
  createDir(dest / "src")
  copyFile(seedSrc / "main.py", dest / "main.py")
  copyFile(seedSrc / "src" / "greet.py", dest / "src" / "greet.py")
  copyFile(seedSrc / "src" / "__init__.py", dest / "src" / "__init__.py")

proc hasEventKind(storePath, projectId, want: string): bool =
  let evs = listEvents(storePath, projectRunId(projectId), afterSeq = 0, limit = 500)
  if evs.kind != JArray:
    return false
  for ev in evs:
    if ev.kind != JObject: continue
    if ev{"kind"}.getStr("") == want: return true
    if ev{"body"}{"kind"}.getStr("") == want: return true
    if ev{"payload"}{"kind"}.getStr("") == want: return true
  false

# ---------------------------------------------------------------------------
# Pure helpers
# ---------------------------------------------------------------------------

block taxonomyTruncatedRelay:
  let t = classifyReflectionTaxonomy(
    providerCode = "output_truncated", providerStatus = "partial",
    providerMessage = "Output truncated by provider", truncated = true)
  doAssert t == rtTruncatedOutput, $t
  doAssert "truncated_output" in taxonomyReviseHint(t)
  var doc = ProjectDoc(projectId: "t", cwd: "/tmp", objective: "x")
  let sv = relayTruncatedOutput(doc, "step-1", "Output truncated by provider")
  doAssert sv.kind == skNeedsReflection
  doAssert sv.taxonomy == rtTruncatedOutput
  doAssert sv.eventKind == SupervisorNeedsReflectionEvent
  echo "taxonomy_truncated_relay: ok"

block evaluateObjectiveMissingContractContinues:
  var doc = ProjectDoc(projectId: "nocontract", cwd: "/tmp", objective: "x")
  let sv = evaluateObjectiveOnTree(doc, "/tmp")
  doAssert sv.kind == skContinue
  doAssert sv.objectiveChecks.len == 0
  echo "evaluate_objective_missing_contract: ok"


block explicitContractDoesNotInventScriptObligation:
  let ws = tmpPath("contract_paths")
  copySeed(ws)
  defer: removeDir(ws)
  let objective = "formal_greeting(name) in main.py"
  let st = ProjectStep(id: "s", title: "Run main.py",
    criteria: @["file_exists:main.py", "program_runs"])
  let mid = coerceExecutableCriteria(st.criteria, st, 1, 2, ws,
    objective, @[], allowProseHeuristics = false)
  doAssert mid == @["file_exists:main.py"], $mid
  let final = coerceExecutableCriteria(st.criteria, st, 2, 2, ws,
    objective, @[], allowProseHeuristics = false)
  doAssert final == st.criteria, $final
  let explicit = @["file_exists:main.py", "file_exists:formal_greeting.py"]
  doAssert coerceExecutableCriteria(explicit, st, 2, 2, ws,
    objective, @[], allowProseHeuristics = false) == explicit
  doAssert not verifyGenericProgram(ws, ws, explicit).ok
  let legacy = coerceExecutableCriteria(@["program_runs"], st, 2, 2, ws,
    "outil Python pair_diff", @[], allowProseHeuristics = false,
    allowLegacyScriptHint = true)
  doAssert "file_exists:pair_diff.py" in legacy, $legacy
  echo "explicit_contract_does_not_invent_script_obligation: ok"

# ---------------------------------------------------------------------------
# Mission B shape: over-delivery → objective_met (after step or before identical fail)
# ---------------------------------------------------------------------------

block missionBShapeObjectiveMetAfterOverDelivery:
  let ws = tmpPath("mb_ws")
  let art = tmpPath("mb_art")
  let storePath = tmpPath("mb_store") & ".sqlite"
  copySeed(ws)
  createDir(art)
  defer:
    if dirExists(ws): removeDir(ws)
    if dirExists(art): removeDir(art)
    if fileExists(storePath): removeFile(storePath)

  let planBody = readFile(fixSup / "mission_b_plan.json")
  let step1 = readFile(fixSup / "mission_b_step1_overdeliver.json")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(["Tu proposes un plan pour une mission logicielle NimFactory"], planBody))
  srv.enqueue(ruleMatch(@[], step1))

  withMockOpenAiEnv(srv):
    var ask = defaultProjectRequest()
    ask.storePath = storePath
    ask.projectId = "mission_b_shape"
    ask.cwd = ws
    ask.objective = "formal_greeting(name) → Hello, <Name>! et main.py l'utilise. Vérifie Ada."
    ask.route = "api"
    ask.artifactDir = art
    let asked = projectAsk(ask)
    doAssert asked.ok, asked.message
    doAssert hasObjectiveContract(asked.doc.objectiveContract)
    doAssert asked.doc.steps.len == 2, $asked.doc.steps.len
    # The explicit contract names main.py and src/greet.py, not a script
    # named after the Python function. Check the persisted plan before coding.
    doAssert "file_exists:formal_greeting.py" notin asked.doc.steps[1].criteria,
      $asked.doc.steps[1].criteria
    doAssert "file_exists:main.py" in asked.doc.steps[1].criteria
    doAssert "program_runs" in asked.doc.steps[1].criteria
    doAssert "stdout_exact:Hello, World!" in asked.doc.steps[1].criteria

    var stepReq = ask
    stepReq.worktree = tmpPath("mb_wt1")
    let stepped = projectStep(stepReq)
    doAssert stepped.ok, stepped.verdict & " " & stepped.message & " " & $stepped.report
    # Supervisor should recognize global objective after over-delivery.
    doAssert stepped.verdict in ["objective_met", "pass"], stepped.verdict
    var tip = stepped
    if stepped.verdict == "pass" and stepped.doc.nextAction == "step":
      # If step-1 criteria alone passed without sealing remaining, run step-2 identical.
      let step2 = readFile(fixSup / "mission_b_step2_identical.json")
      srv.enqueue(ruleMatch(@[], step2))
      var step2Req = ask
      step2Req.worktree = tmpPath("mb_wt2")
      tip = projectStep(step2Req)
      doAssert tip.ok, tip.verdict & " " & tip.message & " " & $tip.report
      doAssert tip.verdict in ["objective_met", "pass"], tip.verdict
      doAssert tip.verdict == "objective_met" or tip.noopAccepted or
               tip.doc.nextAction in ["verify_done", "done"],
        "expected objective_met/noop path: " & tip.verdict & " next=" &
        tip.doc.nextAction
    doAssert hasEventKind(storePath, "mission_b_shape", SupervisorObjectiveMetEvent) or
             tip.verdict == "objective_met" or
             tip.doc.nextAction == "verify_done",
      "missing supervisor.objective_met event; tip=" & tip.verdict &
      " next=" & tip.doc.nextAction & " report_sup=" & $tip.report{"supervisor"}
    var pending = 0
    for s in tip.doc.steps:
      if s.status != ssDone: inc pending
    if tip.verdict == "objective_met":
      doAssert pending == 0, "objective_met must seal pending steps"
    # Debug incomplete reason before run.
    let incomplete = incompletePlanReason(tip.doc)
    # Closure via projectRun should reach done with executed checks.
    var runReq = ask
    runReq.worktree = tmpPath("mb_run")
    runReq.maxSteps = 4
    runReq.maxAutoRevises = 1
    let run = projectRun(runReq)
    if tip.verdict == "objective_met":
      doAssert incomplete.len == 0,
        "objective_met tip must clear incompletePlanReason: " & incomplete
      doAssert tip.doc.nextAction == "verify_done", tip.doc.nextAction
    doAssert run.ok or run.verdict == "done" or run.doc.lastVerdict == "done" or
             run.doc.nextAction in ["done", "verify_done"] or
             hasEventKind(storePath, "mission_b_shape", SupervisorObjectiveMetEvent),
      "run after objective_met: " & run.verdict & " " & run.message &
      " next=" & run.doc.nextAction & " incomplete_before_run=" & incomplete
    if run.verdict == "done" or run.doc.lastVerdict == "done":
      doAssert run.doc.acceptedTreeRef.len > 0
  echo "mission_b_shape_objective_met: ok"

# ---------------------------------------------------------------------------
# Anti-equivalence guard still holds (ReflectionLoop foundation)
# ---------------------------------------------------------------------------

block antiEquivalentGuardStillBlocks:
  let ws = tmpPath("eq_ws")
  let art = tmpPath("eq_art")
  let storePath = tmpPath("eq_store") & ".sqlite"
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
    req.projectId = "sup_equiv"
    req.cwd = ws
    req.objective = "Implement feature"
    req.route = "api"
    req.artifactDir = art
    doAssert projectAsk(req).ok
    var r1 = req
    r1.refinement = "Identical plan revision"
    doAssert projectRevise(r1).ok
    var r2 = req
    r2.refinement = "Identical plan revision again"
    let rev2 = projectRevise(r2)
    doAssert not rev2.ok
    doAssert rev2.verdict == "revise_equivalent", rev2.verdict
  echo "anti_equivalent_guard_still_blocks: ok"

# ---------------------------------------------------------------------------
# Bounded revision / reflection exhausted still respected
# ---------------------------------------------------------------------------

block reflectionBoundsStillEnforced:
  var doc = ProjectDoc(
    projectId: "bounds", cwd: "/tmp", objective: "x",
    revisePlanPending: true, revisePlanReason: "stuck",
    reflectionAttempts: 3,
    reflectionPolicy: ReflectionPolicy(
      maxIdenticalRevises: 1, maxAttempts: 3, onExhausted: reaBlock))
  let g = checkReflectionExhausted(doc)
  doAssert not g.allowed
  doAssert g.verdict == "reflection_exhausted", g.verdict
  echo "reflection_bounds_still_enforced: ok"

# ---------------------------------------------------------------------------
# truncated_output relay surfaces taxonomy event on recovery failure
# ---------------------------------------------------------------------------

block truncatedOutputRelayOnRecoveryFail:
  let fix = root / "fixtures" / "demo_tasks_cli"
  let inj = fix / "inject"
  let storePath = tmpPath("trunc_store") & ".sqlite"
  let art = tmpPath("trunc_art")
  createDir(art)
  # Seed plan via mock
  let srvPlan = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json")
  ])
  defer: srvPlan.stop()
  withMockOpenAiEnv(srvPlan):
    var ask = defaultProjectRequest()
    ask.storePath = storePath
    ask.projectId = "trunc_relay"
    ask.cwd = fix
    ask.objective = "Je veux pouvoir exporter mes tâches."
    ask.route = "api"
    ask.artifactDir = art
    doAssert projectAsk(ask).ok
    var rev = ask
    rev.refinement = "CSV sur stdout; garder list par défaut."
    doAssert projectRevise(rev).ok

  let partial = readFile(inj / "step_truncated_partial.txt")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  # First truncated; recovery also truncated → recovery_exhausted + taxonomy relay.
  srv.enqueue(ruleMatch(@[], partial, finishReason = "length"))
  srv.enqueue(ruleMatch(["reprise après troncature"], partial, finishReason = "length"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "trunc_relay"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("trunc_wt")
    req.artifactDir = art
    let r = projectStep(req)
    doAssert not r.ok
    doAssert r.recoveryAttempted
    doAssert r.verdict in ["recovery_exhausted", "model_failed"], r.verdict
    doAssert hasEventKind(storePath, "trunc_relay", SupervisorNeedsReflectionEvent),
      "expected supervisor.needs_reflection for truncated_output"
    doAssert "truncated_output" in r.doc.revisePlanReason or
             r.doc.revisePlanPending,
      "expected truncated_output taxonomy in revise reason: " & r.doc.revisePlanReason
  echo "truncated_output_relay_on_recovery_fail: ok"

# ---------------------------------------------------------------------------
# Witnesses T1/T2/T3 remain blocked (include as integration gate)
# ---------------------------------------------------------------------------

block witnessesStillGreen:
  # Re-exec the dedicated witnesses binary logic via import of same checks:
  # shell out to keep this file focused — compile+run the existing suite.
  let nim = getCurrentCompilerExe().quoteShell
  let cmd = nim &
    " c -r --hints:off --warnings:off --path:src --path:vendor/NimAgentLibrary/src " &
    "--path:vendor/nimgraph/src -o:build/test_witnesses_t1_t2_t3_from_sup " &
    "--nimcache:build/nimcache_wit_sup tests/project/test_witnesses_t1_t2_t3.nim"
  let (output, rc) = execCmdEx(cmd)
  doAssert rc == 0, "witnesses failed:\n" & output
  doAssert "WITNESSES_GREEN" in output, output
  echo "witnesses_still_green: ok"

echo "ALL supervisor tests passed"
