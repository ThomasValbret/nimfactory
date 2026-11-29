import std/[json, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA5-004",
  "tier": 1,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-14"],
  "title": "Frugal context component probes pass and qualification corpus manifest and scenarios parse strictly",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let (ok, comp, runRes) = compileAndRunRepoNimTest(ctx, "tests/f17/test_a1_component_probes.nim", "test_a1_component_probes", timeoutS = 50.0)
  t.check(ok, "compile test_a1_component_probes failed: " & comp.stderrRaw)
  if ok:
    t.check(runRes.returncode == 0, "test_a1_component_probes failed rc=" & $runRes.returncode)
    t.check("test_a1_component_probes: ok" in runRes.stdoutRaw, "unexpected stdout: " & runRes.stdoutRaw)

  let qualDir = ctx.repoRoot / "tests" / "fixtures" / "qualification"
  let manPath = qualDir / "corpus_manifest.json"
  let man = parseJsonStrict(readFile(manPath), manPath)
  let items = man.getOrDefault("items")
  t.check(items.kind == JArray and items.len == 10, "corpus_manifest expected 10 items, got " & $items.len)
  if items.kind == JArray:
    for item in items.elems:
      let rel = jsonStr(item, "path")
      t.check(rel.len > 0 and fileExists(qualDir / rel), "missing qualification corpus item: " & rel)

  for sc in ["qual-old-constraint-relevant.json", "qual-user-correction.json"]:
    let sp = qualDir / "scenarios" / sc
    t.check(fileExists(sp), "missing scenario: " & sp)
    if fileExists(sp):
      let doc = parseJsonStrict(readFile(sp), sp)
      t.check(doc.kind == JObject, sc & " invalid JSON object")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
