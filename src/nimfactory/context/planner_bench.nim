## Offline bench: planner source collection v1 (alphabetical) vs v2 (RepoMap + explore).

import std/[os, strutils, times, json, options]
import ../contracts/[planning, ids]
import ./[repomap, explore]

type
  PlannerBenchMode* = enum
    pbmV1Alpha = "v1_alpha"
    pbmV2Targeted = "v2_targeted"

  PlannerBenchRow* = object
    mode*: PlannerBenchMode
    corpus*: string
    filesSelected*: int
    firstPath*: string
    targetRank*: int            ## 1-based rank of expected target; 0 if missing
    elapsedMs*: int64
    emptySearches*: int

  PlannerBenchReport* = object
    rows*: seq[PlannerBenchRow]
    generatedAt*: string

proc collectAlpha*(cwd: string; maxFiles = 16): seq[string] =
  ## Legacy v1: first files in alphabetical walk order (no intent scoring).
  let walked = walkWorkspaceFiles(cwd)
  result = @[]
  for item in walked:
    if result.len >= maxFiles:
      break
    let lang = detectLanguage(item.relPath)
    if lang in ["binary", "data"]:
      continue
    result.add(item.relPath)

proc collectV2*(
    cwd: string;
    intent: TaskIntent;
    maxFiles = 16;
    budgetTokens = 2_000): tuple[paths: seq[string]; emptySearches: int; explore: ExploreReport] =
  let explore = exploreWorkspace(cwd, intent)
  let m = buildRepoMap(
    cwd,
    budgetTokens = budgetTokens,
    intent = some(intent),
    focusPaths = explore.focusPaths
  )
  var paths: seq[string] = @[]
  for e in m.entries:
    if paths.len >= maxFiles:
      break
    if e.language in ["binary", "data"]:
      continue
    paths.add(e.path)
  (paths, explore.emptyLabels.len, explore)

proc rankOf(paths: seq[string]; target: string): int =
  let t = target.strip().replace('\\', '/')
  for i, p in paths:
    if p == t:
      return i + 1
  0

proc runPlannerBench*(
    corpora: openArray[tuple[name, cwd, target, goal: string]]): PlannerBenchReport =
  result = PlannerBenchReport(generatedAt: $now())
  for c in corpora:
    if not dirExists(c.cwd):
      continue
    let intent = TaskIntent(
      schema: TaskIntentSchema,
      taskId: taskId("bench-" & c.name),
      goal: c.goal,
      requirements: @[RequirementItem(
        id: requirementId("r1"), text: c.goal, required: true)],
      exclusions: @[],
      expectedOutputs: @[ExpectedOutput(
        path: c.target, channel: "workspace", description: "bench target")],
      acceptanceChecks: @[],
      sourceRefs: @[artifactRef(c.target)]
    )
    block v1:
      let t0 = epochTime()
      let paths = collectAlpha(c.cwd)
      let ms = int64((epochTime() - t0) * 1000.0)
      result.rows.add(PlannerBenchRow(
        mode: pbmV1Alpha,
        corpus: c.name,
        filesSelected: paths.len,
        firstPath: (if paths.len > 0: paths[0] else: ""),
        targetRank: rankOf(paths, c.target),
        elapsedMs: ms,
        emptySearches: 0
      ))
    block v2:
      let t0 = epochTime()
      let (paths, empties, _) = collectV2(c.cwd, intent)
      let ms = int64((epochTime() - t0) * 1000.0)
      result.rows.add(PlannerBenchRow(
        mode: pbmV2Targeted,
        corpus: c.name,
        filesSelected: paths.len,
        firstPath: (if paths.len > 0: paths[0] else: ""),
        targetRank: rankOf(paths, c.target),
        elapsedMs: ms,
        emptySearches: empties
      ))

proc plannerBenchToJson*(r: PlannerBenchReport): JsonNode =
  var rows = newJArray()
  for row in r.rows:
    rows.add(%*{
      "mode": $row.mode,
      "corpus": row.corpus,
      "files_selected": row.filesSelected,
      "first_path": row.firstPath,
      "target_rank": row.targetRank,
      "elapsed_ms": row.elapsedMs,
      "empty_searches": row.emptySearches
    })
  %*{
    "schema": "nimfactory.planner-bench/0.1",
    "generated_at": r.generatedAt,
    "rows": rows
  }
