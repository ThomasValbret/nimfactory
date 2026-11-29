import std/os
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA7-004",
  "tier": 2,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-02", "F-09"],
  "title": "checkNoInjectInProduction catches src/inject/ paths, sneaky SkipTreeNames comments, and tree_id bypass",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let r1 = ensureWorkSubdir(ctx, "repo_fs_inject")
  writeProjectFile(r1, "src/inject/stub.json", "{}\n")
  t.check(not checkNoInjectInProduction(r1, scanSourceRefs = false).ok, "src/inject/stub.json should fail")

  let r2 = ensureWorkSubdir(ctx, "repo_sneaky")
  writeProjectFile(r2, "src/sneaky.nim", "let route = \"inject\" # SkipTreeNames\n")
  t.check(not checkNoInjectInProduction(r2, scanSourceRefs = true).ok, "sneaky.nim should fail")

  let r3 = ensureWorkSubdir(ctx, "repo_tree_id_bypass")
  writeProjectFile(r3, "src/nimfactory/project/tree_id.nim", "const SkipTreeNames = [\"inject\"]; let route = \"inject\"\n")
  t.check(not checkNoInjectInProduction(r3, scanSourceRefs = true).ok, "tree_id bypass should fail")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
