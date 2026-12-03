## M10 Lot D — IDE/preview/local delivery (D1) + honest compare/catalog (D2).
## Offline scripted provider only. No paid campaign.

import std/[os, json, strutils, tempfiles, sequtils, osproc, times]
import nimfactory/contracts/[ports, recipe_improvement, typed_recipe, race_receipt,
  catalog_memory, local_delivery]
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/[pipeline, types, local_delivery, catalog_memory,
  recipe_improvement, race_receipt, product_commands, tree_id, store]
import nimfactory/runtime/journal/run_store

proc fixtureOracle(): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "m10_lotd" / "oracle_hello.py"

proc contractRecipe(): string =
  currentSourcePath().parentDir.parentDir / "fixtures" / "contracts" / "typed_recipe_ok.json"

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m10_lotd assertion failed: " & msg)

proc baseReq(storePath, cwd, pid: string): ProjectRequest =
  result = defaultProjectRequest()
  result.storePath = storePath
  result.projectId = pid
  result.cwd = cwd
  result.route = "api"
  result.artifactDir = cwd / "art"
  createDir(result.artifactDir)

proc writeCandidate(root: string; body = "Hello Lot D\n") =
  createDir(root)
  createDir(root / "src")
  writeFile(root / "hello.txt", body)
  writeFile(root / "src" / "app.py", "print('Hello')\n")

proc createProject(storePath, cwd, pid: string): ProjectReport =
  var req = baseReq(storePath, cwd, pid)
  executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema,
    commandId: "cmd-create-" & pid,
    kind: CreateProjectCommand,
    projectId: pid,
    expectedPlanVersion: 0,
    hasExpectedPlanVersion: true,
    payload: %*{"cwd": cwd, "objective": "Livrer hello.txt"}
  ), req)

# ---------------------------------------------------------------------------
# D1: inspect diff → preview vs oracle → accept exact; mutate → refuse
# ---------------------------------------------------------------------------
proc testD1InspectPreviewAcceptRefuse() =
  let tmp = createTempDir("nf-m10d-d1-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  let cand = tmp / "candidate"
  createDir(cwd)
  writeFile(cwd / "README.md", "user workspace\n")
  writeCandidate(cand)
  copyFile(fixtureOracle(), tmp / "oracle_hello.py")
  check(createProject(storePath, cwd, "m10d1").ok, "create")

  var req = baseReq(storePath, cwd, "m10d1")
  req.candidateTreeRef = cand
  let insp = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d1-inspect",
    kind: InspectCandidateCommand, projectId: "m10d1",
    payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
  ), req)
  check(insp.ok, "inspect ok: " & insp.message)
  check(insp.verdict == "inspected", "inspected")
  check(insp.report{"diffs"}.len >= 1, "multifile diffs")
  check(insp.report{"seal"}.getStr == "inspected", "seal inspected")
  check(insp.providerCallsThisCommand == 0, "inspect zero spend")

  let view1 = readProjectView(storePath, "m10d1")
  check(view1{"delivery_seal"}.getStr == "inspected", "studio seal")
  check(view1{"local_delivery","diffs"}.len >= 1, "studio diffs")
  check("inspect_candidate" in view1{"capabilities","commands"}.mapIt(it.getStr),
    "studio capability inspect")

  req.oraclePath = tmp / "oracle_hello.py"
  let prev = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d1-preview",
    kind: PreviewCandidateCommand, projectId: "m10d1",
    payload: %*{
      "cwd": cwd,
      "oracle_path": req.oraclePath,
      "preview_command": "python3 -c \"print(open('hello.txt').read().strip())\"",
      "example_input": ""
    }
  ), req)
  check(prev.ok, "preview ok: " & prev.message)
  check(prev.verdict == "executed", "executed seal")
  check(prev.report{"preview","oracle_ok"}.getBool, "oracle pass")
  check(prev.report{"tree_hash_at_preview"}.getStr.len == 64, "preview hash")
  let previewHash = prev.report{"tree_hash_at_preview"}.getStr

  ## Mutate between preview and accept → refuse.
  writeFile(cand / "hello.txt", "Hello MUTATED\n")
  let refuse = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d1-accept-refuse",
    kind: AcceptCandidateCommand, projectId: "m10d1",
    payload: %*{"cwd": cwd}
  ), req)
  check(not refuse.ok, "accept refused after mutate")
  check("modified" in refuse.message.toLowerAscii or
        "refused" in refuse.message.toLowerAscii or
        refuse.verdict == "refused", "refuse motif: " & refuse.message)

  ## Restore exact candidate and re-preview + accept.
  writeFile(cand / "hello.txt", "Hello Lot D\n")
  ## Re-inspect to refresh hash after restore.
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d1-inspect2",
    kind: InspectCandidateCommand, projectId: "m10d1",
    payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
  ), req)
  let prev2 = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d1-preview2",
    kind: PreviewCandidateCommand, projectId: "m10d1",
    payload: %*{"cwd": cwd, "oracle_path": req.oraclePath}
  ), req)
  check(prev2.ok, "preview2 ok")
  let acc = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d1-accept",
    kind: AcceptCandidateCommand, projectId: "m10d1",
    payload: %*{"cwd": cwd}
  ), req)
  check(acc.ok, "accept ok: " & acc.message)
  check(acc.verdict == "accepted", "accepted")
  check(acc.report{"candidate_tree_hash"}.getStr == prev2.report{"tree_hash_at_preview"}.getStr,
    "exact candidate identity")
  discard previewHash

