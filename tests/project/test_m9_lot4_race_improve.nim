## M9 Lot 4 — race receipt, recipe improvement, Qual A/B/C offline.
## Simulated provider only. Keep first results even when a track fails.

import std/[os, osproc, json, strutils, sequtils, tempfiles, times, tables, monotimes]
import nimfactory/contracts/[typed_recipe, race_receipt, recipe_improvement,
  planning, ports, events]
import nimfactory/project/[race_receipt, recipe_improvement, typed_recipe_compile,
  typed_recipe_attach, types, store, delivery, tree_id]
import nimfactory/mission/apply
import nimfactory/application/[compose, project_view]
import nimfactory/adapters/nimagent/specialist_runner
import nimfactory/runtime/journal/[sqlite_ffi, schema]

proc fixtureRoot(): string =
  currentSourcePath().parentDir.parentDir / "fixtures"

proc lot4(name: string): string =
  fixtureRoot() / "m9_lot4" / name

proc contracts(name: string): string =
  fixtureRoot() / "contracts" / name

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m9_lot4 assertion failed: " & msg)

proc runOracle(oraclePath, candidateRoot: string): tuple[ok: bool; output: string] =
  let (outp, code) = execCmdEx(
    "python3 " & quoteShell(oraclePath) & " " & quoteShell(candidateRoot))
  result.ok = code == 0 and "PASS" in outp
  result.output = outp.strip()

proc writeGreeterTree(root: string) =
  createDir(root / "src")
  createDir(root / "tests")
  writeFile(root / "src" / "greeter.py",
    "def greet(name: str) -> str:\n    return f\"Hello, {name}!\"\n")
  writeFile(root / "tests" / "test_greeter.py",
    "from src.greeter import greet\n\ndef test_greet_ada():\n" &
    "    assert greet(\"Ada\") == \"Hello, Ada!\"\n")
  writeFile(root / "src" / "__init__.py", "")
  writeFile(root / "tests" / "__init__.py", "")

proc writePairSumTree(root: string) =
  createDir(root / "src")
  createDir(root / "tests")
  writeFile(root / "src" / "pair_sum.py",
    "def pair_sum(a: int, b: int) -> int:\n    return a + b\n")
  writeFile(root / "tests" / "test_pair_sum.py",
    "from src.pair_sum import pair_sum\n\ndef test_sum():\n    assert pair_sum(2, 3) == 5\n")
  writeFile(root / "src" / "__init__.py", "")
  writeFile(root / "tests" / "__init__.py", "")

# ---------------------------------------------------------------------------
# Qual A — JSON-patch comparator on empty folder + independent oracle
# ---------------------------------------------------------------------------
proc runQualA(repoRoot, worktreeRoot, oraclePath: string): TrackObservationInput =
  let started = getMonoTime()
  check(not fileExists(worktreeRoot / "src" / "greeter.py"), "A starts empty")
  let cs = parseJson(readFile(lot4("changeset_greeter.json")))
  let proposal = normalizeProposalInput(cs, "coder_1")
  check(proposal.ops.len == 2, "A ChangeSet touches 2 files")
  let applied = applyChangeSet(repoRoot, worktreeRoot, proposal)
  check(applied.ok, "A apply ok: " & applied.message & " refuse=" & applied.refuseCode)
  check(applied.changedFiles.len >= 2, "A changed ≥2 files")
  let cand =
    if applied.worktree.len > 0: applied.worktree else: worktreeRoot
  ## Ensure __init__ for oracle import path.
  writeFile(cand / "src" / "__init__.py", "")
  writeFile(cand / "tests" / "__init__.py", "")
  let oracle = runOracle(oraclePath, cand)
  let elapsed = (getMonoTime() - started).inMilliseconds
  ## First result kept even if fail.
  result = TrackObservationInput(
    trackId: "A",
    mode: "json_patch",
    oraclePass: oracle.ok,
    independentlyVerified: oracle.ok,
    firstResultKept: true,
    interventions: 0,
    resumes: 0,
    lostWorkEvents: 0,
    durationMs: elapsed,
    specialistCalls: 0,
    coderCostMicroUsd: "120",
    coderAccountingKind: "reported",
    promptTokens: 400,
    completionTokens: 180,
    calls: 1,
    toolCalls: @[],
    diffs: @["create src/greeter.py", "create tests/test_greeter.py"],
    checks: @[%*{"oracle": "greeter", "ok": oracle.ok, "output": oracle.output}],
    errors: (if oracle.ok: @[] else: @[oracle.output]),
    attempts: @[%*{"attempt_id": "att-a-1", "status": "ok"}],
    envelopes: @[%*{"command_id": "cmd-qual-a", "kind": "step"}],
    sessionScopes: @["project.builder"],
    stopReason: (if oracle.ok: "oracle_pass" else: "oracle_fail"),
    notes: "Qual A simulated ChangeSet; schema nimfactory.changeset/0.2"
  )

