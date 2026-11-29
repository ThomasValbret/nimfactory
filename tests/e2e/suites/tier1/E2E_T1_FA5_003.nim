import std/[os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA5-003",
  "tier": 1,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-04", "F-13", "F-15"],
  "title": "Contracts purity and NimAgent message codec roundtrip/fidelity unit suites pass",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  for (relPath, binName) in [
    ("tests/f0/test_contracts_purity.nim", "test_contracts_purity"),
    ("tests/f0/test_message_roundtrip.nim", "test_message_roundtrip"),
    ("tests/f0/test_message_codec_fidelity.nim", "test_message_codec_fidelity"),
  ]:
    let (ok, comp, runRes) = compileAndRunRepoNimTest(ctx, relPath, binName, timeoutS = 50.0)
    t.check(ok, "compile " & relPath & " failed: " & comp.stderrRaw)
    if ok:
      t.check(runRes.returncode == 0, relPath & " failed rc=" & $runRes.returncode)

  var filesToScan: seq[string] = @[]
  let cFile = ctx.repoRoot / "src" / "nimfactory" / "contracts.nim"
  if fileExists(cFile):
    filesToScan.add(cFile)
  let cDir = ctx.repoRoot / "src" / "nimfactory" / "contracts"
  if dirExists(cDir):
    for p in walkDirRec(cDir):
      if p.endsWith(".nim"):
        filesToScan.add(p)

  t.check(filesToScan.len > 0, "no contract nim files found")
  for fp in filesToScan:
    var idx = 0
    for line in readFile(fp).splitLines():
      inc idx
      let s = line.strip()
      if s.startsWith("import ") or s.startsWith("from "):
        let low = s.toLowerAscii()
        for forbidden in ["nimagent", "nimgraph", "sqlite", "asynchttpserver"]:
          t.check(forbidden notin low, fp & ":" & $idx & " forbidden import: " & s)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
