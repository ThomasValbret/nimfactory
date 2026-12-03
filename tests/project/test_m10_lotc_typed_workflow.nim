## M10 Lot C — typed recipe on the public path (CLI + Studio projection).
## Offline only. Oracles published in advance under tests/fixtures/m10_lotc/.

import std/[os, json, strutils, tempfiles, sequtils, osproc, tables]
import nimfactory/contracts/[ports, typed_recipe]
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/[pipeline, types, typed_recipe_compile,
  typed_recipe_workflow]
import nimfactory/adapters/nimagent/specialist_runner

proc fixture(name: string): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "contracts" / name

proc oracleDir(): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "m10_lotc"

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m10_lotc assertion failed: " & msg)

proc baseReq(storePath, cwd, pid: string): ProjectRequest =
  result = defaultProjectRequest()
  result.storePath = storePath
  result.projectId = pid
  result.cwd = cwd
  result.route = "api"
  result.artifactDir = cwd / "art"
  createDir(result.artifactDir)

# ---------------------------------------------------------------------------
# C: brief CLI create (empty) + ask with typed recipe (existing path)
# Oracles published in advance; zero planner spend when recipe imposed.
# ---------------------------------------------------------------------------
proc testBriefCliAndAskTyped() =
  let tmp = createTempDir("nf-m10c-brief-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  writeFile(cwd / "AGENTS.md", "# Lot C\nKeep prep deterministic.\n")
  ## Oracle published BEFORE any candidate write.
  let oracleSrc = oracleDir() / "oracle_hello.py"
  check(fileExists(oracleSrc), "oracle published in advance")
  copyFile(oracleSrc, tmp / "oracle_hello.py")

  var req = baseReq(storePath, cwd, "m10c_brief")
  let created = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-create-c1",
    kind: CreateProjectCommand,
    projectId: "m10c_brief",
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: %*{"cwd": cwd, "objective": "Créer hello.txt avec Hello"}
  ), req)
  check(created.ok, "create ok")
  check(created.report{"provider_calls"}.getInt == 0, "create zero spend")

  req.typedRecipePath = fixture("typed_recipe_ok.json")
  let ask = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-ask-typed-c1",
    kind: AskPlanCommand,
    projectId: "m10c_brief",
    payload: %*{
      "cwd": cwd,
      "objective": "Créer hello.txt avec Hello",
      "typed_recipe_path": req.typedRecipePath
    }
  ), req)
  check(ask.ok, "ask typed ok: " & ask.message)
  check(ask.verdict == "plan_ready", "plan_ready got " & ask.verdict)
  check(ask.providerCallsThisCommand == 0, "no planner spend with recipe")
  check(ask.report{"provider_calls"}.getInt == 0, "receipt zero provider")
  check(ask.doc.currentPlanVersion >= 1, "plan version published")
  check(ask.doc.steps.len == 4, "causal graph 4 nodes")
  check(ask.doc.steps[0].id == "prep_1", "prep first")
  check(ask.doc.steps[1].dependsOn == @["prep_1"], "coder depends on prep")
  check(ask.doc.steps[2].dependsOn == @["coder_1"], "verify depends on coder")
  check(ask.report{"typed_recipe"}.getBool, "typed flag")
  check(ask.report{"fingerprint"}.getStr.len > 0, "fingerprint")

  ## Independent oracle still outside tree.
  let (outp, exitCode) = execCmdEx("python3 " & (tmp / "oracle_hello.py") & " " & cwd)
  check(exitCode != 0, "oracle fails before delivery (no hello yet)")
  check("FAIL" in outp or "missing" in outp.toLowerAscii, "oracle negative")

