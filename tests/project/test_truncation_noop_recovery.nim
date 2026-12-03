## Offline vectors for M7 transfer fixes:
## A) output_truncated → lean truncation recovery (no full re-seed)
## B) identical apply + postconditions already true → noop accept / re-verify only

import std/[os, json, strutils, times]
import nimfactory/application/compose
import nimfactory/mission/provider
import nimfactory/project/[pipeline, plan_context, verify, recipe, types]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_tn_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

proc seedPlan(store, art, pid: string) =
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var ask = defaultProjectRequest()
    ask.storePath = store
    ask.projectId = pid
    ask.cwd = fix
    ask.objective = "Je veux pouvoir exporter mes tâches."
    ask.route = "api"
    ask.artifactDir = art
    doAssert projectAsk(ask).ok
    var rev = ask
    rev.refinement = "CSV sur stdout; garder list par défaut."
    doAssert projectRevise(rev).ok

block truncationMotifHelper:
  var p = ProviderCallResult(ok: false, code: "output_truncated",
                             status: "partial", message: "Output truncated by provider")
  doAssert isProviderOutputTruncated(p)
  p = ProviderCallResult(ok: false, code: "provider_error", status: "failed",
                         message: "boom")
  doAssert not isProviderOutputTruncated(p)
  echo "truncation_motif_helper: ok"

block truncationRecoveryContextLean:
  let ctx = buildTruncationRecoveryContext(
    fix, %*{"goal": "export", "step_id": "add_csv_helpers"},
    "Ajouter helpers", "{\"schema\":\"nimfactory.changeset/0.2\",\"ops\":[")
  doAssert ctx.ok
  doAssert "reprise après troncature" in ctx.userPrompt
  doAssert "ne pas re-raisonner" in ctx.userPrompt
  doAssert ctx.systemPrompt == TruncationRecoverySystemPrompt
  doAssert "output_truncated" in ctx.systemPrompt
  doAssert "planificateur" notin ctx.systemPrompt.toLowerAscii
  echo "truncation_recovery_context_lean: ok"

block implementPromptPrefersSmallChangeset:
  doAssert "ChangeSet petit" in ImplementSystemPrompt or
           "1 fichier" in ImplementSystemPrompt
  doAssert "planificateur" notin ImplementSystemPrompt.toLowerAscii
  echo "implement_prompt_prefers_small_changeset: ok"

block outputTruncationTriggersLeanRecovery:
  let store = tmpPath("trunc") & ".sqlite"
  let art = tmpPath("trunc_art")
  createDir(art)
  seedPlan(store, art, "trunc_demo")
  let partial = readFile(inj / "step_truncated_partial.txt")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  # First implementer call truncated; recovery matched on "troncature".
  srv.enqueue(ruleMatch(@[], partial, finishReason = "length",
                         promptTokens = 200, completionTokens = 40))
  srv.enqueue(ruleFile(["reprise après troncature"], inj / "step_helpers.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "trunc_demo"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("trunc_wt")
    req.artifactDir = art
    let r = projectStep(req)
    doAssert r.recoveryTriggered, "expected truncation recovery"
    doAssert r.recoveryAttempted
    doAssert r.recoveryReason == "output_truncated", r.recoveryReason
    doAssert r.providerCallsThisCommand >= 2, $r.providerCallsThisCommand
    doAssert r.ok, r.verdict & " " & r.message & " " & $r.report
    doAssert r.doc.acceptedTreeRef.len > 0
  echo "output_truncation_triggers_lean_recovery: ok"

block outputTruncationRecoveryFilesShapeApplies:
  ## Live Gemini recovery often returns {files:[{path,content}]} after truncation.
  let store = tmpPath("trunc_files") & ".sqlite"
  let art = tmpPath("trunc_files_art")
  createDir(art)
  seedPlan(store, art, "trunc_files")
  let partial = readFile(inj / "step_truncated_partial.txt")
  let filesShape = """
{"files":[{"path":"src/tasks.nim","content":"## Task list helpers.\nimport std/[json, os, strutils]\n\ntype\n  Task* = object\n    id*: int\n    title*: string\n\nproc defaultTasksPath*(): string =\n  getCurrentDir() / \"data\" / \"tasks.json\"\n\nproc loadTasks*(path = defaultTasksPath()): seq[Task] =\n  let node = parseJson(readFile(path))\n  for item in node:\n    result.add(Task(id: item[\"id\"].getInt, title: item[\"title\"].getStr))\n\nproc formatList*(tasks: openArray[Task]): string =\n  var lines: seq[string] = @[]\n  for t in tasks:\n    lines.add($t.id & \". \" & t.title)\n  lines.join(\"\\n\")\n\nproc csvFieldNeedsQuote*(s: string): bool =\n  for c in s:\n    if c in {',', '\"', '\\n', '\\r'}:\n      return true\n  false\n\nproc csvQuote*(s: string): string =\n  if not csvFieldNeedsQuote(s):\n    return s\n  result = \"\\\"\"\n  for c in s:\n    if c == '\"': result.add(\"\\\"\\\"\")\n    else: result.add(c)\n  result.add('\"')\n\nproc formatCsv*(tasks: openArray[Task]): string =\n  var lines: seq[string] = @[\"id,title\"]\n  for t in tasks:\n    lines.add($t.id & \",\" & csvQuote(t.title))\n  lines.join(\"\\n\")\n"}]}
"""
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@[], partial, finishReason = "length"))
  srv.enqueue(ruleMatch(["reprise après troncature"], filesShape))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "trunc_files"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("trunc_files_wt")
    req.artifactDir = art
    let r = projectStep(req)
    doAssert r.recoveryTriggered
    doAssert r.recoveryReason == "output_truncated"
    doAssert r.ok, r.verdict & " " & r.message & " " & $r.report
  echo "output_truncation_recovery_files_shape_applies: ok"

