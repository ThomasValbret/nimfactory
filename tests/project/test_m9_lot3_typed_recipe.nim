## M9 Lot 3 — typed recipe compile, framing/clarify, specialist RO, Studio projection.

import std/[os, json, strutils, tempfiles, tables]
import nimfactory/contracts/[typed_recipe, ports]
import nimfactory/project/[types, store, typed_recipe_compile, typed_recipe_attach]
import nimfactory/application/[compose, project_view]
import nimfactory/adapters/nimagent/specialist_runner
import nimfactory/adapters/nimgraph/typed_recipe_graph
import nimfactory/runtime/journal/[sqlite_ffi, schema]

proc fixture(name: string): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "contracts" / name

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m9_lot3 assertion failed: " & msg)

proc testCodecAndRejectUnknown() =
  let ok = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_ok.json")))
  check(ok.recipeId == "hello.typed.v1", "recipe id")
  check(ok.version == 1, "version")
  check(ok.nodes.len == 4, "four nodes")
  check(ok.nodes[0].kind == tnkPrep, "prep")
  check(ok.nodes[1].kind == tnkCoder, "coder")
  check(ok.nodes[2].kind == tnkVerify, "verify")
  check(ok.nodes[3].kind == tnkDecision, "decision")
  let round = typedRecipeFromJson(typedRecipeToJson(ok))
  check(typedRecipeFingerprint(ok) == typedRecipeFingerprint(round), "canonical fingerprint stable")
  var raised = false
  try:
    discard typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_bad_unknown.json")))
  except CatchableError:
    raised = true
  check(raised, "unknown field rejected")

proc testQualifyReady() =
  let recipe = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_ok.json")))
  let q = qualifyTypedRecipe(recipe, defaultAvailableCapabilities(), planVersion = 1)
  check(q.status == qsReady, "ready got " & $q.status & " stop=" & q.stopReason)
  check(q.topology.len == 4, "topology")
  check(q.framingQuestions.len == 0, "no framing")
  check(q.retainedHypothesis.len > 0, "hypothesis retained from prep")
  check(q.stopReason == "ready_with_hypothesis", "stop reason")
  let gv = validateTypedRecipeTopology(q.topology)
  check(gv.ok, "graphdef topology ok: " & gv.error)
  check(gv.order.len == 4, "topo order")

proc testFramingBlocksThenClarifyPreserves() =
  var recipe = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_framing.json")))
  let avail = defaultAvailableCapabilities()
  var q1 = qualifyTypedRecipe(recipe, avail, planVersion = 0)
  check(q1.status == qsBlockedFraming, "blocked framing")
  check(q1.framingQuestions.len == 1, "one question")
  check(q1.retainedHypothesis.len > 0, "hypothesis shown while blocked")

  ## Mark prep observation as valid prior (would be preserved if inputs unchanged).
  q1.observations[0].status = "done"
  q1.observations[0].resultValid = true
  q1.observations[0].evidence = @[%*{"kind": "prep_pack", "ok": true}]
  ## Fingerprint must match current open-framing state.
  q1.observations[0].inputFingerprint =
    nodeInputFingerprint(recipe.nodes[0], recipe.version)

  let clarified = clarifyTypedRecipe(recipe, @[
    ClarifyAnswer(
      question: "Quel est le nom exact du binaire CLI à créer ?",
      answer: "pair_diff.py"
    )
  ], notes = "pilot named the binary")
  check(clarified.version == 2, "version bumped")
  var q2 = preserveValidResults(q1, clarified, avail, planVersion = 1)
  check(q2.status == qsReady, "ready after clarify: " & $q2.status & " " & q2.stopReason)
  check(q2.recipeVersion == 2, "recipe version on qualify")
  ## Prep inputs changed (framing closed + hypothesis overwritten) → invalidated.
  check(q2.observations[0].status == "invalidated",
    "prep invalidated when framing inputs change")
  ## Coder had no valid prior → pending.
  check(q2.observations[1].status == "pending", "coder pending")

  ## Second pass: preserve a coder result whose fingerprint still matches.
  q2.observations[1].status = "done"
  q2.observations[1].resultValid = true
  q2.observations[1].diff = "--- a/x\n+++ b/x\n"
  q2.observations[1].inputFingerprint =
    nodeInputFingerprint(clarified.nodes[1], clarified.version)
  let q3 = preserveValidResults(q2, clarified, avail, planVersion = 1)
  check(q3.observations[1].status == "preserved", "coder preserved when inputs stable")
  check(q3.observations[1].diff.len > 0, "diff kept")

