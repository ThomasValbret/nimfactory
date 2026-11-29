import std/[os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA7-002",
  "tier": 2,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-01", "F-02"],
  "title": "checkSdkReadonly detects uncommitted SDK modifications and SOURCE_REVISION SHA mismatch",
  "mode": "offline",
  "requires_toolchains": ["git"],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let repo = ensureWorkSubdir(ctx, "repo_root")
  let sdk = repo / "vendor" / "NimAgentLibrary"
  createDir(sdk)
  discard runExternalCommand("git", ["init"], cwd = sdk)
  discard runExternalCommand("git", ["config", "user.email", "test@example.com"], cwd = sdk)
  discard runExternalCommand("git", ["config", "user.name", "Test"], cwd = sdk)
  writeFile(sdk / "lib.nim", "const v* = 1\n")
  discard runExternalCommand("git", ["add", "lib.nim"], cwd = sdk)
  discard runExternalCommand("git", ["commit", "-m", "init"], cwd = sdk)
  let headRes = runExternalCommand("git", ["rev-parse", "HEAD"], cwd = sdk)
  let sha = headRes.stdoutRaw.strip()

  writeFile(repo / "SOURCE_REVISION", "NimAgentLibrary=" & sha & "\n")
  t.check(checkSdkReadonly(repo, @[sdk]).ok, "clean matching SDK should pass")

  # Dirty SDK
  writeFile(sdk / "lib.nim", "const v* = 2\n")
  t.check(not checkSdkReadonly(repo, @[sdk]).ok, "dirty SDK should fail")
  discard runExternalCommand("git", ["checkout", "--", "lib.nim"], cwd = sdk)

  # Mismatched SOURCE_REVISION
  writeFile(repo / "SOURCE_REVISION", "NimAgentLibrary=0000000000000000000000000000000000000000\n")
  t.check(not checkSdkReadonly(repo, @[sdk]).ok, "mismatched SOURCE_REVISION should fail")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