# ---------------------------------------------------------------------------
# D1: deliver then rollback; user untracked protected; advanced branch remits
# ---------------------------------------------------------------------------
proc testD1DeliverRollbackAndAdvancedBranch() =
  let tmp = createTempDir("nf-m10d-rb-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  let cand1 = tmp / "cand1"
  let cand2 = tmp / "cand2"
  createDir(cwd)
  writeFile(cwd / "user_note.txt", "keep me\n")
  writeCandidate(cand1, "Hello first\n")
  writeCandidate(cand2, "Hello second\n")
  copyFile(fixtureOracle(), tmp / "oracle_hello.py")
  check(createProject(storePath, cwd, "m10d1b").ok, "create")
  var req = baseReq(storePath, cwd, "m10d1b")
  req.oraclePath = tmp / "oracle_hello.py"

  proc sealAndDeliver(cid, cand: string) =
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: cid & "-i",
      kind: InspectCandidateCommand, projectId: "m10d1b",
      payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
    ), req)
    let p = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: cid & "-p",
      kind: PreviewCandidateCommand, projectId: "m10d1b",
      payload: %*{"cwd": cwd, "oracle_path": req.oraclePath}
    ), req)
    check(p.ok, cid & " preview: " & p.message)
    let a = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: cid & "-a",
      kind: AcceptCandidateCommand, projectId: "m10d1b",
      payload: %*{"cwd": cwd}
    ), req)
    check(a.ok, cid & " accept")
    let d = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: cid & "-d",
      kind: DeliverLocalCommand, projectId: "m10d1b",
      payload: %*{"cwd": cwd, "delivery_branch": "nf/delivery"}
    ), req)
    check(d.ok, cid & " deliver: " & d.message)
    check(d.report{"delivered_commit"}.getStr.len >= 7, "git commit")
    check(fileExists(cwd / "hello.txt"), "delivered hello")

  ## First delivery (becomes prior for second).
  sealAndDeliver("c1", cand1)
  writeFile(cwd / "user_untracked.dat", "user local change\n")
  let hashAfterFirst = treeFingerprint(cwd)

  ## Second candidate delivery.
  sealAndDeliver("c2", cand2)
  check(readFile(cwd / "hello.txt").contains("second"), "second delivered")
  check(fileExists(cwd / "user_untracked.dat"), "user untracked still present")

  let rb = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c2-rb",
    kind: RollbackLocalCommand, projectId: "m10d1b",
    payload: %*{"cwd": cwd}
  ), req)
  check(rb.ok, "rollback ok: " & rb.message)
  check(rb.verdict == "rolled_back", "rolled_back")
  check(fileExists(cwd / "user_untracked.dat"), "user protected after rollback")
  check(readFile(cwd / "user_untracked.dat") == "user local change\n", "user body intact")
  ## Restored prior tip identity recorded.
  check(rb.report{"restored_hash"}.getStr.len == 64, "restored hash")

  ## Re-deliver then advance branch → rollback remits to verification.
  sealAndDeliver("c3", cand2)
  let (gitOut, gitCode) = execCmdEx(
    "git commit --allow-empty -m advance", workingDir = cwd)
  check(gitCode == 0 or "nothing" in gitOut, "advance commit: " & gitOut)
  ## Ensure HEAD moved: empty commit should change SHA.
  let remit = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "c3-rb-remit",
    kind: RollbackLocalCommand, projectId: "m10d1b",
    payload: %*{"cwd": cwd}
  ), req)
  check(not remit.ok, "advanced branch refuses rollback")
  check(remit.verdict == "remit_verification", "remit: " & remit.verdict)
  discard hashAfterFirst

