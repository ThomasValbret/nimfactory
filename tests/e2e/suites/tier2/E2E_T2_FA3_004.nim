import std/[json, options, os]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA3-004",
  "tier": 2,
  "feature_area": "E2E-FA3",
  "covered_features": ["F-05", "F-17"],
  "title": "Studio /api/source blocks traversal/wrong hash (404) and detects tampered preview tree mismatch",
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
  let storePath = ctx.workdir / "studio_tamper.db"
  let injDir = ctx.repoRoot / "fixtures" / "hello_empty" / "inject"

  let mockSrv = newMockLlmServer().start()
  mockSrv.configureInjectDir(injDir)
  let sess = initStudioSession(binary = studioOpt, repoRoot = some(ctx.repoRoot))
  try:
    discard sess.start(
      store = storePath,
      projectId = "st_tamper",
      trees = some(treesDir),
      cwd = some(repoDir),
      route = "api",
      artifactDir = some(artDir),
      objective = "Créer hello.py qui affiche bonjour.",
      extraEnv = mockSrv.envOverrides(),
      startupTimeoutS = 15.0,
    )
    try:
      discard sess.postCommand("ask_plan", "cmd-t-ask", objective = some("Créer hello.py qui affiche bonjour."))
      discard sess.postCommand("run", "cmd-t-run")
      discard sess.waitCommandDone("cmd-t-run", timeoutS = 30.0)

      let snap0 = sess.getSnapshot()
      let accHash = if snap0.steps.len >= 1: jsonStr(snap0.steps[0], "accepted_tree_hash") else: ""
      t.check(accHash.len > 0, "accepted_tree_hash missing")

      let rTrav = sess.getSource("../etc", accHash)
      t.check(rTrav.status == 404, "traversal /api/source expected 404, got " & $rTrav.status)

      let rWrong = sess.getSource("create_hello", "wrong_hash_000")
      t.check(rWrong.status == 404, "wrong hash /api/source expected 404, got " & $rWrong.status)

      # Tamper file on disk
      let accepted = if snap0.steps.len >= 1: jsonStr(snap0.steps[0], "accepted_tree_ref") else: ""
      t.check(accepted.len > 0 and parentDir(accepted) == treesDir, "accepted tree outside artifacts")
      writeFile(accepted / "hello.py", "print(\"tampered\")\n")
      let rTamper = sess.getSource("create_hello", accHash)
      t.check(rTamper.status == 404, "tampered file /api/source expected 404, got " & $rTamper.status)

      let snap1 = sess.getSnapshot()
      if snap1.steps.len >= 1:
        let st0 = snap1.steps[0]
        t.check(not jsonBool(st0.getOrDefault("served_tree"), "matches_accepted", true), "served_tree.matches_accepted should be false after tamper")
        t.check(not jsonBool(st0, "preview_tree_match", true), "preview_tree_match should be false after tamper")
      else:
        t.check(false, "steps missing after tamper")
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
