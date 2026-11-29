import std/os
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA7-001",
  "tier": 2,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-02"],
  "title": "checkKeysSecurity fails on missing .gitignore, missing .keys entry, tracked .keys, and git history .keys",
  "mode": "offline",
  "requires_toolchains": ["git"],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc initGitRepo(dir: string) =
  createDir(dir)
  discard runExternalCommand("git", ["init"], cwd = dir)
  discard runExternalCommand("git", ["config", "user.email", "test@example.com"], cwd = dir)
  discard runExternalCommand("git", ["config", "user.name", "Test"], cwd = dir)

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  # 1. Missing .gitignore
  let r1 = ensureWorkSubdir(ctx, "repo_no_ignore")
  initGitRepo(r1)
  t.check(not checkKeysSecurity(r1).ok, "missing .gitignore should fail")

  # 2. .gitignore lacking .keys
  let r2 = ensureWorkSubdir(ctx, "repo_bad_ignore")
  initGitRepo(r2)
  writeFile(r2 / ".gitignore", "build/\n")
  t.check(not checkKeysSecurity(r2).ok, ".gitignore lacking .keys should fail")

  # 3. Tracked .keys
  let r3 = ensureWorkSubdir(ctx, "repo_tracked")
  initGitRepo(r3)
  writeFile(r3 / ".gitignore", ".keys\n")
  writeFile(r3 / ".keys", "dummy\n")
  discard runExternalCommand("git", ["add", "-f", ".keys", ".gitignore"], cwd = r3)
  discard runExternalCommand("git", ["commit", "-m", "track keys"], cwd = r3)
  t.check(not checkKeysSecurity(r3).ok, "tracked .keys should fail")

  # 4. Committed-then-deleted .keys in git history
  let r4 = ensureWorkSubdir(ctx, "repo_history")
  initGitRepo(r4)
  writeFile(r4 / ".gitignore", ".keys\n")
  writeFile(r4 / ".keys", "dummy\n")
  discard runExternalCommand("git", ["add", "-f", ".keys", ".gitignore"], cwd = r4)
  discard runExternalCommand("git", ["commit", "-m", "add keys"], cwd = r4)
  discard runExternalCommand("git", ["rm", ".keys"], cwd = r4)
  discard runExternalCommand("git", ["commit", "-m", "remove keys"], cwd = r4)
  t.check(not checkKeysSecurity(r4).ok, ".keys in git history should fail")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
