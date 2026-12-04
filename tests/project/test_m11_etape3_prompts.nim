## M11 Étape 3 — prompt contracts + tooled seed sections (offline).

import std/[os, json, strutils, tempfiles]
import nimfactory/project/[plan_context, coder_step, types, pipeline, reflection]
import nimfactory/adapters/nimagent/specialist_runner

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m11_etape3 assertion failed: " & msg)

proc testPlanPromptMandate() =
  check("Tu proposes un plan" in PlanSystemPrompt, "plan open")
  check("Tu ne modifies aucun fichier" in PlanSystemPrompt, "no file mods")
  check("pair_diff.py" notin PlanSystemPrompt, "no pair_diff example")
  check("nimfactory.objective/0.1" in PlanSystemPrompt, "schema kept")
  check("Tu révises la version active" in ReviseSystemPrompt, "revise open")
  check("Réalise cette étape dans le mandat" in ImplementSystemPrompt, "impl")
  check("refusée avant écriture" in ProjectRecoverySystemPrompt, "recovery")
  check("sortie précédente a été interrompue" in TruncationRecoverySystemPrompt,
    "truncation")
  check("candidat référencé existe" in ProjectCompileRepairSystemPrompt, "compile")

proc testTooledCoderPromptAndSeed() =
  check("Tu réalises le nœud de code" in TooledCoderSystemPrompt, "tooled open")
  check("workSearch" in TooledCoderSystemPrompt, "tools named")
  let step = ProjectStep(
    id: "coder_1", title: "create synth",
    criteria: @["file_exists:synth.py", "program_runs"])
  let mandate = %*{
    "goal": "Créer synth.py",
    "exclusions": ["secrets.env"],
    "expected_files": ["synth.py"],
    "constraints": ["oracle:words_chars"]
  }
  let seed = buildTooledSeedPrompt(
    step, mandate, @["synth.py", "helpers/util.py"],
    "Créer synth.py à la racine",
    agentsMd = "# AGENTS\nConvention témoin: use UTF-8\n",
    baseRef = "/tmp/base",
    candidateRef = "/tmp/cand",
    exclusions = @[".git"],
    checkTasks = @["shell:python3 -m py_compile synth.py"],
    dependencyProofs = @["prep:abc123"],
    failureDiag = "previous: apply_failed stale revision",
    stepCeiling = 6)
  for section in ["## Tâche", "## Obligations", "## Exclusions",
                  "## Base / candidat", "## Consignes applicables",
                  "## Tâches de vérification", "## Preuves de dépendance",
                  "## Échec éventuel"]:
    check(section in seed, "missing section " & section)
  check("synth.py" in seed, "named obligation visible")
  check("helpers/util.py" notin seed, "files_likely-only not dumped")
  check("Convention témoin: use UTF-8" in seed, "AGENTS excerpt")
  check("secrets.env" in seed, "exclusion")
  check("step_ceiling / max inferences: 6" in seed, "ceiling")
  check("prep:abc123" in seed, "dependency proof")
  check("apply_failed" in seed, "failure diag")

proc testSpecialistPrompt() =
  check("question de diagnostic précise" in SpecialistSystemPrompt, "spec open")
  check("workSearch" in SpecialistSystemPrompt, "ro tools")
  check("N'édite rien" in SpecialistSystemPrompt or
        "N’édite rien" in SpecialistSystemPrompt, "no edit")

proc testConfigFailureNoRevisePrompt() =
  ## Configuration refusal uses engine path — recovery prompts still available
  ## but PlanSystemPrompt must not invent already-executed controls.
  check("N'invente ni contrôle déjà exécuté" in PlanSystemPrompt or
        "N’invente ni contrôle déjà exécuté" in PlanSystemPrompt, "no invent")

