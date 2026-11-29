import std/[json, os, strutils]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T4-FA7-006",
  "tier": 4,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-01", "F-02"],
  "title": "Workload T4-06: Security, Key Isolation, Read-Only SDK, OSS License & Zero src/inject/ Audit",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 60,
  "description": "Offline security audit verifying .keys gitignore/untracked/history, NimAgentLibrary & nimgraph read-only SHAs, OSI Apache-2.0 license, and zero src/inject/ directory (with M3 scan_source_refs gated outside baseline offline)."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  var details = newJObject()
  var checksArr = newJArray()

  let keysRes = checkKeysSecurity(ctx.repoRoot)
  checksArr.add(keysRes.toJson())
  t.check(keysRes.ok, "SEC-KEYS-01 failed: " & keysRes.findings.join(", "))

  let sdkRes = checkSdkReadonly(ctx.repoRoot)
  checksArr.add(sdkRes.toJson())
  t.check(sdkRes.ok, "SEC-SDK-02 failed: " & sdkRes.findings.join(", "))

  let ossRes = checkOssLicense(ctx.repoRoot)
  checksArr.add(ossRes.toJson())
  t.check(ossRes.ok, "SEC-OSS-03 failed: " & ossRes.findings.join(", "))

  # Verify zero src/inject/ directory on all milestones (including M1 baseline).
  # M3's scanSourceRefs=true check is enforced in E2E-T3-FA1-FA7-003 (requires_binary).
  let noInjectFs = checkNoInjectInProduction(ctx.repoRoot, scanSourceRefs = false)
  checksArr.add(noInjectFs.toJson())
  t.check(noInjectFs.ok, "SEC-INJECT-04 (filesystem) failed: " & noInjectFs.findings.join(", "))

  # Verify SOURCE_REVISION exists and does not expose secrets
  let srcRevPath = ctx.repoRoot / "SOURCE_REVISION"
  t.check(fileExists(srcRevPath), "SOURCE_REVISION missing")
  if fileExists(srcRevPath):
    let revText = readFile(srcRevPath)
    t.check("sk-" notin revText, "Unexpected sk- token in SOURCE_REVISION")

  details["checks"] = checksArr
  details["scan_source_refs_offline"] = %false
  trackerToOutcome(ctx, t, details = details)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
