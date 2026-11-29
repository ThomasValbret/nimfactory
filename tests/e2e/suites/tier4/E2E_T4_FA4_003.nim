import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA4-003",
  "tier": 4,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07", "F-08", "F-11", "F-12", "F-16"],
  "title": "Workload T4-03: Industrial Multi-Workflow Coordinated Scenario",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 240,
  "description": "Coordinates concurrent DAG execution and 3 dependent industrial workflows (wf_schema_ingest -> wf_pricing_engine -> wf_gateway_cli) plus wf_abort_probe exercising create, ask, run, pause, pause-after-step, resume (rehydrate & --execute), revise, reassign/reassign-step, confirm (--approved/--deny), abort, command_id replay, candidate isolation, out-of-tree oracle, and telemetry."
}
"""

proc offlineMockEnv(srv: MockLlmServer): Table[string, string] =
  result = srv.envOverrides()
  result["NIMFACTORY_PROVIDER"] = "openai"
  result["GEMINI_API_KEY"] = ""
  result["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"

proc snapshotDirContents(root: string): Table[string, string] =
  result = initTable[string, string]()
  if not dirExists(root):
    return
  for path in walkDirRec(root):
    if fileExists(path):
      let rel = relativePath(path, root).replace('\\', '/')
      result[rel] = readFile(path)

proc checkCliJsonOk(
    t: var CheckTracker;
    res: CliResult;
    label: string;
    expectedRc: int = 0;
    allowedRcs: openArray[int] = [];
) =
  t.check(not res.crashed, label & " crashed")
  t.check(res.stdoutParseErrors.len == 0, label & " invalid NDJSON")
  if allowedRcs.len > 0:
    t.check(res.returncode in allowedRcs, label & " unexpected rc=" & $res.returncode)
  else:
    t.check(res.returncode == expectedRc, label & " expected rc=" & $expectedRc & ", got rc=" & $res.returncode)
  t.check(res.lastJson.isSome, label & " emitted no JSON")

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let wsDir = ensureWorkSubdir(ctx, "ws_industrial")
  copyTreeRec(workspaceFixtureDir(ctx, "industrial_suite"), wsDir)
  let wsBefore = snapshotDirContents(wsDir)
  let pricingWs = ensureWorkSubdir(ctx, "ws_pricing")
  copyTreeRec(wsDir, pricingWs)
  let gatewayWs = ensureWorkSubdir(ctx, "ws_gateway")
  copyTreeRec(wsDir, gatewayWs)

  let storePath = ctx.workdir / "industrial.sqlite"
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  var telRecords: seq[TelemetryRecord] = @[]

  # 1. Concurrent multi-workflow DAG execution via graph runner
  let graphRes = driver.runGraph(
    graph = graphPath(ctx, "multi_workflow_dag.json"),
    store = ctx.workdir / "dag.sqlite",
    runId = "ind-dag-1",
    mode = some("concurrent"),
    maxConcurrency = some(2),
    timeoutS = 45.0,
  )
  telRecords.add(telemetryFromCli(graphRes))
  checkCliJsonOk(t, graphRes, "concurrent DAG run")
  if graphRes.lastJson.isSome:
    let st = jsonStr(graphRes.lastJson.get(), "status")
    t.check(st == "completed", "DAG status != completed: " & st)

  # 2. Coordinated 3-workflow + abort_probe lifecycle sharing industrial.sqlite
  let mockSrv = newMockLlmServer().start()
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "industrial_3wf_queue.json"))
    let env = offlineMockEnv(mockSrv)

    let handoff = parseJson(readFile(graphPath(ctx, "parallel_handoff_spec.json")))
    t.check(handoff["workflows"].len == 3, "parallel_handoff_spec missing 3 workflows")

    # 2a. Explicit project create for all workflows
    for wfDef in [
      ("wf_schema_ingest", wsDir, "Build schema_init and ingest_parser for industrial order pipeline", "cmd-ind-create-schema"),
      ("wf_pricing_engine", pricingWs, "Configure wf_pricing_engine tax_rules and invoice_builder", "cmd-ind-create-pricing"),
      ("wf_gateway_cli", gatewayWs, "Wire wf_gateway_cli and integration_verify for order pipeline", "cmd-ind-create-gateway"),
      ("wf_abort_probe", wsDir, "Auxiliary branch to abort cleanly", "cmd-ind-create-abort"),
    ]:
      let cRes = driver.run(
        [
          "project", "create", "--store", storePath, "--project-id", wfDef[0],
          "--cwd", wfDef[1], "--objective", wfDef[2], "--command-id", wfDef[3],
        ],
        cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
      )
      telRecords.add(telemetryFromCli(cRes))
      checkCliJsonOk(t, cRes, wfDef[0] & " create")
      if cRes.lastJson.isSome:
        let cj = cRes.lastJson.get()
        t.check(jsonBool(cj, "ok"), wfDef[0] & " create ok != true")
        t.check(jsonStr(cj, "verdict") == "project_created",
          wfDef[0] & " create verdict=" & jsonStr(cj, "verdict"))

    # 2b. wf_schema_ingest: ask -> idempotent replay -> pause-after-step -> revise -> resume(rehydrate) -> resume(--execute)
    let askSchema = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "wf_schema_ingest",
        "--cwd", wsDir, "--artifact-dir", artDir,
        "--objective", "Build schema_init and ingest_parser for industrial order pipeline",
        "--route", "api", "--command-id", "cmd-ind-ask-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(askSchema))
    checkCliJsonOk(t, askSchema, "wf_schema_ingest ask")
    if askSchema.lastJson.isSome:
      t.check(jsonBool(askSchema.lastJson.get(), "ok"), "wf_schema_ingest ask ok != true")
    t.check(mockSrv.callCount() > 0, "wf_schema_ingest ask made 0 calls to MockLlmServer")

    let callsBeforeReplay = mockSrv.callCount()
    let askReplay = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "wf_schema_ingest",
        "--cwd", wsDir, "--artifact-dir", artDir,
        "--objective", "Build schema_init and ingest_parser for industrial order pipeline",
        "--route", "api", "--command-id", "cmd-ind-ask-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
    )
    checkCliJsonOk(t, askReplay, "wf_schema_ingest ask replay")
    t.check(mockSrv.callCount() == callsBeforeReplay,
      "command_id replay triggered new MockLlmServer calls")
    if askReplay.lastJson.isSome:
      let repJ = askReplay.lastJson.get()
      t.check(jsonBool(repJ, "replayed"), "replay missing replayed=true")
      t.check(jsonInt(repJ, "new_provider_calls", -1) == 0, "replay new_provider_calls != 0")

    let pauseAfter = driver.run(
      [
        "project", "run", "--store", storePath, "--project-id", "wf_schema_ingest",
        "--cwd", wsDir, "--artifact-dir", artDir, "--worktree", ensureWorkSubdir(ctx, "wt_schema_1"),
        "--route", "api", "--pause-after-step", "--max-steps", "1",
        "--command-id", "cmd-ind-pause-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(pauseAfter))
    checkCliJsonOk(t, pauseAfter, "wf_schema_ingest pause-after-step", allowedRcs = [0, 5])
    if pauseAfter.lastJson.isSome:
      let pv = jsonStr(pauseAfter.lastJson.get(), "verdict")
      t.check(pv in ["paused_after_step", "paused", "done"],
        "pause-after-step unexpected verdict=" & pv)

    let revRes = driver.run(
      [
        "project", "revise", "--store", storePath, "--project-id", "wf_schema_ingest",
        "--cwd", wsDir, "--artifact-dir", artDir,
        "--refinement", "Enable tax validation in ingest_parser while keeping schema_init",
        "--route", "api", "--expected-plan-version", "1",
        "--command-id", "cmd-ind-rev-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(revRes))
    checkCliJsonOk(t, revRes, "wf_schema_ingest selective revise")
    if revRes.lastJson.isSome:
      let rj = revRes.lastJson.get()
      t.check(rj.hasKey("proof_kept"), "revise missing proof_kept")
      t.check(jsonInt(rj, "to_version") == 2, "revise to_version != 2")

    let callsBeforeRehydrate = mockSrv.callCount()
    let resRehydrate = driver.run(
      [
        "project", "resume", "--store", storePath, "--project-id", "wf_schema_ingest",
        "--cwd", wsDir, "--artifact-dir", artDir, "--worktree", ensureWorkSubdir(ctx, "wt_schema_reh"),
        "--route", "api", "--command-id", "cmd-ind-resume-rehydrate-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
    )
    checkCliJsonOk(t, resRehydrate, "wf_schema_ingest resume (rehydrate-only)")
    t.check(mockSrv.callCount() == callsBeforeRehydrate,
      "rehydrate-only resume triggered LLM calls")
    if resRehydrate.lastJson.isSome:
      let rrj = resRehydrate.lastJson.get()
      t.check(jsonStr(rrj, "verdict") == "resumed",
        "rehydrate-only resume verdict != resumed: " & jsonStr(rrj, "verdict"))
      t.check(jsonInt(rrj, "new_provider_calls", -1) == 0,
        "rehydrate-only resume new_provider_calls != 0")

    let resExec = driver.run(
      [
        "project", "resume", "--store", storePath, "--project-id", "wf_schema_ingest",
        "--cwd", wsDir, "--artifact-dir", artDir, "--worktree", ensureWorkSubdir(ctx, "wt_schema_exec"),
        "--route", "api", "--execute", "--command-id", "cmd-ind-resume-exec-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(resExec))
    checkCliJsonOk(t, resExec, "wf_schema_ingest resume --execute")
    var schemaDeliv = ""
    if resExec.lastJson.isSome:
      let rj = resExec.lastJson.get()
      t.check(jsonBool(rj, "ok"), "wf_schema_ingest resume --execute ok != true")
      t.check(jsonStr(rj, "verdict") == "done",
        "wf_schema_ingest resume --execute verdict != done: " & jsonStr(rj, "verdict"))
      schemaDeliv = jsonStr(rj, "delivered_tree")
      t.check(schemaDeliv.len > 0 and dirExists(schemaDeliv),
        "wf_schema_ingest missing delivered_tree")

    # 2c. wf_pricing_engine (depends on wf_schema_ingest): seed from schemaDeliv, confirm(--approved), pause, resume, resume --execute
    if schemaDeliv.len > 0 and dirExists(schemaDeliv):
      removeDir(pricingWs)
      copyTreeRec(schemaDeliv, pricingWs)
    let askPricing = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "wf_pricing_engine",
        "--cwd", pricingWs, "--artifact-dir", artDir,
        "--objective", "Configure wf_pricing_engine tax_rules and invoice_builder",
        "--route", "api", "--command-id", "cmd-ind-ask-pricing",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(askPricing))
    checkCliJsonOk(t, askPricing, "wf_pricing_engine ask")

    let confirmApprove = driver.run(
      [
        "project", "confirm", "--store", storePath, "--project-id", "wf_pricing_engine",
        "--step-id", "tax_rules", "--approved", "--tool-name", "write_file",
        "--request-id", "req-ind-approve-1", "--reason", "Approved in industrial pipeline",
        "--command-id", "cmd-ind-confirm-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, confirmApprove, "wf_pricing_engine confirm --approved")
    if confirmApprove.lastJson.isSome:
      let cfj = confirmApprove.lastJson.get()
      t.check(jsonBool(cfj, "ok"), "confirm --approved ok != true")
      t.check(jsonStr(cfj, "verdict") == "confirmed",
        "confirm --approved verdict=" & jsonStr(cfj, "verdict"))

    let snapPricing = driver.run(
      ["project", "snapshot", "--store", storePath, "--project-id", "wf_pricing_engine"],
      cwd = some(ctx.workdir), env = env, timeoutS = 15.0,
    )
    checkCliJsonOk(t, snapPricing, "wf_pricing_engine snapshot")
    if snapPricing.lastJson.isSome:
      let sj = snapPricing.lastJson.get()
      var foundConf = false
      if sj.hasKey("confirmations") and sj["confirmations"].kind == JArray:
        for item in sj["confirmations"].elems:
          if jsonStr(item, "command_id") == "cmd-ind-confirm-1" and
             jsonStr(item, "request_id") == "req-ind-approve-1" and
             jsonStr(item, "tool_name") == "write_file" and
             jsonBool(item, "approved", false):
            foundConf = true
      t.check(foundConf, "wf_pricing_engine snapshot missing confirm provenance in confirmations")

    let pausePricing = driver.run(
      [
        "project", "pause", "--store", storePath, "--project-id", "wf_pricing_engine",
        "--command-id", "cmd-ind-pause-pricing",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, pausePricing, "wf_pricing_engine pause", allowedRcs = [0, 5])
    if pausePricing.lastJson.isSome:
      let pj = pausePricing.lastJson.get()
      t.check(jsonBool(pj, "ok"), "pause ok != true")
      t.check(jsonStr(pj, "verdict") == "paused", "pause verdict=" & jsonStr(pj, "verdict"))

    let pricingResumeReh = driver.run(
      [
        "project", "resume", "--store", storePath, "--project-id", "wf_pricing_engine",
        "--cwd", pricingWs, "--artifact-dir", artDir, "--worktree", ensureWorkSubdir(ctx, "wt_pricing_reh"),
        "--route", "api", "--command-id", "cmd-ind-pricing-res-reh",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
    )
    checkCliJsonOk(t, pricingResumeReh, "wf_pricing_engine resume (rehydrate)")
    if pricingResumeReh.lastJson.isSome:
      t.check(jsonStr(pricingResumeReh.lastJson.get(), "verdict") == "resumed",
        "pricing rehydrate verdict != resumed")

    let pricingResumeExec = driver.run(
      [
        "project", "resume", "--store", storePath, "--project-id", "wf_pricing_engine",
        "--cwd", pricingWs, "--artifact-dir", artDir, "--worktree", ensureWorkSubdir(ctx, "wt_pricing_exec"),
        "--route", "api", "--execute", "--command-id", "cmd-ind-pricing-res-exec",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(pricingResumeExec))
    checkCliJsonOk(t, pricingResumeExec, "wf_pricing_engine resume --execute")
    var pricingDeliv = ""
    if pricingResumeExec.lastJson.isSome:
      let pj = pricingResumeExec.lastJson.get()
      t.check(jsonBool(pj, "ok"), "wf_pricing_engine resume --execute ok != true")
      t.check(jsonStr(pj, "verdict") == "done",
        "wf_pricing_engine verdict != done: " & jsonStr(pj, "verdict"))
      pricingDeliv = jsonStr(pj, "delivered_tree")
      t.check(pricingDeliv.len > 0 and dirExists(pricingDeliv),
        "wf_pricing_engine missing delivered_tree")

    # 2d. wf_gateway_cli (depends on wf_schema_ingest + wf_pricing_engine): run to completion + out-of-tree oracle
    if pricingDeliv.len > 0 and dirExists(pricingDeliv):
      removeDir(gatewayWs)
      copyTreeRec(pricingDeliv, gatewayWs)
    let askGateway = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "wf_gateway_cli",
        "--cwd", gatewayWs, "--artifact-dir", artDir,
        "--objective", "Wire wf_gateway_cli and integration_verify for order pipeline",
        "--route", "api", "--command-id", "cmd-ind-ask-gateway",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(askGateway))
    checkCliJsonOk(t, askGateway, "wf_gateway_cli ask")

    let runGateway = driver.run(
      [
        "project", "run", "--store", storePath, "--project-id", "wf_gateway_cli",
        "--cwd", gatewayWs, "--artifact-dir", artDir, "--worktree", ensureWorkSubdir(ctx, "wt_gateway_exec"),
        "--route", "api", "--command-id", "cmd-ind-run-gateway",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(runGateway))
    checkCliJsonOk(t, runGateway, "wf_gateway_cli run")
    if runGateway.lastJson.isSome:
      let gj = runGateway.lastJson.get()
      t.check(jsonBool(gj, "ok"), "wf_gateway_cli run ok != true")
      t.check(jsonStr(gj, "verdict") == "done",
        "wf_gateway_cli verdict != done: " & jsonStr(gj, "verdict"))
      let deliv = jsonStr(gj, "delivered_tree")
      t.check(deliv.len > 0 and dirExists(deliv), "wf_gateway_cli missing delivered_tree")
      if deliv.len > 0 and dirExists(deliv):
        let oracleRes = runExternalCommand(
          "python3", [oraclePath(ctx, "out_of_tree_industrial_oracle.py"), deliv],
          cwd = ctx.workdir, timeoutS = 15.0,
        )
        t.check(oracleRes.returncode == 0,
          "out-of-tree industrial oracle failed: " & oracleRes.stdoutRaw & " " & oracleRes.stderrRaw)

    # 2e. wf_abort_probe: ask -> confirm --deny -> reassign & reassign-step parity -> abort -> post-abort guards
    let askAbort = driver.run(
      [
        "project", "ask", "--store", storePath, "--project-id", "wf_abort_probe",
        "--cwd", wsDir, "--artifact-dir", artDir,
        "--objective", "Auxiliary branch to abort cleanly",
        "--route", "api", "--command-id", "cmd-ind-ask-abort",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 30.0,
    )
    telRecords.add(telemetryFromCli(askAbort))
    checkCliJsonOk(t, askAbort, "wf_abort_probe ask")

    let confirmDeny = driver.run(
      [
        "project", "confirm", "--store", storePath, "--project-id", "wf_abort_probe",
        "--step-id", "aux_step_1", "--deny", "--tool-name", "write_file",
        "--request-id", "req-ind-deny-1", "--reason", "Denied auxiliary write",
        "--command-id", "cmd-ind-confirm-deny-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, confirmDeny, "wf_abort_probe confirm --deny")
    if confirmDeny.lastJson.isSome:
      t.check(jsonStr(confirmDeny.lastJson.get(), "verdict") == "denied",
        "confirm --deny verdict=" & jsonStr(confirmDeny.lastJson.get(), "verdict"))

    let reassignParity = driver.run(
      [
        "project", "reassign", "--store", storePath, "--project-id", "wf_abort_probe",
        "--step-id", "aux_step_1", "--role", "implementer", "--assignee", "worker-1",
        "--command-id", "cmd-ind-reassign-live-parity",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, reassignParity, "wf_abort_probe reassign (live)")
    if reassignParity.lastJson.isSome:
      t.check(jsonStr(reassignParity.lastJson.get(), "verdict") == "step_reassigned",
        "reassign verdict=" & jsonStr(reassignParity.lastJson.get(), "verdict"))

    let reassignLive = driver.run(
      [
        "project", "reassign-step", "--store", storePath, "--project-id", "wf_abort_probe",
        "--step-id", "aux_step_1", "--role", "implementer", "--assignee", "worker-2",
        "--command-id", "cmd-ind-reassign-step-live-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, reassignLive, "wf_abort_probe reassign-step (live)")
    if reassignLive.lastJson.isSome:
      t.check(jsonStr(reassignLive.lastJson.get(), "verdict") == "step_reassigned",
        "reassign-step verdict=" & jsonStr(reassignLive.lastJson.get(), "verdict"))

    let abortCmd = driver.run(
      [
        "project", "abort", "--store", storePath, "--project-id", "wf_abort_probe",
        "--reason", "Auxiliary branch cancelled", "--command-id", "cmd-ind-abort-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, abortCmd, "wf_abort_probe abort")
    if abortCmd.lastJson.isSome:
      t.check(jsonStr(abortCmd.lastJson.get(), "verdict") == "aborted",
        "abort verdict=" & jsonStr(abortCmd.lastJson.get(), "verdict"))

    let reassignAfterAbortParity = driver.run(
      [
        "project", "reassign", "--store", storePath, "--project-id", "wf_abort_probe",
        "--step-id", "aux_step_1", "--role", "implementer", "--assignee", "worker-3",
        "--command-id", "cmd-ind-reassign-after-abort-parity",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, reassignAfterAbortParity, "post-abort reassign", expectedRc = 3)
    if reassignAfterAbortParity.lastJson.isSome:
      t.check(jsonStr(reassignAfterAbortParity.lastJson.get(), "verdict") == "aborted",
        "post-abort reassign unexpected verdict=" & jsonStr(reassignAfterAbortParity.lastJson.get(), "verdict"))

    let reassignAfterAbort = driver.run(
      [
        "project", "reassign-step", "--store", storePath, "--project-id", "wf_abort_probe",
        "--step-id", "aux_step_1", "--role", "implementer", "--assignee", "worker-4",
        "--command-id", "cmd-ind-reassign-after-abort-1",
      ],
      cwd = some(ctx.workdir), env = env, timeoutS = 20.0,
    )
    checkCliJsonOk(t, reassignAfterAbort, "post-abort reassign-step", expectedRc = 3)
    if reassignAfterAbort.lastJson.isSome:
      t.check(jsonStr(reassignAfterAbort.lastJson.get(), "verdict") == "aborted",
        "post-abort reassign-step unexpected verdict=" & jsonStr(reassignAfterAbort.lastJson.get(), "verdict"))
  finally:
    mockSrv.destroy()

  # Candidate isolation: original wsDir must remain completely untouched
  let wsAfter = snapshotDirContents(wsDir)
  t.check(wsAfter == wsBefore, "original wsDir mutated during candidate runs")

  let agg = aggregateTelemetry(telRecords)
  t.check(agg.wallClockMs > 0, "wall_clock_ms must be > 0")
  t.check(agg.totalTokens > 0, "total_tokens must be > 0")
  if ctx.ledgerPath.isSome:
    t.check(not fileExists(ctx.ledgerPath.get()), "offline test unexpectedly created real-API budget ledger")
  trackerToOutcome(ctx, t, telemetry = agg)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
