## DEM-9: Studio parcours projection (proposition → diff → revue → résultat → reprise).
import std/[json, os, strutils, tempfiles, unittest]
import nimfactory/application/[parcours, compose]
import nimfactory/runtime/journal/[sqlite_ffi, schema]

suite "Studio parcours stages":
  test "classifies engine event kinds onto parcours stages":
    check classifyEventStage("project.ask") == "proposition"
    check classifyEventStage("project.created") == "proposition"
    check classifyEventStage("project.mandate") == "proposition"
    check classifyEventStage("project.revise") == "revue"
    check classifyEventStage("confirm.responded") == "revue"
    check classifyEventStage("project.resume") == "reprise"
    check classifyEventStage("project.paused") == "reprise"
    check classifyEventStage("project.step", %*{"verdict": "done"}) == "diff"
    check classifyEventStage("project.step", %*{"verdict": "verify_failed"}) == "resultat"
    check classifyEventStage("project.step_refused") == "resultat"
    check classifyEventStage("project.verify_failed") == "resultat"
    check classifyEventStage("unknown.kind") == ""

  test "focus for each stage declares a Studio surface":
    let diffFocus = focusForStage("diff", "wire", true, true, false)
    check diffFocus{"view"}.getStr == "code"
    check diffFocus{"tab"}.getStr == "Diff"
    check diffFocus{"step_id"}.getStr == "wire"
    let revueFocus = focusForStage("revue", "wire", false, false, true)
    check revueFocus{"view"}.getStr == "plan"
    check revueFocus{"highlight"}.getStr == "revise"
    let repriseFocus = focusForStage("reprise", "", false, false, false)
    check repriseFocus{"view"}.getStr == "workflows"
    check repriseFocus{"highlight"}.getStr == "resume"

  test "buildStudioParcours marks stages and clickable items":
    let events = %*[
      {"seq": 1, "kind": "project.ask", "ts": "2026-11-30T00:00:00Z"},
      {"seq": 2, "kind": "project.step", "step_id": "add_csv", "verdict": "done",
       "payload": {"verdict": "done", "step_id": "add_csv"}},
      {"seq": 3, "kind": "project.revise", "ts": "2026-11-30T00:01:00Z"},
      {"seq": 4, "kind": "project.resume", "ts": "2026-11-30T00:02:00Z"}
    ]
    let steps = %*[
      {"id": "add_csv", "title": "CSV", "status": "done",
       "diff": "--- a\n+++ b\n", "verify": {"ok": true, "message": "ok"}}
    ]
    let wf = %*{
      "engine_proposal": "Préciser le séparateur",
      "next_decision": "resume",
      "engine_verdict": {"last_verdict": "paused_after_step"},
      "active_step": {"id": "add_csv"}
    }
    let caps = %*{
      "commands": ["resume", "revise_plan"],
      "revise_plan_pending": false,
      "worker_active": false
    }
    let pc = buildStudioParcours(events, steps, wf, caps)
    check pc{"schema"}.getStr == StudioParcoursSchema
    check pc{"stages"}.len == 5
    var presentCount = 0
    for st in pc{"stages"}:
      if st{"present"}.getBool: inc presentCount
      check st{"focus","view"}.getStr.len > 0
    check presentCount >= 4
    check pc{"items"}.len >= 3
    check pc{"patch","has_patch_proposal"}.getBool
    check pc{"cockpit","mission","timeline_status"}.getStr.len > 0
    # Clicking a diff item focuses the code/diff surface.
    var sawDiff = false
    for it in pc{"items"}:
      if it{"stage"}.getStr == "diff":
        sawDiff = true
        check it{"focus","view"}.getStr == "code"
        check it{"focus","tab"}.getStr == "Diff"
        check it{"focus","step_id"}.getStr == "add_csv"
    check sawDiff

suite "Studio parcours in project view":
  let tmp = createTempDir("nf-parcours-", "")
  defer: removeDir(tmp)
  let path = tmp / "store.sqlite"
  var writer: SqliteDb
  check sqlite3_open(path.cstring, addr writer) == SQLITE_OK
  defer: discard sqlite3_close(writer)
  applySchema(writer)

  test "snapshot aliases readable_diff as diff and exposes parcours":
    let doc = %*{
      "kind": "project_mission",
      "project_id": "parcours_demo",
      "objective": "Exporter en CSV",
      "current_plan_version": 1,
      "last_verdict": "verify_failed",
      "next_action": "revise",
      "revise_plan_pending": true,
      "revise_plan_reason": "séparateur incorrect",
      "revise_plan_step_id": "export",
      "steps": [{
        "id": "export",
        "title": "Exporter",
        "status": "pending",
        "result": {
          "apply": {"target_file": "export.nim", "ok": true},
          "readable_diff": "+ echo csv\n",
          "verify": {"ok": false, "message": "csv_mismatch", "compile_exit": 0},
          "accepted_tree_hash": ""
        }
      }],
      "plan_versions": [{"version": 1, "summary": "v1", "steps": [{"id": "export", "title": "Exporter"}]}]
    }
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json,event_seq) VALUES(?,?,?)",
      ["project:parcours_demo", $doc, "3"])
    writer.runPrepared("INSERT INTO nf_events(run_id,seq,event_json) VALUES(?,?,?)",
      ["project:parcours_demo", "1",
       "{\"kind\":\"project.ask\",\"ts\":\"2026-11-30T10:00:00Z\"}"])
    writer.runPrepared("INSERT INTO nf_events(run_id,seq,event_json) VALUES(?,?,?)",
      ["project:parcours_demo", "2",
       "{\"kind\":\"project.step\",\"step_id\":\"export\",\"verdict\":\"verify_failed\",\"ts\":\"2026-11-30T10:01:00Z\"}"])
    writer.runPrepared("INSERT INTO nf_events(run_id,seq,event_json) VALUES(?,?,?)",
      ["project:parcours_demo", "3",
       "{\"kind\":\"project.revise\",\"ts\":\"2026-11-30T10:02:00Z\"}"])
    let view = readProjectView(path, "parcours_demo")
    check view{"steps"}[0]{"readable_diff"}.getStr.len > 0
    check view{"steps"}[0]{"diff"}.getStr == view{"steps"}[0]{"readable_diff"}.getStr
    check view{"parcours","schema"}.getStr == StudioParcoursSchema
    check view{"parcours","current"}.getStr == "revue"
    var hasRevue = false
    for st in view{"parcours","stages"}:
      if st{"id"}.getStr == "revue" and st{"current"}.getBool:
        hasRevue = true
    check hasRevue
    check view{"events"}.len == 3

suite "Studio front static (origin test_front_* style)":
  let root = currentSourcePath().parentDir.parentDir.parentDir
  let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
  let shell = readFile(root / "src/nimfactory/studio/shell.html")

  test "client projects parcours and does not promote patches":
    check "parcoursPanel" in clientSrc
    check "parcours_stage" in clientSrc
    check "parcours_event" in clientSrc
    check "applyFocus" in clientSrc
    check "proposition → diff → revue → résultat → reprise" in clientSrc
    check "patch/promote" notin clientSrc
    check "id=\"promote-btn\"" notin shell
    check "apply patch" notin shell.toLowerAscii
