## M11 Étape 3 — prompt contracts + tooled seed sections (offline).

import std/[os, json, strutils, tempfiles]
import nimfactory/project/[plan_context, coder_step, types]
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

when isMainModule:
  testPlanPromptMandate()
  echo "e3_plan_prompts: ok"
  testTooledCoderPromptAndSeed()
  echo "e3_tooled_seed: ok"
  testSpecialistPrompt()
  echo "e3_specialist: ok"
  testConfigFailureNoRevisePrompt()
  echo "e3_config_no_invent: ok"
  echo "ALL test_m11_etape3_prompts PASSED"
