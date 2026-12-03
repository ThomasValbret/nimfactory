import std/[json, os, tempfiles, unittest]
import nimfactory/application/compose
import nimfactory/application/project_command
import nimfactory/project/pipeline
import ../helpers/mock_openai_server

suite "Studio revise command receipts":
  let tmp = createTempDir("nf-cmd-", "")
  defer: removeDir(tmp)
  let root = getCurrentDir()
  let fix = root / "fixtures" / "demo_tasks_cli"
  let store = tmp / "project.sqlite"
  let art = tmp / "artifacts"
  createDir(art)

  test "idempotent command_id and stale expected version":
    let srv = startMockOpenAiServer([
      ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], fix / "inject" / "plan_v1.json"),
      ruleFile(["Tu révises la version active du plan"], fix / "inject" / "plan_v2.json")
    ])
    defer: srv.stop()
    withMockOpenAiEnv(srv):
      var ask = defaultProjectRequest()
      ask.storePath = store
      ask.projectId = "cmd_demo"
      ask.cwd = fix
      ask.objective = "Je veux pouvoir exporter mes tâches."
      ask.route = "api"
      ask.artifactDir = art
      let asked = projectAsk(ask)
      check asked.ok
      check asked.doc.currentPlanVersion == 1

      var rev = ask
      rev.refinement = "CSV sur stdout, garder list."
      rev.commandId = "same-cmd"
      rev.expectedPlanVersion = 1
      rev.expectPlanVersion = true
      let first = executeRevisePlan(rev)
      check first.ok
      check first.report{"to_version"}.getInt == 2
      check first.report{"provider_calls"}.getInt == 1
      check first.report{"plan_delta","added"}.len >= 1

      let replay = executeRevisePlan(rev)
      check replay.report{"replayed"}.getBool
      check replay.report{"to_version"}.getInt == 2
      check replay.report{"provider_calls"}.getInt == 1

      var stale = rev
      stale.commandId = "stale-cmd"
      stale.expectedPlanVersion = 1
      let blocked = executeRevisePlan(stale)
      check not blocked.ok
      check blocked.verdict == "stale_plan_version"
      check blocked.report{"provider_calls"}.getInt == 0

      let absentPath = tmp / "absent_receipts.sqlite"
      let absentRec = loadCommandReceipt(absentPath, "cmd_demo", "same-cmd")
      check absentRec.kind == JNull
      check not fileExists(absentPath)

      # M2b: CommandEnvelope mismatch conflict on same command_id
      var conflict = rev
      conflict.refinement = "Conflicting refinement on reused command_id"
      let confRes = executeRevisePlan(conflict)
      check not confRes.ok
      check confRes.verdict == "command_conflict"
      check confRes.report{"code"}.getStr == "validation_failed"
      check confRes.report{"new_provider_calls"}.getInt == 0

      # M2b: normalizeToCommandEnvelope accepts legacy Studio command shape
      let studioEnv = normalizeToCommandEnvelope(%*{
        "command": "pause",
        "project_id": "cmd_demo",
        "command_id": "studio-pause-1",
        "expected_plan_version": 2
      })
      check studioEnv.schema == CommandEnvelopeSchema
      check studioEnv.kind == "pause"
      check studioEnv.hasExpectedPlanVersion and studioEnv.expectedPlanVersion == 2
