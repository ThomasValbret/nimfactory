import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA1-003",
  "tier": 1,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-10", "F-12"],
  "title": "Nim demo_tasks_cli regression: ask -> revise -> run emits quoted CSV and controls_executed",
  "mode": "requires_binary",
  "requires_toolchains": ["nim", "gcc"],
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
  let demoRepo = ctx.workdir / "demo_repo"
  copyDirExcluding(ctx.repoRoot / "fixtures" / "demo_tasks_cli", demoRepo)
  let storePath = ctx.workdir / "demo.db"
  let artDir = ctx.workdir / "art"
  let wtDir = ctx.workdir / "wt"
  let injDir = ctx.repoRoot / "fixtures" / "demo_tasks_cli" / "inject"
  let mockSrv = newMockLlmServer().start()
  var runRes: CliResult
  try:
    mockSrv.configureInjectDir(injDir)
    let askRes = driver.project(
      "ask",
      storePath,
      projectId = some("demo_tasks_cli"),
      cwdPath = some(demoRepo),
      objective = some("Ajouter export CSV"),
      route = some("api"),
      artifactDir = some(artDir),
      env = mockSrv.envOverrides(),
    )
    t.check(askRes.returncode == 0, "ask failed rc=" & $askRes.returncode)

    let revRes = driver.project(
      "revise",
      storePath,
      projectId = some("demo_tasks_cli"),
      cwdPath = some(demoRepo),
      refinement = some("Exporter en CSV quoted sur stdout en gardant list"),
      route = some("api"),
      artifactDir = some(artDir),
      expectedPlanVersion = some(1),
      env = mockSrv.envOverrides(),
    )
    t.check(revRes.returncode == 0, "revise failed rc=" & $revRes.returncode)

    runRes = driver.project(
      "run",
      storePath,
      projectId = some("demo_tasks_cli"),
      cwdPath = some(demoRepo),
      route = some("api"),
      artifactDir = some(artDir),
      worktree = some(wtDir),
      env = mockSrv.envOverrides(),
      timeoutS = 90.0,
    )
  finally:
    mockSrv.destroy()
  t.check(runRes.returncode == 0, "run failed rc=" & $runRes.returncode & " stderr=" & runRes.stderrRaw)
  t.check(runRes.stdoutParseErrors.len == 0, "stdout NDJSON errors")

  if runRes.lastJson.isSome:
    let j = runRes.lastJson.get()
    t.check(jsonBool(j, "ok"), "ok != true")
    t.check(jsonStr(j, "verdict") == "done", "verdict != done: " & jsonStr(j, "verdict"))
    let controls = j.getOrDefault("controls_executed")
    var sawCompile = false
    var sawList = false
    var sawExport = false
    if not controls.isNil and controls.kind == JArray:
      for c in controls.elems:
        if c.kind == JString:
          let cname = c.getStr()
          if cname == "compile": sawCompile = true
          if cname == "list_intact": sawList = true
          if cname == "export_command": sawExport = true
        elif c.kind == JObject:
          let cname = jsonStr(c, "name")
          let cstatus = jsonStr(c, "status")
          let ok = cstatus == "passed" or jsonBool(c, "ok")
          if cname == "compile" and ok: sawCompile = true
          if cname == "list_intact" and ok: sawList = true
          if cname == "export_command" and ok: sawExport = true
    t.check(sawCompile and sawList and sawExport, "controls_executed missing compile/list_intact/export_command: " & $controls)

    let treeDir = jsonStr(j, "delivered_tree")
    t.check(treeDir.len > 0 and dirExists(treeDir), "delivered_tree missing: " & treeDir)
    if treeDir.len > 0 and fileExists(treeDir / "src" / "demo_tasks.nim"):
      let binOut = ctx.workdir / "demo_tasks_bin"
      let ncOut = ctx.workdir / "nc_demo_tasks"
      let comp = runExternalCommand(
        "nim",
        ["c", "--hints:off", "--warnings:off", "--nimcache:" & ncOut, "-o:" & binOut, "src/demo_tasks.nim"],
        cwd = treeDir,
        timeoutS = 45.0,
      )
      t.check(comp.returncode == 0, "compile delivered demo_tasks.nim failed: " & comp.stderrRaw)
      if comp.returncode == 0:
        let csvOut = runExternalCommand(binOut, ["export-csv"], cwd = treeDir, timeoutS = 15.0)
        t.check(csvOut.returncode == 0, "export-csv failed rc=" & $csvOut.returncode)
        t.check("\"Appeler Alice, Bob\"" in csvOut.stdoutRaw, "expected quoted 'Appeler Alice, Bob' in CSV: " & csvOut.stdoutRaw)
  else:
    t.check(false, "run emitted no JSON")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
