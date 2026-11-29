import std/os
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA7-003",
  "tier": 2,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-02"],
  "title": "checkOssLicense rejects Proprietary, dual Proprietary, missing license, and Commercial License markers",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let r1 = ensureWorkSubdir(ctx, "lic_prop")
  writeFile(r1 / "app.nimble", "version = \"0.1.0\"\nlicense = \"Proprietary\"\n")
  t.check(not checkOssLicense(r1).ok, "Proprietary license should fail")

  let r2 = ensureWorkSubdir(ctx, "lic_dual")
  writeFile(r2 / "app.nimble", "version = \"0.1.0\"\nlicense = \"Apache-2.0\"\nlicense = \"Proprietary\"\n")
  t.check(not checkOssLicense(r2).ok, "dual Apache-2.0 + Proprietary license should fail")

  let r3 = ensureWorkSubdir(ctx, "lic_missing")
  writeFile(r3 / "app.nimble", "version = \"0.1.0\"\n")
  t.check(not checkOssLicense(r3).ok, "missing license should fail")

  let r4 = ensureWorkSubdir(ctx, "lic_commercial")
  writeFile(r4 / "app.nimble", "version = \"0.1.0\"\nlicense = \"Apache-2.0\"\n")
  writeFile(r4 / "LICENSE", "This software is distributed under a Commercial License.\n")
  t.check(not checkOssLicense(r4).ok, "Commercial License marker in LICENSE should fail")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