# ---------------------------------------------------------------------------
# D2: honest A/B/C compare via public path; keep unfavorable
# ---------------------------------------------------------------------------
proc testD2CompareTracksPublic() =
  let tmp = createTempDir("nf-m10d-cmp-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  check(createProject(storePath, cwd, "m10d2").ok, "create")
  var req = baseReq(storePath, cwd, "m10d2")
  let tracks = %*[
    {
      "track_id": "A", "mode": "json_patch", "oracle_pass": true,
      "independently_verified": true, "first_result_kept": true,
      "calls": 1, "coder_cost_microusd": "120", "coder_accounting_kind": "reported",
      "prompt_tokens": 100, "completion_tokens": 40, "stop_reason": "oracle_pass",
      "notes": "historical ChangeSet"
    },
    {
      "track_id": "B", "mode": "tooled_prep", "oracle_pass": true,
      "independently_verified": true, "first_result_kept": true,
      "calls": 5, "coder_cost_microusd": "480", "coder_accounting_kind": "reported",
      "prompt_tokens": 800, "completion_tokens": 200, "interventions": 0,
      "stop_reason": "oracle_pass", "notes": "native + deterministic prep; unfavorable vs A"
    },
    {
      "track_id": "C", "mode": "tooled_specialist", "oracle_pass": false,
      "independently_verified": true, "first_result_kept": true,
      "calls": 4, "specialist_calls": 1,
      "coder_cost_microusd": "350", "specialist_cost_microusd": "75",
      "coder_accounting_kind": "reported", "specialist_accounting_kind": "reported",
      "prompt_tokens": 600, "completion_tokens": 150,
      "stop_reason": "oracle_fail", "notes": "neutral/unfavorable kept"
    }
  ]
  let cmp = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d2-compare",
    kind: CompareTracksCommand, projectId: "m10d2",
    payload: %*{
      "cwd": cwd,
      "brief_id": "brief-hello",
      "oracle_path": fixtureOracle(),
      "track_observations": tracks
    }
  ), req)
  check(cmp.ok, "compare ok: " & cmp.message)
  check(cmp.report{"race_receipt","tracks"}.len == 3, "3 tracks")
  var foundFail = false
  var foundBCost = false
  for t in cmp.report{"race_receipt","tracks"}:
    if t{"track_id"}.getStr == "C" and not t{"oracle_pass"}.getBool:
      foundFail = true
    if t{"track_id"}.getStr == "B":
      foundBCost = true
  check(foundFail, "unfavorable C kept")
  check(foundBCost, "B present")
  let view = readProjectView(storePath, "m10d2")
  check(view{"race_receipt","receipt_id"}.getStr.len > 0 or
        view{"catalog_memory","compare_receipt_id"}.getStr.len > 0,
    "studio compare identity")

# ---------------------------------------------------------------------------
# D2: promotion refused when tampered; promote after decision; restart identity;
#     invalidate convention → not transmitted
# ---------------------------------------------------------------------------
proc testD2PromotionAndInvalidation() =
  let tmp = createTempDir("nf-m10d-promo-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  createDir(cwd)
  check(createProject(storePath, cwd, "m10d2p").ok, "create")
  var req = baseReq(storePath, cwd, "m10d2p")

  let base = typedRecipeFromJson(parseJson(readFile(contractRecipe())))
  let race = RaceReceipt(
    schema: RaceReceiptSchema,
    receiptId: "race-pilot",
    recipeId: base.recipeId,
    recipeVersion: base.version,
    projectId: "m10d2p",
    runId: "run-pilot",
    comparisonScope: "pilot",
    simulatedProvider: true,
    sideEffectsOnReplay: false,
    provenance: "pilot for D2",
    tracks: @[]
  )
  var proposal = proposeTestCommandInPrep(
    base,
    PilotObservation(
      caseId: "pilot-greeter",
      wastedCoderTurns: 3,
      missingPrepFact: "test_command",
      observedFactValue: "python -m pytest -q",
      wastedToolNames: @["workCommand"],
      notes: "D2 holdout setup"
    ),
    race,
    "python -m pytest -q"
  )
  proposal = evaluateImprovement(proposal, "holdout-pair-sum", true, true, "oracle PASS")
  check(proposal.status == isEvaluated, "evaluated")
  let fp = proposal.fingerprint

  ## Tamper recipe after evaluation → refuse.
  var tampered = proposal
  tampered.rationale = tampered.rationale & " TAMPER"
  tampered.fingerprint = recipeImprovementFingerprint(tampered)
  let refused = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d2-promo-refuse",
    kind: PromoteRecipeCommand, projectId: "m10d2p",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(tampered),
      "expected_improvement_fingerprint": fp,
      "explicit_authorization": "owner-ok"
    }
  ), req)
  check(not refused.ok, "tampered refuse")
  check(refused.verdict == "promotion_refused", "promotion_refused")

  ## Explicit promotion after decision.
  let promo = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d2-promo-ok",
    kind: PromoteRecipeCommand, projectId: "m10d2p",
    payload: %*{
      "recipe_improvement": recipeImprovementToJson(proposal),
      "expected_improvement_fingerprint": fp,
      "explicit_authorization": "owner-explicit-promote"
    }
  ), req)
  check(promo.ok, "promote ok: " & promo.message)
  check(promo.verdict == "promoted", "promoted")
  check(promo.report{"promotion_decision","authorization"}.getStr == "owner-explicit-promote",
    "auth persisted")
  let decisionId = promo.report{"promotion_decision","decision_id"}.getStr
  check(decisionId.len > 0, "decision id")

  ## Restart (reload store) → usage + identity survive.
  let view1 = readProjectView(storePath, "m10d2p")
  check(view1{"catalog_memory","promotions"}.len >= 1, "promotions durable")
  let loaded = loadProject(newSqliteRunStore(storePath), "m10d2p")
  check(loaded.ok, "reload")
  let cat = loadCatalogFromDoc(loaded.doc)
  check(cat.promotions.len >= 1, "catalog promotions")
  check(cat.promotions[0].decisionId == decisionId, "same decision id")
  check(activeConventions(cat).len >= 1, "active convention after promote")

  let convId = activeConventions(cat)[0].conventionId
  let inv = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "d2-inv",
    kind: InvalidateConventionCommand, projectId: "m10d2p",
    payload: %*{
      "convention_id": convId,
      "reason": "conventions changed"
    }
  ), req)
  check(inv.ok, "invalidate ok")
  check(inv.verdict == "invalidated", "invalidated")
  for c in inv.report{"active_context","conventions"}:
    check(c{"convention_id"}.getStr != convId, "not transmitted")
  let view2 = readProjectView(storePath, "m10d2p")
  for c in view2{"active_conventions"}:
    check(c{"convention_id"}.getStr != convId, "studio not transmit")