block identicalNoopAcceptedWhenPostconditionsTrue:
  let store = tmpPath("noop") & ".sqlite"
  let art = tmpPath("noop_art")
  createDir(art)
  seedPlan(store, art, "noop_demo")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  # Step 1 sur-livre helpers + export ; step 2 propose un replace identical.
  srv.enqueue(ruleFile(@[], inj / "step_helpers_and_export.json"))
  srv.enqueue(ruleFile(@[], inj / "step_export_identical.json"))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "noop_demo"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("noop_h")
    req.artifactDir = art
    let first = projectStep(req)
    doAssert first.ok, first.verdict & " " & first.message
    doAssert not first.noopAccepted
    var req2 = req
    req2.worktree = tmpPath("noop_w")
    let second = projectStep(req2)
    doAssert second.ok, second.verdict & " " & second.message & " " & $second.report
    doAssert second.noopAccepted, "identical apply must noop-accept when postconditions hold"
    doAssert second.verdict == "pass"
    doAssert second.apply.identicalToOriginal or second.apply.refuseCode == "identical"
    doAssert second.providerCallsThisCommand == 1,
      "noop accept must not spend a recovery call: " & $second.providerCallsThisCommand
    # Project can continue to done.
    var runReq = req2
    runReq.worktree = tmpPath("noop_run")
    runReq.maxSteps = 4
    # Remaining: verify_done path via projectRun would re-ask; just status/step until done.
    var guard = 0
    var last = second
    while last.doc.nextAction notin ["verify_done", ""] and guard < 4:
      inc guard
      var n = req2
      n.worktree = tmpPath("noop_n" & $guard)
      last = projectStep(n)
      if last.verdict == "nothing_pending":
        break
    let v = verifyStepCriteria(
      loadProjectRecipe(fix), last.doc.acceptedTreeRef, fix,
      @["compile", "csv_helpers", "list_intact", "export_command"],
      finalStep = true
    )
    doAssert v.ok, v.message
  echo "identical_noop_accepted_when_postconditions_true: ok"

block identicalHelpersNoopWithoutExportCriteriaFailsOrPassesByCriteria:
  ## After helpers done, re-propose the same helpers patch → identical.
  ## Step wire_export_csv criteria include export_command → verify fails → apply_failed.
  let store = tmpPath("noop_bad") & ".sqlite"
  let art = tmpPath("noop_bad_art")
  createDir(art)
  seedPlan(store, art, "noop_bad")
  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleFile(@[], inj / "step_helpers.json"))
  # Second step: identical helpers on tasks.nim (already applied) — postconditions for
  # wire step require export_command which is false → must NOT noop-accept.
  let identicalHelpers = """
{"schema":"nimfactory.changeset/0.2","step_id":"wire_export_csv","ops":[
  {"kind":"patch","path":"src/tasks.nim",
   "search":"proc formatCsv*(tasks: openArray[Task]): string =\n  var lines: seq[string] = @[\"id,title\"]\n  for t in tasks:\n    lines.add($t.id & \",\" & csvQuote(t.title))\n  lines.join(\"\\n\")\n",
   "replace":"proc formatCsv*(tasks: openArray[Task]): string =\n  var lines: seq[string] = @[\"id,title\"]\n  for t in tasks:\n    lines.add($t.id & \",\" & csvQuote(t.title))\n  lines.join(\"\\n\")\n"}
]}
"""
  srv.enqueue(ruleMatch(@[], identicalHelpers))
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = store
    req.projectId = "noop_bad"
    req.cwd = fix
    req.route = "api"
    req.worktree = tmpPath("noop_bad_h")
    req.artifactDir = art
    doAssert projectStep(req).ok
    var req2 = req
    req2.worktree = tmpPath("noop_bad_w")
    let second = projectStep(req2)
    doAssert not second.ok, "must not accept noop when export postcondition missing"
    doAssert not second.noopAccepted
    doAssert second.verdict == "apply_failed", second.verdict
  echo "identical_noop_refused_when_postconditions_false: ok"