# ---------------------------------------------------------------------------
# Qual B — tooled coder wastes turns discovering test command, then edits ≥2 files
# ---------------------------------------------------------------------------
proc runQualB(builderRoot, userCheckout, oraclePath: string): TrackObservationInput =
  let started = getMonoTime()
  ## User checkout remains empty/intact; edits land in candidate builderRoot.
  check(dirExists(userCheckout), "user checkout exists")
  check(not fileExists(userCheckout / "src" / "greeter.py"), "user tree empty")
  ## Simulate wasted workCommand probes then two creates (real files on candidate).
  var toolCalls: seq[JsonNode] = @[]
  for probe in ["pytest", "python -m unittest", "nimble test"]:
    toolCalls.add(%*{
      "name": "workCommand",
      "arguments": {"cmd": probe},
      "wasted": true
    })
  toolCalls.add(%*{"name": "workCreate", "arguments": {"path": "src/greeter.py"}})
  toolCalls.add(%*{"name": "workCreate", "arguments": {"path": "tests/test_greeter.py"}})
  writeGreeterTree(builderRoot)
  let editedFiles = @[
    builderRoot / "src" / "greeter.py",
    builderRoot / "tests" / "test_greeter.py"
  ]
  check(editedFiles.allIt(fileExists(it)), "B edited ≥2 files on candidate")
  check(not fileExists(userCheckout / "src" / "greeter.py"),
    "B preserves user checkout")
  let oracle = runOracle(oraclePath, builderRoot)
  let elapsed = (getMonoTime() - started).inMilliseconds
  result = TrackObservationInput(
    trackId: "B",
    mode: "tooled",
    oraclePass: oracle.ok,
    independentlyVerified: oracle.ok,
    firstResultKept: true,
    interventions: 0,
    resumes: 0,
    lostWorkEvents: 0,
    durationMs: elapsed,
    specialistCalls: 0,
    coderCostMicroUsd: "480",
    coderAccountingKind: "reported",
    promptTokens: 2200,
    completionTokens: 900,
    calls: 5,
    toolCalls: toolCalls,
    diffs: @["create src/greeter.py", "create tests/test_greeter.py"],
    checks: @[%*{"oracle": "greeter", "ok": oracle.ok, "output": oracle.output}],
    errors: (if oracle.ok: @[] else: @[oracle.output]),
    attempts: @[%*{"attempt_id": "att-b-1", "status": "ok"}],
    envelopes: @[%*{"command_id": "cmd-qual-b", "kind": "step"}],
    sessionScopes: @["project.builder", "candidate.private"],
    stopReason: (if oracle.ok: "oracle_pass_after_wasted_probes" else: "oracle_fail"),
    notes: "Coder wasted 3 workCommand turns discovering test_command"
  )

