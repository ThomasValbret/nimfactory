import std/[json, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA2-006",
  "tier": 1,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-05", "F-07"],
  "title": "RunStore journal and CheckRunner suites pass and valid v0.2 done VerdictLedger validates cleanly",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let (jOk, jComp, jRun) = compileAndRunRepoNimTest(ctx, "tests/f3/test_journal.nim", "test_journal", timeoutS = 50.0)
  t.check(jOk, "compile test_journal failed: " & jComp.stderrRaw)
  if jOk:
    t.check(jRun.returncode == 0, "test_journal failed rc=" & $jRun.returncode)

  let (cOk, cComp, cRun) = compileAndRunRepoNimTest(ctx, "tests/project/test_check_runner.nim", "test_check_runner", timeoutS = 50.0)
  t.check(cOk, "compile test_check_runner failed: " & cComp.stderrRaw)
  if cOk:
    t.check(cRun.returncode == 0, "test_check_runner failed rc=" & $cRun.returncode)
    t.check("test_check_runner: ok" in cRun.stdoutRaw, "unexpected test_check_runner output: " & cRun.stdoutRaw)

  let vPath = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier1_2" / "contracts" / "verdict_done_valid.json"
  let vDoc = parseJsonStrict(readFile(vPath), vPath)
  t.check(jsonStr(vDoc, "schema") == "nimfactory.verdict-ledger/0.2", "verdict schema mismatch")
  t.check(jsonStr(vDoc, "verdict") == "done", "verdict != done")
  t.check(jsonStr(vDoc, "final_tree").len > 0, "final_tree empty")
  let results = vDoc.getOrDefault("results")
  t.check(results.kind == JArray and results.len >= 1, "results empty")
  if results.kind == JArray and results.len >= 1:
    let r0 = results[0]
    t.check(jsonStr(r0, "status") == "executed", "result status != executed")
    t.check(jsonStr(r0, "outcome") == "pass", "result outcome != pass")
    t.check(jsonStr(r0, "observation").len > 0, "result observation empty")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
