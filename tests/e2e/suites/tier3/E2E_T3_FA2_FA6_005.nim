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
  "title": "Pairwise FA2xFA6: Unknown provider outcome blocks automatic replay; explicit retry recovers without fabricating zero cost",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Simulates drop_connection during a step, verifies resume and run cannot automatically repeat the unknown send, then explicitly retries and seals the mission while retaining unknown accounting."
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

    # Restore connectivity, but do not grant permission to repeat the send.
    mockSrv.setFaultMode("none")
    let countBeforeResume = mockSrv.callCount()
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
    t.check(resCmd.returncode == 0, "project resume inspection failed: rc=" & $resCmd.returncode)
    t.check(mockSrv.callCount() == countBeforeResume, "resume --execute repeated an unknown provider send")
    t.check(resCmd.lastJson.isSome, "project resume emitted no JSON receipt")
    if resCmd.lastJson.isSome:
      let rj = resCmd.lastJson.get()
      t.check(jsonStr(rj, "verdict") == "interrupted", "expected interrupted, got: " & jsonStr(rj, "verdict"))
      t.check(rj{"resume","provider_attempt_unknown"}.getBool, "resume lost unknown provider outcome")
      t.check(rj{"resume","action"}.getStr == "retry_step", "resume must request an explicit retry")
      t.check(not rj{"resume","automatic_relaunch"}.getBool(true), "automatic relaunch must be explicitly forbidden")
      # Public command envelopes use new_provider_calls/new_api_calls.
      # provider_calls_this_command is an optional engine-report field.
      t.check(jsonInt(rj, "new_provider_calls", -1) == 0, "resume new_provider_calls must be zero: " & $rj{"new_provider_calls"})
      t.check(jsonInt(rj, "new_api_calls", -1) == 0, "resume new_api_calls must be zero")

    let blockedRun = driver.run(
      [
        "project", "run", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--worktree", wtDir, "--artifact-dir", artDir,
        "--route", "api", "--command-id", "cmd-drop-blocked-run",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
    )
    t.check(not blockedRun.crashed and blockedRun.returncode != 0, "run must refuse unresolved provider outcome")
    t.check(blockedRun.stdoutParseErrors.len == 0, "blocked run stdout invalid NDJSON")
    t.check(blockedRun.lastJson.isSome, "blocked run emitted no receipt")
    if blockedRun.lastJson.isSome:
      let rj = blockedRun.lastJson.get()
      t.check(jsonStr(rj, "verdict") == "reconciliation_required", "run did not expose the reconciliation gate")
      t.check(jsonInt(rj, "new_provider_calls", -1) == 0, "blocked run new_provider_calls must be zero: " & $rj{"new_provider_calls"})
      t.check(jsonInt(rj, "new_api_calls", -1) == 0, "blocked run new_api_calls must be zero")
    t.check(mockSrv.callCount() == countBeforeResume, "run repeated an unknown provider send")

    # A distinct operator command explicitly authorizes retrying the step.
    let retried = driver.run(
      [
        "project", "step", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--worktree", wtDir / "explicit_retry", "--artifact-dir", artDir,
        "--route", "api", "--command-id", "cmd-drop-explicit-retry",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(retried))
    t.check(not retried.crashed and retried.returncode == 0, "explicit retry failed: rc=" & $retried.returncode)
    t.check(retried.stdoutParseErrors.len == 0, "explicit retry stdout invalid NDJSON")
    t.check(retried.lastJson.isSome, "explicit retry emitted no receipt")
    if retried.lastJson.isSome:
      let rj = retried.lastJson.get()
      t.check(jsonBool(rj, "ok") and jsonStr(rj, "verdict") == "pass", "explicit retry did not verify step: " & $rj)
      t.check(jsonInt(rj, "new_provider_calls", -1) == 1, "explicit retry must report one new provider call")
    t.check(mockSrv.callCount() == countBeforeResume + 1, "explicit retry must send exactly one new provider request")

    # The completed step now permits closure. Keep the historical requirement
    # of a done verdict, without another model send or clearing unknown cost.
    let countAfterRetry = mockSrv.callCount()
    let closed = driver.run(
      [
        "project", "run", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--worktree", wtDir, "--artifact-dir", artDir,
        "--route", "api", "--command-id", "cmd-drop-close",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(closed))
    t.check(not closed.crashed and closed.returncode == 0, "closure failed: rc=" & $closed.returncode)
    t.check(closed.stdoutParseErrors.len == 0, "closure stdout invalid NDJSON")
    t.check(closed.lastJson.isSome, "closure emitted no JSON receipt")
    if closed.lastJson.isSome:
      let rj = closed.lastJson.get()
      t.check(jsonBool(rj, "ok") and jsonStr(rj, "verdict") == "done", "explicit recovery must finish the mission: " & jsonStr(rj, "verdict"))
      t.check(hasExplicitUnknownAccounting(rj{"usage_by_role"}), "successful retry erased prior unknown accounting")
      let tree = jsonStr(rj, "accepted_tree_ref")
      t.check(tree.len > 0 and fileExists(tree / "src" / "app.py"), "completed candidate missing")
      if tree.len > 0 and fileExists(tree / "src" / "app.py"):
        t.check("STATUS = \"approved\"" in readFile(tree / "src" / "app.py"), "completed candidate does not contain approved status")
    t.check(mockSrv.callCount() == countAfterRetry, "closure repeated a provider send")

    # The original failed command remains replayable as historical evidence,
    # even after the operator has explicitly authorized a successful retry.
    let historical = driver.run(
      [
        "project", "step", "--store", storePath, "--project-id", "t3_drop",
        "--cwd", wsDir, "--worktree", wtDir, "--artifact-dir", artDir,
        "--route", "api", "--command-id", "cmd-drop-step",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
    )
    t.check(historical.lastJson.isSome, "historical failed command emitted no receipt")
    if historical.lastJson.isSome:
      let hj = historical.lastJson.get()
      t.check(jsonBool(hj, "replayed") and not jsonBool(hj, "ok"), "historical failed command was replaced by success")
      t.check(jsonInt(hj, "new_provider_calls", -1) == 0, "historical replay must report zero new calls")
      t.check(hasExplicitUnknownAccounting(hj), "historical failed command lost unknown outcome")
    t.check(mockSrv.callCount() == countAfterRetry, "historical command replay sent a provider request")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
