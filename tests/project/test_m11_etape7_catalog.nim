## M11 Étape 7 — honest A/B/C compare + server promote + briefing conventions.
## Offline only (0 €). Discriminating oracles, not mirrors of implementation.

import std/[os, json, strutils, tempfiles, sequtils]
import nimfactory/contracts/[ports, recipe_improvement, typed_recipe, race_receipt,
  catalog_memory]
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/[
  pipeline, types, catalog_memory, catalog_compare, recipe_improvement,
  race_receipt, product_commands, store, plan_context]

proc fixtureOracle(): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "m10_lotd" / "oracle_hello.py"

proc contractRecipe(): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "contracts" / "typed_recipe_ok.json"

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m11_etape7 assertion failed: " & msg)

proc baseReq(storePath, cwd, pid: string): ProjectRequest =
  result = defaultProjectRequest()
  result.storePath = storePath
  result.projectId = pid
  result.cwd = cwd
  result.route = "api"
  result.artifactDir = cwd / "art"
  createDir(result.artifactDir)

proc createProject(storePath, cwd, pid: string): ProjectReport =
  var req = baseReq(storePath, cwd, pid)
  executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-create-" & pid,
    kind: CreateProjectCommand,
    projectId: pid,
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: %*{"cwd": cwd, "objective": "M11 etape7 catalog"}
  ), req)

# ---------------------------------------------------------------------------
# E7-1: non-comparable budget / missing id / no final proof / distinct sends
# ---------------------------------------------------------------------------
proc testCompareStatuses() =
  let tmp = createTempDir("nf-m11e7-cmp-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  check(createProject(storePath, cwd, "e7cmp").ok, "create")
  var req = baseReq(storePath, cwd, "e7cmp")

  let tracks = %*[
    {
      "track_id": "A", "mode": "json_patch", "oracle_pass": true,
      "independently_verified": true, "first_result_kept": true,
      "calls": 2, "coder_cost_microusd": "200", "coder_accounting_kind": "reported",
      "prompt_tokens": 50, "completion_tokens": 20, "stop_reason": "oracle_pass",
      "budget_ceiling_microusd": "1000",
      "send_ids": ["send-a1", "send-a2"],
      "observation_source": "client",
      "final_proof_present": true,
      "notes": "same tokens twice, distinct sends"
    },
    {
      "track_id": "B", "mode": "tooled_prep", "oracle_pass": true,
      "independently_verified": true, "first_result_kept": true,
      "calls": 1, "coder_cost_microusd": "100", "coder_accounting_kind": "reported",
      "prompt_tokens": 50, "completion_tokens": 20, "stop_reason": "oracle_pass",
      "budget_ceiling_microusd": "5000",
      "send_ids": ["send-b1"],
      "observation_source": "client",
      "final_proof_present": true,
      "notes": "different ceiling → non comparable"
    },
    {
      "track_id": "C", "mode": "tooled_specialist", "oracle_pass": false,
      "independently_verified": true, "first_result_kept": true,
      "calls": 1, "specialist_calls": 0,
      "coder_cost_microusd": "80", "coder_accounting_kind": "reported",
      "prompt_tokens": 40, "completion_tokens": 10,
      "stop_reason": "oracle_fail",
      "budget_ceiling_microusd": "1000",
      "run_id": "missing-run-xyz",
      "strategy_gain_claimed": true,
      "real_provider": false,
      "observation_source": "store",
      "final_proof_present": false,
      "notes": "no specialist + simulated → strategy_gain_refused; missing id"
    }
  ]
  let cmp = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-compare",
    kind: CompareTracksCommand, projectId: "e7cmp",
    payload: %*{
      "cwd": cwd,
      "brief_id": "brief-e7",
      "oracle_path": fixtureOracle(),
      "track_observations": tracks
    }
  ), req)
  check(cmp.ok, "compare ok: " & cmp.message)
  check(cmp.verdict == "compared_non_comparable", "non comparable verdict: " & cmp.verdict)
  check(cmp.report{"same_ceiling"}.getBool == false, "same_ceiling false")
  var sawA, sawB, sawC = false
  for t in cmp.report{"track_status"}:
    case t{"track_id"}.getStr
    of "A":
      sawA = true
      check(t{"comparison_status"}.getStr in ["ok", "non_comparable_budget"],
        "A status: " & t{"comparison_status"}.getStr)
      check(t{"send_ids"}.len == 2, "A keeps 2 send ids")
    of "B":
      sawB = true
      check(t{"comparison_status"}.getStr == "non_comparable_budget",
        "B non_comparable: " & t{"comparison_status"}.getStr)
    of "C":
      sawC = true
      check(t{"comparison_status"}.getStr in ["missing_id", "no_final_proof"],
        "C status: " & t{"comparison_status"}.getStr)
      check(t{"strategy_gain_claimed"}.getBool, "C claimed")
      check(not t{"real_provider"}.getBool, "C not real")
    else: discard
  check(sawA and sawB and sawC, "all tracks present")
  var foundFail = false
  for t in cmp.report{"race_receipt","tracks"}:
    if t{"track_id"}.getStr == "C":
      foundFail = true
      check("strategy_gain_refused" in t{"notes"}.getStr, "strategy refused in notes")
  check(foundFail, "C kept")

