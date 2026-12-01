## Lot 3 acceptance: planner v2 — persistent intents, exclusions, targeted
## explore (non-alphabetical), empty-search negatives, v1 vs v2 bench ranks,
## and multi-file ChangeSet with exclusion refuse (proof gate unchanged).

import std/[os, json, strutils, times, sequtils]
import nimfactory/contracts/[ids, planning]
import nimfactory/context/[explore, planner_bench]
import nimfactory/mission/apply
import nimfactory/project/[plan_context, types, tree_id]

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_p2_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

# --- MockLlm role routing: implement prompt must not look like the planner ---
block implementPromptNotPlanner:
  doAssert "planificateur" notin ImplementSystemPrompt.toLowerAscii
  doAssert "planner" notin ImplementSystemPrompt.toLowerAscii
  echo "implement_prompt_not_planner: ok"

# --- Persistent mission objective + sibling step state in implement context ---
block persistentIntentAndSiblings:
  let dir = tmpPath("persist")
  createDir(dir / "src")
  defer: removeDir(dir)
  writeFile(dir / "src" / "app.py", "def add(a, b):\n    return a + b\n")
  writeFile(dir / "recipe.json", """
{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.py.persist",
  "detect": {"files": ["src/app.py"], "language": "python"},
  "build": ["python3", "-m", "py_compile", "src/app.py"],
  "run": [],
  "checks": [],
  "env": {}
}
""")
  var doc = ProjectDoc(
    kind: "project",
    projectId: "persist-demo",
    cwd: dir,
    objective: "Livrer add() et ses tests unitaires",
    mandatoryCheckIds: @["compile", "unit_tests"],
    steps: @[
      ProjectStep(id: "s1", title: "Implémenter add", status: ssDone,
                  criteria: @["compile"]),
      ProjectStep(id: "s2", title: "Ajouter tests", status: ssPending,
                  dependsOn: @["s1"], criteria: @["unit_tests"])
    ]
  )
  let mandate = %*{
    "goal": "Ajouter tests",
    "step_id": "s2",
    "files_likely": ["tests/test_app.py", "src/app.py"],
    "exclusions": ["vendor/", "docs/secret.md"],
    "constraints": ["ne pas casser add"]
  }
  let ctx = buildImplementContext(
    dir, mandate, "Ajouter tests", @["unit_tests"], doc = doc)
  doAssert ctx.ok, ctx.error
  doAssert "Livrer add() et ses tests unitaires" in ctx.userPrompt
  doAssert "État des étapes sœurs" in ctx.userPrompt
  doAssert "s1" in ctx.userPrompt and "s2" in ctx.userPrompt
  doAssert "<courante>" in ctx.userPrompt
  doAssert "Exclusions (ne pas toucher)" in ctx.userPrompt
  doAssert "docs/secret.md" in ctx.userPrompt
  doAssert ctx.taskIntent.exclusions == @["vendor", "docs/secret.md"]
  doAssert ctx.taskIntent.requirements.len >= 2
  var sawMission = false
  for r in ctx.taskIntent.requirements:
    if "Livrer add()" in r.text:
      sawMission = true
  doAssert sawMission, "mission objective must persist into TaskIntent"
  let checkIds = ctx.taskIntent.acceptanceChecks.mapIt($it)
  doAssert "compile" in checkIds
  doAssert "unit_tests" in checkIds
  echo "persistent_intent_and_siblings: ok"

# --- Exploration is targeted (zeta ahead of aaa noise); empty searches recorded ---
block targetedExploreAndNegatives:
  let dir = tmpPath("explore")
  createDir(dir / "src")
  defer: removeDir(dir)
  for i in 0 ..< 12:
    writeFile(dir / "src" / ("aaa_noise_" & $i & ".py"), "def noise_" & $i & "(): pass\n")
  writeFile(dir / "src" / "zeta_target.py", "def critical_target(): return 42\n")
  let intent = TaskIntent(
    schema: TaskIntentSchema,
    taskId: taskId("explore-1"),
    goal: "Update critical_target helper",
    requirements: @[RequirementItem(
      id: requirementId("r1"), text: "critical_target must stay pure", required: true)],
    exclusions: @[],
    expectedOutputs: @[ExpectedOutput(
      path: "src/zeta_target.py", channel: "workspace", description: "target")],
    acceptanceChecks: @[],
    sourceRefs: @[artifactRef("src/zeta_target.py")]
  )
  let report = exploreWorkspace(dir, intent)
  doAssert report.queries.len > 0
  doAssert "src/zeta_target.py" in report.focusPaths or report.hits.len > 0
  # Force an empty search label into the read-set path.
  var emptyIntent = intent
  emptyIntent.goal = "xyzzy_no_such_symbol_abcdef"
  emptyIntent.requirements = @[RequirementItem(
    id: requirementId("r2"), text: "xyzzy_no_such_symbol_abcdef", required: true)]
  emptyIntent.expectedOutputs = @[]
  let emptyReport = exploreWorkspace(dir, emptyIntent, maxQueries = 2)
  doAssert emptyReport.emptyLabels.len > 0, "empty searches must be recorded"
  for lab in emptyReport.emptyLabels:
    doAssert lab.startsWith(".nimfactory/explore_miss/")
  let (reads, negs) = buildSeedReadSets(dir, @["src/zeta_target.py"], emptyReport.emptyLabels)
  doAssert "src/zeta_target.py" in reads
  doAssert negs.len >= emptyReport.emptyLabels.len
  echo "targeted_explore_and_negatives: ok"

