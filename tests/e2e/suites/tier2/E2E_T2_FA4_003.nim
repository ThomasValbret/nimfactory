import std/[json, options, os, osproc, posix, strtabs, tables, times]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA4-003",
  "tier": 2,
  "feature_area": "E2E-FA4",
  "covered_features": ["F-07", "F-16"],
  "title": "SIGKILL during running step preserves unexpired lease (active/wait, already_running) and marks interrupted on resume after TTL expiry",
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
  let store = ctx.workdir / "kill.db"
  let artDir = ensureWorkSubdir(ctx, "art")
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  try:
    mockSrv.configureInjectDir(injDir)
    let askRes = driver.project(
      "ask", store,
      projectId = some("p_kill"), cwdPath = some(ws),
      objective = some("Créer hello.py qui affiche bonjour."),
      route = some("api"),
      artifactDir = some(artDir),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "ask failed rc=" & $askRes.returncode)
    if askRes.returncode != 0:
      return trackerToOutcome(ctx, t)

    var env = newStringTable(modeCaseSensitive)
    for k, v in envPairs():
      env[k] = v
    for k, v in mockSrv.envOverrides().pairs:
      env[k] = v
    if not env.hasKey("NIMFACTORY_DISABLE_KEYS_FILE"):
      env["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"
    env["NF_PROJECT_STEP_PAUSE_MS"] = "10000"
    env["NF_STEP_LEASE_TTL_MS"] = "2500"

    let bgProc = startProcess(
      cliBin,
      workingDir = ctx.workdir,
      args = [
        "project", "step",
        "--store", store,
        "--project-id", "p_kill",
        "--cwd", ws,
        "--artifact-dir", artDir,
        "--worktree", ctx.workdir / "wt_kill",
        "--route", "api",
      ],
      env = env,
      options = {poDaemon},
    )

    var sawRunning = false
    try:
      let deadline = epochTime() + 10.0
      while epochTime() < deadline:
        let snap = driver.project("snapshot", store, projectId = some("p_kill"))
        if snap.lastJson.isSome:
          let steps = snap.lastJson.get().getOrDefault("steps")
          if not steps.isNil and steps.kind == JArray and steps.len > 0 and jsonStr(steps[0], "status") == "running":
            sawRunning = true
            break
        sleep(50)
      t.check(sawRunning, "step never reached running before SIGKILL")

      let pid = Pid(processID(bgProc))
      discard posix.kill(pid, SIGKILL)
    finally:
      discard bgProc.waitForExit()
      bgProc.close()

    # 1. Immediately after SIGKILL (before 2500ms TTL expires):
    #    M2a uses TTL leases (no kill(pid, 0)), so resume reports active/wait and
    #    a competing `project step` is blocked with exit 3 + already_running.
    let activeRes = driver.project("resume", store, projectId = some("p_kill"), cwdPath = some(ws), artifactDir = some(artDir))
    t.check(activeRes.returncode == 0, "resume while lease unexpired failed rc=" & $activeRes.returncode)
    var expiresAtMs = 0'i64
    if activeRes.lastJson.isSome:
      let ja = activeRes.lastJson.get()
      t.check(jsonStr(ja, "verdict") == "active", "expected pre-TTL verdict=active, got: " & jsonStr(ja, "verdict"))
      let rActive = ja.getOrDefault("resume")
      if not rActive.isNil and rActive.kind == JObject:
        t.check(jsonStr(rActive, "action") == "wait", "expected pre-TTL resume.action=wait, got: " & $rActive)
        t.check(jsonStr(rActive, "step_state") == "running", "expected pre-TTL resume.step_state=running, got: " & $rActive)
        t.check(jsonInt(rActive, "billable_plan_calls", -1) == 0, "expected pre-TTL billable_plan_calls=0")
        let expNode = rActive.getOrDefault("expires_at")
        if not expNode.isNil:
          expiresAtMs = int64(expNode.getBiggestInt(0))
      else:
        t.check(false, "expected pre-TTL resume object, got: " & $rActive)
    else:
      t.check(false, "pre-TTL resume emitted no JSON")

    let concStep = driver.project(
      "step", store,
      projectId = some("p_kill"), cwdPath = some(ws),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_kill_conc"),
      route = some("api"),
      env = mockSrv.envOverrides(),
    )
    t.check(concStep.returncode == 3, "competing step while lease unexpired expected rc=3, got " & $concStep.returncode)
    if concStep.lastJson.isSome:
      let jc = concStep.lastJson.get()
      t.check(not jsonBool(jc, "ok", true), "competing step ok != false")
      t.check(jsonStr(jc, "verdict") == "already_running", "expected verdict=already_running, got: " & jsonStr(jc, "verdict"))
      t.check(jsonInt(jc, "provider_calls_this_command", -1) == 0, "expected provider_calls_this_command=0")
    else:
      t.check(false, "competing step emitted no JSON")

    # 2. Wait strictly past lease expiry, then resume marks interrupted + retry_step.
    let nowMs = int64(epochTime() * 1000.0)
    let sleepMs =
      if expiresAtMs > 0: clamp(int(expiresAtMs - nowMs + 200'i64), 200, 3500)
      else: 2700
    sleep(sleepMs)

    let resRes = driver.project("resume", store, projectId = some("p_kill"), cwdPath = some(ws), artifactDir = some(artDir))
    t.check(resRes.returncode == 0, "resume after SIGKILL+TTL failed rc=" & $resRes.returncode)
    if resRes.lastJson.isSome:
      let j = resRes.lastJson.get()
      t.check(jsonStr(j, "verdict") == "interrupted", "expected verdict=interrupted, got: " & jsonStr(j, "verdict"))
      let rNode = j.getOrDefault("resume")
      t.check(jsonStr(rNode, "interrupted_step") == "create_hello", "expected resume.interrupted_step=create_hello, got: " & $rNode)
      t.check(jsonStr(rNode, "step_state") == "interrupted", "expected resume.step_state=interrupted, got: " & $rNode)
      t.check(jsonStr(rNode, "action") == "retry_step", "expected resume.action=retry_step, got: " & $rNode)
      t.check(jsonBool(rNode, "provider_attempt_unknown"), "expected resume.provider_attempt_unknown=true")
      t.check(jsonInt(rNode, "billable_plan_calls", -1) == 0, "expected resume.billable_plan_calls=0")
    else:
      t.check(false, "resume emitted no JSON")

    # 3. Explicit retry completes the interrupted step.
    let retryRes = driver.project(
      "step", store,
      projectId = some("p_kill"), cwdPath = some(ws),
      artifactDir = some(artDir), worktree = some(ctx.workdir / "wt_kill_retry"),
      route = some("api"),
      env = mockSrv.envOverrides(),
    )
    t.check(retryRes.returncode == 0, "explicit retry after interrupted failed rc=" & $retryRes.returncode)
    if retryRes.lastJson.isSome:
      let jr = retryRes.lastJson.get()
      t.check(jsonBool(jr, "ok"), "retry ok != true")
      t.check(jsonStr(jr, "verdict") == "pass", "expected retry verdict=pass, got: " & jsonStr(jr, "verdict"))
    else:
      t.check(false, "retry emitted no JSON")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