# ---------------------------------------------------------------------------
# E7-2: promote refuses missing holdout / auth; server-immutable on success
# ---------------------------------------------------------------------------
proc testPromoteServerImmutable() =
  let tmp = createTempDir("nf-m11e7-promo-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  check(createProject(storePath, cwd, "e7promo").ok, "create")
  var req = baseReq(storePath, cwd, "e7promo")

  let base = typedRecipeFromJson(parseJson(readFile(contractRecipe())))
  let race = RaceReceipt(
    schema: RaceReceiptSchema,
    receiptId: "race-e7",
    recipeId: base.recipeId,
    recipeVersion: base.version,
    projectId: "e7promo",
    runId: "run-e7",
    comparisonScope: "pilot",
    simulatedProvider: true,
    sideEffectsOnReplay: false,
    provenance: "e7",
    tracks: @[]
  )
  var proposal = proposeTestCommandInPrep(
    base,
    PilotObservation(
      caseId: "pilot-e7",
      wastedCoderTurns: 2,
      missingPrepFact: "test_command",
      observedFactValue: "python -m pytest -q",
      wastedToolNames: @["workCommand"],
      notes: "e7 holdout"
    ),
    race,
    "python -m pytest -q"
  )
  let noHold = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-no-hold",
    kind: PromoteRecipeCommand, projectId: "e7promo",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(proposal),
      "explicit_authorization": "owner-ok"
    }
  ), req)
  check(not noHold.ok, "no holdout refuse")
  check(noHold.verdict == "promotion_refused", "verdict holdout")

  proposal = evaluateImprovement(proposal, "holdout-e7", true, true, "oracle PASS")
  let fp = proposal.fingerprint

  let noAuth = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-no-auth",
    kind: PromoteRecipeCommand, projectId: "e7promo",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(proposal),
      "expected_improvement_fingerprint": fp
    }
  ), req)
  check(not noAuth.ok, "no auth refuse")
  check(noAuth.verdict == "promotion_refused", "verdict auth")

  var tampered = proposal
  tampered.rationale = tampered.rationale & " TAMPER"
  tampered.fingerprint = recipeImprovementFingerprint(tampered)
  let refused = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-tamper",
    kind: PromoteRecipeCommand, projectId: "e7promo",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(tampered),
      "expected_improvement_fingerprint": fp,
      "explicit_authorization": "owner-ok"
    }
  ), req)
  check(not refused.ok, "tamper refuse")
  check(refused.verdict == "promotion_refused", "verdict tamper")

  let promo = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-promo",
    kind: PromoteRecipeCommand, projectId: "e7promo",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(proposal),
      "expected_improvement_fingerprint": fp,
      "explicit_authorization": "owner-explicit-e7"
    }
  ), req)
  check(promo.ok, "promote ok: " & promo.message)
  check(promo.verdict == "promoted", "promoted")
  check(promo.report{"server_immutable"}.getBool, "server_immutable")
  check(promo.report{"promotion_decision","authorization"}.getStr == "owner-explicit-e7",
    "auth")
  var foundConv = false
  for c in promo.report{"active_context","conventions"}:
    if c{"active"}.getBool: foundConv = true
  check(foundConv, "active convention after promote")

