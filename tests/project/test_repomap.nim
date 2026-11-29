## Unit & integration tests for language-agnostic, budget-bounded RepoMap
## and plan_context.nim wiring (0.00 EUR spend).

import std/[os, json, strutils, times, options, tables, sequtils]
import nimfactory/contracts/[ids, context, planning]
import nimfactory/context
import nimfactory/project/[plan_context, recipe]

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_repomap_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

# 1. Empty directory returns valid empty RepoMap without error.
block emptyDirSafe:
  let dir = tmpPath("empty")
  createDir(dir)
  defer: removeDir(dir)
  let m = buildRepoMap(dir)
  validateRepoMap(m)
  doAssert m.schema == RepoMapSchema
  doAssert m.entries.len == 0
  doAssert m.usedTokens == 0
  doAssert not m.truncated
  let ctx = buildAskContext(dir, "Créer un script minimal.")
  doAssert ctx.ok, ctx.error
  doAssert ctx.sources.len == 0
  doAssert ctx.repoMap.entries.len == 0
  echo "repomap_empty_dir: ok"

# 2. Multi-language symbol extraction + SkipTreeNames/oracle/node_modules/symlink skipping.
block multiLanguageAndSkip:
  let dir = tmpPath("multilang")
  createDir(dir / "src")
  createDir(dir / "tests")
  createDir(dir / "oracle")
  createDir(dir / "node_modules" / "pkg")
  createDir(dir / "build")
  defer: removeDir(dir)

  writeFile(dir / "src" / "core.nim", """
# Comment proc fakeComment() = discard
type
  OrderItem* = object
    qty*: int
proc computeTotal*(a, b: int): int =
  a + b
""")
  writeFile(dir / "src" / "worker.py", """
# def comment_should_not_appear():
class TaskRunner:
    def run(self):
        return 1
def helper_fn(x):
    return x
""")
  writeFile(dir / "src" / "calc.c", """
// int fake_c_comment(int x)
struct Point { int x; int y; };
int add_ints(int a, int b) {
  return a + b;
}
""")
  writeFile(dir / "main.go", """
package main
type Server struct{}
func HandleRequest() {}
""")
  writeFile(dir / "tests" / "app.ts", """
export interface Config { port: number; }
export function startApp(cfg: Config) {
  return cfg.port;
}
""")
  writeFile(dir / "oracle" / "secret_oracle.py", "def oracle_fn(): pass\n")
  writeFile(dir / "node_modules" / "pkg" / "index.js", "function depFn() {}\n")
  writeFile(dir / "build" / "artifact.nim", "proc buildProc() = discard\n")

  let m = buildRepoMap(dir, budgetTokens = 4000)
  validateRepoMap(m)
  var byPath = initTable[string, RepoMapEntry]()
  for e in m.entries:
    byPath[e.path] = e

  doAssert "src/core.nim" in byPath
  doAssert byPath["src/core.nim"].language == "nim"
  doAssert byPath["src/core.nim"].symbols.anyIt("computeTotal" in it)
  doAssert not byPath["src/core.nim"].symbols.anyIt("fakeComment" in it)

  doAssert "src/worker.py" in byPath
  doAssert byPath["src/worker.py"].language == "python"
  doAssert byPath["src/worker.py"].symbols.anyIt("class TaskRunner" in it)
  doAssert byPath["src/worker.py"].symbols.anyIt("def helper_fn" in it)
  doAssert not byPath["src/worker.py"].symbols.anyIt("comment_should_not_appear" in it)

  doAssert "src/calc.c" in byPath
  doAssert byPath["src/calc.c"].language == "c"
  doAssert byPath["src/calc.c"].symbols.anyIt("add_ints" in it)

  doAssert "main.go" in byPath
  doAssert byPath["main.go"].language == "go"
  doAssert byPath["main.go"].symbols.anyIt("func HandleRequest" in it)

  doAssert "tests/app.ts" in byPath
  doAssert byPath["tests/app.ts"].language == "typescript"
  doAssert byPath["tests/app.ts"].symbols.anyIt("startApp" in it)

  doAssert "oracle/secret_oracle.py" notin byPath
  doAssert "node_modules/pkg/index.js" notin byPath
  doAssert "build/artifact.nim" notin byPath
  echo "repomap_multilang_and_skip: ok"