# --- Bench: v2 ranks the functional target ahead of alphabetical v1 on noise corpus ---
block plannerBenchV1VsV2:
  let dir = tmpPath("bench")
  createDir(dir / "src")
  defer: removeDir(dir)
  for i in 0 ..< 20:
    writeFile(dir / "src" / ("aaa_noise_" & $i & ".py"), "def noise_" & $i & "(): pass\n")
  writeFile(dir / "src" / "zeta_target.py", "def critical_target(): return 42\n")
  let report = runPlannerBench(@[
    (name: "noise_corpus", cwd: dir, target: "src/zeta_target.py",
     goal: "Update critical_target in zeta_target")
  ])
  doAssert report.rows.len == 2
  var v1Rank = 0
  var v2Rank = 0
  for row in report.rows:
    if row.mode == pbmV1Alpha: v1Rank = row.targetRank
    if row.mode == pbmV2Targeted: v2Rank = row.targetRank
  doAssert v1Rank == 0 or v1Rank > 1,
    "v1 alphabetical should not put zeta first (rank=" & $v1Rank & ")"
  doAssert v2Rank == 1, "v2 targeted should rank zeta first, got " & $v2Rank
  let j = plannerBenchToJson(report)
  doAssert j{"schema"}.getStr == "nimfactory.planner-bench/0.1"
  doAssert j{"rows"}.len == 2
  echo "planner_bench_v1_vs_v2: ok"

# --- Multi-file ChangeSet OK; exclusions refuse without writing ---
block multiFileAndExclusionRefuse:
  let repo = tmpPath("excl_repo")
  createDir(repo / "src")
  defer: removeDir(repo)
  writeFile(repo / "src" / "app.py", "def add(a, b):\n    return 0\n")
  createDir(repo / "docs")
  writeFile(repo / "docs" / "secret.md", "SECRET\n")

  let csJson = %*{
    "schema": "nimfactory.changeset/0.2",
    "step_id": "step_multi",
    "ops": [
      {"kind": "patch", "path": "src/app.py",
       "search": "return 0", "replace": "return a + b"},
      {"kind": "create", "path": "tests/test_app.py",
       "content": "assert True\n"}
    ],
    "rationale": "multi-file functional step"
  }
  let cs = normalizeProposalInput(csJson, "step_multi")
  let wt = tmpPath("excl_wt")
  defer:
    if dirExists(wt): removeDir(wt)
  let before = treeIdForDir(repo)
  let okRes = applyChangeSet(repo, wt, cs, expectedBase = before,
                             exclusions = @["docs/secret.md"])
  doAssert okRes.ok, okRes.message
  doAssert okRes.changedFiles.len == 2
  doAssert okRes.appliedTreeId.startsWith("tree-sha256-")

  let badJson = %*{
    "schema": "nimfactory.changeset/0.2",
    "step_id": "step_bad",
    "ops": [
      {"kind": "replace", "path": "docs/secret.md", "content": "LEAK\n"}
    ],
    "rationale": "must refuse"
  }
  let bad = normalizeProposalInput(badJson, "step_bad")
  let wt2 = tmpPath("excl_wt2")
  defer:
    if dirExists(wt2): removeDir(wt2)
  let refused = applyChangeSet(repo, wt2, bad, exclusions = @["docs/secret.md"])
  doAssert not refused.ok
  doAssert refused.refuseCode == "excluded_path"
  doAssert not dirExists(wt2) or not fileExists(wt2 / "docs" / "secret.md") or
           readFile(repo / "docs" / "secret.md") == "SECRET\n"
  doAssert readFile(repo / "docs" / "secret.md") == "SECRET\n"
  echo "multi_file_and_exclusion_refuse: ok"

# --- Done remains proof-gated: comment-only / empty ops still refused ---
block proofGateUnchanged:
  let repo = tmpPath("proof")
  createDir(repo / "src")
  defer: removeDir(repo)
  writeFile(repo / "src" / "app.py", "def add(a, b):\n    return a + b\n")
  let emptyCs = ChangeSetProposal(
    schema: ChangeSetProposalSchema,
    stepId: stepId("s"),
    ops: @[],
    rationale: "noop"
  )
  let wt = tmpPath("proof_wt")
  defer:
    if dirExists(wt): removeDir(wt)
  let r = applyChangeSet(repo, wt, emptyCs)
  doAssert not r.ok
  doAssert r.refuseCode == "missing_patch"
  echo "proof_gate_unchanged: ok"

echo "test_planner_v2: ok"