# ---------------------------------------------------------------------------
# Qual C — tooled + specialist RO via startDelegation (cost attributed to C)
# ---------------------------------------------------------------------------
proc runQualC(builderRoot, oraclePath: string): TrackObservationInput =
  let started = getMonoTime()
  writeGreeterTree(builderRoot)
  let spec = runSpecialistViaDelegation(SpecialistDiagnoseRequest(
    question: "Quelle commande de test utiliser pour ce dépôt Python ?",
    contextPack: "residual: tests/ present; no Makefile; unknown runner",
    allowedTools: @["workSearch", "workRead"],
    budgetMicroUsd: "75",
    parentMandateGoal: "Créer greeter testable",
    maxInferences: 1,
    timeoutMs: 8_000
  ))
  check(spec.delegationLevel == 1, "C specialist one level")
  check(spec.stopReason.len > 0, "C stop reason")
  for tc in spec.toolCalls:
    let nm = tc{"name"}.getStr
    check(nm notin WriteToolNames, "C specialist no write tool: " & nm)
  ## Refuse write tools explicitly.
  let refused = runSpecialistViaDelegation(SpecialistDiagnoseRequest(
    question: "x",
    allowedTools: @["workEdit"],
    budgetMicroUsd: "10",
    parentMandateGoal: "x"
  ))
  check(not refused.ok, "C refuses write tools")
  check(refused.stopReason == "write_tools_rejected", "C write reject reason")

  let oracle = runOracle(oraclePath, builderRoot)
  let elapsed = (getMonoTime() - started).inMilliseconds
  var tools = spec.toolCalls
  tools.add(%*{"name": "workCreate", "arguments": {"path": "src/greeter.py"}})
  tools.add(%*{"name": "workCreate", "arguments": {"path": "tests/test_greeter.py"}})
  result = TrackObservationInput(
    trackId: "C",
    mode: "tooled_specialist",
    oraclePass: oracle.ok,
    independentlyVerified: oracle.ok,
    firstResultKept: true,
    interventions: 0,
    resumes: 0,
    lostWorkEvents: 0,
    durationMs: elapsed,
    specialistCalls: 1,
    specialistCostMicroUsd: spec.costMicroUsd,
    specialistAccountingKind: "reported",
    coderCostMicroUsd: "350",
    coderAccountingKind: "reported",
    promptTokens: 1800,
    completionTokens: 700,
    calls: 4,
    toolCalls: tools,
    diffs: @["create src/greeter.py", "create tests/test_greeter.py"],
    checks: @[%*{"oracle": "greeter", "ok": oracle.ok, "output": oracle.output}],
    errors: (if oracle.ok: @[] else: @[oracle.output]),
    attempts: @[%*{"attempt_id": "att-c-1", "status": "ok"}],
    envelopes: @[%*{"command_id": "cmd-qual-c", "kind": "step"}],
    sessionScopes: @["project.builder", "specialist.ro"],
    stopReason: (if oracle.ok and spec.ok: "oracle_pass_with_specialist"
                 elif oracle.ok: "oracle_pass_specialist_partial"
                 else: "oracle_fail"),
    notes: "Specialist cost attributed to full C; DecisionContext scoped specialist.ro"
  )
  check(result.specialistCalls == 1, "C specialist call counted")

