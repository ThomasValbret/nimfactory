import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA4-003",
  "tier": 1,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-08", "F-17"],
  "title": "Cross-surface command_id idempotency across Studio HTTP and CLI project revise (zero rebill)",
  "mode": "requires_studio",
  "requires_toolchains": ["nim", "gcc"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  let cliOpt = resolveCli(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let repo = ctx.workdir / "demo_repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", repo)
  let store = ctx.workdir / "cross_idem.db"
  let artDir = ensureWorkSubdir(ctx, "art")
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(injDir)
    let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
    try:
      discard sess.start(
        store = store,
        projectId = "p_cross",
        cwd = some(repo),
        route = "api",
        artifactDir = some(artDir),
        objective = "Export CSV",
        extraEnv = mockSrv.envOverrides(),
        startupTimeoutS = 15.0,
      )
      try:
        let askRes = sess.postCommand("ask_plan", "cmd-ask-1", objective = some("Export CSV"))
        t.check(askRes.status == 200, "ask_plan HTTP " & $askRes.status)

        let rev1 = sess.postCommand(
          "revise_plan", "cmd-idem-1",
          expectedPlanVersion = some(1),
          refinement = some("Quoted CSV"),
        )
        t.check(rev1.status == 200, "first revise_plan HTTP " & $rev1.status)
        if rev1.jsonData.isSome:
          t.check(jsonInt(rev1.jsonData.get(), "to_version") == 2, "first revise to_version != 2")

        let revReplayHttp = sess.postCommand(
          "revise_plan", "cmd-idem-1",
          expectedPlanVersion = some(1),
          refinement = some("Quoted CSV"),
        )
        t.check(revReplayHttp.status == 200, "HTTP replay expected 200, got " & $revReplayHttp.status)
        if revReplayHttp.jsonData.isSome:
          let jh = revReplayHttp.jsonData.get()
          t.check(jsonBool(jh, "replayed"), "HTTP replay replayed != true")
          t.check(jsonInt(jh, "new_provider_calls", -1) == 0, "HTTP replay new_provider_calls != 0")
          t.check(jsonInt(jh, "new_api_calls", -1) == 0, "HTTP replay new_api_calls != 0")
          t.check(jsonInt(jh, "to_version") == 2, "HTTP replay to_version != 2")
      except StudioCrashError as exc:
        t.check(false, "StudioCrashError: " & exc.msg)
      except CatchableError as exc:
        t.check(false, "Studio error: " & exc.msg)
      finally:
        discard sess.stop()
    except CatchableError as exc:
      t.check(false, "Studio start error: " & exc.msg)

    let revReplayCli = driver.project(
      "revise", store,
      projectId = some("p_cross"), cwdPath = some(repo),
      refinement = some("Quoted CSV"), route = some("api"),
      commandId = some("cmd-idem-1"), expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(revReplayCli.returncode == 0, "CLI replay failed rc=" & $revReplayCli.returncode)
    if revReplayCli.lastJson.isSome:
      let jc = revReplayCli.lastJson.get()
      t.check(jsonBool(jc, "replayed"), "CLI replay replayed != true")
      t.check(jsonInt(jc, "new_provider_calls", -1) == 0, "CLI replay new_provider_calls != 0")
      t.check(jsonInt(jc, "new_api_calls", -1) == 0, "CLI replay new_api_calls != 0")
      t.check(jsonInt(jc, "to_version") == 2, "CLI replay to_version != 2")
    else:
      t.check(false, "CLI replay emitted no JSON")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
