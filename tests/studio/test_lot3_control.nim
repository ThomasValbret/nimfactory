## Studio and CLI share these receipts. Exercise the real SQLite transactions.
import std/[json, os, tempfiles, unittest, sequtils]
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/budget/budget
import nimfactory/contracts/ports
import nimfactory/project/[pipeline, store]
import nimfactory/runtime/journal/[sqlite_ffi, schema]

suite "Lot 3 — contrôle Studio":
  let tmp = createTempDir("nf-lot3-", "")
  defer: removeDir(tmp)
  let path = tmp / "store.sqlite"
  var db: SqliteDb
  check sqlite3_open(path.cstring, addr db) == SQLITE_OK
  defer: discard sqlite3_close(db)
  applySchema(db)
  let st = openProjectStore(path)
  defer: closeProjectStore(st)

  proc seed(pid: string): JsonNode =
    %*{"kind":"project_mission", "project_id":pid, "objective":"Review",
       "current_plan_version":1, "next_action":"step", "last_verdict":"ready",
       "steps":[{"id":"a","title":"A","status":"pending"},
                {"id":"b","title":"B","status":"pending"},
                {"id":"c","title":"C","status":"pending"}]}

  template insert(doc: JsonNode) =
    db.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:" & doc{"project_id"}.getStr, $doc])

  test "Studio releases owned budget handles and leaves injected handles open":
    let owner = openProjectBudgetLedger(path, "handles")
    let view = attachBudgetProjection(newJObject(), path, "handles")
    check view{"budget", "ledger_present"}.getBool
    var req = defaultProjectRequest()
    req.storePath = path
    req.projectId = "handles"
    let env = CommandEnvelope(schema:CommandEnvelopeSchema, kind:"create_project",
      commandId:"handles-create", projectId:req.projectId, payload: %*{"objective":"test"})
    check executeCommand(path, env, req).ok
    req.budgetLedger = owner
    check executeCommand(path, env, req).ok
    let other = openProjectBudgetLedger(path, "handles")
    check other == owner
    other.closeFileBudgetLedger()
    owner.closeFileBudgetLedger()
    let fresh = openProjectBudgetLedger(path, "handles")
    check fresh != owner
    fresh.closeFileBudgetLedger()

  test "cost follows task identity, including explicit zero and incomplete data":
    let doc = seed("meter")
    doc["usage_by_task"] = %*{
      "a":{"coder":{"calls":1,"prompt_tokens":7,"completion_tokens":2,"cost_microusd":"120","accounting_kind":"reported"},
           "repair":{"calls":1,"prompt_tokens":4,"completion_tokens":1,"cost_microusd":"30","accounting_kind":"estimated"}},
      "b":{"local":{"calls":1,"prompt_tokens":0,"completion_tokens":0,"cost_microusd":"0","accounting_kind":"reported"}},
      "c":{"other":{"calls":1}}}
    doc["qualified_execution"] = %*{"topology":[{"id":"c"},{"id":"a"},{"id":"b"},{"id":"unmeasured"}],
      "observations":[{"node_id":"a","cost_microusd":"0"}]}
    insert(doc)
    let view = readProjectView(st, "meter")
    let steps = view{"steps"}
    let nodes = view{"recipe_nodes"}
    check steps[0]{"cost_microusd"}.getStr == "150"
    check nodes[1]{"cost_microusd"}.getStr == "150"
    check nodes[1]{"usage","total_tokens"}.getInt == 14
    check nodes[1]{"usage","accounting_kind"}.getStr == "estimated"
    check nodes[2]{"cost_microusd"}.getStr == "0"
    check nodes[0]{"cost_microusd"}.getStr == "unknown"
    check nodes[3]{"cost_microusd"}.getStr == "unknown"
    check view{"usage_by_task","c","_total","cost_microusd"}.getStr == "unknown"
    check view{"cost","cost_microusd"}.getStr == "unknown"
    check bootstrapProjectView("empty"){"cost","cost_microusd"}.getStr == "unknown"

  for isRun in [true, false]:
    test "pause is pending during work and survives stale writes, run=" & $isRun:
      let pid = if isRun: "running" else: "stepping"
      let doc = seed(pid)
      insert(doc)
      let key = if isRun: runActivationKey(pid) else: stepActivationKey(pid, 1, "a")
      let acq = st.acquire(key, 60_000, makeLeaseOwner(if isRun: "run" else: "step"))
      let env = CommandEnvelope(schema:CommandEnvelopeSchema, kind:"pause",
        commandId:"hold-" & pid, projectId:pid, payload:newJObject())
      let paused = executeCommand(st, env)
      check paused.ok and paused.verdict == "pause_requested"
      check paused.report{"pause_requested"}.getBool
      check not paused.report{"paused"}.getBool
      let fresh = readProjectView(st, pid)
      check fresh{"pause_requested"}.getBool and not fresh{"paused"}.getBool
      check fresh{"pending_human_gates"}.len == 0
      check fresh{"capabilities","worker_active"}.getBool
      var resume = defaultProjectRequest()
      resume.projectId = pid
      resume.cwd = tmp
      check projectResume(st, resume).verdict == "pause_requested"
      check "resume" notin fresh{"capabilities","commands"}.getElems.mapIt(it.getStr)
      let replay = executeCommand(st, env)
      check replay.report{"replayed"}.getBool and replay.verdict == "pause_requested"
      doc["last_verdict"] = %"check_failed"
      doc["pause_requested"] = %false
      doc["paused"] = %false
      st.commitProjectState("project:" & pid, key, acq.lease, doc, 1, "project.state_checkpoint")
      check readProjectView(st, pid){"pause_requested"}.getBool
      st.release(key, acq.lease, aoReleased)
      let seen = readProjectView(st, pid)
      check seen{"paused"}.getBool and not seen{"pause_requested"}.getBool
      check seen{"last_verdict"}.getStr == "check_failed"
      check seen{"next_action"}.getStr == "resume"
      check not seen{"capabilities","worker_active"}.getBool
      let events = seen{"events"}.getElems.mapIt(it{"kind"}.getStr)
      check "project.pause_requested" in events and "project.paused" in events
      let idle = executeCommand(st, CommandEnvelope(schema:CommandEnvelopeSchema,
        kind:"pause", commandId:"idle-" & pid, projectId:pid, payload:newJObject()))
      check idle.verdict == "paused"
      check not idle.report{"pause_requested"}.getBool
      var req = defaultProjectRequest()
      req.projectId = pid
      req.cwd = tmp
      check projectRun(st, req).verdict == "paused"
      check readProjectView(st, pid){"paused"}.getBool

  test "an abandoned request is never mistaken for a live execution or an acknowledgement":
    let doc = seed("abandoned")
    doc["steps"][0]["status"] = %"interrupted"
    doc["pause_requested"] = %true
    insert(doc)
    let view = readProjectView(st, "abandoned")
    check not view{"capabilities","worker_active"}.getBool
    check view{"pause_requested"}.getBool and not view{"paused"}.getBool
    check "pause" in view{"capabilities","commands"}.getElems.mapIt(it.getStr)
    let confirmed = executeCommand(st, CommandEnvelope(schema:CommandEnvelopeSchema,
      kind:"pause", projectId:"abandoned", commandId:"confirm-stop", payload:newJObject()))
    check confirmed.ok and confirmed.verdict == "paused"

  test "a recovery click cannot authorize a different effect in the same plan":
    let doc = seed("recovery")
    doc["delivery_effect"] = %*{"schema":"nimfactory.delivery-effect/0.1",
      "effect_id":"actual", "operation":"deliver_local", "phase":"applying",
      "plan_version":1,"recovery_version":1,"backup_ref":"private/path"}
    insert(doc)
    let snap = readProjectView(st, "recovery")
    check snap{"delivery_effect","effect_id"}.getStr == "actual"
    check snap{"delivery_effect","backup_ref"}.isNil
    for cmd in ["reconcile_delivery", "restore_delivery"]:
      let r = executeCommand(st, CommandEnvelope(schema:CommandEnvelopeSchema, kind:cmd,
        commandId:"old-" & cmd, projectId:"recovery", hasExpectedPlanVersion:true,
        expectedPlanVersion:1, payload: %*{"expected_effect_id":"previous"}))
      check not r.ok and r.verdict == "stale_delivery_effect"
      check readProjectView(st, "recovery"){"delivery_effect","phase"}.getStr == "applying"
