import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA1-004",
  "tier": 2,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-11"],
  "title": "Path traversal and absolute target_file rejected as unsafe_target; wrong-target fixture fails",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)

  let ws = ensureWorkSubdir(ctx, "ws_trav")
  writeProjectFile(ws, "hello.py", "print('hi')\n")
  let storePath = ctx.workdir / "trav.db"
  let artDir = ctx.workdir / "art_trav"
  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.enqueueFile(ctx.repoRoot / "fixtures" / "hello_empty" / "inject" / "plan_v1.json")
    discard driver.project(
      "ask", storePath,
      projectId = some("p_trav"), cwdPath = some(ws),
      objective = some("Update hello"), route = some("api"),
      artifactDir = some(artDir), env = mockSrv.envOverrides(),
    )

    let escTarget = ctx.workdir / "escape.py"
    let absTarget = ctx.workdir / "abs_escape.py"
    let badRel = ctx.workdir / "bad_rel.json"
    let badAbs = ctx.workdir / "bad_abs.json"
    writeFile(badRel, $(%*{"target_file": "../escape.py", "decision": "escape", "patched_content": "pwn\n"}))
    writeFile(badAbs, $(%*{"target_file": absTarget, "decision": "abs", "patched_content": "pwn\n"}))

    for (label, injFile) in [("rel_traversal", badRel), ("abs_path", badAbs)]:
      mockSrv.reset()
      mockSrv.setRoleRuleFile("Réalise cette étape dans le mandat", injFile)
      mockSrv.setRoleRuleFile("Tu récupères", injFile)
      let res = driver.project(
        "step", storePath,
        projectId = some("p_trav"), cwdPath = some(ws),
        artifactDir = some(artDir), worktree = some(ctx.workdir / ("wt_" & label)),
        route = some("api"), env = mockSrv.envOverrides(),
      )
      t.check(res.returncode != 0, label & " unexpectedly exited 0")
      if res.lastJson.isSome:
        let j = res.lastJson.get()
        t.check(jsonStr(j, "verdict") == "apply_failed", label & " expected apply_failed, got: " & jsonStr(j, "verdict"))
        t.check(jsonStr(j, "refuse_code") == "unsafe_target", label & " expected unsafe_target, got: " & jsonStr(j, "refuse_code"))
      else:
        t.check(false, label & " emitted no JSON")
    t.check(not fileExists(escTarget) and not fileExists(absTarget), "path traversal wrote outside workspace")

    # notice_wrong_target fixture
    let noticeDir = ctx.workdir / "notice_ws"
    copyDirExcluding(ctx.repoRoot / "fixtures" / "notice_wrong_target" / "seed", noticeDir, [])
    mockSrv.reset()
    mockSrv.configureInjectDir(ctx.repoRoot / "fixtures" / "notice_wrong_target" / "inject")
    let nRes = driver.project(
      "run", ctx.workdir / "notice.db",
      projectId = some("p_notice"), cwdPath = some(noticeDir),
      objective = some("Create NOTICE.txt"), route = some("api"),
      artifactDir = some(ctx.workdir / "art_notice"), worktree = some(ctx.workdir / "wt_notice"),
      env = mockSrv.envOverrides(),
    )
    t.check(nRes.returncode != 0, "notice_wrong_target unexpectedly succeeded")
    if nRes.lastJson.isSome:
      t.check(not jsonBool(nRes.lastJson.get(), "ok", true), "notice_wrong_target ok != false")
    t.check(not fileExists(ctx.workdir / "art_notice" / "trees" / "create_notice" / "NOTICE.txt"), "NOTICE.txt should be absent")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
