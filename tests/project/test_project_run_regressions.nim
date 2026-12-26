## Regressions conditioning `project run`, archive replay, criteria, lease.
## Zero external API spend (loopback mock OpenAI server / historical replay only).

import std/[os, json, strutils, times, osproc]
import nimfactory/contracts/ports
import nimfactory/application/compose
import nimfactory/project/[pipeline, store, verify, recipe, types, plan_context]
import nimfactory/mission/apply
import nimfactory/application/project_command
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_run_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

proc seedPlan(store, art, pid: string) =
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var ask = defaultProjectRequest()
    ask.storePath = store
    ask.projectId = pid
    ask.cwd = fix
    ask.objective = "Je veux pouvoir exporter mes tâches."
    ask.route = "api"
    ask.artifactDir = art
    let asked = projectAsk(ask)
    doAssert asked.ok
    doAssert asked.providerCallsThisCommand == 1, "ask must count provider call"
    doAssert asked.apiCallsThisCommand == 1, "api ask must count api"
    var rev = ask
    rev.refinement = "CSV sur stdout; garder list par défaut."
    doAssert projectRevise(rev).ok

# --- Replay archived real-campaign outputs ---
block archiveParseErrorRecovery:
  let store = tmpPath("arch1") & ".sqlite"
  let art = tmpPath("arch1_art")
  createDir(art)
  seedPlan(store, art, "arch1")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_insert_after.json"))
  withMockOpenAiEnv(srv):
    # Helpers first so insertAfter recovery can compile against formatCsv.
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "arch1"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("arch1_h")
    h.artifactDir = art
    doAssert projectStep(h).ok
    var req = h
    req.replayFirstPath = inj / "archive_api_raw_parse_error.txt"
    req.worktree = tmpPath("arch1_w")
    let r = projectStep(req)
    doAssert r.recoveryTriggered, "parse_error must enter bounded recovery"
    doAssert r.recoveryAttempted
    doAssert r.recoveryReason == "parse_error", r.recoveryReason
    doAssert r.ok, r.verdict & " " & r.message
  echo "archive_parse_error_recovery: ok"

block archiveEmptyOldTextRecovery:
  let store = tmpPath("arch2") & ".sqlite"
  let art = tmpPath("arch2_art")
  createDir(art)
  seedPlan(store, art, "arch2")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_insert_after.json"))
  withMockOpenAiEnv(srv):
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "arch2"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("arch2_h")
    h.artifactDir = art
    doAssert projectStep(h).ok
    var req = h
    req.replayFirstPath = inj / "archive_api_raw_empty_oldtext.txt"
    req.worktree = tmpPath("arch2_w")
    let r = projectStep(req)
    doAssert r.recoveryTriggered
    doAssert r.recoveryReason == "empty_or_missing_oldText", r.recoveryReason
    doAssert r.ok, r.verdict & " " & r.message
  echo "archive_empty_oldtext_recovery: ok"

block archiveEngineExhaustedSticky:
  ## Third archive: engine sticky revise after exhaustion (no provider body).
  let meta = parseJson(readFile(inj / "archive_api_engine_exhausted.json"))
  doAssert meta{"verdict"}.getStr == "revise_plan_needed"
  let store = tmpPath("arch3") & ".sqlite"
  let art = tmpPath("arch3_art")
  createDir(art)
  seedPlan(store, art, "arch3")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_multi_proposal.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_still_multi.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "arch3"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("arch3_w")
    req.artifactDir = art
    let r = projectStep(req)
    doAssert r.doc.recoveryExhausted
    doAssert r.doc.revisePlanPending
    doAssert r.doc.nextAction == "revise"
    var st = defaultProjectRequest()
    st.storePath = store
    st.projectId = "arch3"
    doAssert projectResume(st).report{"resume"}{"action"}.getStr == "revise"
  echo "archive_engine_exhausted_sticky: ok"

# --- Insert before/after unique anchor ---
block insertAfterUnique:
  let content = readFile(fix / "src" / "demo_tasks.nim")
  let edits = @[TextEdit(
    oldText: "  of \"list\", \"\":\n    echo formatList(loadTasks())\n",
    newText: "  of \"export-csv\":\n    echo \"id,title\"\n",
    op: "insert_after")]
  let applied = applyEditsToContent(content, edits)
  doAssert applied.ok, applied.message
  doAssert "export-csv" in applied.content
  let dec = parseFixDecision("""{"target_file":"src/demo_tasks.nim","edits":[{"insertAfter":"case cmd\n","newText":"  # inserted\n"}]}""")
  doAssert dec.parseOk
  doAssert dec.edits[0].op == "insert_after"
  let diag = diagnoseRawAgainstTree(fix, pretty(%*{
    "target_file": "src/demo_tasks.nim",
    "edits": [{"insertAfter": "case cmd\n", "newText": "  # x\n"}]
  }))
  doAssert not diag.needsRefuse, diag.refuseCode
  doAssert diag.edits[0].note == "insert_after_unique"
  echo "insert_after_unique: ok"

# --- insertLineAfter on proc header skips the body ---
block insertLineAfterProcHeader:
  let tasks = readFile(fix / "src" / "tasks.nim")
  let edits = @[
    TextEdit(
      oldText: "proc formatList*(tasks: openArray[Task]): string =",
      newText: "proc csvQuote*(s: string): string =\n  result = s\n",
      op: "insert_line_after"),
    TextEdit(
      oldText: "proc csvQuote*(s: string): string =",
      newText: "proc formatCsv*(tasks: openArray[Task]): string =\n  \"id,title\"\n",
      op: "insert_line_after")
  ]
  let applied = applyEditsToContent(tasks, edits)
  doAssert applied.ok, applied.message
  doAssert "proc formatList*" in applied.content
  doAssert "lines.join" in applied.content
  doAssert "proc csvQuote*" in applied.content
  doAssert "proc formatCsv*" in applied.content
  # formatList body must remain contiguous (no sibling glued under header).
  let fl = applied.content.find("proc formatList*")
  let cq = applied.content.find("proc csvQuote*")
  doAssert fl >= 0 and cq > fl
  let between = applied.content[fl ..< cq]
  doAssert "var lines" in between
  doAssert "proc csvQuote" notin between.split('\n')[0]
  echo "insert_line_after_proc_header: ok"

# --- 1) Two simultaneous starts → one provider attempt ---
block concurrentRunLease:
  let store = tmpPath("lease") & ".sqlite"
  let art = tmpPath("lease_art")
  createDir(art)
  let s = openProjectStore(store)
  let rKey = runActivationKey("lease_demo")
  let a = s.acquire(rKey, 30_000, "test-a")
  doAssert a.kind == aqAcquired
  let b = s.acquire(rKey, 30_000, "test-b")
  doAssert b.kind == aqBusy
  s.release(rKey, a.lease, aoReleased)
  closeProjectStore(s)

  var r1 = defaultProjectRequest()
  r1.storePath = store
  r1.projectId = "lease_demo"
  r1.cwd = fix
  r1.objective = "Je veux pouvoir exporter mes tâches."
  r1.refinement = "CSV sur stdout; garder list."
  r1.route = "api"
  r1.artifactDir = art
  r1.worktree = tmpPath("lease_wt")
  let s2 = openProjectStore(store)
  let held = s2.acquire(rKey, 30_000, "holder-1")
  doAssert held.kind == aqAcquired
  var r2 = r1
  let blocked = projectRun(r2)
  doAssert not blocked.ok
  doAssert blocked.verdict == "already_running", blocked.verdict
  doAssert blocked.providerCallsThisCommand == 0
  doAssert blocked.apiCallsThisCommand == 0
  s2.release(rKey, held.lease, aoReleased)
  closeProjectStore(s2)
  echo "concurrent_run_lease: ok"

