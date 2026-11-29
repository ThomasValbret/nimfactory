import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA2-005",
  "tier": 2,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-04", "F-05", "F-06"],
  "title": "Strict JSON validation, green T1/T2/T3 witnesses, unicode duplicate-key rejection, and exit classification",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 90
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let (vOk, vComp, vRun) = compileAndRunRepoNimTest(ctx, "tests/f0/test_validation_strict.nim", "test_validation_strict", timeoutS = 50.0)
  t.check(vOk, "compile test_validation_strict failed: " & vComp.stderrRaw)
  if vOk:
    t.check(vRun.returncode == 0, "test_validation_strict failed rc=" & $vRun.returncode)

  let (wOk, wComp, wRun) = compileAndRunRepoNimTest(ctx, "tests/project/test_witnesses_t1_t2_t3.nim", "test_witnesses_t1_t2_t3", timeoutS = 50.0)
  t.check(wOk, "compile test_witnesses_t1_t2_t3 failed: " & wComp.stderrRaw)
  if wOk:
    t.check(wRun.returncode == 0, "test_witnesses_t1_t2_t3 failed rc=" & $wRun.returncode)
    t.check("WITNESSES_GREEN all T1/T2/T3 blocked" in wRun.stdoutRaw, "witnesses output mismatch: " & wRun.stdoutRaw)

  # Unicode-escaped duplicate key check
  var dupRejected = false
  try:
    discard parseJsonStrict("{\"check_id\":\"a\",\"\\u0063heck_id\":\"b\"}", "unicode_dup.json")
  except CaseValidationError:
    dupRejected = true
  t.check(dupRejected, "parseJsonStrict failed to reject unicode-escaped duplicate key")

  let invPath = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier1_2" / "contracts" / "verdict_done_invalid_deferred.json"
  let invDoc = parseJsonStrict(readFile(invPath), invPath)
  t.check(jsonStr(invDoc, "verdict") == "done", "invalid deferred fixture verdict != done")
  t.check(jsonStr(invDoc["results"][0], "status") == "deferred", "invalid deferred fixture status != deferred")

  t.check(classifyExit(0).exitKind == "ok", "classifyExit(0) mismatch")
  t.check(classifyExit(2).exitKind == "invalid", "classifyExit(2) mismatch")
  t.check(classifyExit(3).exitKind == "blocked", "classifyExit(3) mismatch")
  t.check(classifyExit(4).exitKind == "failed", "classifyExit(4) mismatch")
  t.check(classifyExit(5).interrupted and classifyExit(130).interrupted, "classifyExit(5/130) interrupted mismatch")
  t.check(classifyExit(-11).crashed and classifyExit(139).crashed, "classifyExit(-11/139) crash mismatch")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
