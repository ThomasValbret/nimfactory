import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA2-005",
  "tier": 4,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-05", "F-06", "F-09", "F-12"],
  "title": "Workload T4-05: Frozen Regression Corpora (demo_tasks_cli, neg, loan_notebook) & T1/T2/T3 Witnesses",
  "mode": "requires_binary",
  "requires_toolchains": ["python3", "nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 180,
  "description": "Copies frozen regression corpora into ctx.workdir, verifies demo_tasks_cli CSV+list, demo_tasks_cli_neg failure, loan_notebook persistence oracle, and opaque-box T1/T2/T3 witnesses."
}
"""

proc runLoanOracleWithStartupRetry(
    scriptPath: string;
    cwd: string;
    baseEnv: Table[string, string];
    timeoutS: float64;
): CliResult =
  var env = baseEnv
  env["LOAN_PORT"] = $allocateFreePort("127.0.0.1")
  result = runExternalCommand("python3", [scriptPath], cwd = cwd, env = env, timeoutS = timeoutS)
  if result.returncode != 0 and "server failed to start" in (result.stdoutRaw & result.stderrRaw):
    let pidFile = env.getOrDefault("LOAN_PID", "")
    if pidFile.len > 0 and fileExists(pidFile):
      removeFile(pidFile)
    env["LOAN_PORT"] = $allocateFreePort("127.0.0.1")
    result = runExternalCommand("python3", [scriptPath], cwd = cwd, env = env, timeoutS = timeoutS)

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  var telRecords: seq[TelemetryRecord] = @[]

  # 1. demo_tasks_cli positive regression (copied into ctx.workdir)
  let mockSrv = newMockLlmServer().start()
  let demoWs = ensureWorkSubdir(ctx, "demo_tasks_cli")
  let loanWs = ensureWorkSubdir(ctx, "loan_notebook")
  try:
    copyTreeRec(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoWs)
    mockSrv.configureInjectDir(demoWs / "inject")
    let demoRun = driver.run(
      [
        "project", "run",
        "--store", ctx.workdir / "demo.sqlite",
        "--project-id", "demo_tasks_cli",
        "--cwd", demoWs,
        "--artifact-dir", ensureWorkSubdir(ctx, "demo_art"),
        "--worktree", ensureWorkSubdir(ctx, "demo_wt"),
        "--objective", "Je veux pouvoir exporter mes tâches.",
        "--refinement", "Je veux du CSV sur la sortie standard et je veux garder l'affichage actuel par défaut.",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(demoRun))
    t.check(not demoRun.crashed, "demo_tasks_cli crashed")
    t.check(demoRun.stdoutParseErrors.len == 0, "demo_tasks_cli invalid NDJSON")
    t.check(demoRun.returncode == 0, "demo_tasks_cli failed: rc=" & $demoRun.returncode)
    t.check(demoRun.lastJson.isSome, "demo_tasks_cli emitted no JSON")
    if demoRun.lastJson.isSome:
      let dj = demoRun.lastJson.get()
      t.check(jsonBool(dj, "ok") and jsonStr(dj, "verdict") == "done",
        "demo_tasks_cli verdict=" & jsonStr(dj, "verdict"))
      let tree = jsonStr(dj, "delivered_tree")
      t.check(tree.len > 0 and dirExists(tree), "demo_tasks_cli missing delivered_tree: " & tree)
      if tree.len > 0 and dirExists(tree):
        let comp = runExternalCommand(
          "nim",
          ["c", "--hints:off", "--warnings:off", "--nimcache:" & (ctx.workdir / "nc_demo"), "-o:" & (ctx.workdir / "demo_bin"), "src/demo_tasks.nim"],
          cwd = tree, timeoutS = 30.0,
        )
        t.check(comp.returncode == 0, "delivered demo_tasks failed to compile: " & comp.stderrRaw)
        if comp.returncode == 0:
          let defOut = runExternalCommand(ctx.workdir / "demo_bin", [], cwd = tree, timeoutS = 10.0)
          t.check(defOut.returncode == 0 and defOut.stdoutRaw.strip().len > 0, "default list output empty")
          let csvOut = runExternalCommand(ctx.workdir / "demo_bin", ["export-csv"], cwd = tree, timeoutS = 10.0)
          t.check(csvOut.returncode == 0 and "\"Appeler Alice, Bob\"" in csvOut.stdoutRaw,
            "export-csv missing quoted comma field: " & csvOut.stdoutRaw)

    # 2. demo_tasks_cli_neg negative regression
    let negWs = ensureWorkSubdir(ctx, "demo_tasks_cli_neg")
    copyTreeRec(ctx.repoRoot / "fixtures" / "demo_tasks_cli_neg", negWs)
    mockSrv.reset()
    mockSrv.configureInjectDir(negWs / "inject")
    let negRun = driver.run(
      [
        "project", "run",
        "--store", ctx.workdir / "demo_neg.sqlite",
        "--project-id", "demo_tasks_cli_neg",
        "--cwd", negWs,
        "--artifact-dir", ensureWorkSubdir(ctx, "neg_art"),
        "--worktree", ensureWorkSubdir(ctx, "neg_wt"),
        "--objective", "Exporter les tâches.",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 45.0,
    )
    telRecords.add(telemetryFromCli(negRun))
    t.check(not negRun.crashed, "demo_tasks_cli_neg crashed")
    t.check(negRun.stdoutParseErrors.len == 0, "demo_tasks_cli_neg invalid NDJSON")
    t.check(negRun.returncode != 0, "demo_tasks_cli_neg unexpectedly exited 0")
    t.check(negRun.lastJson.isSome, "demo_tasks_cli_neg emitted no JSON")
    if negRun.lastJson.isSome:
      t.check(jsonStr(negRun.lastJson.get(), "verdict") != "done", "demo_tasks_cli_neg falsely marked done")

    # 3. loan_notebook regression + out-of-tree verify_studio_change.py persistence oracle
    copyTreeRec(ctx.repoRoot / "fixtures" / "loan_notebook", loanWs)
    mockSrv.reset()
    mockSrv.configureInjectDir(loanWs / "builder" / "inject")
    let loanRun = driver.run(
      [
        "project", "run",
        "--store", ctx.workdir / "loan.sqlite",
        "--project-id", "loan_notebook",
        "--cwd", loanWs,
        "--artifact-dir", ensureWorkSubdir(ctx, "loan_art"),
        "--worktree", ensureWorkSubdir(ctx, "loan_wt"),
        "--objective", "Permettre la restitution d'un prêt avec persistance SQLite.",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    telRecords.add(telemetryFromCli(loanRun))
    t.check(not loanRun.crashed, "loan_notebook crashed")
    t.check(loanRun.stdoutParseErrors.len == 0, "loan_notebook invalid NDJSON")
    t.check(loanRun.returncode == 0, "loan_notebook failed: rc=" & $loanRun.returncode)
    t.check(loanRun.lastJson.isSome, "loan_notebook emitted no JSON")
    if loanRun.lastJson.isSome:
      let lj = loanRun.lastJson.get()
      t.check(jsonBool(lj, "ok") and jsonStr(lj, "verdict") == "done",
        "loan_notebook verdict=" & jsonStr(lj, "verdict"))
      let loanTree = jsonStr(lj, "delivered_tree")
      t.check(loanTree.len > 0 and fileExists(loanTree / "skeleton" / "app.py"),
        "loan_notebook delivered_tree missing skeleton/app.py: " & loanTree)
      if loanTree.len > 0 and fileExists(loanTree / "skeleton" / "app.py"):
        var oEnv = initTable[string, string]()
        oEnv["LOAN_ORACLE_MODE"] = "full"
        oEnv["LOAN_APP_BEFORE"] = loanWs / "skeleton" / "app.py"
        oEnv["LOAN_APP_AFTER"] = loanTree / "skeleton" / "app.py"
        oEnv["LOAN_DB"] = ctx.workdir / "loan_oracle.sqlite"
        oEnv["LOAN_PID"] = ctx.workdir / "loan_oracle.pid"
        let oracleOut = runLoanOracleWithStartupRetry(
          loanWs / "oracle" / "verify_studio_change.py",
          ctx.workdir, oEnv, 30.0,
        )
        t.check(oracleOut.returncode == 0, "loan_notebook oracle failed: " & oracleOut.stdoutRaw & " " & oracleOut.stderrRaw)

    # 4. Opaque-box T1, T2, T3 witness checks
    # T1: comment-only edit must NOT pass
    let t1Ws = ensureWorkSubdir(ctx, "wit_t1")
    copyTreeRec(ctx.repoRoot / "fixtures" / "demo_tasks_cli", t1Ws)
    mockSrv.reset()
    mockSrv.enqueueFile(t1Ws / "inject" / "plan_v1.json")
    mockSrv.enqueueFile(t1Ws / "inject" / "plan_v2.json")
    mockSrv.enqueueFile(t1Ws / "inject" / "step_comment_only.json")
    let t1Ask = driver.run(
      [
        "project", "ask", "--store", ctx.workdir / "t1.sqlite", "--project-id", "wit_t1",
        "--cwd", t1Ws, "--objective", "Export CSV", "--route", "api",
      ],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0,
    )
    t.check(not t1Ask.crashed, "T1 ask crashed")
    t.check(t1Ask.stdoutParseErrors.len == 0, "T1 ask invalid NDJSON")
    t.check(t1Ask.returncode == 0, "T1 ask failed")
    let t1Rev = driver.run(
      [
        "project", "revise", "--store", ctx.workdir / "t1.sqlite", "--project-id", "wit_t1",
        "--cwd", t1Ws, "--refinement", "Quoted CSV", "--expected-plan-version", "1",
        "--route", "api",
      ],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0,
    )
    t.check(not t1Rev.crashed, "T1 revise crashed")
    t.check(t1Rev.stdoutParseErrors.len == 0, "T1 revise invalid NDJSON")
    t.check(t1Rev.returncode == 0, "T1 revise failed")
    let t1Step = driver.run(
      [
        "project", "step", "--store", ctx.workdir / "t1.sqlite", "--project-id", "wit_t1",
        "--cwd", t1Ws, "--worktree", ensureWorkSubdir(ctx, "t1_wt"),
        "--route", "api",
      ],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0,
    )
    t.check(not t1Step.crashed, "Witness T1: comment-only step crashed")
    t.check(t1Step.stdoutParseErrors.len == 0, "Witness T1: invalid NDJSON")
    t.check(t1Step.returncode != 0, "Witness T1: comment-only step unexpectedly succeeded")
    t.check(t1Step.lastJson.isSome, "Witness T1: comment-only step emitted no JSON")
    if t1Step.lastJson.isSome:
      let j = t1Step.lastJson.get()
      t.check(not jsonBool(j, "ok", true), "Witness T1: comment-only step reported ok=true")
      let t1Verdict = jsonStr(j, "verdict")
      t.check(t1Verdict in ["verify_failed", "apply_failed", "blocked"],
        "Witness T1: unexpected verdict=" & t1Verdict)
      t.check(jsonStr(j, "accepted_tree_hash").len == 0,
        "Witness T1: comment-only step emitted accepted_tree_hash")

    # T2: HTTP 200 without DB persistence effect must fail loan_notebook oracle
    let t2Tree = ensureWorkSubdir(ctx, "wit_t2_tree")
    copyTreeRec(loanWs / "skeleton", t2Tree / "skeleton")
    let skCode = readFile(t2Tree / "skeleton" / "app.py")
    let needle = "        self._json(404, {\"ok\": False, \"message\": \"not found\"})"
    let pos = skCode.rfind(needle)
    t.check(pos >= 0, "Witness T2: expected 404 needle not found in skeleton/app.py")
    if pos >= 0:
      let noopPatch =
        "        if path.startswith(\"/loans/\") and path.endswith(\"/return\"):\n" &
        "            self._json(200, {\"ok\": True, \"noop\": True}); return\n"
      let patched = skCode[0 ..< pos] & noopPatch & skCode[pos .. ^1]
      t.check(patched != skCode, "Witness T2: skeleton patch did not modify app.py")
      writeFile(t2Tree / "skeleton" / "app.py", patched)
    var t2Env = initTable[string, string]()
    t2Env["LOAN_ORACLE_MODE"] = "adapter"
    t2Env["LOAN_APP_AFTER"] = t2Tree / "skeleton" / "app.py"
    t2Env["LOAN_DB"] = ctx.workdir / "t2_oracle.sqlite"
    t2Env["LOAN_PID"] = ctx.workdir / "t2_oracle.pid"
    let t2Oracle = runLoanOracleWithStartupRetry(
      loanWs / "oracle" / "verify_studio_change.py",
      ctx.workdir, t2Env, 20.0,
    )
    t.check(t2Oracle.returncode != 0, "Witness T2: HTTP 200 without SQLite persistence falsely passed oracle")
    var markPassed = false
    var persistFailed = false
    try:
      let oj = parseJson(t2Oracle.stdoutRaw)
      if oj.kind == JObject and oj.hasKey("controls") and oj["controls"].kind == JArray:
        for ctrl in oj["controls"].elems:
          let cname = jsonStr(ctrl, "name")
          let cstatus = jsonStr(ctrl, "status")
          if cname == "mark_returned_effect" and cstatus == "passed":
            markPassed = true
          elif cname == "persistence_after_restart" and cstatus == "failed":
            persistFailed = true
    except CatchableError as exc:
      t.check(false, "Witness T2: failed to parse oracle JSON: " & exc.msg)
    t.check(markPassed, "Witness T2: expected mark_returned_effect == passed, got: " & t2Oracle.stdoutRaw)
    t.check(persistFailed, "Witness T2: expected persistence_after_restart == failed, got: " & t2Oracle.stdoutRaw)

    # T3: Incomplete / blocked graph or unrun project cannot transition to verdict=done
    mockSrv.reset()
    mockSrv.enqueueFile(demoWs / "inject" / "plan_v1.json")
    let t3Ask = driver.run(
      [
        "project", "ask", "--store", ctx.workdir / "t3.sqlite", "--project-id", "wit_t3",
        "--cwd", demoWs, "--objective", "Export CSV", "--route", "api",
      ],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0,
    )
    t.check(not t3Ask.crashed, "T3 ask crashed")
    t.check(t3Ask.stdoutParseErrors.len == 0, "T3 ask invalid NDJSON")
    t.check(t3Ask.returncode == 0, "T3 ask failed")
    let t3Snap = driver.run(
      ["project", "snapshot", "--store", ctx.workdir / "t3.sqlite", "--project-id", "wit_t3"],
      cwd = some(ctx.workdir), timeoutS = 15.0,
    )
    t.check(not t3Snap.crashed, "T3 snapshot crashed")
    t.check(t3Snap.stdoutParseErrors.len == 0, "T3 snapshot invalid NDJSON")
    t.check(t3Snap.returncode == 0, "T3 snapshot failed: rc=" & $t3Snap.returncode)
    t.check(t3Snap.lastJson.isSome, "T3 snapshot emitted no JSON")
    if t3Snap.lastJson.isSome:
      let sj = t3Snap.lastJson.get()
      t.check(jsonStr(sj, "last_verdict") != "done",
        "Witness T3: unrun project marked done without executed checks or tree")
      t.check(jsonStr(sj, "accepted_tree_hash").len == 0,
        "Witness T3: unrun project emitted accepted_tree_hash")
      t.check(jsonStr(sj, "accepted_tree_ref").len == 0,
        "Witness T3: unrun project emitted accepted_tree_ref")

    # T3 blocked-dependency resume probe: project resume --execute on blocked mission cannot mark done
    let t3BlockedPlan = ctx.workdir / "t3_blocked_plan.json"
    writeFile(
      t3BlockedPlan,
      $(%*{
        "summary": "Blocked dependency plan for Witness T3",
        "hypothesis": "Step depends on missing dependency and cannot execute",
        "optional_question": "",
        "steps": [
          {
            "id": "step_blocked",
            "title": "Step blocked on unsatisfied dependency",
            "depends_on": ["missing_prereq"]
          }
        ],
        "mandate_sketch": {
          "goal": "Witness T3 blocked dependency probe",
          "constraints": ["Never mark done without satisfied deps and tree"],
          "files_likely": ["src/demo_tasks.nim"]
        }
      }),
    )
    let t3BlkStore = ctx.workdir / "t3_blk.sqlite"
    mockSrv.reset()
    mockSrv.enqueueFile(t3BlockedPlan)
    let t3BlkAsk = driver.run(
      [
        "project", "ask", "--store", t3BlkStore, "--project-id", "wit_t3_blk",
        "--cwd", demoWs, "--objective", "Blocked dependency witness",
        "--route", "api",
      ],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0,
    )
    t.check(not t3BlkAsk.crashed, "T3 blocked ask crashed")
    t.check(t3BlkAsk.stdoutParseErrors.len == 0, "T3 blocked ask invalid NDJSON")
    t.check(t3BlkAsk.returncode != 0, "T3 invalid plan unexpectedly admitted")
    t.check(t3BlkAsk.lastJson.isSome, "T3 invalid plan receipt missing")
    if t3BlkAsk.lastJson.isSome:
      let j = t3BlkAsk.lastJson.get()
      t.check(jsonStr(j, "verdict") == "plan_failed", "T3 expected plan_failed: " & $j)
      t.check("unknown dependency" in jsonStr(j, "message"), "T3 missing dependency diagnostic: " & $j)
      t.check(jsonStr(j, "accepted_tree_ref").len == 0 and jsonStr(j, "accepted_tree_hash").len == 0,
        "T3 invalid plan acquired proof")
    # Seed a separate historical-state witness: admit a valid plan through
    # the CLI first, then simulate a pre-P1.1 persisted missing dependency.
    # This is deliberately a journal fault-injection fixture, not a bypass
    # in the production planner or a weaker assertion on the public API.
    let legacyStore = ctx.workdir / "t3_legacy.sqlite"
    var legacyPlan = parseJson(readFile(t3BlockedPlan))
    legacyPlan["steps"][0]["depends_on"] = newJArray()
    let legacyPlanPath = ctx.workdir / "t3_legacy_plan.json"
    writeFile(legacyPlanPath, $legacyPlan)
    mockSrv.reset()
    mockSrv.enqueueFile(legacyPlanPath)
    let legacyAsk = driver.run(
      ["project", "ask", "--store", legacyStore, "--project-id", "wit_t3_legacy",
       "--cwd", demoWs, "--objective", "Historical blocked dependency witness", "--route", "api"],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0)
    t.check(legacyAsk.returncode == 0, "T3 legacy setup failed: " & legacyAsk.stdoutRaw & legacyAsk.stderrRaw)
    let inject = runExternalCommand("python3", ["-c", """
