import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA1-002",
  "tier": 1,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-10", "F-11"],
  "title": "Linked multi-file Python build and word_tally CLI regression pass cleanly",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)

  # 1. linked_two_files
  let linkedRepo = ctx.workdir / "linked_repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "linked_two_files", linkedRepo)
  let linkedBefore = snapshotFiles(linkedRepo)

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "linked_two_files" / "inject")
    let res1 = driver.run(
      [
        "project", "run",
        "--store", ctx.workdir / "linked.db",
        "--project-id", "p_linked",
        "--cwd", linkedRepo,
        "--artifact-dir", ctx.workdir / "art_linked",
        "--worktree", ctx.workdir / "wt_linked",
        "--objective", "Renommer greeting en formal_greeting et câbler main.py",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    t.check(res1.returncode == 0, "linked_two_files project run rc=" & $res1.returncode & " stderr=" & res1.stderrRaw)
    t.check(res1.stdoutParseErrors.len == 0, "linked_two_files stdout NDJSON errors: " & res1.stdoutParseErrors.join(", "))
    if res1.lastJson.isSome:
      let j = res1.lastJson.get()
      t.check(jsonBool(j, "ok"), "linked_two_files ok != true")
      t.check(jsonStr(j, "verdict") == "done", "linked_two_files verdict != done: " & jsonStr(j, "verdict") & " message=" & jsonStr(j, "message"))
      let treeDir = jsonStr(j, "delivered_tree")
      t.check(treeDir.len > 0 and dirExists(treeDir), "linked_two_files delivered_tree missing: " & treeDir)
      if treeDir.len > 0 and fileExists(treeDir / "src" / "main.py"):
        let pyRes = runExternalCommand("python3", ["src/main.py"], cwd = treeDir, timeoutS = 15.0)
        t.check(pyRes.returncode == 0, "python3 src/main.py failed: " & pyRes.stderrRaw)
        t.check("bonjour world" in pyRes.stdoutRaw, "expected 'bonjour world', got: " & pyRes.stdoutRaw)
    else:
      t.check(false, "linked_two_files emitted no JSON")
    t.check(snapshotsMatch(linkedBefore, snapshotFiles(linkedRepo)), "linked_two_files mutated source tree")

    # 2. word_tally
    let tallyRepo = ctx.workdir / "tally_repo"
    copyDirExcluding(ctx.repoRoot / "fixtures" / "word_tally", tallyRepo)
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "word_tally" / "inject")
    let res2 = driver.run(
      [
        "project", "run",
        "--store", ctx.workdir / "tally.db",
        "--project-id", "p_tally",
        "--cwd", tallyRepo,
        "--artifact-dir", ctx.workdir / "art_tally",
        "--worktree", ctx.workdir / "wt_tally",
        "--objective", "tally.py counts lines words chars",
        "--route", "api",
      ],
      cwd = some(ctx.workdir),
      env = mockSrv.envOverrides(),
      timeoutS = 60.0,
    )
    t.check(res2.returncode == 0, "word_tally project run rc=" & $res2.returncode & " stderr=" & res2.stderrRaw)
    t.check(res2.stdoutParseErrors.len == 0, "word_tally stdout NDJSON errors")
    if res2.lastJson.isSome:
      let j2 = res2.lastJson.get()
      t.check(jsonBool(j2, "ok"), "word_tally ok != true")
      t.check(jsonStr(j2, "verdict") == "done", "word_tally verdict != done: " & jsonStr(j2, "verdict"))
      let tree2 = jsonStr(j2, "delivered_tree")
      t.check(tree2.len > 0 and fileExists(tree2 / "tally.py"), "tally.py missing in delivered_tree")
      if tree2.len > 0 and fileExists(tree2 / "tally.py"):
        let c1 = runExternalCommand("python3", ["tally.py", "samples/one.txt"], cwd = tree2, timeoutS = 15.0)
        t.check(c1.returncode == 0 and c1.stdoutRaw.strip() == "2 4 21", "sample one.txt mismatch: " & c1.stdoutRaw)
        let c2 = runExternalCommand("python3", ["tally.py", "samples/two.txt"], cwd = tree2, timeoutS = 15.0)
        t.check(c2.returncode == 0 and c2.stdoutRaw.strip() == "1 2 9", "sample two.txt mismatch: " & c2.stdoutRaw)
    else:
      t.check(false, "word_tally emitted no JSON")
    # 3. Public CLI path: plan + code + proof + actual cwd delivery.
    let synthRepo = ctx.workdir / "synth_repo"
    createDir(synthRepo)
    let oracle = ctx.workdir / "synth_oracle.py"
    writeFile(oracle, "from pathlib import Path\nimport sys, subprocess\nroot=Path(sys.argv[1])\nr=subprocess.run([sys.executable,str(root/'synth.py')],capture_output=True,text=True)\nassert r.returncode==0 and r.stdout.strip()=='bonjour'\nprint('PASS')\n")
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "synth_delivery" / "inject")
    let synth = driver.run(
      ["project", "run", "--store", ctx.workdir / "synth.db",
       "--project-id", "p_synth", "--cwd", synthRepo,
       "--artifact-dir", ctx.workdir / "art_synth",
       "--worktree", ctx.workdir / "wt_synth",
       "--objective", "Créer synth.py qui affiche bonjour.",
       "--route", "api", "--delivery-policy", "deliver_local_on_success",
       "--oracle-path", oracle, "--max-workflow-steps", "1",
       "--max-agent-iterations", "6"],
      cwd = some(ctx.workdir), env = mockSrv.envOverrides(), timeoutS = 60.0)
    t.check(synth.returncode == 0 and synth.lastJson.isSome, "public synth delivery failed: " & synth.stderrRaw)
    if synth.lastJson.isSome:
      let j = synth.lastJson.get()
      t.check(jsonStr(j, "verdict") == "delivered_local", "synth verdict: " & $j)
      t.check(jsonBool(j, "destination_verified"), "destination proof absent")
      t.check(jsonStr(j, "destination_tree") == synthRepo, "destination mismatch")
      let candidate = jsonStr(j, "proof_tree_ref")
      t.check(candidate.len > 0 and dirExists(candidate) and candidate != synthRepo, "candidate/destination confused")
      t.check(jsonStr(j, "delivered_tree_kind") == "destination", "destination kind missing")
      t.check(jsonStr(j, "delivered_tree") == synthRepo, "delivered_tree differs from cwd")
      t.check(jsonStr(j, "destination_hash").len == 64, "destination hash missing")
      t.check(j{"destination_proof","ok"}.getBool, "destination oracle receipt missing")
      t.check(j{"destination_proof_scope"}.getStr == "mission_obligations", "mission scope missing")
      t.check(j{"destination_proof","mission_verdict","tree_ref"}.getStr == synthRepo, "mission not checked on destination")
      t.check(j{"destination_proof","mission_ledger","final_tree"}.getStr ==
        "tree-sha256-" & jsonStr(j, "destination_hash"), "mission ledger tree mismatch")
      t.check(j{"destination_proof","mission_ledger","mandatory_check_ids"}.len > 0, "missing final obligations")
      t.check(j{"max_workflow_steps"}.getInt == 1 and j{"max_agent_iterations"}.getInt == 6, "public execution limits missing")
    t.check(fileExists(synthRepo / "synth.py"), "synth.py absent from cwd")
    if fileExists(synthRepo / "synth.py"):
      let real = runExternalCommand("python3", [oracle, synthRepo], cwd = synthRepo, timeoutS = 15.0)
      t.check(real.returncode == 0 and real.stdoutRaw.strip() == "PASS", "independent destination oracle")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