# ---------------------------------------------------------------------------
# E7-3: invalidate → absent from implementer briefing prompt
# ---------------------------------------------------------------------------
proc testBriefingDropsInvalidated() =
  let tmp = createTempDir("nf-m11e7-brief-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  check(createProject(storePath, cwd, "e7brief").ok, "create")
  var req = baseReq(storePath, cwd, "e7brief")

  let base = typedRecipeFromJson(parseJson(readFile(contractRecipe())))
  let race = RaceReceipt(
    schema: RaceReceiptSchema,
    receiptId: "race-brief",
    recipeId: base.recipeId,
    recipeVersion: base.version,
    projectId: "e7brief",
    runId: "run-brief",
    comparisonScope: "pilot",
    simulatedProvider: true,
    sideEffectsOnReplay: false,
    provenance: "brief",
    tracks: @[]
  )
  var proposal = proposeTestCommandInPrep(
    base,
    PilotObservation(
      caseId: "pilot-brief",
      wastedCoderTurns: 1,
      missingPrepFact: "test_command",
      observedFactValue: "true",
      wastedToolNames: @[],
      notes: "brief"
    ),
    race,
    "true"
  )
  proposal = evaluateImprovement(proposal, "holdout-brief", true, true, "ok")
  let fp = proposal.fingerprint
  let promo = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-brief-promo",
    kind: PromoteRecipeCommand, projectId: "e7brief",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(proposal),
      "expected_improvement_fingerprint": fp,
      "explicit_authorization": "owner-brief"
    }
  ), req)
  check(promo.ok, "promo for brief")
  let cat1 = loadCatalogFromDoc(promo.doc)
  check(activeConventions(cat1).len >= 1, "active before invalidate")
  let convId = activeConventions(cat1)[0].conventionId
  let briefingBefore = renderCatalogBriefing(cat1)
  check(convId in briefingBefore or "promoted_recipe" in briefingBefore,
    "briefing contains convention")

  let inv = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "e7-brief-inv",
    kind: InvalidateConventionCommand, projectId: "e7brief",
    payload: %*{
      "convention_id": convId,
      "reason": "stale base"
    }
  ), req)
  check(inv.ok, "invalidate")
  let cat2 = loadCatalogFromDoc(inv.doc)
  check(activeConventions(cat2).allIt(it.conventionId != convId), "not active")
  let briefingAfter = renderCatalogBriefing(cat2)
  check(convId notin briefingAfter, "absent from briefing text")

  writeFile(cwd / "AGENTS.md", "# test\n")
  ## Project recipe (not typed-recipe) so implement context loads.
  let projectRecipe = currentSourcePath().parentDir.parentDir.parentDir /
    "fixtures" / "demo_tasks_cli" / "recipe.json"
  writeFile(cwd / "recipe.json", readFile(projectRecipe))
  let ctx = buildImplementContext(
    cwd,
    %*{"step_id": "s1", "goal": "demo"},
    "demo step",
    @["true"],
    doc = inv.doc
  )
  check(ctx.ok, "implement ctx: " & ctx.error)
  check(convId notin ctx.userPrompt, "not in user prompt")

when isMainModule:
  testCompareStatuses()
  echo "E7-1 compare statuses OK"
  testPromoteServerImmutable()
  echo "E7-2 promote server-immutable OK"
  testBriefingDropsInvalidated()
  echo "E7-3 briefing drops invalidated OK"
  echo "ALL M11 étape 7 catalog tests passed"