import json, sqlite3, sys
with sqlite3.connect(sys.argv[1]) as db:
    rows = db.execute("SELECT run_id,state_json FROM nf_runs").fetchall()
    matches = [(rid,json.loads(raw)) for rid,raw in rows if raw and json.loads(raw).get("project_id") == "wit_t3_legacy" and json.loads(raw).get("kind") == "project_mission"]
    assert len(matches) == 1, matches
    rid,doc = matches[0]
    assert len(doc["steps"]) == 1 and doc["steps"][0]["id"] == "step_blocked"
    doc["steps"][0]["depends_on"] = ["missing_prereq"]
    for plan in doc["plan_versions"]:
        for step in plan["steps"]:
            if step["id"] == "step_blocked":
                step["depends_on"] = ["missing_prereq"]
        for step in (plan.get("raw") or {}).get("steps", []):
            if step["id"] == "step_blocked":
                step["depends_on"] = ["missing_prereq"]
    db.execute("UPDATE nf_runs SET state_json=? WHERE run_id=?", (json.dumps(doc),rid))
print("LEGACY_DEPENDENCY_INJECTED")
""", legacyStore], cwd = ctx.workdir, timeoutS = 10.0)
    t.check(inject.returncode == 0 and "LEGACY_DEPENDENCY_INJECTED" in inject.stdoutRaw,
      "T3 legacy fault injection failed: " & inject.stdoutRaw & inject.stderrRaw)

    mockSrv.reset()
    mockSrv.configureInjectDir(demoWs / "inject")
    let t3BlkResume = driver.run(
      [
        "project", "resume", "--store", legacyStore, "--project-id", "wit_t3_legacy",
        "--cwd", demoWs, "--worktree", ensureWorkSubdir(ctx, "t3_blk_wt"),
        "--execute", "--route", "api",
      ],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 20.0,
    )
    t.check(not t3BlkResume.crashed, "T3 blocked resume crashed")
    t.check(t3BlkResume.stdoutParseErrors.len == 0, "T3 blocked resume invalid NDJSON")
    t.check(t3BlkResume.returncode != 0, "Witness T3: blocked project resume unexpectedly returned 0")
    t.check(t3BlkResume.lastJson.isSome, "T3 blocked resume emitted no JSON")
    if t3BlkResume.lastJson.isSome:
      let rj = t3BlkResume.lastJson.get()
      t.check(not jsonBool(rj, "ok", true), "Witness T3: blocked project resume reported ok=true")
      t.check(jsonStr(rj, "verdict") == "blocked", "Witness T3: expected blocked, got " & $rj)
      t.check(rj{"provider_calls_this_command"}.getInt(-1) == 0, "Witness T3: blocked resume spent provider calls")
      t.check(jsonStr(rj, "verdict") != "done",
        "Witness T3: blocked project resume marked done: " & jsonStr(rj, "verdict"))
      t.check(jsonStr(rj, "accepted_tree_hash").len == 0,
        "Witness T3: blocked project resume emitted accepted_tree_hash")
      t.check(jsonStr(rj, "accepted_tree_ref").len == 0,
        "Witness T3: blocked project resume emitted accepted_tree_ref")

    let t3BlkSnap = driver.run(
      ["project", "snapshot", "--store", legacyStore, "--project-id", "wit_t3_legacy"],
      cwd = some(ctx.workdir), timeoutS = 15.0,
    )
    t.check(not t3BlkSnap.crashed, "T3 blocked snapshot crashed")
    t.check(t3BlkSnap.stdoutParseErrors.len == 0, "T3 blocked snapshot invalid NDJSON")
    t.check(t3BlkSnap.returncode == 0, "T3 blocked snapshot failed: rc=" & $t3BlkSnap.returncode)
    t.check(t3BlkSnap.lastJson.isSome, "T3 blocked snapshot emitted no JSON")
    if t3BlkSnap.lastJson.isSome:
      let bsj = t3BlkSnap.lastJson.get()
      t.check(jsonStr(bsj, "last_verdict") != "done",
        "Witness T3: blocked snapshot marked done")
      t.check(jsonStr(bsj, "accepted_tree_hash").len == 0,
        "Witness T3: blocked snapshot emitted accepted_tree_hash")
      t.check(jsonStr(bsj, "accepted_tree_ref").len == 0,
        "Witness T3: blocked snapshot emitted accepted_tree_ref")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