proc testFunctionalPlan() =
  let p = %*{"summary":"feature", "mandate_sketch":{"goal":"feature"},
    "steps":[
      {"id":"a","title":"API","depends_on":[],"postconditions":["file_exists:src/a.py"],
        "group_path":["Backend","API"],"task_goal":"API contract",
        "target_files":["src/a.py","src/b.py"],"assigned_role":"coder","execution_mode":"tooled"},
      {"id":"b","title":"UI","depends_on":["a"],"postconditions":["file_exists:ui.py"],
        "target_files":["ui.py"]}]}
  check(validatePlanNode(p).ok, "functional DAG")
  let steps = stepsFromPlanNode(p, "m")
  check(steps[0].groupPath == @["Backend","API"], "group path")
  check(stepFromJson(stepToJson(steps[0])).targetFiles == @["src/a.py","src/b.py"], "scope roundtrip")
  let m = scopedStepMandate(%*{"goal":"feature","files_likely":["ui.py"],
    "expected_files":["src/a.py","ui.py"],"exclusions":["secret"]}, steps[0])
  check(m{"files_likely"} == %*["src/a.py","src/b.py"], "local write scope")
  check(m{"expected_files"} == %*["src/a.py"], "local obligations")
  check(m{"exclusions"} == %*["secret"], "exclusions preserved")
  check(collectScopeFiles(steps[0], m) == @["src/a.py","src/b.py"], "explicit scope takes precedence")
  var old = steps
  old[0].status = ssDone
  var changed = steps
  changed[0].taskGoal = "different responsibility"
  let retained = applySelectiveProofRetention(old, changed, @[])
  check(changed[0].status != ssDone and retained.dropped.len > 0, "changed mandate invalidates proof")
  let bounded = boundPlanSteps(steps, budget = 1)
  check(bounded.steps[0].id == "a", "native multi-file task not split by JSON budget")
  p["steps"][0]["depends_on"] = %*["b"]
  check(not validatePlanNode(p).ok, "cycle rejected")
  p["steps"][0]["depends_on"] = %*["missing"]
  check(not validatePlanNode(p).ok, "unknown dependency rejected")
  p["steps"][0]["depends_on"] = newJArray()
  p["steps"][0]["target_files"] = %*["../escape"]
  check(not validatePlanNode(p).ok, "unsafe scope rejected")

proc testScopedInstructions() =
  let root = createTempDir("nf-p11-agents-", "")
  defer: removeDir(root)
  createDir(root / "src" / "api")
  createDir(root / "unrelated")
  writeFile(root / "AGENTS.md", "root convention")
  writeFile(root / "src" / "AGENTS.md", "source convention")
  writeFile(root / "src" / "api" / "AGENTS.md", "API convention")
  writeFile(root / "unrelated" / "AGENTS.md", "unrelated convention")
  let body = loadScopedAgentsMd(root, @["src/api/main.py","src/api/test.py"])
  check("root convention" in body and "source convention" in body and "API convention" in body, "scoped instructions")
  check("unrelated convention" notin body, "unrelated not sent")
  check(body.count("source convention") == 1, "dedup")
  check(loadScopedAgentsMd(root, @["src/api/main.py"], maxBytes = 30).len <= 30, "bounded")

proc testOptionalFramingAndAgentProfile() =
  let plan = %*{"summary":"feature","mandate_sketch":{"goal":"feature"},
    "optional_questions":[{"id":"db","question":"SQLite ou PostgreSQL ?","assumption":"SQLite local"},
      {"id":"ui","question":"CLI ou interface web ?","assumption":"CLI"}],
    "steps":[{"id":"a","title":"API","depends_on":[],"postconditions":["program_runs"],
      "execution_mode":"tooled","agent_profile":{"max_iterations":4,"allow_shell":false}}]}
  check(validatePlanNode(plan).ok, "structured optional framing admitted")
  let steps = stepsFromPlanNode(plan, "m")
  var doc = ProjectDoc(currentPlanVersion: 1, planVersions: @[PlanVersion(version: 1, raw: plan)])
  check(optionalFraming(doc).len == 2, "active questions exposed")
  check(optionalFraming(docFromJson(docToJson(doc))) == optionalFraming(doc), "framing survives persistence")
  let step = stepFromJson(stepToJson(steps[0]))
  check(step.agentProfile == steps[0].agentProfile, "profile survives persistence")
  check(restrictedAgentIterations(step, 12) == 4, "profile restricts loop")
  check(restrictedAgentIterations(step, 2) == 2, "profile cannot raise operator ceiling")
  check(restrictedShellCriteria(step).len == 0, "shell denied in resolved profile")
  check(step.criteria.len > 0, "engine checks retained")
  plan["steps"][0]["agent_profile"]["allow_network"] = %true
  check(not validatePlanNode(plan).ok, "unknown capability refused")
  plan["steps"][0]["agent_profile"].delete("allow_network")
  plan["optional_questions"][1]["id"] = %"db"
  check(not validatePlanNode(plan).ok, "duplicate optional question refused")
  plan["optional_questions"][1]["id"] = %"ui"
  plan["optional_questions"][1]["assumption"] = %""
  check(not validatePlanNode(plan).ok, "missing assumption refused")

when isMainModule:
  testOptionalFramingAndAgentProfile()
  testFunctionalPlan()
  testScopedInstructions()
  testPlanPromptMandate()
  echo "e3_plan_prompts: ok"
  testTooledCoderPromptAndSeed()
  echo "e3_tooled_seed: ok"
  testSpecialistPrompt()
  echo "e3_specialist: ok"
  testConfigFailureNoRevisePrompt()
  echo "e3_config_no_invent: ok"
  echo "ALL test_m11_etape3_prompts PASSED"