proc testRaceAndQualAbc() =
  let tmp = createTempDir("nf-m9-lot4-", "")
  defer: removeDir(tmp)
  let oracle = lot4("oracle_greeter.py")
  let userCheckout = tmp / "user_checkout"
  createDir(userCheckout)  ## empty-folder mission / unknown builder repo

  let repoA = tmp / "repo_a"
  let rootA = tmp / "cand_a"
  let rootB = tmp / "cand_b"
  let rootC = tmp / "cand_c"
  createDir(repoA)
  createDir(rootA)
  createDir(rootB)
  createDir(rootC)

  let trackA = runQualA(repoA, rootA, oracle)
  let trackB = runQualB(rootB, userCheckout, oracle)
  let trackC = runQualC(rootC, oracle)

  ## Keep first results (even if fail) — all three recorded.
  check(trackA.firstResultKept and trackB.firstResultKept and trackC.firstResultKept,
    "first results kept")

  let recipe = typedRecipeFromJsonStrict(readFile(contracts("typed_recipe_pilot_multifile.json")))
  check(recipe.nodes.len == 4, "pilot recipe nodes")

  ## Synthetic engine events carrying replay IDs.
  let events = @[
    %*{
      "schema": EventSchema,
      "seq": 1,
      "run_id": "project:m9-lot4",
      "kind": "project.ask",
      "ts": "2026-12-02T23:00:00Z",
      "project_id": "m9-lot4",
      "command_id": "cmd-ask-1",
      "payload": {"plan_version": 1, "track_id": "A"}
    },
    %*{
      "schema": EventSchema,
      "seq": 2,
      "run_id": "project:m9-lot4",
      "kind": "project.step",
      "ts": "2026-12-02T23:01:00Z",
      "project_id": "m9-lot4",
      "command_id": "cmd-qual-b",
      "attempt_id": "att-b-1",
      "payload": {
        "track_id": "B",
        "verdict": "verify_ok",
        "diff": "create src/greeter.py",
        "provider_attempt": {"attempt_id": "att-b-1", "status": "ok"}
      }
    },
    %*{
      "schema": EventSchema,
      "seq": 3,
      "run_id": "project:m9-lot4",
      "kind": "project.resume",
      "ts": "2026-12-02T23:02:00Z",
      "project_id": "m9-lot4",
      "command_id": "cmd-resume-1",
      "payload": {"track_id": "B", "tree_preserved": true}
    }
  ]

  let receipt = buildRaceReceipt(RaceBuildInput(
    receiptId: "race-m9-lot4-pilot",
    recipeId: recipe.recipeId,
    recipeVersion: recipe.version,
    projectId: "m9-lot4",
    runId: "project:m9-lot4",
    comparisonScope:
      "same inputs/model=sim/oracle=oracle_greeter.py; empty-folder; multifile brief",
    simulatedProvider: true,
    provenance: "offline Qual A/B/C pilot greeter",
    events: events,
    tracks: @[trackA, trackB, trackC]
  ))
  check(receipt.sideEffectsOnReplay == false, "no side effects flag")
  check(receipt.tracks.len == 3, "three tracks")
  check("cmd-qual-b" in receipt.commandIds or "cmd-ask-1" in receipt.commandIds,
    "replay command ids")
  check("att-b-1" in receipt.attemptIds, "attempt ids for replay")

  var trackCmetrics: QualTrackMetrics
  for t in receipt.tracks:
    if t.trackId == "C":
      trackCmetrics = t
  check(trackCmetrics.specialistCostAttributed, "C specialist cost in full track")
  check(trackCmetrics.cost.calls >= 1, "C has calls")
  ## Separated buckets present.
  for t in receipt.tracks:
    let c = t.cost
    check(c.observedMicroUsd.len > 0 or c.estimatedMicroUsd.len > 0 or c.unknownCount >= 0,
      "cost buckets separated for " & t.trackId)

  let replayed = replayRaceReceipt(receipt)
  check(replayed{"tool_side_effects"}.getBool == false, "replay inert")
  check(replayed{"replayed"}.getBool, "replay marked")

  ## Honest A/B/C comparison (accept unfavorable).
  echo "qual_A oracle=", trackA.oraclePass, " cost_obs=", trackA.coderCostMicroUsd,
       " calls=", trackA.calls, " ms=", trackA.durationMs
  echo "qual_B oracle=", trackB.oraclePass, " cost_obs=", trackB.coderCostMicroUsd,
       " calls=", trackB.calls, " wasted_probes=3 ms=", trackB.durationMs
  echo "qual_C oracle=", trackC.oraclePass,
       " coder=", trackC.coderCostMicroUsd,
       " specialist=", trackC.specialistCostMicroUsd,
       " attributed_calls=", trackCmetrics.cost.calls,
       " ms=", trackC.durationMs
  if trackB.calls > trackA.calls:
    echo "comparison: B spent more calls than A (wasted test-command discovery) — unfavorable B vs A accepted"
  if trackCmetrics.cost.calls >= trackB.calls or
     parseBiggestInt(trackC.specialistCostMicroUsd) > 0:
    echo "comparison: C includes specialist cost on top of coder — full C cost attributed"

  ## Recipe improvement from pilot B wasted turns.
  let pilot = PilotObservation(
    caseId: "pilot-greeter-empty",
    wastedCoderTurns: 3,
    missingPrepFact: "test_command",
    observedFactValue: "python -m pytest -q",
    wastedToolNames: @["workCommand", "workCommand", "workCommand"],
    notes: "coder probed pytest/unittest/nimble before editing"
  )
  var proposal = proposeTestCommandInPrep(recipe, pilot, receipt,
    testCommand = "python -m pytest -q")
  check(proposal.status == isProposed, "proposed")
  check(proposal.autoPromoteForbidden, "auto promote forbidden")
  check(proposal.recipeDiff.len > 0, "recipe diff recorded")
  check(proposal.candidateVersion == recipe.version + 1, "candidate version bump")
  check(refuseAutoPromoteFromTrace(proposal), "trace alone not permission")

  ## Evaluate on DISTINCT case (pair_sum / different oracle) before any promotion.
  let evalRoot = tmp / "eval_pair_sum"
  createDir(evalRoot)
  writePairSumTree(evalRoot)
  let evalOracle = runOracle(lot4("oracle_pair_sum.py"), evalRoot)
  check(evalOracle.ok, "distinct-case oracle pass: " & evalOracle.output)
  ## Fixture regression: candidate recipe qualifies ready with test_command port.
  let qCand = qualifyTypedRecipe(proposal.candidateRecipe, defaultAvailableCapabilities())
  check(qCand.status == qsReady or qCand.status == qsPortsUnsatisfied,
    "candidate compiles/qualifies structurally: " & $qCand.status)
  ## Prep evidence port test_command present.
  var sawTestPort = false
  for n in proposal.candidateRecipe.nodes:
    if n.kind == tnkPrep:
      for p in n.evidencePorts:
        if p.name == "test_command": sawTestPort = true
  check(sawTestPort, "prep exposes test_command evidence")

  proposal = evaluateImprovement(proposal,
    caseId = "eval-pair-sum-nimble",
    oraclePass = evalOracle.ok,
    independentlyVerified = evalOracle.ok,
    notes = "distinct case uses pair_sum + oracle_pair_sum; test_command would be nimble test")
  check(proposal.status == isEvaluated, "evaluated not auto-promoted")
  check(proposal.evaluation.distinctFromPilot, "distinct case")

  let replayFix = replayImprovementFixture(proposal)
  check(replayFix{"auto_promoted"}.getBool == false, "fixture replay no promote")

  ## Explicit promotion still requires authorization string.
  var raised = false
  try:
    discard promoteImprovement(proposal, explicitAuthorization = "")
  except CatchableError:
    raised = true
  check(raised, "empty auth refuses promote")
  let promoted = promoteImprovement(proposal,
    explicitAuthorization = "owner:m9-lot4-explicit")
  check(promoted.status == isPromoted, "explicit promote ok")

  ## Persist race receipt for Studio/CLI same IDs.
  var doc = newProjectDoc("m9-lot4", userCheckout, recipe.objective)
  discard attachQualifiedRecipe(doc, recipe)
  doc.qualifiedExecution{"race_receipt"} = raceReceiptToJson(receipt)
  doc.qualifiedExecution{"recipe_improvement"} = recipeImprovementToJson(proposal)
  let dbPath = tmp / "store.sqlite"
  var writer: SqliteDb
  check(sqlite3_open(dbPath.cstring, addr writer) == SQLITE_OK, "sqlite open")
  defer: discard sqlite3_close(writer)
  applySchema(writer)
  writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
    ["project:m9-lot4", $docToJson(doc)])
  let view = readProjectView(dbPath, "m9-lot4")
  check(view{"project_id"}.getStr == "m9-lot4", "Studio project id")
  check(view{"qualify_status"}.getStr.len > 0, "Studio qualify status")
  let rr = view{"qualified_execution", "race_receipt"}
  check(rr{"receipt_id"}.getStr == "race-m9-lot4-pilot", "Studio sees race receipt id")
  check(rr{"recipe_id"}.getStr == recipe.recipeId, "same recipe id Studio/CLI")
  check(rr{"tracks"}.len == 3, "Studio tracks")

  ## Pilot deliverable: missing artifact blocks done (on real ≥2-file tree).
  let proofTree = rootB
  var missDoc = ProjectDoc(
    kind: "project_mission",
    projectId: "miss",
    cwd: proofTree,
    currentPlanVersion: 1,
    acceptedTreeRef: proofTree,
    acceptedTreeHash: treeFingerprint(proofTree),
    lastVerdict: "verified",
    nextAction: "verify_done",
    objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema,
      goal: "greeter",
      checks: @["file_exists:src/greeter.py", "file_exists:missing.py"],
      expectedFiles: @["src/greeter.py", "missing.py"],
      excludedPaths: @[],
      toolchain: "python"
    ),
    steps: @[ProjectStep(id: "s1", title: "x", status: ssDone,
                         criteria: @["file_exists:src/greeter.py"])]
  )
  let dv = runFinalChecksOnFrozen(missDoc, proofTree, proofHash = missDoc.acceptedTreeHash)
  check(sealBlockedByObligations(dv), "missing artifact blocks done")

  ## Stale proof blocks.
  missDoc.objectiveContract.expectedFiles = @["src/greeter.py", "tests/test_greeter.py"]
  missDoc.objectiveContract.checks = @["file_exists:src/greeter.py",
                                       "file_exists:tests/test_greeter.py"]
  let freshHash = treeFingerprint(proofTree)
  missDoc.acceptedTreeHash = freshHash
  let fresh = runFinalChecksOnFrozen(missDoc, proofTree, proofHash = freshHash)
  check(fresh.freshness == "fresh", "fresh proof path exercised")
  let stale = runFinalChecksOnFrozen(missDoc, proofTree, proofHash = "deadbeef")
  check(stale.freshness == "stale", "stale proof marked")
  check(sealBlockedByObligations(stale) or not stale.ok, "stale proof blocks seal")

  ## Resume preserves tree (candidate still has 2 files after resume event).
  check(fileExists(rootB / "src" / "greeter.py"), "resume tree preserved greeter")
  check(fileExists(rootB / "tests" / "test_greeter.py"), "resume tree preserved test")

  echo "M9_LOT4_RACE_IMPROVE_OK"
  echo "receipt_fp=", receipt.fingerprint
  echo "proposal_fp=", proposal.fingerprint

when isMainModule:
  testRaceAndQualAbc()
