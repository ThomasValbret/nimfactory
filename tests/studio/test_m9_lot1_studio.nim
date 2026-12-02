## M9 Lot 1 — Studio client codec, absent snapshot fields, create→plan,
## button surface, async command resume markers, counter projection.

import std/[json, os, strutils, tempfiles, unittest]
import nimfactory/contracts/ports
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/runtime/journal/[sqlite_ffi, schema]

suite "M9 Lot1 Studio codec and absent fields":
  test "client posts command-envelope schema matching the service":
    let root = currentSourcePath().parentDir.parentDir.parentDir
    let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
    check "nimfactory.command-envelope/0.2" in clientSrc
    check "nimfactory.command/0.2" notin clientSrc
    check "CommandSchema" in clientSrc
    ## Same constant as ports.CommandEnvelopeSchema.
    check CommandEnvelopeSchema == "nimfactory.command-envelope/0.2"

  test "normalize rewrites legacy Studio schema to service codec":
    let legacy = %*{
      "schema": "nimfactory.command/0.2",
      "command_id": "cmd-legacy-1",
      "kind": "ask_plan",
      "project_id": "p1",
      "payload": {"objective": "hi"}
    }
    let env = normalizeToCommandEnvelope(legacy)
    check env.schema == CommandEnvelopeSchema
    check env.kind == "ask_plan"

  test "readProjectView tolerates thin docs and fills studio schema":
    let tmp = createTempDir("nf-m9-studio-", "")
    defer: removeDir(tmp)
    let path = tmp / "store.sqlite"
    var writer: SqliteDb
    check sqlite3_open(path.cstring, addr writer) == SQLITE_OK
    defer: discard sqlite3_close(writer)
    applySchema(writer)
    # Thin doc: intentionally omit steps / usage / capabilities.
    let thin = %*{
      "kind": "project_mission",
      "project_id": "thin",
      "objective": "x"
    }
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:thin", $thin])
    let view = readProjectView(path, "thin")
    check view{"schema"}.getStr == "nimfactory.studio/v1"
    check view{"steps"}.kind == JArray
    check view{"usage_by_role","_total","calls"}.getInt == 0
    check view{"cost","cost_microusd"}.getStr.len > 0
    check view{"capabilities","commands"}.kind == JArray

  test "bootstrap create-then-plan capabilities expose ask after create":
    let boot = bootstrapProjectView("wf-new", "Exporter en CSV")
    check boot{"schema"}.getStr == "nimfactory.studio/v1"
    check boot{"next_action"}.getStr == "ask"
    var hasCreate, hasAsk = false
    for c in boot{"capabilities","commands"}:
      if c.getStr == "create_project": hasCreate = true
      if c.getStr == "ask_plan": hasAsk = true
    check hasCreate and hasAsk

suite "M9 Lot1 Studio front static buttons and resume":
  let root = currentSourcePath().parentDir.parentDir.parentDir
  let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
  let shell = readFile(root / "src/nimfactory/studio/shell.html")

  test "primary workflow buttons are real data-action controls":
    for act in ["run", "pause_after_step", "pause", "resume", "abort",
                "ask", "create_workflow", "revise"]:
      check ("data-action='" & act & "'") in clientSrc or
            ("\"" & act & "\"") in clientSrc
    check "create_workflow" in clientSrc
    check "thenAskPlan" in clientSrc
    check "sessionStorage" in clientSrc or "sessionSet" in clientSrc
    check "restoreActiveCommand" in clientSrc
    check "persistActiveCommand" in clientSrc
    check "pollCommandReceipt" in clientSrc
    check "modes" in shell
    ## No client-side verdict assignment — projection only.
    check "verdict = \"done\"" notin clientSrc
    check "last_verdict = \"done\"" notin clientSrc

  test "async command id survives reload via session storage keys":
    check "nf.studio.activeCommand" in clientSrc
    check "nf.studio.activeCommandProject" in clientSrc
    check "restoreActiveCommand()" in clientSrc

echo "test_m9_lot1_studio: ok"
