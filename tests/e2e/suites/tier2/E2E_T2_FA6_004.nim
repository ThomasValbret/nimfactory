import std/[options, os, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA6-004",
  "tier": 2,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16", "F-18"],
  "title": "Real-API double-lock (env + --real-api -> exit 2) and exhausted budget cap (exit 3) in run_e2e",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let runnerBin =
    if fileExists(ctx.repoRoot / "build" / "e2e" / "run_e2e") and isExecutableFile(ctx.repoRoot / "build" / "e2e" / "run_e2e"):
      ctx.repoRoot / "build" / "e2e" / "run_e2e"
    else:
      let outBin = ctx.workdir / "run_e2e"
      let nc = ctx.workdir / "nc_re2e"
      let nimExe = findExe("nim")
      let comp = runCli(
        ["c", "--hints:off", "--warnings:off", "--threads:on", "--nimcache:" & nc, "-o:" & outBin, ctx.repoRoot / "tests" / "e2e" / "run_e2e.nim"],
        cwd = some(ctx.workdir),
        binary = some(nimExe),
        timeoutS = 60.0,
      )
      t.check(comp.returncode == 0, "compile run_e2e failed: " & comp.stderrRaw)
      outBin

  if not isExecutableFile(runnerBin):
    return trackerToOutcome(ctx, t)

  let suitesDir = ctx.workdir / "suites"
  createDir(suitesDir / "tier1")
  let ledgerPath = ctx.workdir / "ledger.json"

  # 1. --real-api without NIMFACTORY_E2E_REAL_API=1 -> exit 2
  let r1 = runCli(
    ["--repo-root", ctx.workdir, "--suites-dir", suitesDir, "--ledger-path", ledgerPath, "--real-api"],
    cwd = some(ctx.workdir),
    env = {"NIMFACTORY_E2E_REAL_API": ""}.toTable,
    binary = some(runnerBin),
  )
  t.check(r1.returncode == 2, "missing env lock expected rc=2, got " & $r1.returncode)

  # 2. --mode real_api without --real-api -> exit 2
  let r2 = runCli(
    ["--repo-root", ctx.workdir, "--suites-dir", suitesDir, "--ledger-path", ledgerPath, "--mode", "real_api"],
    cwd = some(ctx.workdir),
    env = {"NIMFACTORY_E2E_REAL_API": "1"}.toTable,
    binary = some(runnerBin),
  )
  t.check(r2.returncode == 2, "missing --real-api expected rc=2, got " & $r2.returncode)

  # 3. Exhausted ledger -> exit 3
  let g = initBudgetGuard(ledgerPath, 10.0, 1.0)
  let resId = g.reserve("exhaust_run", 10_000_000'i64)
  discard g.markUnknown(resId, "exhausted")
  let r3 = runCli(
    ["--repo-root", ctx.workdir, "--suites-dir", suitesDir, "--ledger-path", ledgerPath, "--mode", "real_api", "--real-api"],
    cwd = some(ctx.workdir),
    env = {"NIMFACTORY_E2E_REAL_API": "1", "OPENAI_API_KEY": "sk-mock-dummy-key-123456", "NIMFACTORY_E2E_USD_TO_EUR": "1.0"}.toTable,
    binary = some(runnerBin),
  )
  t.check(r3.returncode == 3, "exhausted budget expected rc=3, got " & $r3.returncode)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