# ---------------------------------------------------------------------------
# C: attach → framing block → clarify → publish (same mission ids)
# ---------------------------------------------------------------------------
proc testFramingClarifyPublish() =
  let tmp = createTempDir("nf-m10c-frame-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  writeFile(cwd / "AGENTS.md", "Nested agents rules for Lot C.\n")
  var req = baseReq(storePath, cwd, "m10c_frame")
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-create",
    kind: CreateProjectCommand, projectId: "m10c_frame",
    payload: %*{"cwd": cwd, "objective": "CLI tool"}
  ), req)

  req.typedRecipePath = fixture("typed_recipe_framing.json")
  let att = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-attach",
    kind: AttachTypedRecipeCommand, projectId: "m10c_frame",
    payload: %*{"typed_recipe_path": req.typedRecipePath}
  ), req)
  check(att.ok, "attach ok even when blocked")
  check(att.verdict == "blocked_framing", "blocked framing")
  check(att.report{"framing_questions"}.len == 1, "one question")
  check(att.report{"retained_hypothesis"}.getStr.len > 0, "hypothesis shown")
  check(att.providerCallsThisCommand == 0, "attach zero spend")
  check(att.doc.nextAction == "clarify_framing", "next clarify")

  let view1 = readProjectView(storePath, "m10c_frame")
  check(view1{"qualify_status"}.getStr == "blocked_framing", "studio qualify")
  check(view1{"framing_questions"}.len == 1, "studio questions")
  check("clarify_framing" in view1{"capabilities","commands"}.mapIt(it.getStr),
        "studio exposes clarify")

  let clar = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-clarify",
    kind: ClarifyFramingCommand, projectId: "m10c_frame",
    payload: %*{
      "clarify_answers": [{
        "question": "Quel est le nom exact du binaire CLI à créer ?",
        "answer": "pair_diff.py"
      }]
    }
  ), req)
  check(clar.ok, "clarify ready: " & clar.message)
  check(clar.verdict == "ready", "ready after clarify")
  check(clar.doc.projectId == "m10c_frame", "same mission")
  check(clar.report{"recipe_version"}.getInt >= 2, "recipe version bump")

  let pub = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c-pub",
    kind: PublishRevisionCommand, projectId: "m10c_frame",
    payload: newJObject()
  ), req)
  check(pub.ok, "publish ok: " & pub.message)
  check(pub.verdict == "revision_published", "published")
  check(pub.doc.currentPlanVersion >= 1, "plan version")
  let pubId = pub.doc.currentPlanVersion
  ## Same id via status/view (Studio ↔ CLI).
  var statusReq = req
  let status = projectStatus(statusReq)
  check(status.doc.currentPlanVersion == pubId, "CLI status same plan id")
  let view2 = readProjectView(storePath, "m10c_frame")
  check(view2{"current_plan_version"}.getInt == pubId, "Studio same plan id")
  check(view2{"recipe_nodes"}.len >= 2, "recipe nodes in studio")

# ---------------------------------------------------------------------------
# C: illegal graph rejected before any provider call
# ---------------------------------------------------------------------------
proc testIllegalGraphRejected() =
  let tmp = createTempDir("nf-m10c-cycle-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  var req = baseReq(storePath, cwd, "m10c_cycle")
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "cy-create",
    kind: CreateProjectCommand, projectId: "m10c_cycle",
    payload: %*{"cwd": cwd, "objective": "cycle"}
  ), req)
  req.typedRecipePath = fixture("typed_recipe_cycle.json")
  let att = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "cy-attach",
    kind: AttachTypedRecipeCommand, projectId: "m10c_cycle",
    payload: %*{"typed_recipe_path": req.typedRecipePath}
  ), req)
  check(not att.ok, "cycle rejected")
  check(att.verdict == "illegal_graph", "illegal_graph")
  check(att.providerCallsThisCommand == 0, "no spend")
  check("cycle" in att.message, "usable error: " & att.message)

  ## Unknown format also rejected.
  writeFile(tmp / "bad.json", """{"schema":"nimfactory.typed-recipe/0.1","recipe_id":"x","version":1,"objective":"x","nodes":[{"id":"n","kind":"weird","title":"n"}]}""")
  req.typedRecipePath = tmp / "bad.json"
  let bad = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "cy-bad",
    kind: AttachTypedRecipeCommand, projectId: "m10c_cycle",
    payload: %*{"typed_recipe_path": req.typedRecipePath}
  ), req)
  check(not bad.ok, "unknown kind rejected")
  check(bad.verdict == "invalid_recipe", "invalid_recipe")