block bareFileExistsAcceptsPackageInit:
  let dir = tmpPath("bare_fe")
  createDir(dir / "src" / "pkg")
  writeFile(dir / "src" / "pkg" / "__init__.py", "\"\"\"pkg\"\"\"\n")
  let v = verifyGenericProgram(dir, dir, @["file_exists"])
  doAssert v.ok, v.message
  echo "bare_file_exists_accepts_package_init: ok"

block criteriaHintsFromObjective:
  doAssert extractQuotedExactStdout(
    "affiche \"4 3 1\". Python 3") == "4 3 1"
  doAssert isPlaceholderStdoutExact("<nb_1> <nb_2> <nb_communes>")
  doAssert extractToolScriptHint(
    "outil Python pair_diff qui compare") == "pair_diff.py"
  let st = ProjectStep(
    id: "s3", title: "tests + README",
    criteria: @["stdout_exact:<nb_1> <nb_2> <nb_communes>", "program_runs"])
  let got = coerceExecutableCriteria(
    st.criteria, st, 3, 3, "/tmp/empty",
    "outil pair_diff → \"4 3 1\". Python 3", @[])
  doAssert "stdout_exact:4 3 1" in got, $got
  doAssert "file_exists:pair_diff.py" in got, $got
  let mid = ProjectStep(
    id: "s1", title: "Création du package logique",
    criteria: @["program_runs", "cli_cases", "stdout_exact:<n_left> <n_right>"])
  let midGot = coerceExecutableCriteria(
    mid.criteria, mid, 1, 3, "/tmp/empty",
    "outil pair_diff → \"4 3 1\". Livrer README.md. Python 3", @[])
  doAssert "program_runs" notin midGot, $midGot
  doAssert "cli_cases" notin midGot, $midGot
  doAssert "file_exists:README.md" notin midGot, $midGot
  let entry = ProjectStep(
    id: "s1b", title: "Création du script exécutable pair_diff",
    criteria: @["program_runs", "cli_cases"])
  let entryGot = coerceExecutableCriteria(
    entry.criteria, entry, 1, 3, "/tmp/empty",
    "outil pair_diff → \"4 3 1\". Python 3", @[])
  doAssert "file_exists:pair_diff.py" in entryGot, $entryGot
  doAssert "program_runs" notin entryGot, $entryGot
  echo "criteria_hints_from_objective: ok"

block structuredPathTokensSkipProseHeuristics:
  ## file_exists:hello.py must NOT inject stdout_contains:hello (E2E-T1-FA3-002).
  let st = ProjectStep(
    id: "s", title: "Créer hello.py",
    criteria: @["file_exists:hello.py", "program_runs"])
  let got = coerceExecutableCriteria(
    st.criteria, st, 1, 1, "/tmp/empty",
    "Je veux un programme Python qui affiche bonjour.", @[])
  doAssert "file_exists:hello.py" in got, $got
  doAssert "stdout_contains:hello" notin got, $got
  echo "structured_path_tokens_skip_prose_heuristics: ok"

block engineReadmeStubHelpers:
  let st = ProjectStep(
    id: "doc", title: "Rédaction README",
    criteria: @["file_exists:README.md", "program_runs", "stdout_exact:4 3 1"])
  doAssert stepWantsReadmeOnly(st)
  let js = engineReadmeStubJson("doc", "outil pair_diff Python")
  doAssert "README.md" in js and "pair_diff" in js
  echo "engine_readme_stub_helpers: ok"

block weakPreferredTargetIgnoredForProgramRuns:
  let dir = tmpPath("weak_pref")
  createDir(dir / "pair_diff")
  writeFile(dir / "pair_diff" / "comparator.py", "def f():\n  return 1\n")
  createDir(dir / "tests")
  writeFile(dir / "tests" / "__init__.py", "")
  let v = verifyGenericProgram(
    dir, dir, @["program_runs"], expectedPath = "tests/__init__.py")
  doAssert v.ok, v.message
  echo "weak_preferred_target_ignored_for_program_runs: ok"

echo "ALL truncation/noop recovery tests passed"
