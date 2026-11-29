## Unit & integration tests for declarative nimfactory.recipe/0.2 loader,
## validator, detector, scaffold safety, prompt summary, and multi-language verification.

import std/[os, json, strutils, tempfiles, options]
import nimfactory/contracts/[ids, checks, planning, errors]
import nimfactory/project/[recipe, verify, plan_context]

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_recipe_v02 assertion failed: " & msg)

proc testMigratedFixturesAndRecipes() =
  let fixturePaths = [
    "fixtures/demo_tasks_cli",
    "fixtures/demo_tasks_cli_neg",
    "fixtures/loan_notebook",
    "fixtures/word_tally",
    "fixtures/longueur_py",
    "fixtures/linked_two_files"
  ]
  for fp in fixturePaths:
    let loaded = tryLoadProjectRecipe(fp)
    check(loaded.found, "expected recipe.json in " & fp & ": " & loaded.error)
    check(loaded.error.len == 0, "unexpected error loading " & fp & ": " & loaded.error)
    check(loaded.recipe.schema == RecipeSchema, "schema mismatch in " & fp)
    let strictParsed = projectRecipeFromJsonStrict(readFile(fp / "recipe.json"))
    check($strictParsed.recipeId == $loaded.recipe.recipeId, "strict roundtrip id for " & fp)

  let canonicalRecipes = [
    "recipes/demo_tasks_cli.recipe.json",
    "recipes/loan_notebook.recipe.json",
    "recipes/word_tally.recipe.json",
    "recipes/longueur_py.recipe.json",
    "recipes/linked_two_files.recipe.json"
  ]
  for rp in canonicalRecipes:
    check(fileExists(rp), "missing canonical recipe: " & rp)
    let r = loadRecipeFromFile(rp)
    check(r.schema == RecipeSchema, "canonical schema mismatch: " & rp)
    check(recipeCheckIds(r).len > 0, "canonical recipe has checks: " & rp)

