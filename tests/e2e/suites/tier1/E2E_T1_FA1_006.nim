import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA1-006",
  "tier": 1,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-09", "F-10"],
  "title": "Multi-language CLI execution: Nim mission-fix via MockLlmServer, Python project run, graph validate, and recipe v0.2 schemas",
  "mode": "requires_binary",
  "requires_toolchains": ["python3", "nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 120
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)

  # 1. Nim target via nimfactory_cli mission-fix --route local + MockLlmServer
  let nimRepo = ctx.workdir / "nim_repo_b"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "e2e_intervention" / "repo_b", nimRepo)
  let wtNim = ctx.workdir / "wt_nim_b"
  let srv = newMockLlmServer().start()
  try:
    let payload = readFile(ctx.repoRoot / "fixtures" / "e2e_intervention" / "inject" / "ref_fix_b.json")
    srv.enqueue(initMockResponse(content = payload, promptTokens = 160, completionTokens = 45))

    let nimRes = driver.run(
      [
        "mission-fix",
        "--repo", nimRepo,
        "--oracle", ctx.repoRoot / "fixtures" / "e2e_intervention" / "oracle",
        "--worktree", wtNim,
        "--route", "local",
        "--target", "src/labels.nim",
        "--diagnosis", "formatUserLabel ignores blank input",
      ],
      cwd = some(ctx.workdir),
      env = {"OLLAMA_HOST": srv.ollamaHost}.toTable,
      timeoutS = 45.0,
    )
    t.check(nimRes.returncode == 0, "Nim mission-fix rc=" & $nimRes.returncode & " stderr=" & nimRes.stderrRaw)
    t.check(nimRes.stdoutParseErrors.len == 0, "Nim mission-fix stdout NDJSON errors")
    t.check(srv.callCount() == 1, "expected MockLlmServer callCount=1, got " & $srv.callCount())
    if srv.callCount() >= 1:
      t.check(srv.requests()[0].path == "/api/chat", "expected /api/chat, got: " & srv.requests()[0].path)
    if nimRes.lastJson.isSome:
      let jn = nimRes.lastJson.get()
      t.check(jsonStr(jn, "command") == "mission-fix", "mission-fix command field mismatch: " & jsonStr(jn, "command"))
      t.check(jsonStr(jn, "verdict") == "pass", "mission-fix verdict != pass: " & jsonStr(jn, "verdict"))
      t.check(jsonBool(jn.getOrDefault("verify"), "ok"), "mission-fix verify.ok != true")
      t.check(jsonStr(jn.getOrDefault("provider"), "provider_kind") == "ollama", "provider_kind != ollama")
    else:
      t.check(false, "Nim mission-fix emitted no JSON")
    t.check(fileExists(wtNim / "src" / "labels.nim"), "patched Nim file missing in worktree: " & (wtNim / "src" / "labels.nim"))
    if fileExists(wtNim / "src" / "labels.nim"):
      t.check("isBlank" in readFile(wtNim / "src" / "labels.nim"), "patched Nim file missing isBlank fix")
  finally:
    srv.destroy()

  # 2. Python target via nimfactory_cli project run on fixtures/salut_exact
  let pyWs = ensureWorkSubdir(ctx, "py_salut_ws")
  let pySrv = newMockLlmServer().start()
  var pyRes: CliResult
  try:
    pySrv.configureInjectDir(ctx.repoRoot / "fixtures" / "salut_exact" / "inject")
    pyRes = driver.project(
      "run", ctx.workdir / "salut.db",
      projectId = some("p_multi_py"),
      cwdPath = some(pyWs),
      objective = some("Créer salut.py qui affiche exactement merci."),
      route = some("api"),
      artifactDir = some(ctx.workdir / "art_py"),
      worktree = some(ctx.workdir / "wt_py"),
      env = pySrv.envOverrides(),
    )
  finally:
    pySrv.destroy()
  t.check(pyRes.returncode == 0, "Python project run rc=" & $pyRes.returncode & " stderr=" & pyRes.stderrRaw)
  t.check(pyRes.stdoutParseErrors.len == 0, "Python project run stdout NDJSON errors")
  if pyRes.lastJson.isSome:
    let jp = pyRes.lastJson.get()
    t.check(jsonBool(jp, "ok"), "Python project run ok != true")
    t.check(jsonStr(jp, "verdict") == "done", "Python project run verdict != done: " & jsonStr(jp, "verdict"))
    let deliveredHash = jsonStr(jp, "delivered_hash")
    let deliveredTree = jsonStr(jp, "delivered_tree")
    t.check(isHex64(deliveredHash), "Python delivered_hash is not 64-hex SHA-256: " & deliveredHash)
    t.check(deliveredTree.len > 0 and fileExists(deliveredTree / "salut.py"), "delivered salut.py missing: " & deliveredTree)
    if deliveredTree.len > 0 and fileExists(deliveredTree / "salut.py"):
      let pyExec = runExternalCommand("python3", ["salut.py"], cwd = deliveredTree, timeoutS = 15.0)
      t.check(pyExec.returncode == 0 and pyExec.stdoutRaw.strip() == "merci", "delivered salut.py output mismatch: " & pyExec.stdoutRaw)
  else:
    t.check(false, "Python project run emitted no JSON")

  # 3. Graph validate via nimfactory_cli on recipes/m1_diamond.json
  let valRes = driver.validate(ctx.repoRoot / "recipes" / "m1_diamond.json")
  t.check(valRes.returncode == 0, "validate m1_diamond.json rc=" & $valRes.returncode & " stderr=" & valRes.stderrRaw)
  t.check(valRes.stdoutParseErrors.len == 0, "validate stdout NDJSON errors")
  if valRes.lastJson.isSome:
    let jv = valRes.lastJson.get()
    t.check(jsonStr(jv, "command") == "validate", "validate command mismatch: " & jsonStr(jv, "command"))
    t.check(jsonStr(jv, "status") == "ok", "validate status != ok: " & jsonStr(jv, "status"))
  else:
    t.check(false, "validate emitted no JSON")

  # 4. Multi-language recipe v0.2 & check v0.2 schemas presence/structure
  let recipeDir = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier3_4" / "recipes"
  for (fname, expectedLang) in [
    ("python_cli_recipe_v02.json", "python"),
    ("nim_cli_recipe_v02.json", "nim"),
    ("c_cli_recipe_v02.json", "c"),
  ]:
    let path = recipeDir / fname
    t.check(fileExists(path), "recipe missing: " & path)
    if fileExists(path):
      let doc = parseJsonStrict(readFile(path), path)
      t.check(jsonStr(doc, "schema") == "nimfactory.recipe/0.2", fname & " schema mismatch")
      t.check(jsonStr(doc.getOrDefault("detect"), "language") == expectedLang, fname & " language mismatch")
      t.check(doc.hasKey("checks") and doc["checks"].kind == JArray and doc["checks"].len >= 1, fname & " has no checks")

  let chkSpecSchema = parseJsonStrict(
    readFile(ctx.repoRoot / "schemas" / "nimfactory.check-spec.0.2.json"),
    "nimfactory.check-spec.0.2.json",
  )
  t.check(jsonStr(chkSpecSchema, "$id") == "nimfactory.check-spec/0.2", "check-spec schema id mismatch")
  let chkResSchema = parseJsonStrict(
    readFile(ctx.repoRoot / "schemas" / "nimfactory.check-result.0.2.json"),
    "nimfactory.check-result.0.2.json",
  )
  t.check(jsonStr(chkResSchema, "$id") == "nimfactory.check-result/0.2", "check-result schema id mismatch")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
