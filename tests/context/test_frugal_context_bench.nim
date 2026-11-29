## Frugal SeedAssembler, PreparationCache read-set & negative-dependency tests,
## and reproducible naive vs frugal token benchmark across multi-language fixtures.

import std/[json, math, os, sets, strutils]
import nimfactory/contracts/[ids, errors, context]
import nimfactory/context
import nimfactory/project/plan_context

proc naiveWorkspaceTokens(root: string): tuple[files: int, bytes: int, tokens: int] =
  var skipSet = toHashSet([
    ".git", "build", "nimcache", "node_modules", "oracle", "inject",
    "dist", "target", "vendor", ".venv", "venv"
  ])
  var stack = @[root]
  while stack.len > 0:
    let cur = stack.pop()
    for kind, path in walkDir(cur):
      let name = extractFilename(path)
      if kind in {pcDir, pcLinkToDir}:
        if name notin skipSet:
          stack.add(path)
      elif kind in {pcFile, pcLinkToFile}:
        let ext = splitFile(path).ext.toLowerAscii()
        if ext in [".db", ".sqlite", ".sqlite3", ".png", ".jpg", ".pyc", ".o"]:
          continue
        try:
          let raw = readFile(path)
          inc result.files
          result.bytes += raw.len
          result.tokens += estimateTokens(raw)
        except CatchableError:
          discard

# 1. SeedAssembler budget enforcement & omission accounting
block seedAssemblerContract:
  let binding = ModelBinding(provider: "gemini", model: "gemini-2.5-flash", maxTokens: 1024)
  let order = PrepOrder(
    schema: PrepOrderSchema,
    stage: "step",
    purpose: "implement",
    maxInputTokens: 500,
    outputReserveTokens: 200
  ) # available = 300

  let reqOk = @[
    Fragment(fragmentId: fragmentId("sys"), kind: fkInstruction,
      content: repeat("a", 200), derivation: "exact", required: true), # 50 tok
    Fragment(fragmentId: fragmentId("task"), kind: fkTask,
      content: repeat("b", 200), derivation: "exact", required: true), # 50 tok
    Fragment(fragmentId: fragmentId("opt1"), kind: fkEvidence,
      content: repeat("c", 600), derivation: "slice", required: false), # 150 tok (fits -> 250)
    Fragment(fragmentId: fragmentId("opt2"), kind: fkEvidence,
      content: repeat("d", 600), derivation: "slice", required: false)  # 150 tok (drops)
  ]
  let seed = assembleSeed(order, binding, reqOk, budgetScope = "default")
  validateSeed(seed)
  doAssert seed.receipt.included == @[fragmentId("sys"), fragmentId("task"), fragmentId("opt1")]
  doAssert seed.receipt.omitted.len == 1
  doAssert seed.receipt.omitted[0].fragmentId == fragmentId("opt2")
  doAssert seed.receipt.omitted[0].reason == "budget_exceeded"
  doAssert seed.receipt.tokenAccounting.inputTokens == 250
  doAssert seed.receipt.tokenAccounting.margin == 50

  # Same inputs -> identical deterministic seedId
  let seed2 = assembleSeed(order, binding, reqOk, budgetScope = "default")
  doAssert seed.seedId == seed2.seedId

  # Required overflow raises fecBudgetExhausted — never silent truncation
  var raisedBudgetErr = false
  let reqTooBig = @[
    Fragment(fragmentId: fragmentId("sys"), kind: fkInstruction,
      content: repeat("x", 1600), derivation: "exact", required: true) # 400 > 300
  ]
  try:
    discard assembleSeed(order, binding, reqTooBig, budgetScope = "default")
  except FactoryError as fe:
    raisedBudgetErr = (fe.code == fecBudgetExhausted)
  doAssert raisedBudgetErr, "Required overflow must raise fecBudgetExhausted"
  echo "seed_assembler_contract: ok"