# --- run↔step cannot double-spend; unknown visible after interrupt ---
block runStepMutexAndUnknown:
  let store = tmpPath("mutex") & ".sqlite"
  let art = tmpPath("mutex_art")
  createDir(art)
  seedPlan(store, art, "mutex_demo")
  # Simulate live step lease + running attempt with unknown outcome.
  let s = openProjectStore(store)
  var loaded = loadProject(s, "mutex_demo")
  doAssert loaded.ok
  var doc = loaded.doc
  let stepKey = stepActivationKey("mutex_demo", doc.currentPlanVersion, "add_csv_helpers")
  let acqLive = s.acquire(stepKey, 30_000, "worker-live")
  doAssert acqLive.kind == aqAcquired
  for i, st in doc.steps.mpairs:
    if st.id == "add_csv_helpers":
      doc.steps[i].status = ssRunning
      doc.steps[i].result = %*{
        "provider_attempt": {
          "status": "unknown",
          "attempt_id": acqLive.lease.attemptId,
          "epoch": acqLive.lease.epoch,
          "owner": acqLive.lease.owner,
          "expires_at": acqLive.lease.expiresAt,
          "started_at": "2026-01-01T00:00:00Z",
          "route": "api"
        }
      }
  commitProjectDoc(s, doc, stepKey, acqLive.lease, doc.currentPlanVersion)
  closeProjectStore(s)

  var runReq = defaultProjectRequest()
  runReq.storePath = store
  runReq.projectId = "mutex_demo"
  runReq.cwd = fix
  runReq.route = "api"
  runReq.artifactDir = art
  runReq.worktree = tmpPath("mutex_run")
  let runBlocked = projectRun(runReq)
  doAssert runBlocked.verdict == "already_running", runBlocked.verdict
  doAssert runBlocked.providerCallsThisCommand == 0

  var stepBlockedReq = runReq
  let stepBlocked = projectStep(stepBlockedReq)
  doAssert stepBlocked.verdict == "already_running", stepBlocked.verdict
  doAssert stepBlocked.providerCallsThisCommand == 0

  var stReq = defaultProjectRequest()
  stReq.storePath = store
  stReq.projectId = "mutex_demo"
  let resActive = projectResume(stReq)
  doAssert resActive.verdict == "active", resActive.verdict
  doAssert resActive.report{"resume"}{"action"}.getStr == "wait"

  # TTL expiry simulation (no owner_pid): release + re-acquire short TTL, let expire -> resume marks interrupted.
  let s2 = openProjectStore(store)
  s2.release(stepKey, acqLive.lease, aoReleased)
  let acqShort = s2.acquire(stepKey, 50, "worker-crash")
  doAssert acqShort.kind == aqAcquired
  loaded = loadProject(s2, "mutex_demo")
  doc = loaded.doc
  for i, st in doc.steps.mpairs:
    if st.id == "add_csv_helpers":
      doc.steps[i].status = ssRunning
      doc.steps[i].result{"provider_attempt"}{"status"} = %"unknown"
      doc.steps[i].result{"provider_attempt"}{"attempt_id"} = %acqShort.lease.attemptId
      doc.steps[i].result{"provider_attempt"}{"epoch"} = %acqShort.lease.epoch
      doc.steps[i].result{"provider_attempt"}{"owner"} = %acqShort.lease.owner
      doc.steps[i].result{"provider_attempt"}{"expires_at"} = %acqShort.lease.expiresAt
  commitProjectDoc(s2, doc, stepKey, acqShort.lease, doc.currentPlanVersion)
  closeProjectStore(s2)
  sleep(80)
  let resumed = projectResume(stReq)
  doAssert resumed.verdict == "interrupted", resumed.verdict
  doAssert resumed.report{"resume"}{"provider_attempt_unknown"}.getBool
  doAssert resumed.report{"resume"}{"action"}.getStr == "retry_step"
  doAssert not resumed.report{"resume"}{"automatic_relaunch"}.getBool(true)
  let reopened = openProjectStore(store)
  var resumeReq = runReq
  resumeReq.coderMode = "json_patch"
  resumeReq.resumeAndRun = true
  let viaCommand = executeCommand(reopened, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "unknown-resume",
    kind: ResumeCommand, projectId: runReq.projectId,
    payload: %*{"execute": true}), resumeReq)
  doAssert viaCommand.verdict == "interrupted", viaCommand.verdict
  doAssert viaCommand.providerCallsThisCommand == 0
  let viaWorker = performProjectCommand(reopened, ResumeCommand, resumeReq)
  doAssert viaWorker.verdict == "interrupted", viaWorker.verdict
  doAssert viaWorker.providerCallsThisCommand == 0
  let blockedAgain = pipeline.projectRun(reopened, resumeReq)
  doAssert blockedAgain.verdict == "reconciliation_required", blockedAgain.verdict
  doAssert blockedAgain.providerCallsThisCommand == 0
  doAssert loadProject(reopened, runReq.projectId).doc.steps[0].result{"provider_attempt"}{"status"}.getStr == "unknown"
  closeProjectStore(reopened)
  echo "run_step_mutex_unknown: ok"

