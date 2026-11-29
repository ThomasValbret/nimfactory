import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA1-006",
  "tier": 2,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-04", "F-05", "F-06"],
  "title": "Negative contract/graph validation via NimFactory v0.2 validators and CLI validate rejection boundaries",
  "mode": "requires_binary",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)

  # 1. Execute NimFactory's actual strict v0.2 contract validator suite
  #    (validates check_spec_bad_unknown.json, check_result_not_exec_pass.json,
  #     verdict_ledger_done_without_checks.json, duplicate keys, NaN/Inf/1e999,
  #     and CommandEnvelope negative boundaries directly in nimfactory/contracts)
  let (v02Ok, v02Comp, v02Run) = compileAndRunRepoNimTest(
    ctx,
    "tests/f0/test_contracts_v02.nim",
    "test_contracts_v02",
    timeoutS = 60.0,
  )
  t.check(v02Ok, "compile test_contracts_v02 failed: " & v02Comp.stderrRaw)
  if v02Ok:
    t.check(v02Run.returncode == 0, "test_contracts_v02 failed rc=" & $v02Run.returncode & " err=" & v02Run.stderrRaw)
    t.check("test_contracts_v02: ok" in v02Run.stdoutRaw, "unexpected test_contracts_v02 output: " & v02Run.stdoutRaw)

  # 2. Execute NimFactory's F0 strict validation & fixture consumer suites
  let (strictOk, strictComp, strictRun) = compileAndRunRepoNimTest(
    ctx,
    "tests/f0/test_validation_strict.nim",
    "test_validation_strict",
    timeoutS = 60.0,
  )
  t.check(strictOk, "compile test_validation_strict failed: " & strictComp.stderrRaw)
  if strictOk:
    t.check(strictRun.returncode == 0, "test_validation_strict failed rc=" & $strictRun.returncode & " err=" & strictRun.stderrRaw)
    t.check("test_validation_strict: ok" in strictRun.stdoutRaw, "unexpected test_validation_strict output: " & strictRun.stdoutRaw)

  let (consOk, consComp, consRun) = compileAndRunRepoNimTest(
    ctx,
    "tests/f0/test_fixture_consumers.nim",
    "test_fixture_consumers",
    timeoutS = 60.0,
  )
  t.check(consOk, "compile test_fixture_consumers failed: " & consComp.stderrRaw)
  if consOk:
    t.check(consRun.returncode == 0, "test_fixture_consumers failed rc=" & $consRun.returncode & " err=" & consRun.stderrRaw)
    t.check("test_fixture_consumers: ok" in consRun.stdoutRaw, "unexpected test_fixture_consumers output: " & consRun.stdoutRaw)

  # 3. Execute NimFactory's CheckRunner adversarial suite (comment-only stubs & oracle boundaries)
  let (chkOk, chkComp, chkRun) = compileAndRunRepoNimTest(
    ctx,
    "tests/project/test_check_runner.nim",
    "test_check_runner",
    timeoutS = 60.0,
  )
  t.check(chkOk, "compile test_check_runner failed: " & chkComp.stderrRaw)
  if chkOk:
    t.check(chkRun.returncode == 0, "test_check_runner failed rc=" & $chkRun.returncode & " err=" & chkRun.stderrRaw)
    t.check("test_check_runner: ok" in chkRun.stdoutRaw, "unexpected test_check_runner output: " & chkRun.stdoutRaw)

  # 4. Drive nimfactory_cli validate against negative/malformed graph inputs
  let badDir = ensureWorkSubdir(ctx, "bad_inputs")

  let trailingPath = badDir / "trailing_comma.json"
  writeFile(trailingPath, "{\"schema\":\"nimfactory.graph/0.1\",}")
  let trailingRes = driver.validate(trailingPath)
  t.check(trailingRes.returncode != 0, "validate unexpectedly accepted trailing-comma JSON")
  if trailingRes.lastJson.isSome:
    let jt = trailingRes.lastJson.get()
    t.check(jsonStr(jt, "status") != "ok", "trailing-comma JSON reported status=ok")
    t.check(jsonStr(jt, "error").len > 0, "trailing-comma JSON missing error diagnostic")

  let notJsonPath = badDir / "malformed.json"
  writeFile(notJsonPath, "not valid json {")
  let notJsonRes = driver.validate(notJsonPath)
  t.check(notJsonRes.returncode != 0, "validate unexpectedly accepted malformed JSON")
  if notJsonRes.lastJson.isSome:
    t.check(jsonStr(notJsonRes.lastJson.get(), "error").len > 0, "malformed JSON missing error field")

  let missingNodesPath = badDir / "missing_nodes.json"
  writeFile(missingNodesPath, "{\"schema\":\"nimfactory.graph/0.1\",\"graph_id\":\"bad_missing_nodes\",\"version\":1}")
  let missingNodesRes = driver.validate(missingNodesPath)
  t.check(missingNodesRes.returncode != 0, "validate unexpectedly accepted graph without nodes")
  if missingNodesRes.lastJson.isSome:
    let jm = missingNodesRes.lastJson.get()
    t.check(jsonStr(jm, "code") == "missing_required_input", "expected missing_required_input, got: " & $jm)

  let cyclePath = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier1_2" / "graphs" / "bad_cycle.json"
  let cycleRes = driver.validate(cyclePath)
  t.check(cycleRes.returncode == 2, "validate bad_cycle expected rc=2, got " & $cycleRes.returncode)
  if cycleRes.lastJson.isSome:
    let jc = cycleRes.lastJson.get()
    t.check(jsonStr(jc, "status") == "failed", "bad_cycle status != failed")
    let diags = jc.getOrDefault("diagnostics")
    t.check(not diags.isNil and diags.kind == JArray and diags.len > 0 and jsonStr(diags[0], "code") == "dependency_cycle", "bad_cycle diagnostic code mismatch")
  else:
    t.check(false, "validate bad_cycle emitted no JSON")

  let portPath = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier1_2" / "graphs" / "bad_missing_port.json"
  let portRes = driver.validate(portPath)
  t.check(portRes.returncode == 2, "validate bad_missing_port expected rc=2, got " & $portRes.returncode)
  if portRes.lastJson.isSome:
    let jp = portRes.lastJson.get()
    t.check(jsonStr(jp, "status") == "failed", "bad_missing_port status != failed")
    let diags = jp.getOrDefault("diagnostics")
    t.check(not diags.isNil and diags.kind == JArray and diags.len > 0 and jsonStr(diags[0], "code") == "missing_required_input", "bad_missing_port diagnostic code mismatch")
  else:
    t.check(false, "validate bad_missing_port emitted no JSON")

  # 5. Drive nimfactory_cli project run with invalid/missing inject payload
  let badInjectRes = driver.run(
    [
      "project", "run",
      "--store", badDir / "bad_proj.db",
      "--project-id", "p_bad_inj",
      "--cwd", badDir,
      "--route", "inject",
    ],
    cwd = some(ctx.workdir),
  )
  t.check(badInjectRes.returncode == 2, "project run --route inject without --inject expected rc=2, got " & $badInjectRes.returncode)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