proc testSpecialistRoOnly() =
  let runner = scriptedSpecialistRunner("bug is missing import")
  let okRes = runner(SpecialistDiagnoseRequest(
    question: "Pourquoi compile échoue ?",
    contextPack: "error: NameError",
    allowedTools: @["workSearch", "workRead"],
    budgetMicroUsd: "100",
    parentMandateGoal: "fix hello"
  ))
  check(okRes.ok, "specialist ok")
  check(okRes.delegationLevel == 1, "one level")
  check(okRes.toolCalls.len >= 1, "tools observed")
  for tc in okRes.toolCalls:
    check(tc{"name"}.getStr notin WriteToolNames, "no write tool")

  let bad = runner(SpecialistDiagnoseRequest(
    question: "x",
    allowedTools: @["workEdit", "workSearch"],
    budgetMicroUsd: "100"
  ))
  check(not bad.ok, "refuse write tools")
  check(bad.stopReason == "write_tools_rejected", "stop reason write")

  let filtered = filterRoTools(@["workCreate", "workRead"])
  check(not filtered.ok, "filter rejects create")

proc testAttachAndStudioProjection() =
  var doc = newProjectDoc("lot3", "/tmp", "Créer hello")
  let q = attachTypedRecipeFile(doc, fixture("typed_recipe_ok.json"))
  check(q.status == qsReady, "attach ready")
  check(doc.typedRecipe != nil, "typed recipe stored")
  check(doc.qualifiedExecution != nil, "qualified stored")

  let tmp = createTempDir("nf-m9-lot3-", "")
  defer: removeDir(tmp)
  let path = tmp / "store.sqlite"
  var writer: SqliteDb
  check(sqlite3_open(path.cstring, addr writer) == SQLITE_OK, "sqlite open")
  defer: discard sqlite3_close(writer)
  applySchema(writer)
  writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
    ["project:lot3", $docToJson(doc)])

  let view = readProjectView(path, "lot3")
  check(view{"schema"}.getStr == "nimfactory.studio/v1", "studio schema")
  check(view{"recipe_nodes"}.kind == JArray, "recipe_nodes")
  check(view{"recipe_nodes"}.len == 4, "4 recipe nodes")
  check(view{"qualify_status"}.getStr == "ready", "qualify status")
  check(view{"retained_hypothesis"}.getStr.len > 0, "hypothesis in view")
  let n0 = view{"recipe_nodes"}[0]
  check(n0{"kind"}.getStr == "prep", "prep kind")
  check(n0{"mandate_goal"}.getStr.len > 0, "mandate on node")
  check(n0{"depends_on"}.kind == JArray, "deps")

  ## Specialist observation merges into Studio surface.
  let spec = scriptedSpecialistRunner("diag")(SpecialistDiagnoseRequest(
    question: "où est le bug ?",
    allowedTools: specialistToolAllowlist(),
    budgetMicroUsd: "50"
  ))
  applySpecialistObservation(doc, "coder_1", %*{
    "ok": spec.ok,
    "status": spec.status,
    "tool_calls": spec.toolCalls,
    "evidence": spec.evidence,
    "cost_microusd": spec.costMicroUsd,
    "stop_reason": spec.stopReason
  })
  let qe = doc.qualifiedExecution
  var sawTools = false
  for o in qe{"observations"}:
    if o{"node_id"}.getStr == "coder_1":
      check(o{"tool_calls"}.len > 0, "tools on coder observation")
      check(o{"cost_microusd"}.getStr == "50", "cost")
      sawTools = true
  check(sawTools, "coder observation updated")

  ## Client static surface mentions recipe nodes / framing / tools.
  let root = currentSourcePath().parentDir.parentDir.parentDir
  let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
  check("recipe_nodes" in clientSrc, "client reads recipe_nodes")
  check("QUESTIONS BLOQUANTES" in clientSrc, "framing UI")
  check("APPELS OUTILS OBSERVÉS" in clientSrc, "tool calls UI")
  check("Hypothèse retenue" in clientSrc, "hypothesis UI")

proc testBindingsAndBudgetGate() =
  var recipe = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_ok.json")))
  recipe.bindings["missing.cap"] = "nowhere"
  let q = qualifyTypedRecipe(recipe, defaultAvailableCapabilities())
  check(q.status == qsBindingsUnresolved, "bindings unresolved")

  var recipe2 = typedRecipeFromJsonStrict(readFile(fixture("typed_recipe_ok.json")))
  recipe2.reservedBudgetMicroUsd = "100"
  recipe2.nodes[1].limits.budgetMicroUsd = "500"
  let q2 = qualifyTypedRecipe(recipe2, defaultAvailableCapabilities())
  check(q2.status == qsBudgetExceeded, "budget gate before spend")

when isMainModule:
  testCodecAndRejectUnknown()
  testQualifyReady()
  testFramingBlocksThenClarifyPreserves()
  testSpecialistRoOnly()
  testAttachAndStudioProjection()
  testBindingsAndBudgetGate()
  echo "M9_LOT3_TYPED_RECIPE_OK"
