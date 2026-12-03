## CLI/API parity: approve_step / reject_step CommandEnvelope + snapshot fields.

import std/[os, json, options, strutils, tempfiles]
import nimfactory/contracts/ports
import nimfactory/application/[project_command, project_view, compose]
import nimfactory/project/[pipeline, types]
import nimfactory/adapters/nimgraph/human_bridge
import ../helpers/mock_openai_server

let root = currentSourcePath().parentDir.parentDir.parentDir
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc baseReq(storePath, artDir, pid, cwd: string): ProjectRequest =
  result = defaultProjectRequest()
  result.storePath = storePath
  result.projectId = pid
  result.cwd = cwd
  result.route = "api"
  result.artifactDir = artDir

proc main() =
  resetSharedProjectHumanStore()
  let tmp = createTempDir("nf-human-gate-", "")
  defer:
    try: removeDir(tmp)
    except CatchableError: discard
  let cwd = tmp / "demo"
  copyDir(fix, cwd)
  let storePath = tmp / "proj.sqlite"
  let artDir = tmp / "art"
  createDir(artDir)
  let pid = "hg_demo"

  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json")
  ])
  defer: srv.stop()

  withMockOpenAiEnv(srv):
    var req = baseReq(storePath, artDir, pid, cwd)
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-ask",
      kind: "ask_plan",
      projectId: pid,
      payload: %*{"objective": "Export tasks to CSV.", "cwd": cwd}
    ), req)
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-rev",
      kind: "revise_plan",
      projectId: pid,
      expectedPlanVersion: 1,
      hasExpectedPlanVersion: true,
      payload: %*{"refinement": "CSV sur stdout."}
    ), req)

    # Pause enqueues a pending human gate
    let pauseRes = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-pause",
      kind: "pause",
      projectId: pid,
      expectedPlanVersion: 2,
      hasExpectedPlanVersion: true,
      payload: newJObject()
    ), req)
    doAssert pauseRes.ok and pauseRes.verdict == "paused", pauseRes.message
    doAssert pauseRes.doc.pendingHumanGates.len >= 1, $pauseRes.doc.pendingHumanGates
    let stepId = pauseRes.doc.pendingHumanGates[0]{"step_id"}.getStr
    doAssert stepId.len > 0

    let viewPaused = readProjectView(storePath, pid)
    doAssert viewPaused{"pending_human_gates"}.len >= 1
    var cmds: seq[string] = @[]
    for c in viewPaused{"capabilities","commands"}.getElems: cmds.add(c.getStr)
    doAssert "approve_step" in cmds, $cmds
    doAssert "reject_step" in cmds, $cmds

    let rej = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-rej-1",
      kind: "reject_step",
      projectId: pid,
      expectedPlanVersion: 2,
      hasExpectedPlanVersion: true,
      payload: %*{"step_id": stepId, "reason": "operator reject"}
    ), req)
    doAssert rej.ok and rej.verdict == "step_rejected", rej.message
    doAssert rej.doc.pendingHumanGates.len == 0
    doAssert rej.doc.humanGates.len == 1
    doAssert not rej.doc.humanGates[0].approved
    doAssert rej.report{"human_gate"}{"step_id"}.getStr == stepId

    let viewRej = readProjectView(storePath, pid)
    doAssert viewRej{"human_gates"}.len == 1
    doAssert viewRej{"pending_human_gates"}.len == 0
    var sawReject = false
    for ev in viewRej{"events"}.getElems:
      if ev{"kind"}.getStr == "human.step_rejected" or "human.step_rejected" in $ev:
        sawReject = true
        break
    doAssert sawReject, "expected human.step_rejected in snapshot events: " & $viewRej{"events"}

    let peek = peekHumanDecision(sharedProjectHumanStore(), projectRunId(pid), stepId)
    doAssert peek.isSome
    doAssert not peek.get().approved

    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-reass",
      kind: "reassign_step",
      projectId: pid,
      expectedPlanVersion: 2,
      hasExpectedPlanVersion: true,
      payload: %*{
        "step_id": stepId,
        "assignee": "operator",
        "reset_status": true
      }
    ), req)
    let pause2 = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-pause-2",
      kind: "pause",
      projectId: pid,
      expectedPlanVersion: 2,
      hasExpectedPlanVersion: true,
      payload: newJObject()
    ), req)
    doAssert pause2.ok
    doAssert pause2.doc.pendingHumanGates.len >= 1
    let step2 = pause2.doc.pendingHumanGates[0]{"step_id"}.getStr

    let appr = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-appr-1",
      kind: "approve_step",
      projectId: pid,
      expectedPlanVersion: 2,
      hasExpectedPlanVersion: true,
      payload: %*{"step_id": step2, "reason": "operator approve"}
    ), req)
    doAssert appr.ok and appr.verdict == "step_approved", appr.message
    doAssert appr.doc.pendingHumanGates.len == 0
    doAssert appr.doc.nextAction == "resume"
    let apprReplay = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: "hg-appr-1",
      kind: "approve_step",
      projectId: pid,
      expectedPlanVersion: 2,
      hasExpectedPlanVersion: true,
      payload: %*{"step_id": step2, "reason": "operator approve"}
    ), req)
    doAssert apprReplay.ok and apprReplay.report{"replayed"}.getBool

    let peekOk = peekHumanDecision(sharedProjectHumanStore(), projectRunId(pid), step2)
    doAssert peekOk.isSome and peekOk.get().approved

  echo "test_human_gate_commands: ok"

main()