proc testLoaderFailClosedAndHelpers() =
  let root = createTempDir("nf_recipe_v02_", "")
  defer: removeDir(root)

  # Missing recipe -> found=false, empty error
  let missing = tryLoadProjectRecipe(root)
  check(not missing.found, "missing recipe should report found=false")
  check(missing.error.len == 0, "missing recipe must not error: " & missing.error)

  # Malformed JSON -> fail closed
  writeFile(root / "recipe.json", "{not json")
  let badJson = tryLoadProjectRecipe(root)
  check(not badJson.found and badJson.error.len > 0, "malformed JSON must fail closed")
  let badCtx = buildAskContext(root, "ajouter feature")
  check(not badCtx.ok and badCtx.error.len > 0, "plan_context must fail closed on malformed recipe")

  # Duplicate key -> fail closed
  writeFile(root / "recipe.json", """{"schema":"nimfactory.recipe/0.2","recipe_id":"x","recipe_id":"y","detect":{"files":[],"language":"python"},"build":[],"run":[],"checks":[],"env":{}}""")
  let dupKey = tryLoadProjectRecipe(root)
  check(not dupKey.found and dupKey.error.len > 0, "duplicate key must fail closed")

  # Wrong schema major -> fail closed
  writeFile(root / "recipe.json", """{"schema":"nimfactory.recipe/1.0","recipe_id":"x","detect":{"files":[],"language":"python"},"build":[],"run":[],"checks":[],"env":{}}""")
  let badSchema = tryLoadProjectRecipe(root)
  check(not badSchema.found and badSchema.error.len > 0, "wrong major schema must fail closed")

  # Unknown key -> fail closed
  writeFile(root / "recipe.json", """{"schema":"nimfactory.recipe/0.2","recipe_id":"x","extra_bogus":1,"detect":{"files":[],"language":"python"},"build":[],"run":[],"checks":[],"env":{}}""")
  let unkKey = tryLoadProjectRecipe(root)
  check(not unkKey.found and unkKey.error.len > 0, "unknown field must fail closed")

  # Valid recipe helpers & prompt summary
  removeFile(root / "recipe.json")
  let pyDir = root / "py_proj"
  createDir(pyDir)
  writeFile(pyDir / "main.py", "print('hello')\n")
  let rJson = %*{
    "schema": RecipeSchema,
    "recipe_id": "sample_py",
    "detect": {"files": ["main.py"], "language": "python"},
    "scaffold": {"README.md": "# Sample\n"},
    "build": ["python3", "-m", "py_compile", "main.py"],
    "run": ["python3", "main.py"],
    "checks": [
      {
        "schema": CheckSpecSchema,
        "check_id": "smoke",
        "kind": "command",
        "cmd": ["python3", "main.py"],
        "oracle_ref": "",
        "structural_rule": "",
        "expect": {"has_exit_code": true, "exit_code": 0, "stdout_contains": ["hello"]},
        "mandatory": true,
        "timeout_ms": 5000
      },
      {
        "schema": CheckSpecSchema,
        "check_id": "optional_style",
        "kind": "structural",
        "cmd": [],
        "oracle_ref": "",
        "structural_rule": "non_comment_code:main.py",
        "expect": {"custom_rule": "non_comment_code:main.py"},
        "mandatory": false,
        "timeout_ms": 5000
      }
    ],
    "env": {"APP_MODE": "test"}
  }
  writeFile(pyDir / "recipe.json", $rJson)
  let loaded = loadProjectRecipe(pyDir)
  check(loaded.found and loaded.error.len == 0, "valid recipe should load")
  check(recipeCheckIds(loaded.recipe) == @["smoke", "optional_style"], "recipeCheckIds mismatch")
  check(recipeMandatoryCheckIds(loaded.recipe) == @["smoke"], "recipeMandatoryCheckIds mismatch")
  check(recipeBuildCheck(loaded.recipe).isSome, "recipeBuildCheck should return Some")
  check(recipeRunCheck(loaded.recipe).isSome, "recipeRunCheck should return Some")
  check(recipeEnvPairs(loaded.recipe) == @[("APP_MODE", "test")], "recipeEnvPairs mismatch")
  let prompt = recipeToSummaryPrompt(loaded.recipe)
  check("sample_py" in prompt and "smoke" in prompt and "mandatory" in prompt, "summary prompt content")

  # Scaffold valid + unsafe path rejection
  let created = applyRecipeScaffold(loaded.recipe, pyDir)
  check("README.md" in created and fileExists(pyDir / "README.md"), "scaffold README.md created")
  var badScaffold = loaded.recipe
  badScaffold.scaffold = %*{"../escape.txt": "bad"}
  var rejected = false
  try:
    discard applyRecipeScaffold(badScaffold, pyDir)
  except CatchableError:
    rejected = true
  check(rejected, "scaffold traversal path must be rejected")

  # Auto-detect from recipes dir
  let detectDir = root / "auto_detect"
  createDir(detectDir / "src")
  writeFile(detectDir / "src" / "main.py", "print('ok')\n")
  writeFile(detectDir / "src" / "greet.py", "def greeting(x): return x\n")
  let detected = detectRecipe(detectDir, "recipes")
  check(detected.found and $detected.recipe.recipeId == "linked_two_files",
    "detectRecipe should match linked_two_files, got: " & $detected.recipe.recipeId)

