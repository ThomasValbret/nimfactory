import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA3-003",
  "tier": 2,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Write-enabled Studio /api/command rejects malformed JSON, >1MB payload (413), and invalid command fields (400)",
  "mode": "requires_studio",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 45
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let repoDir = ensureWorkSubdir(ctx, "hello_repo")
  let artDir = ensureWorkSubdir(ctx, "art")
  let storePath = ctx.workdir / "studio_val.db"
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_val",
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      extraEnv = mockSrv.envOverrides(),
      startupTimeoutS = 15.0,
    )
    try:
      let hdrs = {"Content-Type": "application/json"}.toTable

      let rBad = sess.probeRaw("POST", "/api/command", body = some("{bad"), headers = hdrs)
      t.check(rBad.status == 400, "invalid JSON expected 400, got " & $rBad.status)

      let bigBody = "{\"command\":\"ask_plan\",\"command_id\":\"c_big\",\"objective\":\"" & repeat("a", 1_000_050) & "\"}"
      let rBig = sess.probeRaw("POST", "/api/command", body = some(bigBody), headers = hdrs)
      t.check(rBig.status == 413, ">1MB payload expected 413, got " & $rBig.status)

      let rUnsup = sess.probeRaw("POST", "/api/command", body = some("{\"command\":\"abort_unknown\",\"command_id\":\"c1\"}"), headers = hdrs)
      t.check(rUnsup.status == 400, "unsupported_command expected 400, got " & $rUnsup.status)
      t.check(rUnsup.jsonData.isSome and jsonStr(rUnsup.jsonData.get(), "verdict") == "unsupported_command", "expected unsupported_command verdict")

      let rEmptyId = sess.probeRaw("POST", "/api/command", body = some("{\"command\":\"ask_plan\",\"command_id\":\"\",\"objective\":\"x\"}"), headers = hdrs)
      t.check(rEmptyId.status == 400, "empty command_id expected 400, got " & $rEmptyId.status)

      let rNoObj = sess.probeRaw("POST", "/api/command", body = some("{\"command\":\"ask_plan\",\"command_id\":\"c2\"}"), headers = hdrs)
      t.check(rNoObj.status == 400, "ask_plan missing objective expected 400, got " & $rNoObj.status)

      let rNoVer = sess.probeRaw("POST", "/api/command", body = some("{\"command\":\"revise_plan\",\"command_id\":\"c3\",\"refinement\":\"x\"}"), headers = hdrs)
      t.check(rNoVer.status == 400, "revise_plan missing expected_plan_version expected 400, got " & $rNoVer.status)
    except StudioCrashError as exc:
      t.check(false, "StudioCrashError: " & exc.msg)
    except CatchableError as exc:
      t.check(false, "Studio error: " & exc.msg)
    finally:
      discard sess.stop()
  except CatchableError as exc:
    t.check(false, "Studio start error: " & exc.msg)
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
