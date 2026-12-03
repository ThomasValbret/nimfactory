import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA2-FA6-005",
  "tier": 3,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-07", "F-08", "F-16"],
  "title": "Pairwise FA2xFA6: Mid-dispatch provider drop marks unknown and resume recovers without fabricating zero cost",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Simulates drop_connection provider failure during project step, asserts unknown accounting is preserved, and verifies project resume recovers cleanly."
}
"""

proc hasExplicitUnknownAccounting(n: JsonNode): bool =
  if n.isNil:
    return false
  case n.kind
  of JObject:
    for k in ["accounting_kind", "accounting_status", "cost_status", "cost_microusd", "cost_micro_usd", "status", "verdict"]:
      if n.hasKey(k) and n[k].kind == JString and n[k].getStr().strip().toLowerAscii() == "unknown":
        return true
    if n.hasKey("provider_attempt_unknown") and n["provider_attempt_unknown"].kind == JBool and n["provider_attempt_unknown"].getBool():
      return true
    if n.hasKey("unknown_micro_usd") and n["unknown_micro_usd"].kind == JString:
      let s = n["unknown_micro_usd"].getStr().strip()
      if s.len > 0 and s != "0":
        return true
    for _, v in n.pairs:
      if hasExplicitUnknownAccounting(v):
        return true
  of JArray:
    for item in n.elems:
      if hasExplicitUnknownAccounting(item):
        return true
  else:
    discard
  false

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let wsDir = ensureWorkSubdir(ctx, "ws_drop")
  copyTreeRec(workspaceFixtureDir(ctx, "two_step_py"), wsDir)
  let storePath = ctx.workdir / "drop.sqlite"
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  let wtDir = ensureWorkSubdir(ctx, "worktrees")
  var telRecords: seq[TelemetryRecord] = @[]

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.setRoleMap({
      "Tu proposes un plan": initMockResponse($( %*{
        "summary": "Drop recovery plan",
        "hypothesis": "Recover from mid-dispatch network drop",
        "optional_question": "",
        "final_criteria": ["chk-two-step-py"],
        "steps": [{"id": "step_1", "title": "Update status", "depends_on": [], "postconditions": ["unittest passes"]}],
        "mandate_sketch": {"goal": "Update status", "constraints": [], "files_likely": ["src/app.py"]},
      })),
      "Réalise cette étape dans le mandat": initMockResponse($( %*{
        "target_file": "src/app.py",
        "decision": "approve_status",
        "edits": [{"oldText": "STATUS = \"pending\"", "newText": "STATUS = \"approved\""}],
      })),
    }.toTable)
    let env = mockSrv.envOverrides()

    let askRes = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--artifact-dir", artDir, "--objective", "Update status",
        "--route", "api", "--command-id", "cmd-drop-ask",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(askRes))
    t.check(askRes.returncode == 0, "ask failed: rc=" & $askRes.returncode)

    # Inject mid-dispatch drop_connection on step
    mockSrv.setFaultMode("drop_connection")
    let dropStep = driver.run(
      [
        "project", "step", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--worktree", wtDir, "--artifact-dir", artDir,
        "--route", "api", "--command-id", "cmd-drop-step",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(dropStep))
    t.check(not dropStep.crashed, "CLI crashed on drop_connection")
    t.check(dropStep.returncode in ValidCliExitCodes, "invalid exit code: " & $dropStep.returncode)
    t.check(dropStep.returncode != 0, "drop_connection step unexpectedly succeeded")
    t.check(dropStep.stdoutParseErrors.len == 0, "drop_connection stdout invalid NDJSON")

    # Verify status/events record unknown accounting and non-done state
    let evRes = driver.events(storePath, "project:t3_drop", timeoutS = 20.0)
    t.check(evRes.returncode == 0, "events after drop failed: rc=" & $evRes.returncode)
    t.check(evRes.stdoutParseErrors.len == 0, "events stdout invalid NDJSON")

    let snapRes = driver.run(
      ["project", "snapshot", "--store", storePath, "--project-id", "t3_drop"],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 20.0,
    )
    t.check(snapRes.returncode == 0, "snapshot after drop failed")
    var sawUnknownAccounting = false
    for rec in dropStep.ndjsonRecords:
      if hasExplicitUnknownAccounting(rec):
        sawUnknownAccounting = true
    for rec in evRes.ndjsonRecords:
      if hasExplicitUnknownAccounting(rec):
        sawUnknownAccounting = true
    if snapRes.lastJson.isSome:
      let snap = snapRes.lastJson.get()
      let lv = jsonStr(snap, "last_verdict")
      t.check(lv != "done", "dropped step falsely marked done")
      if hasExplicitUnknownAccounting(snap):
        sawUnknownAccounting = true
    t.check(sawUnknownAccounting, "missing explicit unknown accounting/cost status in events/snapshot after drop_connection")

    # Clear fault and resume
    mockSrv.setFaultMode("none")
    let resCmd = driver.run(
      [
        "project", "resume", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--worktree", wtDir, "--artifact-dir", artDir,
        "--route", "api", "--command-id", "cmd-drop-resume", "--execute",
      ],
      cwd = some(ctx.workdir),
      env = env,
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(resCmd))
    t.check(not resCmd.crashed, "project resume crashed")
    t.check(resCmd.stdoutParseErrors.len == 0, "project resume stdout invalid NDJSON")
    t.check(resCmd.returncode == 0, "project resume failed after clearing fault: rc=" & $resCmd.returncode)
    t.check(resCmd.lastJson.isSome, "project resume emitted no JSON receipt")
    if resCmd.lastJson.isSome:
      let rj = resCmd.lastJson.get()
      t.check(jsonStr(rj, "verdict") == "done", "project resume verdict != done: " & jsonStr(rj, "verdict"))
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
