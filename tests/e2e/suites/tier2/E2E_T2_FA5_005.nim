import std/[json, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA5-005",
  "tier": 2,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-14", "F-15"],
  "title": "Zero direct SDK callTool() calls in src/, execution.nim present, and negative qualification scenarios parse strictly",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let srcDir = ctx.repoRoot / "src"
  var scanned = 0
  for fp in walkDirRec(srcDir):
    if fp.endsWith(".nim"):
      inc scanned
      var idx = 0
      for line in readFile(fp).splitLines():
        inc idx
        t.check("callTool(" notin line, fp & ":" & $idx & " invokes callTool(")
  t.check(scanned > 0, "no .nim files scanned in src/")

  let execFile = ctx.repoRoot / "vendor" / "NimAgentLibrary" / "src" / "nimagent" / "core" / "execution.nim"
  t.check(fileExists(execFile), "missing SDK execution.nim: " & execFile)

  let scDir = ctx.repoRoot / "tests" / "fixtures" / "qualification" / "scenarios"
  for sc in [
    "qual-indispensable-small-skill-dep.json",
    "qual-false-small-model-ids.json",
    "qual-bulky-irrelevant-skill.json",
  ]:
    let sp = scDir / sc
    t.check(fileExists(sp), "missing scenario: " & sp)
    if fileExists(sp):
      let doc = parseJsonStrict(readFile(sp), sp)
      t.check(doc.kind == JObject, sc & " invalid JSON")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
