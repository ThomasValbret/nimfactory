import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA3-003",
  "tier": 1,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-17"],
  "title": "Studio /api/source returns accepted source matching delivered file and SHA-256 accepted_tree_hash",
  "mode": "requires_studio",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let studioOpt = resolveStudio(ctx)
  if studioOpt.isNone:
    return skipStudioMissing(ctx)

  var t = initCheckTracker()
  let repoDir = ensureWorkSubdir(ctx, "hello_repo")
  let artDir = ensureWorkSubdir(ctx, "art")
  let treesDir = artDir / "trees"
  createDir(treesDir)
  let storePath = ctx.workdir / "studio_src.db"
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_src",
      trees = some(treesDir),
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      objective = "Créer hello.py qui affiche bonjour.",
      extraEnv = mockSrv.envOverrides(),
      startupTimeoutS = 15.0,
    )
    try:
      let askRes = sess.postCommand("ask_plan", "cmd-src-ask", objective = some("Créer hello.py qui affiche bonjour."))
      t.check(askRes.status == 200, "ask_plan HTTP " & $askRes.status)
      let runRes = sess.postCommand("run", "cmd-src-run")
      t.check(runRes.status in [200, 202], "run HTTP " & $runRes.status)
      let (okDone, _, errDone, _) = safeWaitCommandDone(sess, "cmd-src-run", timeoutS = 30.0)
      t.check(okDone, "waitCommandDone failed: " & errDone)

      let (okSnap, snap, errSnap, _) = safeGetSnapshot(sess)
      t.check(okSnap, "getSnapshot failed: " & errSnap)
      if okSnap and snap.steps.len >= 1:
        let st0 = snap.steps[0]
        let accHash = jsonStr(st0, "accepted_tree_hash")
        t.check(isHex64(accHash), "accepted_tree_hash not 64-hex SHA-256: " & accHash)
        t.check(jsonStr(st0.getOrDefault("served_tree"), "hash") == accHash, "served_tree.hash != accepted_tree_hash")

        let srcRes = sess.getSource("create_hello", accHash)
        t.check(srcRes.status == 200, "/api/source HTTP " & $srcRes.status & " body=" & srcRes.bodyText)
        if srcRes.jsonData.isSome:
          let sj = srcRes.jsonData.get()
          t.check(jsonStr(sj, "file") == "hello.py", "source file != hello.py: " & $sj)
          let recorded = jsonStr(st0, "accepted_tree_ref")
          t.check(recorded.len > 0 and parentDir(recorded) == treesDir, "accepted source must reside under trees")
          let diskText = readFile(recorded / "hello.py")
          t.check(jsonStr(sj, "text") == diskText, "source text mismatch vs disk")
        else:
          t.check(false, "/api/source returned non-JSON")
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