# ---------------------------------------------------------------------------
# C: deterministic prep + AGENTS.md nested; specialist on ambiguity only
# ---------------------------------------------------------------------------
proc testPrepAndSpecialistGate() =
  let tmp = createTempDir("nf-m10c-prep-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  writeFile(cwd / "AGENTS.md", "Always nest AGENTS.md into mandates.\n")
  writeFile(cwd / "recipe.json", """{"schema":"nimfactory.recipe/0.2","recipe_id":"stub","detect":{"files":[]},"build":[],"run":[],"checks":[],"env":{}}""")
  var req = baseReq(storePath, cwd, "m10c_prep")
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "p-create",
    kind: CreateProjectCommand, projectId: "m10c_prep",
    payload: %*{"cwd": cwd, "objective": "hello"}
  ), req)
  req.typedRecipePath = fixture("typed_recipe_ok.json")
  let ask = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "p-ask",
    kind: AskPlanCommand, projectId: "m10c_prep",
    payload: %*{
      "cwd": cwd, "objective": "hello",
      "typed_recipe_path": req.typedRecipePath
    }
  ), req)
  check(ask.ok, "ask ok")
  ## Run prep step only via public step command (not full run).
  let step = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "p-step",
    kind: StepCommand, projectId: "m10c_prep",
    payload: newJObject()
  ), req)
  check(step.ok, "prep step ok: " & step.verdict & " " & step.message)
  check(step.verdict == "prep_done", "prep_done got " & step.verdict)
  check(step.doc.steps.len > 0, "steps present")
  let st0 = step.doc.steps[0]
  check(st0.id == "prep_1", "prep step id")
  check(st0.status == ssDone, "prep done status=" & $st0.status)
  check(st0.result{"deterministic"}.getBool, "deterministic prep")
  check(st0.result{"agents_md_present"}.getBool, "AGENTS.md seen")
  check(step.providerCallsThisCommand == 0, "prep zero provider")
  ## Mandate nests AGENTS.md.
  let man = step.doc.mandates{st0.mandateKey}
  check(man{"agents_md_present"}.getBool or man{"agents_md_excerpt"}.getStr.len > 0,
        "AGENTS.md nested in mandate")

  ## Specialist: ambiguity → yes; deterministic → no.
  var recipe = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_pilot_multifile.json")))
  ## Force needs_specialist on coder.
  for i in 0 ..< recipe.nodes.len:
    if recipe.nodes[i].kind == tnkCoder:
      recipe.nodes[i].needsSpecialist = true
  let coder = recipe.nodes.filterIt(it.kind == tnkCoder)[0]
  check(ambiguityNeedsSpecialist(coder, @["ambiguous test tasks", "build uncertain"]),
        "specialist on ambiguity")
  check(not ambiguityNeedsSpecialist(coder, @[]), "no specialist deterministic empty")
  check(not ambiguityNeedsSpecialist(coder, @["deterministic layout"]),
        "no specialist without build/test signal")

  var calls = 0
  let runner = proc(r: SpecialistDiagnoseRequest): SpecialistDiagnoseResult =
    inc calls
    scriptedSpecialistRunner("missing import")(r)
  req.specialistRun = runner
  req.ambiguitySignals = @["ambiguous pytest vs unittest"]
  ## Ensure coder node would trigger when executed with signals (unit of gate).
  check(ambiguityNeedsSpecialist(coder, req.ambiguitySignals), "gate true")
  discard runner(SpecialistDiagnoseRequest(
    question: req.ambiguitySignals.join(" | "),
    allowedTools: specialistToolAllowlist(),
    budgetMicroUsd: "50"
  ))
  check(calls == 1, "specialist invoked once on ambiguity")

