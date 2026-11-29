import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA3-004",
  "tier": 4,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-08", "F-15", "F-16", "F-17"],
  "title": "Workload T4-04: Studio Agentic IDE Full E2E Multi-Project & Multi-Workflow Scenario",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 240,
  "description": "Full Studio IDE E2E scenario verifying SPA assets, zero client verdict logic, security headers, Host/Origin 403, GET /api/projects, per-project snapshots, parallel multi-workflow run/pause_after_step, all commands (create_project, ask_plan, run, pause, pause_after_step, resume, revise_plan, reassign_step, abort, confirm_response), idempotent replay, /api/source positive & traversal 404, pure projection, and consistent telemetry."
}
"""

proc collectProjectIds(node: JsonNode): seq[string] =
  result = @[]
  if node.isNil:
    return
  var arr: seq[JsonNode] = @[]
  if node.kind == JArray:
    arr = node.elems
  elif node.kind == JObject:
    if node.hasKey("projects") and node["projects"].kind == JArray:
      arr = node["projects"].elems
    elif node.hasKey("items") and node["items"].kind == JArray:
      arr = node["items"].elems
  for item in arr:
    if item.kind == JString:
      result.add(item.getStr())
    elif item.kind == JObject:
      let pid = jsonStr(item, "project_id", jsonStr(item, "id"))
      if pid.len > 0:
        result.add(pid)

proc verifySnapshotProjection(t: var CheckTracker; snap: StudioSnapshot; label: string) =
  for step in snap.steps:
    if step.hasKey("controls_executed") and step["controls_executed"].kind == JArray:
      for ctrl in step["controls_executed"].elems:
        let st = jsonStr(ctrl, "status").toLowerAscii()
        if st in ["not_run", "unexecuted", "skipped"]:
          t.check(not jsonBool(ctrl, "ok", true),
            label & ": " & st & " control falsely marked ok=true")
  if snap.lastVerdict == "done":
    t.check(jsonStr(snap.raw, "accepted_tree_hash").len > 0,
      label & ": last_verdict == done with empty accepted_tree_hash")
    for step in snap.steps:
      if step.hasKey("controls_executed") and step["controls_executed"].kind == JArray:
        for ctrl in step["controls_executed"].elems:
          let st = jsonStr(ctrl, "status").toLowerAscii()
          let mandatory = jsonBool(ctrl, "mandatory", true)
          if mandatory:
            t.check(st notin ["failed", "not_run", "unexecuted"],
              label & ": last_verdict == done despite mandatory control status=" & st)

proc verifyUsageAndCostProjection(t: var CheckTracker; snap: StudioSnapshot; label: string) =
  t.check(not snap.cost.isNil and snap.cost.kind == JObject,
    label & ": snapshot missing cost object")
  t.check(not snap.usageByRole.isNil and snap.usageByRole.kind == JObject,
    label & ": snapshot missing usage_by_role object")
  if snap.usageByRole.isNil or snap.usageByRole.kind != JObject:
    return
  t.check(snap.usageByRole.hasKey("_total") and snap.usageByRole["_total"].kind == JObject,
    label & ": usage_by_role missing _total object")
  let totalChk = verifyUsageByRoleTotal(snap.usageByRole)
  t.check(totalChk.ok, label & ": usage_by_role._total invalid: " & totalChk.mismatches.join("; "))
  if snap.usageByRole.hasKey("_total") and snap.usageByRole["_total"].kind == JObject:
    let totalNode = snap.usageByRole["_total"]
    var sumCalls = 0
    var sumPrompt = 0
    var sumCompletion = 0
    var hasRoleRows = false
    for role, row in snap.usageByRole.pairs:
      if role == "_total" or row.kind != JObject:
        continue
      hasRoleRows = true
      sumCalls += jsonInt(row, "calls", 0)
      sumPrompt += jsonInt(row, "prompt_tokens", 0)
      sumCompletion += jsonInt(row, "completion_tokens", 0)
    t.check(hasRoleRows, label & ": usage_by_role missing per-role entries")
    if hasRoleRows:
      t.check(jsonInt(totalNode, "calls", -1) == sumCalls,
        label & ": usage_by_role._total.calls double-counted or mismatched")
      if totalNode.hasKey("prompt_tokens"):
        t.check(jsonInt(totalNode, "prompt_tokens", -1) == sumPrompt,
          label & ": usage_by_role._total.prompt_tokens mismatched")
      if totalNode.hasKey("completion_tokens"):
        t.check(jsonInt(totalNode, "completion_tokens", -1) == sumCompletion,
          label & ": usage_by_role._total.completion_tokens mismatched")
    if not snap.cost.isNil and snap.cost.kind == JObject:
      t.check(snap.cost.hasKey("calls"), label & ": cost missing calls field")
      if snap.cost.hasKey("calls"):
        t.check(jsonInt(snap.cost, "calls", -1) == jsonInt(totalNode, "calls", -2),
          label & ": cost.calls != usage_by_role._total.calls")

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let wsDir = ensureWorkSubdir(ctx, "ws_studio_full")
  copyTreeRec(workspaceFixtureDir(ctx, "industrial_suite"), wsDir)
  let storePath = ctx.workdir / "studio_full.sqlite"
  let treesDir = ensureWorkSubdir(ctx, "trees")
  let artDir = ensureWorkSubdir(ctx, "artifacts")
  var details = newJObject()

  let mockSrv = newMockLlmServer().start()
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    configureMockFromFile(mockSrv, mockLlmPath(ctx, "industrial_3wf_queue.json"))
    var extraEnv = mockSrv.envOverrides()
    extraEnv["NIMFACTORY_PROVIDER"] = "openai"
    extraEnv["GEMINI_API_KEY"] = ""
    extraEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"

    var started = false
    try:
      discard sess.start(
        store = storePath,
        projectId = "studio_wf_a",
        trees = some(treesDir),
        cwd = some(wsDir),
        route = "api",
        artifactDir = some(artDir),
        objective = "Build schema_init and ingest_parser for studio_wf_a",
        extraEnv = extraEnv,
        startupTimeoutS = 15.0,
      )
      started = true
    except StudioCrashError as exc:
      t.check(false, "Studio crashed on startup: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio failed to start: " & exc.msg)

    if started:
      # 1. SPA shell, assets, ExpectedSpaIds, pure client projection, security headers, Host/Origin 403
      let spa = sess.verifySpaShellAndAssets()
      t.check(jsonInt(spa, "root_status") == 200, "GET / != 200")
      t.check(jsonInt(spa, "css_status") == 200 and jsonInt(spa, "css_len") > 0, "/studio.css invalid")
      t.check(jsonInt(spa, "js_status") == 200 and jsonInt(spa, "js_len") > 0, "/studio.js invalid")
      t.check(spa["missing_ids"].len == 0, "SPA missing IDs: " & $spa["missing_ids"])
      let sec = spa["security_headers"]
      t.check(jsonStr(sec, "x_content_type_options").toLowerAscii() == "nosniff", "missing nosniff")
      t.check("no-store" in jsonStr(sec, "cache_control").toLowerAscii(), "missing no-store")
      t.check("default-src 'self'" in jsonStr(sec, "content_security_policy"), "weak/missing CSP")

      let jsRes = sess.getJs()
      t.check(jsRes.status == 200, "GET /studio.js != 200")
      let jsViolations = verifyClientNoVerdictLogic(jsRes.bodyText)
      t.check(jsViolations.len == 0, "Client verdict synthesis detected in /studio.js: " & jsViolations.join("; "))
      let decodedJs = decodeNimJsStrings(jsRes.bodyText)
      t.check("nimfactory.studio/v1" in decodedJs, "/studio.js missing schema projection check")
      t.check("last_verdict" in decodedJs, "/studio.js missing last_verdict projection")
      t.check("controls_executed" in decodedJs, "/studio.js missing controls_executed projection")

      let badHost = safeProbeRaw(sess, "GET", "/api/snapshot", headers = {"Host": "evil.example:8085"}.toTable)
      t.check(badHost.ok and badHost.res.status == 403, "foreign Host expected 403")
      let badOrigin = safeProbeRaw(
        sess, "POST", "/api/command",
        body = some("{\"command\":\"ask_plan\",\"command_id\":\"bad-orig\"}"),
        headers = {"Origin": "http://evil.example", "Content-Type": "application/json"}.toTable,
      )
      t.check(badOrigin.ok and badOrigin.res.status == 403, "foreign Origin expected 403")

      # 2. Prompt submission & command_id replay on studio_wf_a
      let askA = sess.postCommand(
        "ask_plan", "cmd-t4st-ask-a",
        projectId = some("studio_wf_a"),
        objective = some("Build schema_init and ingest_parser for studio_wf_a"),
      )
      t.check(askA.status == 200, "ask_plan studio_wf_a status=" & $askA.status)
      let callsBeforeReplay = mockSrv.callCount()

      let askReplay = sess.postCommand(
        "ask_plan", "cmd-t4st-ask-a",
        projectId = some("studio_wf_a"),
        objective = some("Build schema_init and ingest_parser for studio_wf_a"),
      )
      t.check(askReplay.status == 200, "ask_plan replay status=" & $askReplay.status)
      t.check(mockSrv.callCount() == callsBeforeReplay, "command_id replay triggered new provider calls")
      t.check(askReplay.jsonData.isSome, "ask_plan replay returned non-JSON: " & askReplay.bodyText)
      if askReplay.jsonData.isSome:
        t.check(jsonBool(askReplay.jsonData.get(), "replayed"), "replay missing replayed=true")
        t.check(jsonInt(askReplay.jsonData.get(), "new_provider_calls", -1) == 0, "replay new_provider_calls != 0")

      # 3. Create second workflow studio_wf_b + ask_plan so it has a real plan and step IDs
      let createB = sess.postCommand(
        "create_project", "cmd-t4st-create-b",
        projectId = some("studio_wf_b"),
        objective = some("Parallel pricing service workflow"),
      )
      t.check(createB.status in [200, 202],
        "create_project studio_wf_b status=" & $createB.status & " body=" & createB.bodyText)

      let askB = sess.postCommand(
        "ask_plan", "cmd-t4st-ask-b",
        projectId = some("studio_wf_b"),
        objective = some("Parallel pricing service workflow"),
      )
      t.check(askB.status == 200,
        "ask_plan studio_wf_b status=" & $askB.status & " body=" & askB.bodyText)

      # 4. GET /api/projects & multi-project /api/snapshot?project_id=... isolation
      let projIdx = sess.getProjects()
      t.check(projIdx.status == 200, "GET /api/projects expected 200, got " & $projIdx.status)
      t.check(projIdx.jsonData.isSome, "GET /api/projects returned non-JSON: " & projIdx.bodyText)
      if projIdx.jsonData.isSome:
        let pids = collectProjectIds(projIdx.jsonData.get())
        t.check("studio_wf_a" in pids, "GET /api/projects missing studio_wf_a: " & $pids)
        t.check("studio_wf_b" in pids, "GET /api/projects missing studio_wf_b: " & $pids)

      var snapAOk = false
      var snapBOk = false
      try:
        let snapA = sess.getSnapshot(projectId = some("studio_wf_a"))
        snapAOk = true
        t.check(snapA.projectId == "studio_wf_a", "snapshot A project_id=" & snapA.projectId)
        t.check("studio_wf_a" in jsonStr(snapA.raw, "objective"), "snapshot A wrong objective")
        t.check(snapA.steps.len >= 2, "snapshot A missing expected steps")
      except CatchableError as exc:
        t.check(false, "GET /api/snapshot?project_id=studio_wf_a failed: " & exc.msg)
      try:
        let snapB = sess.getSnapshot(projectId = some("studio_wf_b"))
        snapBOk = true
        t.check(snapB.projectId == "studio_wf_b", "snapshot B project_id=" & snapB.projectId)
        t.check("Parallel pricing" in jsonStr(snapB.raw, "objective"), "snapshot B wrong objective")
        t.check(snapB.steps.len >= 1, "snapshot B missing expected steps")
        if snapB.steps.len > 0:
          t.check(jsonStr(snapB.steps[0], "id") == "tax_rules",
            "snapshot B step contaminated with studio_wf_a step: " & jsonStr(snapB.steps[0], "id"))
      except CatchableError as exc:
        t.check(false, "GET /api/snapshot?project_id=studio_wf_b failed: " & exc.msg)
      discard snapAOk
      discard snapBOk

      # 5. Parallel multi-workflow execution: pause_after_step on studio_wf_a & run on studio_wf_b concurrently
      let pauseStepA = sess.postCommand(
        "pause_after_step", "cmd-t4st-pause-step-a",
        projectId = some("studio_wf_a"),
        pauseAfterStep = true,
        maxSteps = some(1),
      )
      let runB = sess.postCommand(
        "run", "cmd-t4st-run-b",
        projectId = some("studio_wf_b"),
      )
      t.check(pauseStepA.status in [200, 202], "pause_after_step A status=" & $pauseStepA.status)
      t.check(runB.status in [200, 202], "run B status=" & $runB.status)

      if pauseStepA.status == 202:
        try:
          let donePauseA = sess.waitCommandDone("cmd-t4st-pause-step-a", timeoutS = 45.0, projectId = some("studio_wf_a"))
          t.check(jsonBool(donePauseA, "ok") and jsonStr(donePauseA, "verdict") == "paused_after_step",
            "pause_after_step A verdict=" & jsonStr(donePauseA, "verdict"))
        except CatchableError as exc:
          t.check(false, "waitCommandDone pause_after_step A failed: " & exc.msg)
      elif pauseStepA.status == 200:
        t.check(pauseStepA.jsonData.isSome, "pause_after_step A returned non-JSON on HTTP 200: " & pauseStepA.bodyText)
        if pauseStepA.jsonData.isSome:
          let donePauseA = pauseStepA.jsonData.get()
          t.check(jsonBool(donePauseA, "ok") and jsonStr(donePauseA, "verdict") == "paused_after_step",
            "pause_after_step A HTTP 200 verdict=" & jsonStr(donePauseA, "verdict"))

      if runB.status == 202:
        try:
          let doneB = sess.waitCommandDone("cmd-t4st-run-b", timeoutS = 45.0, projectId = some("studio_wf_b"))
          t.check(jsonBool(doneB, "ok") and jsonStr(doneB, "verdict") == "done",
            "parallel run B verdict=" & jsonStr(doneB, "verdict"))
        except CatchableError as exc:
          t.check(false, "waitCommandDone run B failed: " & exc.msg)
      elif runB.status == 200:
        t.check(runB.jsonData.isSome, "parallel run B returned non-JSON on HTTP 200: " & runB.bodyText)
        if runB.jsonData.isSome:
          let doneB = runB.jsonData.get()
          t.check(jsonBool(doneB, "ok") and jsonStr(doneB, "verdict") == "done",
            "parallel run B HTTP 200 verdict=" & jsonStr(doneB, "verdict"))

      # 6. revise_plan -> pause -> resume on studio_wf_a
      let revA = sess.postCommand(
        "revise_plan", "cmd-t4st-rev-a",
        projectId = some("studio_wf_a"),
        expectedPlanVersion = some(1),
        refinement = some("Enable tax validation in ingest_parser"),
      )
      t.check(revA.status == 200, "revise_plan studio_wf_a status=" & $revA.status)

      let pauseA = sess.postCommand(
        "pause", "cmd-t4st-pause-a",
        projectId = some("studio_wf_a"),
      )
      t.check(pauseA.status == 200, "pause studio_wf_a expected 200, got " & $pauseA.status)
      t.check(pauseA.jsonData.isSome, "pause studio_wf_a returned non-JSON: " & pauseA.bodyText)
      if pauseA.jsonData.isSome:
        t.check(jsonStr(pauseA.jsonData.get(), "verdict") == "paused",
          "pause studio_wf_a verdict=" & jsonStr(pauseA.jsonData.get(), "verdict"))

      let resA = sess.postCommand("resume", "cmd-t4st-res-a", projectId = some("studio_wf_a"))
      t.check(resA.status in [200, 202], "resume studio_wf_a status=" & $resA.status)
      if resA.status == 202:
        try:
          let doneA = sess.waitCommandDone("cmd-t4st-res-a", timeoutS = 45.0, projectId = some("studio_wf_a"))
          t.check(jsonBool(doneA, "ok") and jsonStr(doneA, "verdict") == "done",
            "resume A verdict=" & jsonStr(doneA, "verdict"))
        except CatchableError as exc:
          t.check(false, "waitCommandDone resume A failed: " & exc.msg)
      elif resA.status == 200:
        t.check(resA.jsonData.isSome, "resume A returned non-JSON on HTTP 200: " & resA.bodyText)
        if resA.jsonData.isSome:
          let doneA = resA.jsonData.get()
          t.check(jsonBool(doneA, "ok") and jsonStr(doneA, "verdict") == "done",
            "resume A HTTP 200 verdict=" & jsonStr(doneA, "verdict"))

      # 7. studio_wf_c: create_project -> ask_plan -> confirm_response (pre-abort) -> reassign_step (pre-abort) -> abort -> post-abort reassign_step 409
      let createC = sess.postCommand(
        "create_project", "cmd-t4st-create-c",
        projectId = some("studio_wf_c"),
        objective = some("Auxiliary workflow for abort/reassign/confirm"),
      )
      t.check(createC.status in [200, 202], "create_project studio_wf_c status=" & $createC.status)
      let askC = sess.postCommand(
        "ask_plan", "cmd-t4st-ask-c",
        projectId = some("studio_wf_c"),
        objective = some("Auxiliary workflow for abort/reassign/confirm"),
      )
      t.check(askC.status == 200, "ask_plan studio_wf_c status=" & $askC.status)

      var cStepId = "aux_step_1"
      try:
        let snapC = sess.getSnapshot(projectId = some("studio_wf_c"))
        t.check(snapC.projectId == "studio_wf_c", "snapshot C project_id=" & snapC.projectId)
        let hasStepC = snapC.steps.len > 0 and jsonStr(snapC.steps[0], "id").len > 0
        t.check(hasStepC, "snapshot C missing expected step id")
        if hasStepC:
          cStepId = jsonStr(snapC.steps[0], "id")
      except CatchableError as exc:
        t.check(false, "GET /api/snapshot?project_id=studio_wf_c failed: " & exc.msg)

      let confC = sess.postCommand(
        "confirm_response", "cmd-t4st-conf-c",
        projectId = some("studio_wf_c"),
        stepId = some(cStepId),
        requestId = some("req-st-1"),
        toolName = some("write_file"),
        approved = some(true),
        reason = some("Approved in Studio E2E"),
      )
      t.check(confC.status == 200, "confirm_response pre-abort expected 200, got " & $confC.status & " body=" & confC.bodyText)
      t.check(confC.jsonData.isSome, "confirm_response pre-abort returned non-JSON: " & confC.bodyText)
      if confC.jsonData.isSome:
        t.check(jsonStr(confC.jsonData.get(), "verdict") == "confirmed",
          "confirm_response verdict=" & jsonStr(confC.jsonData.get(), "verdict"))

      let reassC = sess.postCommand(
        "reassign_step", "cmd-t4st-reass-c",
        projectId = some("studio_wf_c"),
        stepId = some(cStepId),
        role = some("implementer"),
        assignee = some("worker-2"),
      )
      t.check(reassC.status == 200, "reassign_step pre-abort expected 200, got " & $reassC.status & " body=" & reassC.bodyText)
      t.check(reassC.jsonData.isSome, "reassign_step pre-abort returned non-JSON: " & reassC.bodyText)
      if reassC.jsonData.isSome:
        t.check(jsonStr(reassC.jsonData.get(), "verdict") == "step_reassigned",
          "reassign_step verdict=" & jsonStr(reassC.jsonData.get(), "verdict"))

      let abortC = sess.postCommand(
        "abort", "cmd-t4st-abort-c",
        projectId = some("studio_wf_c"),
        reason = some("Operator abort check"),
      )
      t.check(abortC.status == 200, "abort expected 200, got " & $abortC.status & " body=" & abortC.bodyText)
      t.check(abortC.jsonData.isSome, "abort returned non-JSON: " & abortC.bodyText)
      if abortC.jsonData.isSome:
        t.check(jsonStr(abortC.jsonData.get(), "verdict") == "aborted",
          "abort verdict=" & jsonStr(abortC.jsonData.get(), "verdict"))

      let reassPostAbort = sess.postCommand(
        "reassign_step", "cmd-t4st-reass-post-abort-c",
        projectId = some("studio_wf_c"),
        stepId = some(cStepId),
        role = some("implementer"),
        assignee = some("worker-3"),
      )
      t.check(reassPostAbort.status == 409,
        "post-abort reassign_step expected 409, got " & $reassPostAbort.status & " body=" & reassPostAbort.bodyText)
      t.check(reassPostAbort.jsonData.isSome, "post-abort reassign_step returned non-JSON: " & reassPostAbort.bodyText)
      if reassPostAbort.jsonData.isSome:
        t.check(jsonStr(reassPostAbort.jsonData.get(), "verdict") == "aborted",
          "post-abort reassign_step verdict=" & jsonStr(reassPostAbort.jsonData.get(), "verdict"))

      # 8. /api/source traversal 404 + positive /api/source on studio_wf_a & studio_wf_b + pure projection & telemetry
      let trav = sess.getSource("../../etc/passwd", "deadbeef", projectId = some("studio_wf_a"))
      t.check(trav.status == 404, "/api/source traversal expected 404, got " & $trav.status)

      try:
        let finalSnapA = sess.getSnapshot(projectId = some("studio_wf_a"))
        t.check(finalSnapA.lastVerdict == "done", "finalSnapA.lastVerdict expected done, got " & finalSnapA.lastVerdict)
        verifySnapshotProjection(t, finalSnapA, "studio_wf_a")
        verifyUsageAndCostProjection(t, finalSnapA, "studio_wf_a")

        var foundAcceptedStep = false
        for step in finalSnapA.steps:
          let stId = jsonStr(step, "id")
          let treeHash = jsonStr(step, "accepted_tree_hash")
          if stId.len > 0 and treeHash.len > 0:
            foundAcceptedStep = true
            let srcRes = sess.getSource(stId, treeHash, projectId = some("studio_wf_a"))
            t.check(srcRes.status == 200,
              "positive GET /api/source failed: status=" & $srcRes.status & " body=" & srcRes.bodyText)
            t.check(srcRes.jsonData.isSome, "positive GET /api/source returned non-JSON: " & srcRes.bodyText)
            if srcRes.jsonData.isSome:
              t.check(jsonStr(srcRes.jsonData.get(), "text").len > 0,
                "positive GET /api/source returned empty text")
            break
        t.check(foundAcceptedStep, "studio_wf_a had no step with accepted_tree_hash for /api/source check")
      except CatchableError as exc:
        t.check(false, "final snapshot studio_wf_a failed: " & exc.msg)

      try:
        let finalSnapB = sess.getSnapshot(projectId = some("studio_wf_b"))
        t.check(finalSnapB.lastVerdict == "done", "finalSnapB.lastVerdict expected done, got " & finalSnapB.lastVerdict)
        t.check(finalSnapB.steps.len >= 1, "finalSnapB missing expected steps")
        verifySnapshotProjection(t, finalSnapB, "studio_wf_b")
        verifyUsageAndCostProjection(t, finalSnapB, "studio_wf_b")
      except CatchableError as exc:
        t.check(false, "final snapshot studio_wf_b failed: " & exc.msg)

      # 9. Optional headless browser check (never skips/fails if absent)
      if ctx.hasHeadlessBrowser:
        details["browser_dom_verified"] = %"skipped_browser_driver_unwired"
      else:
        details["browser_dom_verified"] = %"skipped_browser_absent"
  except StudioCrashError as exc:
    t.check(false, "StudioCrashError (segfault=" & $exc.isSegfault & "): " & exc.msg)
  except CatchableError as exc:
    t.check(false, "Studio exception: " & exc.msg)
  finally:
    discard sess.stop()
    mockSrv.destroy()

  t.check(not sess.crashed, "Studio session crashed")
  if ctx.ledgerPath.isSome:
    t.check(not fileExists(ctx.ledgerPath.get()), "offline test unexpectedly created real-API budget ledger")
  trackerToOutcome(ctx, t, details = details)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