proc testMultiLanguageVerification() =
  let root = createTempDir("nf_recipe_verify_", "")
  defer: removeDir(root)

  # 1. Python (linked_two_files)
  let pyWork = root / "linked_two_files"
  copyDir("fixtures/linked_two_files", pyWork)
  let pyLoaded = loadProjectRecipe(pyWork)
  let pyVerify = verifyStepCriteria(pyLoaded, pyWork, pyWork, @["file_exists", "program_runs"], finalStep = true)
  check(pyVerify.ok, "linked_two_files should verify cleanly: " & pyVerify.message)

  # 2. Nim (demo_tasks_cli initial list checks)
  let nimWork = root / "demo_tasks_cli"
  copyDir("fixtures/demo_tasks_cli", nimWork)
  let nimLoaded = loadProjectRecipe(nimWork)
  let nimVerify = verifyStepCriteria(nimLoaded, nimWork, nimWork, @["compile", "list_no_args", "list_intact"], finalStep = true)
  check(nimVerify.ok, "demo_tasks_cli mandatory checks should pass: " & nimVerify.message)

  # 3. C language compile error localization + passing C cli_case
  let gccExe = findExe("gcc")
  if gccExe.len > 0:
    let cDir = root / "c_proj"
    createDir(cDir)
    let cRecipe = %*{
      "schema": RecipeSchema,
      "recipe_id": "c_echo",
      "detect": {"files": ["main.c"], "language": "c"},
      "scaffold": newJNull(),
      "build": ["gcc", "-O2", "main.c", "-o", "c_echo"],
      "run": ["./c_echo"],
      "checks": [
        {
          "schema": CheckSpecSchema,
          "check_id": "compile",
          "kind": "command",
          "cmd": ["gcc", "-O2", "main.c", "-o", "c_echo"],
          "oracle_ref": "",
          "structural_rule": "",
          "expect": {"has_exit_code": true, "exit_code": 0, "expected_artifacts": ["c_echo"]},
          "mandatory": true,
          "timeout_ms": 15000
        },
        {
          "schema": CheckSpecSchema,
          "check_id": "run_ok",
          "kind": "command",
          "cmd": ["./c_echo", "nimfactory"],
          "oracle_ref": "",
          "structural_rule": "",
          "expect": {"has_exit_code": true, "exit_code": 0, "custom_rule": "stdout_exact:hi nimfactory"},
          "mandatory": true,
          "timeout_ms": 10000
        }
      ],
      "env": newJObject()
    }
    writeFile(cDir / "recipe.json", $cRecipe)
    writeFile(cDir / "main.c", "#include <stdio.h>\nint main(void) { return missing_sym; }\n")
    let cLoaded = loadProjectRecipe(cDir)
    let badRes = verifyStepCriteria(cLoaded, cDir, cDir, @["compile", "run_ok"], finalStep = true)
    check(not badRes.ok, "broken C program must fail")
    check(badRes.compileExit != 0, "broken C must populate compileExit")
    check(badRes.details{"compile_out"}.getStr("").len > 0, "broken C must populate compile_out")

    writeFile(cDir / "main.c", "#include <stdio.h>\nint main(int argc, char **argv) {\n  printf(\"hi %s\\n\", argc > 1 ? argv[1] : \"world\");\n  return 0;\n}\n")
    let goodRes = verifyStepCriteria(cLoaded, cDir, cDir, @["compile", "run_ok"], finalStep = true)
    check(goodRes.ok, "valid C program should pass verifyStepCriteria: " & goodRes.message)

