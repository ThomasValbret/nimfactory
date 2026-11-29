import std/[options, os, strutils]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA1-FA7-003",
  "tier": 3,
  "feature_area": "E2E-FA1",
  "covered_features": ["F-01", "F-02", "F-05"],
  "title": "Pairwise FA1xFA7: Out-of-tree ckOracle boundary and SDK/OSS/no-inject security checks",
  "mode": "requires_binary",
  "requires_toolchains": ["python3"],
  "runner_kind": "nim_case",
  "timeout_sec": 120,
  "description": "Verifies out-of-tree calculator oracle rejects unimplemented trees, passes on valid trees without entering candidate tree, and validates SDK read-only, OSS license, and zero inject source refs."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let oracleFile = oraclePath(ctx, "out_of_tree_calc_oracle.py")
  t.check(fileExists(oracleFile), "missing out-of-tree oracle: " & oracleFile)

  # 1. Out-of-tree oracle rejects buggy candidate tree
  let badTree = ensureWorkSubdir(ctx, "bad_calc_tree")
  writeProjectFile(
    badTree,
    "src/calc.py",
    "import sys\nprint(0)\n",
  )
  let badRes = runExternalCommand("python3", [oracleFile, badTree], cwd = ctx.workdir, timeoutS = 15.0)
  t.check(badRes.returncode != 0, "out-of-tree oracle falsely accepted buggy calc.py")

  # 2. Out-of-tree oracle accepts valid candidate tree (and remains external)
  let goodTree = ensureWorkSubdir(ctx, "good_calc_tree")
  writeProjectFile(
    goodTree,
    "src/calc.py",
    "import sys\nop, a, b = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])\n" &
    "print({'add': a+b, 'mul': a*b, 'sub': a-b}[op])\n",
  )
  let goodRes = runExternalCommand("python3", [oracleFile, goodTree], cwd = ctx.workdir, timeoutS = 15.0)
  t.check(goodRes.returncode == 0, "out-of-tree oracle failed on valid tree: " & goodRes.stdoutRaw & " " & goodRes.stderrRaw)
  t.check(not fileExists(goodTree / "out_of_tree_calc_oracle.py"), "oracle leaked inside candidate tree")

  # 3. Validate CLI works cleanly and security compliance checks pass (including M3 scanSourceRefs=true)
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let valRes = driver.validate(ctx.repoRoot / "recipes" / "m1_diamond.json")
  t.check(valRes.returncode == 0, "CLI validate failed: rc=" & $valRes.returncode)
  t.check(valRes.stdoutParseErrors.len == 0, "CLI validate stdout invalid NDJSON")

  let keysChk = checkKeysSecurity(ctx.repoRoot)
  t.check(keysChk.ok, "SEC-KEYS-01 failed: " & keysChk.findings.join(", "))
  let sdkChk = checkSdkReadonly(ctx.repoRoot)
  t.check(sdkChk.ok, "SEC-SDK-02 failed: " & sdkChk.findings.join(", "))
  let ossChk = checkOssLicense(ctx.repoRoot)
  t.check(ossChk.ok, "SEC-OSS-03 failed: " & ossChk.findings.join(", "))
  let injChk = checkNoInjectInProduction(ctx.repoRoot, scanSourceRefs = true)
  t.check(injChk.ok, "SEC-INJECT-04 (scanSourceRefs=true) failed: " & injChk.findings.join(", "))

  trackerToOutcome(ctx, t, telemetry = telemetryFromCli(valRes))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