# 3. Oversized data file guard: NEVER leaks raw content or line-1 header; prompt < 64KB.
block oversizedDataGuard:
  let dir = tmpPath("oversized")
  createDir(dir / "src")
  createDir(dir / "data")
  defer: removeDir(dir)

  writeFile(dir / "AGENTS.md", "Keep prompts under 64KB.\n")
  writeFile(dir / "recipe.json", """
{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.py.oversized",
  "detect": {"files": ["src/main.py"], "language": "python"},
  "build": ["python3", "-m", "py_compile", "src/main.py"],
  "run": ["python3", "src/main.py"],
  "checks": [],
  "env": {}
}
""")
  writeFile(dir / "src" / "main.py", "def run_cli():\n    return 0\n")
  var big = "# OVERSIZED_DATA_HEADER\n"
  for i in 0 ..< 2500:
    big.add("ROW_" & $i & "_DO_NOT_TRUNCATE_SILENTLY_PAYLOAD_PADDING_0123456789ABCDEF\n")
  writeFile(dir / "data" / "huge_blob.txt", big)

  let loaded = loadProjectRecipe(dir)
  let intent = buildAskTaskIntent(dir, "Fix run_cli", @["build"], @["src/main.py"])
  let m = buildRepoMap(dir, budgetTokens = 1500, intent = some(intent), recipe = some(loaded.recipe))
  validateRepoMap(m)
  doAssert m.truncated
  let mJson = $repoMapToJson(m)
  doAssert "OVERSIZED_DATA_HEADER" notin mJson
  doAssert mJson.len < 65_536

  let askCtx = buildAskContext(dir, "Fix run_cli")
  doAssert askCtx.ok, askCtx.error
  doAssert "OVERSIZED_DATA_HEADER" notin askCtx.userPrompt
  doAssert "data/huge_blob.txt" notin askCtx.sourceIds
  doAssert "src/main.py" in askCtx.sourceIds
  doAssert askCtx.userPrompt.len + askCtx.systemPrompt.len < 48_000

  let implCtx = buildImplementContext(
    dir,
    %*{"goal": "Fix run_cli", "files_likely": ["src/main.py"]},
    "Fix run_cli",
    @["build"]
  )
  doAssert implCtx.ok
  doAssert "OVERSIZED_DATA_HEADER" notin implCtx.userPrompt
  doAssert implCtx.userPrompt.len + implCtx.systemPrompt.len < 48_000
  echo "repomap_oversized_guard: ok"

# 4. TaskIntent + ProjectRecipe prioritization puts focused files ahead of unrelated files.
block prioritizationOrder:
  let dir = tmpPath("prio")
  createDir(dir / "src")
  createDir(dir / "docs")
  defer: removeDir(dir)

  for i in 0 ..< 20:
    writeFile(dir / "src" / ("aaa_noise_" & $i & ".py"), "def noise_" & $i & "(): pass\n")
  writeFile(dir / "src" / "zeta_target.py", "def critical_target(): return 42\n")
  writeFile(dir / "recipe.json", """
{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.py.prio",
  "detect": {"files": ["src/zeta_target.py"], "language": "python"},
  "build": ["python3", "-m", "py_compile", "src/zeta_target.py"],
  "run": [],
  "checks": [],
  "env": {}
}
""")
  let intent = TaskIntent(
    schema: TaskIntentSchema,
    taskId: taskId("step-zeta"),
    goal: "Update critical_target in zeta_target",
    requirements: @[RequirementItem(id: requirementId("r1"), text: "critical_target", required: true)],
    expectedOutputs: @[ExpectedOutput(path: "src/zeta_target.py", channel: "workspace", description: "target")],
    acceptanceChecks: @[],
    sourceRefs: @[artifactRef("src/zeta_target.py")]
  )
  let m = buildRepoMap(dir, budgetTokens = 120, intent = some(intent))
  validateRepoMap(m)
  doAssert m.entries.len > 0
  doAssert m.entries[0].path == "src/zeta_target.py", "got first=" & m.entries[0].path
  echo "repomap_prioritization: ok"

echo "test_repomap: ok"