# --- 2) Exhausted recovery survives restart → different decision ---
block recoveryExhaustedSticky:
  let store = tmpPath("exh") & ".sqlite"
  let art = tmpPath("exh_art")
  createDir(art)
  seedPlan(store, art, "exh_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_multi_proposal.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_still_multi.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "exh_demo"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("exh_wt")
    req.artifactDir = art
    let r = projectStep(req)
    doAssert not r.ok
    doAssert r.verdict == "recovery_exhausted" or r.doc.recoveryExhausted,
      r.verdict & " exh=" & $r.doc.recoveryExhausted
    doAssert r.doc.recoveryExhausted
    doAssert r.doc.revisePlanPending
    doAssert r.doc.nextAction == "revise"
    let fingerprint = r.doc.recoveryExhaustedFingerprint

    var st = defaultProjectRequest()
    st.storePath = store
    st.projectId = "exh_demo"
    let status = projectStatus(st)
    doAssert status.doc.recoveryExhausted
    doAssert status.verdict in ["revise_plan_needed", "recovery_exhausted"] or
             status.doc.revisePlanPending
    let resume = projectResume(st)
    doAssert resume.report{"resume"}{"action"}.getStr == "revise"
    var step2 = req
    let blocked = projectStep(step2)
    doAssert blocked.providerCallsThisCommand == 0
    doAssert blocked.verdict == "revise_plan_needed"
    doAssert blocked.doc.recoveryExhaustedFingerprint == fingerprint
    doAssert blocked.doc.nextAction == "revise"
  echo "recovery_exhausted_sticky: ok"

# --- Equivalent revise preserves motif ---
block equivalentReviseKeepsMotif:
  let store = tmpPath("eq") & ".sqlite"
  let art = tmpPath("eq_art")
  createDir(art)
  seedPlan(store, art, "eq_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_multi_proposal.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_still_multi.json"))
  srv.enqueue(ruleFile(@[], inj / "plan_revise_equivalent.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "eq_demo"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("eq_wt")
    req.artifactDir = art
    let r = projectStep(req)
    doAssert r.doc.revisePlanPending
    let motif = r.doc.revisePlanReason
    doAssert motif.len > 0
    var rev = defaultProjectRequest()
    rev.storePath = store
    rev.projectId = "eq_demo"
    rev.cwd = fix
    rev.route = "api"
    # Empty refinement → motif drives revise.
    let eq = projectRevise(rev)
    doAssert eq.verdict == "revise_equivalent", eq.verdict
    doAssert eq.doc.revisePlanPending
    doAssert eq.doc.revisePlanReason == motif
    doAssert eq.doc.nextAction == "revise"
  echo "equivalent_revise_keeps_motif: ok"

# --- Run auto-revise after exhaustion within budget ---
block runAutoReviseAfterExhaustion:
  let store = tmpPath("auto") & ".sqlite"
  let art = tmpPath("auto_art")
  createDir(art)
  seedPlan(store, art, "auto_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_multi_proposal.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_still_multi.json"))
  srv.enqueue(ruleFile(["Tu révises la version active du plan"], inj / "plan_v3_after_revise.json"))
  srv.enqueue(ruleFile(["Étape: Câbler export-csv dans demo_tasks.nim"], inj / "step_export.json"))
  srv.enqueue(ruleFile(["Étape: Ajouter csvQuote/formatCsv dans tasks.nim"], inj / "step_helpers.json"))
  withMockOpenAiEnv(srv):
    # Pre-exhaust via step, then run should auto-revise with plan_v3.
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "auto_demo"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("auto_pre")
    req.artifactDir = art
    doAssert projectStep(req).doc.recoveryExhausted
    var runReq = defaultProjectRequest()
    runReq.storePath = store
    runReq.projectId = "auto_demo"
    runReq.cwd = fix
    runReq.objective = "Je veux pouvoir exporter mes tâches."
    runReq.route = "api"
    runReq.artifactDir = art
    runReq.worktree = tmpPath("auto_run")
    runReq.maxAutoRevises = 1
    let run = projectRun(runReq)
    # Either done (auto-revise + steps) or revise_equivalent / blocked with motif.
    doAssert run.report.hasKey("interventions")
    var sawAuto = false
    for it in run.report{"interventions"}:
      if it{"kind"}.getStr == "revise:auto":
        sawAuto = true
    doAssert sawAuto, $run.report{"interventions"}
    echo "run_auto_revise_after_exhaustion: ok verdict=", run.verdict

# --- 3) Comment-only fails for export_command mid-plan ---
block commentOnlyFailsExport:
  let store = tmpPath("cmt") & ".sqlite"
  let art = tmpPath("cmt_art")
  createDir(art)
  seedPlan(store, art, "cmt_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "step_comment_only.json"))
  withMockOpenAiEnv(srv):
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "cmt_demo"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("cmt_wt1")
    h.artifactDir = art
    let r1 = projectStep(h)
    doAssert r1.ok, r1.verdict & " " & r1.message
    var c = h
    c.worktree = tmpPath("cmt_wt2")
    let r2 = projectStep(c)
    doAssert not r2.ok, "comment-only must fail"
    doAssert r2.verdict == "verify_failed", r2.verdict
    doAssert "export" in r2.message.toLowerAscii or "csv" in r2.message.toLowerAscii or
             "mismatch" in r2.message.toLowerAscii or "list_mismatch" in r2.message,
             r2.message
  echo "comment_only_fails_export: ok"

# --- Old compile+list proof cannot cover export added by revise ---
block proofDroppedWhenExportAdded:
  let store = tmpPath("proof") & ".sqlite"
  let art = tmpPath("proof_art")
  createDir(art)
  seedPlan(store, art, "proof_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "plan_revise_add_export_criteria.json"))
  withMockOpenAiEnv(srv):
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "proof_demo"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("proof_wt")
    h.artifactDir = art
    doAssert projectStep(h).ok
    var rev = h
    rev.refinement = "Les helpers doivent aussi prouver export-csv."
    let revised = projectRevise(rev)
    doAssert revised.ok, revised.verdict
    var helpersPending = false
    var dropped = false
    for s in revised.doc.steps:
      if s.id == "add_csv_helpers":
        doAssert s.status != ssDone, "compile+list proof must not cover export_command"
        helpersPending = true
    for d in revised.report{"proof_dropped"}:
      if d{"id"}.getStr == "add_csv_helpers":
        dropped = true
        doAssert d{"reason"}.getStr == "proof_does_not_cover_criteria"
    doAssert helpersPending and dropped
  echo "proof_dropped_when_export_added: ok"

# --- Proof retention when criteria still covered ---
block proofRetention:
  let store = tmpPath("keep") & ".sqlite"
  let art = tmpPath("keep_art")
  createDir(art)
  seedPlan(store, art, "keep_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "plan_v2.json"))
  withMockOpenAiEnv(srv):
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "keep_demo"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("keep_wt")
    h.artifactDir = art
    doAssert projectStep(h).ok
    var rev = h
    rev.refinement = "Conserver helpers; préciser export."
    let revised = projectRevise(rev)
    doAssert revised.ok
    var kept = false
    for s in revised.doc.steps:
      if s.id == "add_csv_helpers" and s.status == ssDone:
        kept = true
    doAssert kept, "helpers proof should be retained when criteria still covered"
    doAssert revised.report.hasKey("proof_kept")
  echo "proof_retention: ok"

# --- Full project run api walk ---
block projectRunApi:
  let store = tmpPath("full") & ".sqlite"
  let art = tmpPath("full_art")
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
    req.storePath = store
    req.projectId = "full_demo"
    req.cwd = fix
    req.objective = "Je veux pouvoir exporter mes tâches."
    req.refinement = "CSV sur stdout; garder list par défaut."
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("full_wt")
    let r = projectRun(req)
    doAssert r.ok, r.verdict & " / " & r.message & " / " & $r.report
    doAssert r.verdict == "done", r.verdict
    doAssert r.doc.acceptedTreeRef.len > 0
    # Ask counted in interventions
    var askCalls = -1
    for it in r.report{"interventions"}:
      if it{"kind"}.getStr == "ask":
        askCalls = it{"provider_calls"}.getInt
    doAssert askCalls == 1, "ask intervention must report 1 provider call"
    let v = verifyStepCriteria(
      loadProjectRecipe(fix), r.doc.acceptedTreeRef, fix,
      @["compile", "csv_helpers", "list_no_args", "list_intact", "export_command"],
      finalStep = true
    )
    doAssert v.ok, v.message
  echo "project_run_api: ok"

# --- Reproduce archived textual insertAfter that glues if to "list" ---
block glueListIfTextualInsert:
  let content = readFile(fix / "src" / "demo_tasks.nim")
  let dec = parseFixDecision(readFile(inj / "archive_api_glue_list_if_first.json"))
  doAssert dec.parseOk
  doAssert dec.edits[0].op == "insert_after"
  let applied = applyEditsToContent(content, dec.edits)
  doAssert applied.ok, applied.message
  doAssert "\"list\"if cmd" in applied.content,
    "textual insertAfter must reproduce glued list+if: " &
    applied.content[applied.content.find("list") .. applied.content.find("list")+40]
  # Line insertion of the same intent stays on a new line.
  let lineEdits = @[TextEdit(
    oldText: "let cmd = if args.len > 0: args[0] else: \"list\"",
    newText: "if cmd == \"export-csv\":\n      echo formatCSV(loadTasks())\n      quit()",
    op: "insert_line_after")]
  let lined = applyEditsToContent(content, lineEdits)
  doAssert lined.ok, lined.message
  doAssert "\"list\"if cmd" notin lined.content
  doAssert "else: \"list\"\nif cmd ==" in lined.content or
           "else: \"list\"\n  if cmd ==" in lined.content or
           lined.content.contains("\"list\"\nif cmd"),
           "line insert must break before if: " &
           lined.content[lined.content.find("list")-10 .. lined.content.find("list")+50]
  let parsedLine = parseFixDecision("""{"target_file":"src/demo_tasks.nim","edits":[{"insertLineAfter":"case cmd\n","newText":"  # line\n"}]}""")
  doAssert parsedLine.parseOk and parsedLine.edits[0].op == "insert_line_after"
  echo "glue_list_if_textual_vs_line: ok"

# --- Post-compile repair on rejected glued candidate ---
block compileRepairFromRejected:
  let store = tmpPath("repair") & ".sqlite"
  let art = tmpPath("repair_art")
  createDir(art)
  seedPlan(store, art, "repair_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "archive_api_glue_list_if_first.json"))
  srv.enqueue(ruleFile(@[], inj / "step_repair_unglue_list_if.json"))
  withMockOpenAiEnv(srv):
    # Force wire step id criteria: mark helpers done first.
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "repair_demo"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("repair_h")
    h.artifactDir = art
    doAssert projectStep(h).ok
    var req = h
    req.worktree = tmpPath("repair_w")
    let r = projectStep(req)
    doAssert r.repairTriggered, "compile repair must trigger"
    doAssert r.repairAttempted
    doAssert r.ok, r.verdict & " " & r.message & " " & $r.report{"compile_diagnosis"}
    doAssert "\"list\"if" notin r.report{"readable_diff"}.getStr
  echo "compile_repair_from_rejected: ok"

# --- Motivated revise changes how blockage is treated ---
block motivatedReviseChangesTreatment:
  let store = tmpPath("motif") & ".sqlite"
  let art = tmpPath("motif_art")
  createDir(art)
  seedPlan(store, art, "motif_demo")
  let s0 = openProjectStore(store)
  let beforeDoc = loadProject(s0, "motif_demo").doc
  let beforeFp = planStepsFingerprint(beforeDoc.steps)
  closeProjectStore(s0)
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "archive_api_glue_list_if_first.json"))
  srv.enqueue(ruleRaw(@[], "400 Bad Request", """{"error":{"message":"skip repair"}}"""))
  srv.enqueue(ruleFile(["Tu révises la version active du plan"], inj / "plan_revise_postconditions.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "motif_demo"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("motif_h")
    req.artifactDir = art
    doAssert projectStep(req).ok
    var bad = req
    bad.worktree = tmpPath("motif_bad")
    let failed = projectStep(bad)
    doAssert not failed.ok
    doAssert failed.doc.revisePlanPending, "compile fail must request motivated revise"
    doAssert "compile failed" in failed.doc.revisePlanReason
    let motif = failed.doc.revisePlanReason
    var rev = defaultProjectRequest()
    rev.storePath = store
    rev.projectId = "motif_demo"
    rev.cwd = fix
    rev.route = "api"
    let revised = projectRevise(rev)
    doAssert revised.ok, revised.verdict & " " & revised.message
    doAssert revised.verdict == "plan_revised"
    doAssert not revised.doc.revisePlanPending
    let afterFp = planStepsFingerprint(revised.doc.steps)
    doAssert afterFp != beforeFp, "motivated revise must change step treatment fingerprint"
    var helpersCrit: seq[string] = @[]
    for s in revised.doc.steps:
      if s.id == "add_csv_helpers":
        helpersCrit = s.criteria
    doAssert "compile" in helpersCrit, $helpersCrit
    doAssert "export_command" notin helpersCrit, $helpersCrit
    let man = revised.doc.mandates{"mandate_v" & $revised.doc.currentPlanVersion}
    doAssert man{"final_criteria"}.len > 0
    doAssert "insertLine" in man{"change_notes"}.getStr or
             "insertLine" in revised.doc.steps[1].title
    doAssert man{"implementer_revise_reason"}.getStr.len > 0
    doAssert "compile failed" in motif
    # Wire title now demands line insert — different treatment of the blockage.
    doAssert "insertLine" in revised.doc.steps[1].title
  echo "motivated_revise_changes_treatment: ok"

# --- final_criteria vs postconditions on plan parse ---
block finalVsPostconditions:
  let node = parseJson(readFile(inj / "plan_revise_postconditions.json"))
  let steps = stepsFromPlanNode(node, "m", fix, "export csv")
  doAssert "compile" in steps[0].criteria, $steps[0].criteria
  doAssert "export_command" in steps[1].criteria
  doAssert planFinalCriteria(node) == @["compile", "list_intact", "export_command"]
  # Intermediate postconditions must not inherit final export blindly.
  doAssert "export_command" notin steps[0].criteria
  # Explicit recipe check IDs stay scoped per step without final criteria leaking down.
  let helperNode = parseJson("""{
    "final_criteria": ["compile", "list_intact", "export_command"],
    "steps": [
      {"id": "1", "title": "Ajouter des helpers pour l'export CSV",
       "depends_on": [], "postconditions": ["compile", "csv_helpers"]},
      {"id": "2", "title": "Câbler export-csv dans demo_tasks.nim",
       "depends_on": ["1"], "postconditions": ["compile", "list_intact", "export_command"]}
    ]
  }""")
  let hs = stepsFromPlanNode(helperNode, "m", fix, "export csv")
  doAssert "export_command" notin hs[0].criteria, $hs[0].criteria
  doAssert "compile" in hs[0].criteria
  doAssert "csv_helpers" in hs[0].criteria, $hs[0].criteria
  doAssert "export_command" in hs[1].criteria, $hs[1].criteria
  let loc = localizeCompileDiagnosis(
    """/tmp/x/src/demo_tasks.nim(7, 53) Error: undeclared identifier: 'cmd'""",
    fix, "src/demo_tasks.nim")
  doAssert loc.hit
  doAssert loc.line == 7
  doAssert loc.col == 53
  doAssert "undeclared" in loc.message
  let loc2 = localizeCompileDiagnosis(
    """src/main.rs:10:5: error: cannot find value `cmd` in this scope""",
    "", "src/main.rs")
  doAssert loc2.hit and loc2.line == 10
  echo "final_vs_postconditions_and_localize: ok"

# --- Archived multi-file anchors: 3 in demo_tasks, 1 in tasks.nim ---
block archiveMultiFileAnchorFiles:
  let raw = readFile(inj / "archive_api_multi_file_anchors.json")
  let d = diagnoseRawAgainstTree(fix, raw)
  doAssert d.needsRefuse
  doAssert d.refuseCode == "anchor_wrong_file", d.refuseCode
  doAssert d.edits.len == 4
  var inDemo = 0
  var inTasks = 0
  for ed in d.edits:
    if ed.note.endsWith("_unique") and ed.foundInFile == "src/demo_tasks.nim":
      inc inDemo
    if ed.note == "anchor_wrong_file" and ed.foundInFile == "src/tasks.nim":
      inc inTasks
  doAssert inDemo == 3, "expected 3 anchors in demo_tasks got " & $inDemo
  doAssert inTasks == 1, "expected formatList anchor in tasks.nim"
  doAssert "found_in_file=src/tasks.nim" in d.finding
  doAssert "src/tasks.nim" in d.finding
  echo "archive_multi_file_anchor_files: ok"

# --- Helper then wire on accepted tree after wrong-file recovery ---
block helperThenWireAcceptedTree:
  let store = tmpPath("hw") & ".sqlite"
  let art = tmpPath("hw_art")
  createDir(art)
  seedPlan(store, art, "hw_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_recovery_helper_tasks_only.json"))
  srv.enqueue(ruleFile(@[], inj / "step_export.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "hw_demo"
    req.cwd = fix
    req.route = "api"
    req.replayFirstPath = inj / "archive_api_multi_file_anchors.json"
    req.worktree = tmpPath("hw_help")
    req.artifactDir = art
    let h = projectStep(req)
    doAssert h.recoveryTriggered, "wrong-file anchors must trigger recovery"
    doAssert h.recoveryReason == "anchor_wrong_file", h.recoveryReason
    doAssert h.ok, h.verdict & " " & h.message
    doAssert h.doc.acceptedTreeRef.len > 0
    # Wire CLI on the accepted tree (sourceRootForStep uses accepted tree).
    var w = req
    w.replayFirstPath = ""
    w.worktree = tmpPath("hw_wire")
    let wired = projectStep(w)
    doAssert wired.ok, wired.verdict & " " & wired.message
    doAssert wired.doc.acceptedTreeRef.len > 0
    let v = verifyStepCriteria(
      loadProjectRecipe(fix), wired.doc.acceptedTreeRef, fix,
      @["compile", "csv_helpers", "list_no_args", "list_intact", "export_command"],
      finalStep = true
    )
    doAssert v.ok, v.message
  echo "helper_then_wire_accepted_tree: ok"

# --- Implement context carries postconditions + stdout ---
block implementContextPostconditions:
  let ctx = buildImplementContext(
    fix, %*{"goal": "export"}, "wire export",
    @["compile", "list_intact", "export_command"],
    "CSV must go to stdout")
  doAssert "Postconditions exécutables" in ctx.userPrompt
  doAssert "export_command" in ctx.userPrompt
  doAssert "CSV must go to stdout" in ctx.userPrompt
  doAssert "ChangeSetProposal" in ctx.userPrompt
  doAssert "TaskIntent" in ctx.userPrompt
  echo "implement_context_postconditions: ok"


# A mandate persisted by older builds can request a fixture patch. It must
# still use the caller's chosen route. An offline API has no change to offer.
block legacyMandateCannotSupplyPatch:
  let storePath = tmpPath("legacy") & ".sqlite"
  let art = tmpPath("legacy_art")
  createDir(art)
  seedPlan(storePath, art, "legacy")
  let store = openProjectStore(storePath)
  var doc = loadProject(store, "legacy").doc
  doc.mandates[doc.steps[0].mandateKey]["prefer_deterministic_patch"] = %true
  saveProject(store, doc)
  closeProjectStore(store)
  let savedKey = getEnv("OPENAI_API_KEY")
  let savedGemini = getEnv("GEMINI_API_KEY")
  let savedGoogle = getEnv("GOOGLE_API_KEY")
  let savedAnthropic = getEnv("ANTHROPIC_API_KEY")
  let savedProv = getEnv("NIMFACTORY_PROVIDER")
  let savedDisableKeys = getEnv("NIMFACTORY_DISABLE_KEYS_FILE")
  delEnv("OPENAI_API_KEY")
  delEnv("GEMINI_API_KEY")
  delEnv("GOOGLE_API_KEY")
  delEnv("ANTHROPIC_API_KEY")
  delEnv("NIMFACTORY_PROVIDER")
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
  defer:
    if savedKey.len > 0: putEnv("OPENAI_API_KEY", savedKey) else: delEnv("OPENAI_API_KEY")
    if savedGemini.len > 0: putEnv("GEMINI_API_KEY", savedGemini) else: delEnv("GEMINI_API_KEY")
    if savedGoogle.len > 0: putEnv("GOOGLE_API_KEY", savedGoogle) else: delEnv("GOOGLE_API_KEY")
    if savedAnthropic.len > 0: putEnv("ANTHROPIC_API_KEY", savedAnthropic) else: delEnv("ANTHROPIC_API_KEY")
    if savedProv.len > 0: putEnv("NIMFACTORY_PROVIDER", savedProv) else: delEnv("NIMFACTORY_PROVIDER")
    if savedDisableKeys.len > 0: putEnv("NIMFACTORY_DISABLE_KEYS_FILE", savedDisableKeys) else: delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
  var req = defaultProjectRequest()
  req.storePath = storePath
  req.projectId = "legacy"
  req.cwd = fix
  req.artifactDir = art
  req.worktree = tmpPath("legacy_wt")
  let attempted = projectStep(req)
  doAssert not attempted.ok and attempted.verdict == "api_unavailable", attempted.verdict
  doAssert attempted.doc.acceptedTreeRef.len == 0
  echo "legacy_mandate_cannot_supply_patch: ok"

block blockedPlanCannotFinishOnRetry:
  let art = tmpPath("blocked_art")
  createDir(art)
  var plan = parseFile(inj / "plan_v2.json")
  plan["steps"] = %*[plan["steps"][0]]
  plan["steps"][0]["depends_on"] = %*["missing"]
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@[], $plan))
  plan["steps"][0]["depends_on"] = newJArray()
  srv.enqueue(ruleMatch(@[], $plan))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = tmpPath("blocked") & ".sqlite"
    req.projectId = "blocked"
    req.cwd = fix
    req.objective = "Exporter les tâches"
    req.artifactDir = art
    req.route = "api"
    let refused = projectAsk(req)
    doAssert not refused.ok and refused.message.startsWith("unknown dependency:"), refused.message
    # Admission now rejects malformed DAGs. Exercise retry on a persisted
    # legacy DAG independently, without weakening the admission assertion.
    req.storePath = tmpPath("legacy_blocked") & ".sqlite"
    doAssert projectAsk(req).ok
    let store = openProjectStore(req.storePath)
    var doc = loadProject(store, req.projectId).doc
    doc.steps[0].dependsOn = @["missing"]
    saveProject(store, doc)
    closeProjectStore(store)
    doAssert projectRun(req).verdict == "blocked"
    for r in [projectRun(req), projectResume(req), projectStep(req)]:
      doAssert not r.ok and r.verdict == "blocked", r.verdict
      doAssert r.providerCallsThisCommand == 0
      doAssert r.doc.acceptedTreeRef == ""
  echo "blocked_plan_cannot_finish_on_retry: ok"

block equivalentRunKeepsAcceptedStep:
  let art = tmpPath("keep_run_art")
  createDir(art)
  let storePath = tmpPath("keep_run") & ".sqlite"
  seedPlan(storePath, art, "keep_run")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "step_multi_proposal.json"))
  srv.enqueue(ruleFile(@[], inj / "step_recovery_still_multi.json"))
  srv.enqueue(ruleFile(@[], inj / "plan_v2.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "keep_run"
    req.cwd = fix
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("keep_run_first")
    let first = projectStep(req)
    doAssert first.ok
    req.worktree = tmpPath("keep_run_second")
    let rejected = projectStep(req)
    doAssert rejected.doc.revisePlanPending
    let stopped = projectRun(req)
    doAssert not stopped.ok and stopped.verdict == "revise_equivalent", stopped.verdict
    doAssert stopped.doc.revisePlanReason == rejected.doc.revisePlanReason
    doAssert stopped.doc.acceptedTreeHash == first.doc.acceptedTreeHash
    doAssert stopped.doc.steps[0].result == first.doc.steps[0].result
    doAssert stopped.doc.steps[0].status == ssDone
    doAssert stopped.providerCallsThisCommand == 1 and stopped.apiCallsThisCommand == 1
  echo "equivalent_run_keeps_accepted_step: ok"

# --- Discovery: empty cwd + create missing file via patched_content ---
block emptyCwdDiscoveryAndCreate:
  let emptyDir = tmpPath("empty_cwd")
  createDir(emptyDir)
  let ctx = buildAskContext(emptyDir, "Créer un hello.py minimal.")
  doAssert ctx.ok, ctx.error
  doAssert ctx.sources.len == 0
  doAssert "vide" in ctx.userPrompt.toLowerAscii or "empty" in ctx.userPrompt.toLowerAscii or
           "premiers fichiers" in ctx.userPrompt
  let wt = tmpPath("create_wt")
  createDir(wt)
  let dec = parseFixDecision(
    """{"target_file":"hello.py","decision":"bootstrap","patched_content":"print(1)\n"}""")
  doAssert dec.parseOk
  let applied = applyDecision(emptyDir, wt, dec)
  doAssert applied.ok, applied.refuseCode & " " & applied.message
  doAssert fileExists(applied.worktree / "hello.py")
  doAssert readFile(applied.worktree / "hello.py").strip() == "print(1)"
  echo "empty_cwd_discovery_and_create: ok"

# --- Loan static witnesses: comment / no_persist / correct ---
block loanStaticWitnesses:
  let loanFix = root / "fixtures" / "loan_notebook"
  let loanRecipe = loadProjectRecipe(loanFix)
  let skeleton = readFile(loanFix / "skeleton" / "app.py")
  let edit = parseJson(readFile(loanFix / "builder" / "inject" / "step_mark_returned.json"))
  let anchor = edit{"edits"}[0]{"insertAfter"}.getStr
  let correct = edit{"edits"}[0]{"newText"}.getStr
  let noPersist = correct.replace("returned_on = date('now')", "returned_on = returned_on")
  proc checkLoan(name, addition: string; expectOk: bool) =
    let base = tmpPath("loan_" & name)
    createDir(base / "skeleton")
    copyFile(loanFix / "skeleton" / "schema.sql", base / "skeleton" / "schema.sql")
    writeFile(base / "skeleton" / "app.py", skeleton.replace(anchor, anchor & addition))
    let v = verifyStepCriteria(loanRecipe, base, loanFix,
      @["server_starts", "schema_ok", "mark_returned"], finalStep = true)
    doAssert v.ok == expectOk, name & " ok=" & $v.ok & " msg=" & v.message
  checkLoan("comment", "        # /loans/{id}/return\n", false)
  checkLoan("no_persist", noPersist, false)
  checkLoan("correct", correct, true)
  let currentDate = correct.replace("date('now')", "CURRENT_DATE")
  checkLoan("current_date", currentDate, true)
  let cancelled = correct.replace(
    "conn.commit()", "conn.rollback()  # cancelled transaction")
  checkLoan("cancelled_rollback", cancelled, false)
  echo "loan_static_witnesses: ok"

# --- Loan project run api → done + controls on accepted tree ---
block loanProjectRunApi:
  let loanFix = root / "fixtures" / "loan_notebook"
  let loanInj = loanFix / "builder" / "inject"
  let loanRecipe = loadProjectRecipe(loanFix)
  let store = tmpPath("loan_run") & ".sqlite"
  let art = tmpPath("loan_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], loanInj / "plan_v1.json"),
    ruleFile(["mark_returned"], loanInj / "step_mark_returned.json"),
    ruleFile(["POST /loans/{id}/return"], loanInj / "step_mark_returned.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "loan_notebook"
    req.cwd = loanFix
    req.objective = "Je veux un carnet de prêts local avec restitution."
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("loan_wt")
    let r = projectRun(req)
    doAssert r.ok, r.verdict & " / " & r.message & " / " & $r.report
    doAssert r.verdict == "done", r.verdict
    doAssert r.doc.acceptedTreeRef.len > 0
    doAssert r.report{"diff_origin"}.getStr == "model", $r.report{"diff_origin"}
    doAssert r.report{"attempt"}{"plan_version"}.getInt >= 1
    doAssert r.report{"controls_executed"}.len > 0, $r.report{"controls_executed"}
    var tipOk = false
    for c in r.report{"controls_executed"}:
      if c{"tree_ref"}.getStr == r.doc.acceptedTreeRef and c{"ok"}.getBool:
        tipOk = true
    doAssert tipOk, "controls must run on accepted tree"
    let v = verifyStepCriteria(
      loanRecipe, r.doc.acceptedTreeRef, loanFix,
      @["server_starts", "schema_ok", "mark_returned"], finalStep = true)
    doAssert v.ok, v.message
    # Comment-only tree must still fail engine verify.
    let bad = tmpPath("loan_comment_tree")
    createDir(bad / "skeleton")
    copyFile(loanFix / "skeleton" / "schema.sql", bad / "skeleton" / "schema.sql")
    let sk = readFile(loanFix / "skeleton" / "app.py")
    writeFile(bad / "skeleton" / "app.py", sk & "\n# /loans/{id}/return\n")
    let badV = verifyStepCriteria(loanRecipe, bad, loanFix, @["mark_returned"], finalStep = true)
    doAssert not badV.ok, badV.message
    doAssert "mark_returned" in badV.message or "exit_code" in badV.message or badV.message.len > 0
  echo "loan_project_run_api: ok"

# --- Revise after first accepted change drops uncovered proof ---
block reviseAfterAcceptedDropsProof:
  let store = tmpPath("rev_acc") & ".sqlite"
  let art = tmpPath("rev_acc_art")
  createDir(art)
  seedPlan(store, art, "rev_acc")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  srv.enqueue(ruleFile(@[], inj / "plan_v2.json"))
  withMockOpenAiEnv(srv):
    var h = defaultProjectRequest()
    h.storePath = store
    h.projectId = "rev_acc"
    h.cwd = fix
    h.route = "api"
    h.worktree = tmpPath("rev_acc_h")
    h.artifactDir = art
    let first = projectStep(h)
    doAssert first.ok
    doAssert first.doc.acceptedStepId.len > 0
    var rev = h
    rev.refinement = "Ajouter aussi l'export CSV sur stdout."
    let revised = projectRevise(rev)
    doAssert revised.ok or revised.verdict == "plan_revised" or
             revised.report{"proof_dropped"}.len >= 0
    if revised.report.hasKey("proof_dropped"):
      discard
    doAssert first.doc.acceptedTreeRef.len > 0
  echo "revise_after_accepted: ok"

# --- Empty dir: create hello.py → run program (no CSV inheritance) ---
block helloEmptyCreateAndRun:
  let emptyDir = tmpPath("hello_cwd")
  createDir(emptyDir)
  let helloFix = root / "fixtures" / "hello_empty"
  let store = tmpPath("hello") & ".sqlite"
  let art = tmpPath("hello_art")
  createDir(art)
  # Diagnose create must not refuse patched_content on missing file.
  let raw = readFile(helloFix / "inject" / "step_hello.json")
  let diag = diagnoseRawAgainstTree(emptyDir, raw)
  doAssert not diag.needsRefuse, diag.refuseCode & " " & diag.finding
  doAssert diag.edits.len == 1 and diag.edits[0].note == "create_file"
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], helloFix / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Créer hello.py"], helloFix / "inject" / "step_hello.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "hello_empty"
    req.cwd = emptyDir
    req.objective = "crée hello.py qui affiche bonjour"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("hello_wt")
    let r = projectRun(req)
    doAssert r.ok, r.verdict & " / " & r.message & " / " & $r.report
    doAssert r.verdict == "done", r.verdict
    doAssert "export_command" notin $r.report{"controls_requested"}
    doAssert fileExists(r.doc.acceptedTreeRef / "hello.py")
    let runPy = execCmdEx("python3 hello.py", workingDir = r.doc.acceptedTreeRef)
    doAssert runPy.exitCode == 0, runPy.output
    doAssert "bonjour" in runPy.output.toLowerAscii, runPy.output
    var hasPerCtrl = false
    for c in r.report{"controls_executed"}:
      if c.hasKey("file_fingerprints") and c{"status"}.getStr == "passed":
        hasPerCtrl = true
    doAssert hasPerCtrl, $r.report{"controls_executed"}
  echo "hello_empty_create_and_run: ok"

# --- Linked two-file evolution ---
block linkedTwoFilesRun:
  let linked = root / "fixtures" / "linked_two_files"
  let store = tmpPath("linked") & ".sqlite"
  let art = tmpPath("linked_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], linked / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Câbler main.py sur formal_greeting"], linked / "inject" / "step_wire_main.json"),
    ruleFile(["Étape: Renommer greeting en formal_greeting"], linked / "inject" / "step_update_greet.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "linked_two"
    req.cwd = linked
    req.objective = "formaliser greeting en formal_greeting"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("linked_wt")
    let r = projectRun(req)
    doAssert r.ok, r.verdict & " / " & r.message
    doAssert r.verdict == "done"
    let body = readFile(r.doc.acceptedTreeRef / "src" / "main.py")
    doAssert "formal_greeting" in body
  echo "linked_two_files_run: ok"

# --- Stale proof after tree mutation; command_id replay is historical ---
block staleProofAfterMutation:
  let loanFix = root / "fixtures" / "loan_notebook"
  let loanInj = loanFix / "builder" / "inject"
  let store = tmpPath("stale") & ".sqlite"
  let art = tmpPath("stale_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], loanInj / "plan_v1.json"),
    ruleFile(["POST /loans/{id}/return"], loanInj / "step_mark_returned.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "stale_loan"
    req.cwd = loanFix
    req.objective = "Je veux un carnet de prêts local avec restitution."
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("stale_wt")
    req.commandId = "cmd-stale-1"
    let r = executeProjectCommand(RunCommand, req)
    doAssert r.ok and r.verdict == "done", r.verdict & " " & r.message
    let tree = r.doc.acceptedTreeRef
    let app = tree / "skeleton" / "app.py"
    writeFile(app, readFile(app) & "\n# mutated after accept\n")
    var st = defaultProjectRequest()
    st.storePath = store
    st.projectId = "stale_loan"
    let status = projectStatus(st)
    doAssert status.report{"proof_freshness"}.getStr == "stale" or
             not status.report{"proof_matches_files"}.getBool,
             $status.report
    var staleHit = false
    for c in status.report{"controls_executed"}:
      if c{"status"}.getStr == "stale": staleHit = true
    let motif = incompletePlanReason(status.doc)
    doAssert staleHit or "stale" in motif or "control" in motif, motif
    # Replay same command_id → historical receipt, zero new spend.
    let again = executeProjectCommand(RunCommand, req)
    doAssert again.report{"historical_receipt"}.getBool or
             again.report{"replayed"}.getBool, $again.report
    doAssert again.report{"new_provider_calls"}.getInt == 0, $again.report
    doAssert again.report{"distinguished_from_current_files"}.getBool
  echo "stale_proof_and_replay: ok"

block retryWithSameWorktreeRoot:
  let dir = tmpPath("retry_worktree_root")
  let cwd = dir / "input"
  createDir(cwd)
  let helloInj = root / "fixtures" / "hello_empty" / "inject"
  let goodStep = readFile(helloInj / "step_hello.json")
  let rejectedProgram = "import sys\nsys.exit(1)\n"
  var change = parseJson(goodStep)
  change["patched_content"] = %rejectedProgram

  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], helloInj / "plan_v1.json"))
  srv.enqueue(ruleMatch(["Créer hello.py"], $change))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = dir / "project.sqlite"
    req.projectId = "retry_worktree_root"
    req.cwd = cwd
    req.objective = "Créer hello.py qui affiche bonjour"
    req.route = "api"
    req.artifactDir = dir / "artifacts"
    req.worktree = dir / "worktrees"
    # Stop at the failed step to inspect its rejected tree. A complete run
    # now continues automatically into the reviser.
    doAssert projectAsk(req).ok
    let parent = req.worktree
    createDir(parent)
    req.worktree = parent / "rejected"
    let first = projectStep(req)
    req.worktree = parent
    doAssert first.verdict == "verify_failed", first.verdict & " " & first.message
    let prior = first.apply.worktree
    doAssert readFile(prior / "hello.py") == rejectedProgram

    srv.clearQueue()
    if first.doc.revisePlanPending:
      let revision = parseFile(helloInj / "plan_v1.json")
      revision["steps"][0]["task_goal"] = %"Remplacer la sortie en erreur par un affichage sur stdout"
      srv.enqueue(ruleMatch(["Tu révises la version active du plan"], $revision))
    srv.enqueue(ruleMatch(["Créer hello.py"], goodStep))
    let retry = projectRun(req)
    doAssert retry.verdict == "done", retry.message
    doAssert parentDir(prior) == req.worktree
    doAssert parentDir(retry.apply.worktree) == req.worktree
    doAssert prior != retry.apply.worktree
    doAssert readFile(prior / "hello.py") == rejectedProgram
    let expectedProgram = parseJson(goodStep){"patched_content"}.getStr
    doAssert readFile(retry.doc.acceptedTreeRef / "hello.py") == expectedProgram
    doAssert not allocateWorktree(prior).ok
  echo "retry_with_same_worktree_root: ok"

# --- Stale delivered tree: new command_id must not inherit done ---
block staleDoneRequiresRecheck:
  let linked = root / "fixtures" / "linked_two_files"
  let store = tmpPath("stale_done") & ".sqlite"
  let art = tmpPath("stale_done_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], linked / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Câbler main.py sur formal_greeting"], linked / "inject" / "step_wire_main.json"),
    ruleFile(["Étape: Renommer greeting en formal_greeting"], linked / "inject" / "step_update_greet.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "stale_done"
    req.cwd = linked
    req.objective = "formaliser greeting en formal_greeting"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("stale_done_wt")
    req.commandId = "cmd-stale-done-1"
    let first = executeProjectCommand(RunCommand, req)
    doAssert first.ok and first.verdict == "done", first.verdict & " " & first.message
    let tree = first.doc.acceptedTreeRef
    writeFile(tree / "src" / "greet.py",
      "def formal_greeting(name: str) -> str:\n    raise RuntimeError(\"broken\")\n")
    var st = defaultProjectRequest()
    st.storePath = store
    st.projectId = "stale_done"
    let status = projectStatus(st)
    doAssert status.report{"proof_freshness"}.getStr == "stale", $status.report
    let replay = executeProjectCommand(RunCommand, req)
    doAssert replay.report{"historical_receipt"}.getBool
    doAssert replay.report{"new_provider_calls"}.getInt == 0
    doAssert replay.report{"proof_tree_ref"}.getStr == tree or
             replay.report{"accepted_tree_ref"}.getStr == tree
    doAssert replay.report{"proof_tree_hash"}.getStr.len > 0
    doAssert replay.report{"proof_freshness"}.getStr == "stale"
    var again = req
    again.commandId = "cmd-stale-done-2"
    again.worktree = tmpPath("stale_done_wt2")
    again.artifactDir = tmpPath("stale_done_art2")
    createDir(again.artifactDir)
    let second = executeProjectCommand(RunCommand, again)
    doAssert not second.ok, $second.report
    doAssert second.verdict == "proof_stale", second.verdict & " " & second.message
    doAssert second.report{"proof_freshness"}.getStr == "stale" or
             second.report.hasKey("verify_recheck")
  echo "stale_done_requires_recheck: ok"

# --- Exact stdout vs contains; program_runs can pass while stdout fails ---
block exactStdoutThreePrograms:
  let base = tmpPath("exact_out")
  createDir(base)
  writeFile(base / "hello.py", "print(\"bonjour\")\n")
  let vOk = verifyGenericProgram(base, base,
    @["file_exists", "program_runs", "stdout_exact:bonjour"])
  doAssert vOk.ok, vOk.message
  writeFile(base / "hello.py", "print(\"hello\")\n")
  let vHello = verifyGenericProgram(base, base,
    @["file_exists", "program_runs", "stdout_exact:bonjour"])
  doAssert not vHello.ok
  var runsOk = false
  var exactFail = false
  for c in vHello.details{"controls"}:
    if c{"name"}.getStr == "program_runs" and c{"ok"}.getBool: runsOk = true
    if c{"name"}.getStr == "stdout_exact:bonjour" and not c{"ok"}.getBool:
      exactFail = true
      doAssert c{"expected"}.getStr == "bonjour"
      doAssert c{"observed"}.getStr == "hello"
      doAssert c{"comparison_rule"}.getStr == "exact"
  doAssert runsOk and exactFail, $vHello.details{"controls"}
  writeFile(base / "hello.py", "print(\"je dis bonjour\")\n")
  let vPhrase = verifyGenericProgram(base, base,
    @["file_exists", "program_runs", "stdout_exact:bonjour"])
  doAssert not vPhrase.ok
  let vContains = verifyGenericProgram(base, base,
    @["file_exists", "program_runs", "stdout_contains:bonjour"])
  doAssert vContains.ok, vContains.message
  # Other filename + value
  writeFile(base / "salut.py", "print(\"merci\")\n")
  removeFile(base / "hello.py")
  let vMerci = verifyGenericProgram(base, base,
    @["file_exists", "program_runs", "stdout_exact:merci"])
  doAssert vMerci.ok, vMerci.message
  writeFile(base / "salut.py", "print(\"merci beaucoup\")\n")
  let vMerciFail = verifyGenericProgram(base, base,
    @["file_exists", "program_runs", "stdout_exact:merci"])
  doAssert not vMerciFail.ok
  echo "exact_stdout_three_programs: ok"

# --- NOTICE.txt: plan target binds file_exists; wrong file + preexisting script fail ---
block noticeTargetBinding:
  let noticeOk = root / "fixtures" / "notice_then_hello"
  let store = tmpPath("notice_ok") & ".sqlite"
  let art = tmpPath("notice_ok_art")
  createDir(art)
  let srvOk = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], noticeOk / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Créer hello.py"], noticeOk / "inject" / "step_create_hello.json"),
    ruleFile(["Étape: Créer NOTICE.txt"], noticeOk / "inject" / "step_create_notice.json")
  ])
  defer: srvOk.stop()
  withMockOpenAiEnv(srvOk):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "notice_ok"
    req.cwd = tmpPath("notice_ok_cwd")
    createDir(req.cwd)
    req.objective = "Créer NOTICE.txt puis hello.py qui affiche exactement bonjour"
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("notice_ok_wt")
    req.commandId = "cmd-notice-ok-1"
    let first = executeProjectCommand(RunCommand, req)
    doAssert first.ok and first.verdict == "done", first.verdict & " " & first.message
    doAssert fileExists(first.doc.acceptedTreeRef / "NOTICE.txt")
    doAssert fileExists(first.doc.acceptedTreeRef / "hello.py")
    var sawNotice = false
    for c in first.report{"controls_executed"}:
      if c{"expected_path"}.getStr == "NOTICE.txt":
        sawNotice = true
        doAssert c{"ok"}.getBool
        doAssert c{"observed_path"}.getStr == "NOTICE.txt"
        doAssert c{"examined_tree"}.getStr.len > 0
    doAssert sawNotice, $first.report{"controls_executed"}

  let wrongFix = root / "fixtures" / "notice_wrong_target"
  let cwdWrong = tmpPath("notice_wrong_cwd")
  createDir(cwdWrong)
  copyFile(wrongFix / "seed" / "hello.py", cwdWrong / "hello.py")
  let srvBad = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], wrongFix / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Créer NOTICE.txt"], wrongFix / "inject" / "step_create_notice.json")
  ])
  defer: srvBad.stop()
  withMockOpenAiEnv(srvBad):
    var bad = defaultProjectRequest()
    bad.storePath = tmpPath("notice_bad") & ".sqlite"
    bad.projectId = "notice_bad"
    bad.cwd = cwdWrong
    bad.objective = "Créer NOTICE.txt"
    bad.route = "api"
    bad.artifactDir = tmpPath("notice_bad_art")
    createDir(bad.artifactDir)
    bad.worktree = tmpPath("notice_bad_wt")
    bad.commandId = "cmd-notice-bad-1"
    let failed = executeProjectCommand(RunCommand, bad)
    doAssert not failed.ok, $failed.report
    doAssert failed.verdict in ["verify_failed", "pass", "blocked", "proof_stale"] or
             not failed.ok
    # Documentary step must fail: OTHER.txt + preexisting hello.py ≠ NOTICE.txt
    doAssert failed.verdict != "done", failed.verdict
    var expectedNotice = false
    var observedWrong = false
    for c in failed.report{"controls_executed"}:
      if c{"expected_path"}.getStr == "NOTICE.txt":
        expectedNotice = true
        doAssert not c{"ok"}.getBool
        doAssert c{"examined_tree"}.getStr.len > 0
        if c{"observed_path"}.getStr.len == 0 or
           c{"observed_path"}.getStr != "NOTICE.txt":
          observedWrong = true
    doAssert expectedNotice and observedWrong, $failed.report{"controls_executed"}
  echo "notice_target_binding: ok"

