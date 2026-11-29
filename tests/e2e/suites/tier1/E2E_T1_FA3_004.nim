import std/[options, os, strutils, tables, uri]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA3-004",
  "tier": 1,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Studio NIMFACTORY_STUDIO_ALLOW_HOSTS, CORS/OPTIONS Allow header, and matching Origin POST succeed",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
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
  let storePath = ctx.workdir / "studio_host.db"
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  var stEnv = mockSrv.envOverrides()
  stEnv["NIMFACTORY_STUDIO_ALLOW_HOSTS"] = "studio.local"
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_hosts",
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      objective = "Host allow check",
      extraEnv = stEnv,
      startupTimeoutS = 15.0,
    )
    try:
      let portStr = parseUri(sess.baseUrl).port
      let (okHost, resHost, errHost, _) = safeProbeRaw(
        sess, "GET", "/api/snapshot",
        headers = {"Host": "studio.local:" & portStr}.toTable,
      )
      t.check(okHost and resHost.status == 200, "allowed Host studio.local expected 200, got " & $resHost.status & " " & errHost)

      let (okOpt, resOpt, errOpt, _) = safeProbeRaw(sess, "OPTIONS", "/api/command")
      t.check(okOpt and resOpt.status == 204, "OPTIONS /api/command expected 204, got " & $resOpt.status & " " & errOpt)
      let allowHdr = resOpt.header("Allow")
      t.check("GET" in allowHdr and "POST" in allowHdr and "OPTIONS" in allowHdr, "Allow header mismatch: " & allowHdr)

      let askRes = sess.postCommand(
        "ask_plan", "cmd-allow-1",
        objective = some("Créer hello.py"),
        hostHeader = some("127.0.0.1:" & portStr),
        originHeader = some("http://127.0.0.1:" & portStr),
      )
      t.check(askRes.status == 200, "ask_plan with matching Host+Origin expected 200, got " & $askRes.status)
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