# 2. PreparationCache read-set hash & negative-dependency invalidation
block cacheReadSetAndNegativeDeps:
  let dir = getTempDir() / ("nf_cache_test_" & $getCurrentProcessId())
  if dirExists(dir): removeDir(dir)
  createDir(dir / "src")
  defer: removeDir(dir)

  writeFile(dir / "recipe.json", """{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.python.cli",
  "detect": {"files": ["src/app.py"], "language": "python"},
  "scaffold": null,
  "build": ["python3", "-m", "compileall", "-q", "src"],
  "run": ["python3", "src/app.py"],
  "checks": [],
  "env": {"PYTHONDONTWRITEBYTECODE": "1"}
}
""")
  writeFile(dir / "src" / "app.py", "def run():\n    return 1\n")

  let cache = newPreparationCache()
  let first = assemblePlanSeed(dir, "Add greet()", maxInputTokens = 8000, cache = cache)
  doAssert first.ctx.ok, first.ctx.error
  doAssert cache.misses == 1
  doAssert cache.hits == 0
  doAssert cache.invalidations == 0

  # Unchanged workspace -> cache hit
  let second = assemblePlanSeed(dir, "Add greet()", maxInputTokens = 8000, cache = cache)
  doAssert second.ctx.ok
  doAssert cache.hits == 1
  doAssert second.seed.seedId == first.seed.seedId

  # Modify read-set file -> cache invalidation
  writeFile(dir / "src" / "app.py", "def run():\n    return 2\n")
  let third = assemblePlanSeed(dir, "Add greet()", maxInputTokens = 8000, cache = cache)
  doAssert third.ctx.ok
  doAssert cache.invalidations == 1

  # Negative dependency (AGENTS.md did not exist before, now appears) -> cache invalidation
  writeFile(dir / "AGENTS.md", "# Project rules\n")
  let fourth = assemblePlanSeed(dir, "Add greet()", maxInputTokens = 8000, cache = cache)
  doAssert fourth.ctx.ok
  doAssert cache.invalidations == 2
  echo "cache_read_set_and_negative_deps: ok"

# 3. Reproducible Naive vs Frugal Benchmark across multi-language fixtures
block naiveVsFrugalBenchmark:
  let root = currentSourcePath().parentDir.parentDir.parentDir
  let corpuses = @[
    (name: "demo_tasks_cli (Nim)", path: root / "fixtures" / "demo_tasks_cli",
     prompt: "Ajouter export-csv sans casser list", stepMax: 2400,
     filesLikely: @["src/demo_tasks.nim"]),
    (name: "loan_notebook (Python)", path: root / "fixtures" / "loan_notebook",
     prompt: "Permettre la restitution d'un pret avec persistance SQLite", stepMax: 2400,
     filesLikely: @["skeleton/app.py"]),
    (name: "industrial_suite (Multi-lang)", path: root / "tests" / "e2e" / "fixtures" / "tier3_4" / "workspaces" / "industrial_suite",
     prompt: "Complete pipeline step", stepMax: 2400,
     filesLikely: @["src/ingest/parser.py"]),
    (name: "oversized_context_py (Python oversized)", path: root / "tests" / "e2e" / "fixtures" / "tier3_4" / "workspaces" / "oversized_context_py",
     prompt: "Update app configuration cleanly", stepMax: 2000,
     filesLikely: @["src/main.py"])
  ]

  var totalNaiveTok = 0
  var totalFrugalTok = 0
  var resultsJson = newJArray()
  for c in corpuses:
    if not dirExists(c.path):
      continue
    let naive = naiveWorkspaceTokens(c.path)
    # Naive prompt sends SystemInstruction + Task + ALL workspace sources verbatim
    let naivePromptTok = estimateTokens(ImplementSystemPrompt) + estimateTokens(c.prompt) + naive.tokens
    let mandate = %*{"files_likely": c.filesLikely}
    let frugalSeed = assembleStepSeed(
      cwd = c.path,
      title = c.name,
      userTaskPrompt = c.prompt,
      mandate = mandate,
      maxInputTokens = c.stepMax,
      outputReserveTokens = 512
    )
    let frugalTok = frugalSeed.receipt.tokenAccounting.inputTokens
    doAssert frugalTok <= (c.stepMax - 512), "Frugal seed exceeded step input ceiling"
    let ratio =
      if naivePromptTok > 0:
        round((1.0 - float(frugalTok) / float(naivePromptTok)) * 1000.0) / 10.0
      else: 0.0
    totalNaiveTok += naivePromptTok
    totalFrugalTok += frugalTok
    resultsJson.add(%*{
      "corpus": c.name,
      "naive_files": naive.files,
      "naive_tokens": naivePromptTok,
      "frugal_tokens": frugalTok,
      "included_fragments": frugalSeed.receipt.included.len,
      "omitted_fragments": frugalSeed.receipt.omitted.len,
      "savings_pct": ratio
    })

  let totalSavingsPct =
    if totalNaiveTok > 0:
      round((1.0 - float(totalFrugalTok) / float(totalNaiveTok)) * 1000.0) / 10.0
    else: 0.0
  doAssert totalFrugalTok < totalNaiveTok,
    "Expected frugal tokens < naive tokens (" & $totalFrugalTok & " vs " & $totalNaiveTok & ")"
  echo "FRUGAL_BENCHMARK_JSON=" & $(%*{
    "total_naive_tokens": totalNaiveTok,
    "total_frugal_tokens": totalFrugalTok,
    "total_savings_pct": totalSavingsPct,
    "corpuses": resultsJson
  })
  echo "frugal_benchmark: ok"