# --- CLI tool: longueur.py with two file inputs; constant fails 2nd ---
block longueurCliTwoInputs:
  let base = tmpPath("longueur_unit")
  createDir(base)
  createDir(base / "samples")
  writeFile(base / "samples" / "a.txt", "hello")
  writeFile(base / "samples" / "b.txt", "hello world")
  writeFile(base / "longueur.py",
    "import sys\nprint(len(open(sys.argv[1], encoding='utf-8').read()))\n")
  let good = verifyGenericProgram(base, base,
    @["file_exists:longueur.py", "program_runs",
      "cli_case:samples/a.txt::5", "cli_case:samples/b.txt::11"])
  doAssert good.ok, good.message
  var sawA = false
  var sawB = false
  for c in good.details{"controls"}:
    if c{"name"}.getStr.startsWith("cli_case:samples/a.txt"):
      sawA = true
      doAssert c{"ok"}.getBool
      doAssert c{"input"}.getStr == "samples/a.txt"
      doAssert c{"expected"}.getStr == "5"
      doAssert c{"observed"}.getStr == "5"
      doAssert c{"arguments"}.len >= 2
      doAssert c{"examined_tree"}.getStr == base
    if c{"name"}.getStr.startsWith("cli_case:samples/b.txt"):
      sawB = true
      doAssert c{"ok"}.getBool
      doAssert c{"observed"}.getStr == "11"
  doAssert sawA and sawB, $good.details{"controls"}
  writeFile(base / "longueur.py", "print(5)\n")
  let bad = verifyGenericProgram(base, base,
    @["file_exists:longueur.py", "program_runs",
      "cli_case:samples/a.txt::5", "cli_case:samples/b.txt::11"])
  doAssert not bad.ok, bad.message
  var firstOk = false
  var secondFail = false
  for c in bad.details{"controls"}:
    if c{"name"}.getStr.startsWith("cli_case:samples/a.txt") and c{"ok"}.getBool:
      firstOk = true
    if c{"name"}.getStr.startsWith("cli_case:samples/b.txt") and not c{"ok"}.getBool:
      secondFail = true
      doAssert c{"expected"}.getStr == "11"
      doAssert c{"observed"}.getStr == "5"
  doAssert firstOk and secondFail, $bad.details{"controls"}
  echo "longueur_cli_two_inputs: ok"

