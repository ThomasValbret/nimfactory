import std/[json, options, os, osproc, posix, strtabs, tables, times]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA4-002",
  "tier": 2,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07"],
  "title": "Concurrent CLI project step and project run collide safely with already_running and zero provider calls",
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
  let cliBin = cliOpt.get()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let ws = ensureWorkSubdir(ctx, "hello_ws")
  let store = ctx.workdir / "conc.db"
  let artDir = ensureWorkSubdir(ctx, "art")
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(injDir)
    let askRes = driver.project(
      "ask", store,
      projectId = some("p_conc"), cwdPath = some(ws),
      objective = some("Créer hello.py qui affiche bonjour."),
      route = some("api"),
      artifactDir = some(artDir),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "ask failed")

    var env = newStringTable(modeCaseSensitive)
    for k, v in envPairs():
      env[k] = v
    for k, v in mockSrv.envOverrides().pairs:
      env[k] = v
    env["NF_PROJECT_STEP_PAUSE_MS"] = "2500"

    let bgProc = startProcess(
      cliBin,
      workingDir = ctx.workdir,
      args = [
        "project", "step",
        "--store", store,
        "--project-id", "p_conc",
        "--cwd", ws,
        "--artifact-dir", artDir,
        "--worktree", ctx.workdir / "wt_bg",
        "--route", "api",
      ],
      env = env,
      options = {poDaemon},
    )

    var sawRunning = false
    try:
      let deadline = epochTime() + 10.0
      while epochTime() < deadline:
        let snap = driver.project("snapshot", store, projectId = some("p_conc"))
        if snap.lastJson.isSome:
          let steps = snap.lastJson.get().getOrDefault("steps")
          if steps.kind == JArray and steps.len > 0 and jsonStr(steps[0], "status") == "running":
            sawRunning = true
            break
        sleep(50)
      t.check(sawRunning, "background step never reached running state")

      if sawRunning:
        let cStep = driver.project(
          "step", store,
          projectId = some("p_conc"), cwdPath = some(ws),
          artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_c1"),
          route = some("api"),
          env = mockSrv.envOverrides(),
        )
        t.check(cStep.returncode != 0, "concurrent step unexpectedly exited 0")
        if cStep.lastJson.isSome:
          let j1 = cStep.lastJson.get()
          t.check(jsonStr(j1, "verdict") == "already_running", "concurrent step expected already_running, got: " & jsonStr(j1, "verdict"))
          t.check(jsonInt(j1, "provider_calls_this_command", -1) == 0, "concurrent step provider_calls != 0")

        let cRun = driver.project(
          "run", store,
          projectId = some("p_conc"), cwdPath = some(ws),
          artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_c2"),
          route = some("api"),
          env = mockSrv.envOverrides(),
        )
        t.check(cRun.returncode != 0, "concurrent run unexpectedly exited 0")
        if cRun.lastJson.isSome:
          let j2 = cRun.lastJson.get()
          t.check(jsonStr(j2, "verdict") == "already_running", "concurrent run expected already_running, got: " & jsonStr(j2, "verdict"))
          t.check(jsonInt(j2, "provider_calls_this_command", -1) == 0, "concurrent run provider_calls != 0")
    finally:
      discard bgProc.waitForExit()
      bgProc.close()
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