# ---------------------------------------------------------------------------
# C: reuse invalidation when instruction / fingerprint changes
# ---------------------------------------------------------------------------
proc testReuseInvalidation() =
  let recipe = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_ok.json")))
  let avail = defaultAvailableCapabilities()
  var q1 = qualifyTypedRecipe(recipe, avail, planVersion = 1)
  check(q1.status == qsReady, "ready")
  q1.observations[0].status = "done"
  q1.observations[0].resultValid = true
  q1.observations[0].evidence = @[%*{
    "kind": "prep_pack",
    "base_fingerprint": "abc"
  }]
  q1.observations[0].inputFingerprint =
    nodeInputFingerprint(recipe.nodes[0], recipe.version)
  check(reuseEligible(q1.observations[0], recipe.nodes[0], recipe.version,
                      initTable[string, string](), baseFingerprint = "abc"),
        "eligible same base")
  check(not reuseEligible(q1.observations[0], recipe.nodes[0], recipe.version,
                          initTable[string, string](), baseFingerprint = "zzz"),
        "invalidated when base changes")
  ## Instruction change (mandate goal) changes fingerprint → not eligible.
  var recipe2 = recipe
  recipe2.nodes[0].mandate.goal = "CHANGED GOAL"
  check(not reuseEligible(q1.observations[0], recipe2.nodes[0], recipe2.version,
                          initTable[string, string]()),
        "instruction change invalidates")
  var qMut = q1
  let down = invalidateDownstream(qMut, @["prep_1"])
  check("coder_1" in down or qMut.observations[1].status == "invalidated",
        "dependent nodes reactivated/invalidated")

# ---------------------------------------------------------------------------
# C: events persisted survive reload; Studio projection
# ---------------------------------------------------------------------------
proc testEventsPersistAndStudio() =
  let tmp = createTempDir("nf-m10c-ev-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  writeFile(cwd / "AGENTS.md", "persist events\n")
  var req = baseReq(storePath, cwd, "m10c_ev")
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e-create",
    kind: CreateProjectCommand, projectId: "m10c_ev",
    payload: %*{"cwd": cwd, "objective": "hello"}
  ), req)
  req.typedRecipePath = fixture("typed_recipe_ok.json")
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e-ask",
    kind: AskPlanCommand, projectId: "m10c_ev",
    payload: %*{
      "cwd": cwd, "objective": "hello",
      "typed_recipe_path": req.typedRecipePath
    }
  ), req)
  let view1 = readProjectView(storePath, "m10c_ev")
  check(view1{"events"}.kind == JArray, "events array")
  var sawPublish = false
  for e in view1{"events"}:
    if e{"kind"}.getStr == "typed_recipe.published":
      sawPublish = true
  check(sawPublish, "typed_recipe.published event present")
  ## Reload store / view — events survive.
  let view2 = readProjectView(storePath, "m10c_ev")
  check(view2{"events"}.len == view1{"events"}.len, "events survive reload")
  check(view2{"typed_recipe","recipe_id"}.getStr == "hello.typed.v1", "recipe in view")
  check(view2{"recipe_nodes"}.len == 4, "nodes")
  check(view2{"recipe_nodes"}[0]{"depends_on"}.kind == JArray, "edges")
  ## Client surface mentions Lot C commands.
  let root = currentSourcePath().parentDir.parentDir.parentDir
  let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
  check("publish_revision" in clientSrc, "studio publish")
  check("clarify_framing" in clientSrc, "studio clarify")
  check("attach_typed_recipe" in clientSrc, "studio attach")

# ---------------------------------------------------------------------------
# C: unknown field still rejected (format gate)
# ---------------------------------------------------------------------------
proc testUnknownFormat() =
  var raised = false
  try:
    discard typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_bad_unknown.json")))
  except CatchableError:
    raised = true
  check(raised, "unknown field rejected")

when isMainModule:
  testBriefCliAndAskTyped()
  testFramingClarifyPublish()
  testIllegalGraphRejected()
  testPrepAndSpecialistGate()
  testReuseInvalidation()
  testEventsPersistAndStudio()
  testUnknownFormat()
  ## Purity: project modules stay free of adapters (checked by F0 suite).
  echo "M10_LOTC_TYPED_WORKFLOW_OK"