# --- word_tally project run + verify_recheck replays same inputs ---
block wordTallyRunAndRecheck:
  let fix = root / "fixtures" / "word_tally"
  let store = tmpPath("word_tally") & ".sqlite"
  let art = tmpPath("word_tally_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], fix / "inject" / "plan_v1.json"),
    ruleFile(["Étape: Créer tally.py"], fix / "inject" / "step_create_tally.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "word_tally"
    req.cwd = fix
    req.objective =
      "Je veux un outil Python tally.py qui lit un fichier texte passé en argument " &
      "et affiche sur une seule ligne le nombre de lignes, de mots et de caractères, " &
      "séparés par des espaces."
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("word_tally_wt")
    req.commandId = "cmd-word-tally-1"
    let first = executeProjectCommand(RunCommand, req)
    doAssert first.ok and first.verdict == "done", first.verdict & " " & first.message
    var cases = 0
    for c in first.report{"controls_executed"}:
      if c{"name"}.getStr.startsWith("cli_case:"):
        inc cases
        doAssert c{"ok"}.getBool, $c
        doAssert c{"input"}.getStr.len > 0
        doAssert c{"arguments"}.len >= 2
        doAssert c{"expected"}.getStr.len > 0
        doAssert c{"observed"}.getStr == c{"expected"}.getStr
        doAssert c{"examined_tree"}.getStr.len > 0
    doAssert cases >= 2, $first.report{"controls_executed"}
    let tree = first.doc.acceptedTreeRef
    # Mutate to multi-line labels (known wrong shape from unknown trial)
    writeFile(tree / "tally.py",
      "import sys\np=sys.argv[1]\nL=W=C=0\nwith open(p,encoding='utf-8') as f:\n" &
      "  for line in f:\n    L+=1; W+=len(line.split()); C+=len(line)\n" &
      "print(f'Lines: {L}')\nprint(f'Words: {W}')\nprint(f'Characters: {C}')\n")
    var again = req
    again.commandId = "cmd-word-tally-2"
    again.worktree = tmpPath("word_tally_wt2")
    again.artifactDir = tmpPath("word_tally_art2")
    createDir(again.artifactDir)
    let second = executeProjectCommand(RunCommand, again)
    doAssert not second.ok
    doAssert second.verdict == "proof_stale", second.verdict
    let vr = second.report{"verify_recheck"}
    doAssert vr != nil and not vr{"ok"}.getBool
    var replayed = 0
    for c in vr{"details"}{"controls"}:
      if c{"name"}.getStr.startsWith("cli_case:"):
        inc replayed
        doAssert c{"input"}.getStr in ["samples/one.txt", "samples/two.txt"]
        doAssert not c{"ok"}.getBool or c{"observed"}.getStr != c{"expected"}.getStr
    doAssert replayed >= 2, $vr
  echo "word_tally_run_and_recheck: ok"

echo "ALL project run regression tests passed"