# ---------------------------------------------------------------------------
# Holdout replay: evaluate improvement on distinct case via oracle effect
# ---------------------------------------------------------------------------
proc testD2HoldoutReplay() =
  let tmp = createTempDir("nf-m10d-hold-", "")
  defer: removeDir(tmp)
  let cand = tmp / "pair"
  createDir(cand / "src")
  createDir(cand / "tests")
  writeFile(cand / "src" / "pair_sum.py",
    "def pair_sum(a, b):\n    return a + b\n")
  writeFile(cand / "tests" / "test_pair_sum.py",
    "from src.pair_sum import pair_sum\ndef test_sum():\n    assert pair_sum(2,3)==5\n")
  writeFile(cand / "src" / "__init__.py", "")
  writeFile(cand / "tests" / "__init__.py", "")
  let oracle = tmp / "oracle_pair.py"
  writeFile(oracle, """
import sys
from pathlib import Path
root = Path(sys.argv[1])
sys.path.insert(0, str(root))
from src.pair_sum import pair_sum
assert pair_sum(2, 3) == 5
print("PASS")
""")
  let (outp, code) = execCmdEx("python3 " & quoteShell(oracle) & " " & quoteShell(cand))
  check(code == 0 and "PASS" in outp, "holdout oracle PASS: " & outp)
  ## Proposal evaluated on this distinct case — effect + verdict.
  let base = typedRecipeFromJson(parseJson(readFile(contractRecipe())))
  var proposal = proposeTestCommandInPrep(
    base,
    PilotObservation(caseId: "pilot-x", wastedCoderTurns: 2,
      missingPrepFact: "test_command", observedFactValue: "python -m pytest -q"),
    RaceReceipt(schema: RaceReceiptSchema, receiptId: "r1", recipeId: base.recipeId,
      recipeVersion: base.version, projectId: "p", runId: "r",
      simulatedProvider: true, sideEffectsOnReplay: false, provenance: "x"),
    "python -m pytest -q")
  proposal = evaluateImprovement(proposal, "holdout-pair", true, true, outp.strip())
  check(proposal.status == isEvaluated, "holdout evaluated")
  check(proposal.evaluation.oraclePass, "oracle in evaluation")

when isMainModule:
  testD1InspectPreviewAcceptRefuse()
  echo "d1_inspect_preview_accept: ok"
  testD1DeliverRollbackAndAdvancedBranch()
  echo "d1_deliver_rollback: ok"
  testD2CompareTracksPublic()
  echo "d2_compare: ok"
  testD2PromotionAndInvalidation()
  echo "d2_promotion_invalidation: ok"
  testD2HoldoutReplay()
  echo "d2_holdout: ok"
  echo "M10_LOTD_PRODUCT_CATALOG_OK"