proc testChallengerRegressions() =
  let root = createTempDir("nf_recipe_challenger_", "")
  defer: removeDir(root)

  # 1. Unknown/unexecuted criterion must fail verifyStepCriteria even with passing criteria
  let pyDir = root / "py_unknown"
  createDir(pyDir)
  writeFile(pyDir / "main.py", "print('OK')\n")
  let pyRecipe = %*{
    "schema": RecipeSchema,
    "recipe_id": "py_unknown_crit",
    "detect": {"files": ["main.py"], "language": "python"},
    "scaffold": newJNull(),
    "build": [],
    "run": ["python3", "main.py"],
    "checks": [],
    "env": newJObject()
  }
  writeFile(pyDir / "recipe.json", $pyRecipe)
  let pyLoaded = loadProjectRecipe(pyDir)
  let unkRes = verifyStepCriteria(pyLoaded, pyDir, pyDir, @["file_exists:main.py", "nonexistent_criterion_xyz"])
  check(not unkRes.ok, "verifyStepCriteria must fail closed on unexecuted/unknown criterion")
  var sawUnexec = false
  for c in unkRes.details{"controls"}:
    if c{"name"}.getStr("") == "nonexistent_criterion_xyz":
      check(not c{"ok"}.getBool(true), "unknown criterion control must have ok=false")
      check(c{"status"}.getStr("") == "unexecuted", "unknown criterion status must be unexecuted")
      sawUnexec = true
  check(sawUnexec, "unexecuted control must be emitted for nonexistent_criterion_xyz")

  # 2a. cli_case: + stdout_* must NOT be mutually exclusive
  let cliDir = root / "py_cli_stdout"
  createDir(cliDir)
  writeFile(cliDir / "in.txt", "OUT1\n")
  writeFile(cliDir / "app.py",
    "import sys\n" &
    "if len(sys.argv) > 1:\n" &
    "  print(open(sys.argv[1]).read().strip())\n" &
    "else:\n" &
    "  print('B')\n"
  )
  let cliRecipe = %*{
    "schema": RecipeSchema,
    "recipe_id": "py_cli_stdout",
    "detect": {"files": ["app.py"], "language": "python"},
    "scaffold": newJNull(),
    "build": [],
    "run": ["python3", "app.py"],
    "checks": [],
    "env": newJObject()
  }
  writeFile(cliDir / "recipe.json", $cliRecipe)
  let cliLoaded = loadProjectRecipe(cliDir)
  let cliPlusBadStdout = verifyStepCriteria(cliLoaded, cliDir, cliDir,
    @["cli_case:in.txt::OUT1", "stdout_exact:NEVER_MATCHES"])
  check(not cliPlusBadStdout.ok,
    "cli_case + failing stdout_exact must return ok=false, got ok=true: " & cliPlusBadStdout.message)

  let cliPlusGoodStdout = verifyStepCriteria(cliLoaded, cliDir, cliDir,
    @["cli_case:in.txt::OUT1", "stdout_exact:B"])
  check(cliPlusGoodStdout.ok,
    "cli_case + matching stdout_exact must return ok=true: " & cliPlusGoodStdout.message)

  # 2b. Multiple stdout_exact: rules must ALL be evaluated (never overwrite earlier customRule)
  let multiStdoutFail = verifyStepCriteria(cliLoaded, cliDir, cliDir,
    @["stdout_exact:A", "stdout_exact:B"])
  check(not multiStdoutFail.ok,
    "stdout_exact:A + stdout_exact:B when output is B must fail, got ok=true: " & multiStdoutFail.message)

  let multiStdoutPass = verifyStepCriteria(cliLoaded, cliDir, cliDir,
    @["stdout_exact:B", "stdout_contains:B"])
  check(multiStdoutPass.ok,
    "matching stdout_exact + stdout_contains must pass: " & multiStdoutPass.message)

  # 3. applyRecipeScaffold symlink containment inside workDir
  when defined(posix):
    let outsideDir = root / "outside_secret"
    let workDir = root / "scaffold_work"
    createDir(outsideDir)
    createDir(workDir)
    createSymlink(outsideDir, workDir / "sub")
    var symRecipe = pyLoaded.recipe
    symRecipe.scaffold = %*{"sub/pwned.txt": "escaped"}
    var symRejected = false
    try:
      discard applyRecipeScaffold(symRecipe, workDir)
    except FactoryError:
      symRejected = true
    check(symRejected, "applyRecipeScaffold must raise FactoryError on dir symlink escape")
    check(not fileExists(outsideDir / "pwned.txt"),
      "applyRecipeScaffold must NOT write outside workDir via dir symlink")

    createSymlink(outsideDir / "pwned2.txt", workDir / "link.txt")
    symRecipe.scaffold = %*{"link.txt": "escaped2"}
    var fileSymRejected = false
    try:
      discard applyRecipeScaffold(symRecipe, workDir)
    except FactoryError:
      fileSymRejected = true
    check(fileSymRejected, "applyRecipeScaffold must raise FactoryError on file symlink escape")
    check(not fileExists(outsideDir / "pwned2.txt"),
      "applyRecipeScaffold must NOT write outside workDir via file symlink")

testMigratedFixturesAndRecipes()
testLoaderFailClosedAndHelpers()
testMultiLanguageVerification()
testChallengerRegressions()
echo "test_recipe_v02: ok"
