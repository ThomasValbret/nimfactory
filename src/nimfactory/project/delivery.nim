## Final delivery obligations: derive from versioned plan / ObjectiveContract,
## distinguish step postconditions from final checks, run finals on a frozen
## candidate (tree identity + plan version), publish verdict with evidence and
## freshness. Missing / failed / unknown obligations block the seal.

import std/[json, os, sequtils, strutils, tables, times]
import ../contracts/[ids, checks, planning, ports]
import ./[types, verify, recipe, tree_id]

type
  ObligationKind* = enum
    okFinalCheck = "final_check"
    okExpectedFile = "expected_file"

  FinalObligation* = object
    id*: string
    kind*: ObligationKind
    source*: string
    planVersion*: int

  DeliveryVerdict* = object
    ok*: bool
    decision*: string          ## "seal" | "block"
    reason*: string
    planVersion*: int
    treeId*: string
    treeHash*: string
    treeRef*: string
    freshness*: string         ## fresh | stale | absent
    obligations*: seq[FinalObligation]
    missing*: seq[string]
    failed*: seq[string]
    unknown*: seq[string]
    evidence*: JsonNode
    ledger*: VerdictLedger
    verify*: ProjectVerifyResult

proc addUniqueObligation(dst: var seq[FinalObligation]; id, source: string;
                         kind: ObligationKind; planVersion: int) =
  let tok = id.strip()
  if tok.len == 0:
    return
  for o in dst:
    if o.id == tok:
      return
  dst.add(FinalObligation(
    id: tok, kind: kind, source: source, planVersion: planVersion))

proc stepPostconditionIds*(doc: ProjectDoc; stepId: string): seq[string] =
  ## Step-local postconditions / criteria — not the mission final set.
  for s in doc.steps:
    if s.id == stepId:
      return s.criteria
  @[]

proc allStepPostconditionIds*(doc: ProjectDoc): seq[string] =
  var seen = initTable[string, bool]()
  for s in doc.steps:
    for c in s.criteria:
      let tok = c.strip()
      if tok.len == 0 or tok in seen:
        continue
      seen[tok] = true
      result.add(tok)

proc planGroundedExpectedFiles*(doc: ProjectDoc): seq[string] =
  ## Versioned plan `mandate_sketch.files_likely` (current plan only). Empty when
  ## the plan does not declare file targets — callers then keep contract paths.
  let pv = doc.currentPlanVersion
  for plan in doc.planVersions:
    if plan.version != pv:
      continue
    let node = plan.raw
    if node.isNil or node.kind != JObject:
      return
    let mandate = node{"mandate_sketch"}
    if mandate.isNil or mandate.kind != JObject:
      return
    let fl = mandate{"files_likely"}
    if fl.isNil or fl.kind != JArray:
      return
    for item in fl:
      let p = item.getStr("").strip().replace('\\', '/')
      if p.len == 0:
        continue
      if p notin result:
        result.add(p)
    return

proc pathAllowedByPlanGrounding(path: string; grounded: seq[string]): bool =
  ## When the plan lists files_likely, drop heuristic objective filenames that
  ## are not among those targets (e.g. formal_greeting.py / bare main.py inferred
  ## from prose). Exact path match only — basename aliases are not grounded.
  if grounded.len == 0:
    return true
  let p = path.strip().replace('\\', '/')
  p.len > 0 and p in grounded

proc filePathFromCheckId(id: string): string =
  const prefixes = ["file_exists:", "file_created:", "non_empty_file:"]
  for pref in prefixes:
    if id.startsWith(pref):
      return id[pref.len .. ^1].strip().replace('\\', '/')
  ""

proc deriveFinalObligations*(doc: ProjectDoc): seq[FinalObligation] =
  ## Prefer ObjectiveContract checks + expected_files; else plan_version final_criteria;
  ## never invent from intermediate step postconditions alone.
  ## When the versioned plan declares files_likely, file-path obligations must be
  ## grounded there so synthesizeObjectiveContract heuristics cannot invent seal
  ## blockers (E2E linked_two_files / resume / node paths).
  let pv = doc.currentPlanVersion
  let grounded = planGroundedExpectedFiles(doc)
  if hasObjectiveContract(doc.objectiveContract):
    ## expected_files first so file presence obligations stay tagged as such
    ## even when the same path also appears in checks.
    for f in doc.objectiveContract.expectedFiles:
      let path = f.strip().replace('\\', '/')
      if path.len == 0:
        continue
      if not pathAllowedByPlanGrounding(path, grounded):
        continue
      addUniqueObligation(result, "file_exists:" & path, "expected_files",
                          okExpectedFile, pv)
    for c in doc.objectiveContract.checks:
      let tok = c.strip()
      let fpath = filePathFromCheckId(tok)
      if fpath.len > 0 and not pathAllowedByPlanGrounding(fpath, grounded):
        continue
      addUniqueObligation(result, tok, "objective_contract", okFinalCheck, pv)
    if result.len > 0:
      return
  if doc.mandatoryCheckIds.len > 0:
    for c in doc.mandatoryCheckIds:
      let tok = c.strip()
      let fpath = filePathFromCheckId(tok)
      if fpath.len > 0 and not pathAllowedByPlanGrounding(fpath, grounded):
        continue
      addUniqueObligation(result, tok, "mandatory_check_ids", okFinalCheck, pv)
  ## Last plan version may carry final_criteria.
  for plan in doc.planVersions:
    if plan.version != pv:
      continue
    let node = plan.raw
    if node.isNil:
      break
    let arr = node{"final_criteria"}
    if arr.isNil or arr.kind != JArray:
      break
    for item in arr:
      if item.kind == JString:
        let tok = item.getStr.strip()
        let fpath = filePathFromCheckId(tok)
        if fpath.len > 0 and not pathAllowedByPlanGrounding(fpath, grounded):
          continue
        ## Expand bare file_exists against grounded plan files when available.
        if tok in ["file_exists", "file_created"] and grounded.len > 0:
          for g in grounded:
            addUniqueObligation(result, "file_exists:" & g, "plan_final_criteria",
                                okExpectedFile, pv)
          continue
        addUniqueObligation(result, tok, "plan_final_criteria",
                            okFinalCheck, pv)
    break
  if result.len == 0:
    ## Tip-step criteria only as last resort (still tagged plan_version).
    for s in doc.steps:
      if s.id == doc.acceptedStepId and s.criteria.len > 0:
        for c in s.criteria:
          addUniqueObligation(result, c, "tip_step_criteria", okFinalCheck, pv)
        break

proc finalObligationIds*(doc: ProjectDoc): seq[string] =
  for o in deriveFinalObligations(doc):
    result.add(o.id)

proc obligationsDistinctFromStepPostconditions*(doc: ProjectDoc): bool =
  ## True when at least one final obligation is not merely a union of step posts,
  ## OR when expected_files produced file_exists obligations beyond step criteria.
  let finals = deriveFinalObligations(doc)
  if finals.len == 0:
    return false
  let posts = allStepPostconditionIds(doc)
  for o in finals:
    if o.kind == okExpectedFile:
      return true
    if o.id notin posts:
      return true
  ## Finals may equal tip criteria but still be tagged as plan obligations.
  finals.anyIt(it.source in ["objective_contract", "expected_files",
                              "plan_final_criteria", "mandatory_check_ids"])

proc classifyObligationOutcomes(ids: seq[string];
                                verify: ProjectVerifyResult): tuple[
    missing, failed, unknown: seq[string]] =
  var byName = initTable[string, JsonNode]()
  if not verify.details.isNil:
    for c in verify.details{"controls"}.getElems:
      let nm = c{"name"}.getStr
      if nm.len > 0:
        byName[nm] = c
  for cr in verify.checkResults:
    let cid = $cr.checkId
    if cid.len > 0 and cid notin byName:
      byName[cid] = %*{
        "name": cid,
        "ok": cr.status == csExecuted and cr.outcome == coPass,
        "status": (if cr.status == csExecuted and cr.outcome == coPass: "passed"
                   elif cr.status == csNotExecuted: "unexecuted"
                   else: "failed")
      }
  for id in ids:
    if id notin byName:
      ## Soft match file_exists / file_created aliases.
      var matched = false
      for nm, node in byName.pairs:
        if nm == id or
           (id.startsWith("file_exists:") and
            (nm == "file_exists" or nm.startsWith("file_exists:"))) or
           (id == "file_exists" and nm.startsWith("file_exists:")):
          matched = true
          let st = node{"status"}.getStr
          let ok = if st.len > 0: st == "passed" else: node{"ok"}.getBool(false)
          if st in ["unexecuted", "not_run", "absent", "unknown", ""]:
            if not ok:
              result.unknown.add(id)
          elif not ok or st in ["failed", "failed_legacy", "stale", "skipped"]:
            result.failed.add(id)
          break
      if not matched:
        result.missing.add(id)
      continue
    let node = byName[id]
    let st = node{"status"}.getStr
    let ok = if st.len > 0: st == "passed" else: node{"ok"}.getBool(false)
    if st in ["unexecuted", "not_run", "absent", "unknown"] or
       (st.len == 0 and not node.hasKey("ok")):
      result.unknown.add(id)
    elif not ok or st in ["failed", "failed_legacy", "stale", "skipped"]:
      result.failed.add(id)

proc controlOkForId(verify: ProjectVerifyResult; id: string): tuple[
    found: bool; ok: bool; status: string; diagnostic: string] =
  result.found = false
  result.ok = false
  result.status = "absent"
  result.diagnostic = ""
  if not verify.details.isNil:
    for c in verify.details{"controls"}.getElems:
      let nm = c{"name"}.getStr
      let match =
        nm == id or
        (id.startsWith("file_exists:") and
         (nm == "file_exists" or nm.startsWith("file_exists:"))) or
        (id == "file_exists" and nm.startsWith("file_exists:"))
      if not match:
        continue
      result.found = true
      let st = c{"status"}.getStr
      result.status = st
      result.ok = if st.len > 0: st == "passed" else: c{"ok"}.getBool(false)
      result.diagnostic =
        if c{"observations"}.getStr.len > 0: c{"observations"}.getStr
        elif c{"message"}.getStr.len > 0: c{"message"}.getStr
        elif c{"observation"}.kind == JString: c{"observation"}.getStr
        else: (if result.ok: "ok" else: "fail")
      return
  for cr in verify.checkResults:
    if $cr.checkId == id:
      result.found = true
      result.ok = cr.status == csExecuted and cr.outcome == coPass
      result.status = $cr.status
      result.diagnostic =
        if cr.diagnostic.len > 0: cr.diagnostic
        else: (if result.ok: "ok" else: "fail")
      return

proc buildDeliveryLedger*(doc: ProjectDoc; treeRef, treeHash: string;
                          verify: ProjectVerifyResult;
                          obligationIds: seq[string]): VerdictLedger =
  ## One CheckResult per obligation id on the frozen tree identity so evaluateDone
  ## sees plan_version + final_tree + mandatory set coherently.
  let tid =
    if treeHash.len > 0: treeId("tree-sha256-" & treeHash)
    elif treeRef.len > 0: treeIdForDir(treeRef)
    else: treeId("")
  var mIds: seq[CheckId] = @[]
  var results: seq[CheckResult] = @[]
  let nowMs = int64(epochTime() * 1000.0)
  for id in obligationIds:
    mIds.add(checkId(id))
    let hit = controlOkForId(verify, id)
    let executed = hit.found and hit.status notin ["unexecuted", "not_run", "absent", ""]
    let pass = hit.found and hit.ok and executed
    let obs =
      if hit.diagnostic.len > 0: hit.diagnostic
      elif pass: "obligation passed: " & id
      else: "obligation incomplete: " & id
    results.add(CheckResult(
      schema: CheckResultSchema,
      checkId: checkId(id),
      kind: ckCommand,
      status: (if executed: csExecuted else: csNotExecuted),
      outcome: (if pass: coPass else: coFail),
      treeRef: tid,
      observation: artifactRef("art-obs-" & id),
      exitCode: (if pass: 0 else: 1),
      ranAt: nowMs,
      diagnostic: obs
    ))
  result = VerdictLedger(
    schema: VerdictLedgerSchema,
    missionId: missionId(projectRunId(doc.projectId)),
    planVersion: max(0, doc.currentPlanVersion),
    finalTree: tid,
    mandatoryCheckIds: mIds,
    results: results,
    verdict: vdDone,
    recordedAt: nowMs
  )

proc runFinalChecksOnFrozen*(
    doc: ProjectDoc; treeRef: string;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil;
    proofHash = "";
    liveHash = ""): DeliveryVerdict =
  ## Execute plan-derived final obligations on a frozen candidate tree.
  result.planVersion = doc.currentPlanVersion
  result.treeRef = treeRef
  result.obligations = deriveFinalObligations(doc)
  result.evidence = newJObject()
  result.missing = @[]
  result.failed = @[]
  result.unknown = @[]
  let ids = finalObligationIds(doc)
  result.evidence["obligation_ids"] = %ids
  result.evidence["obligations"] = newJArray()
  for o in result.obligations:
    result.evidence["obligations"].add(%*{
      "id": o.id, "kind": $o.kind, "source": o.source,
      "plan_version": o.planVersion
    })
  if treeRef.len == 0 or not dirExists(treeRef):
    result.ok = false
    result.decision = "block"
    result.reason = "frozen candidate tree missing"
    result.freshness = "absent"
    result.missing = ids
    return
  let live =
    if liveHash.len > 0: liveHash
    else: treeFingerprint(treeRef)
  let proof =
    if proofHash.len > 0: proofHash
    elif doc.acceptedTreeHash.len > 0: doc.acceptedTreeHash
    else: live
  result.treeHash = proof
  result.treeId = $treeId("tree-sha256-" & proof)
  if proof.len > 0 and live != proof:
    result.freshness = "stale"
  else:
    result.freshness = "fresh"
  result.evidence["proof_tree_hash"] = %proof
  result.evidence["files_current_hash"] = %live
  result.evidence["proof_freshness"] = %result.freshness
  result.evidence["plan_version"] = %result.planVersion
  if ids.len == 0:
    result.ok = false
    result.decision = "block"
    result.reason = "no final obligations derived from plan"
    result.unknown = @["<empty_final_obligations>"]
    return
  ## Expected files must exist on the frozen tree before check runner.
  for o in result.obligations:
    if o.kind != okExpectedFile:
      continue
    let rel = o.id.replace("file_exists:", "")
    if rel.len == 0:
      continue
    if not fileExists(treeRef / rel) and not dirExists(treeRef / rel):
      result.missing.add(o.id)
  if result.missing.len > 0:
    result.ok = false
    result.decision = "block"
    result.reason = "missing required file obligation: " & result.missing.join(", ")
    result.evidence["missing"] = %result.missing
    return
  let recipe = tryLoadProjectRecipe(doc.cwd)
  result.verify = verifyStepCriteria(
    recipe, treeRef, doc.cwd, ids, finalStep = true,
    runner = runner, artifactStore = artifactStore)
  let classified = classifyObligationOutcomes(ids, result.verify)
  result.missing.add(classified.missing)
  result.failed = classified.failed
  result.unknown = classified.unknown
  result.ledger = buildDeliveryLedger(doc, treeRef, proof, result.verify, ids)
  result.evidence["verify_ok"] = %result.verify.ok
  result.evidence["verify_message"] = %result.verify.message
  result.evidence["missing"] = %result.missing
  result.evidence["failed"] = %result.failed
  result.evidence["unknown"] = %result.unknown
  if result.freshness == "stale":
    result.ok = false
    result.decision = "block"
    result.reason = "proof stale vs frozen candidate; current verdict invalidated"
    return
  if result.missing.len > 0 or result.failed.len > 0 or result.unknown.len > 0 or
     not result.verify.ok:
    result.ok = false
    result.decision = "block"
    var parts: seq[string] = @[]
    if result.missing.len > 0:
      parts.add("missing=" & result.missing.join(","))
    if result.failed.len > 0:
      parts.add("failed=" & result.failed.join(","))
    if result.unknown.len > 0:
      parts.add("unknown=" & result.unknown.join(","))
    if not result.verify.ok:
      parts.add(result.verify.message)
    result.reason = "final obligations incomplete: " & parts.join("; ")
    return
  let eval = evaluateDone(result.ledger)
  if not eval.ok:
    result.ok = false
    result.decision = "block"
    result.reason = "verdict ledger refuses seal: " & eval.reason
    ## Treat ledger gaps as missing/unknown for callers.
    if "missing" in eval.reason:
      result.missing.add(eval.reason)
    else:
      result.unknown.add(eval.reason)
    return
  result.ok = true
  result.decision = "seal"
  result.reason = "final obligations satisfied on frozen candidate"

proc publishDeliveryVerdict*(v: DeliveryVerdict; historical: JsonNode = nil): JsonNode =
  ## Machine receipt: evidence + freshness, distinct from a historical command receipt.
  result = %*{
    "schema": "nimfactory.delivery-verdict/0.1",
    "ok": v.ok,
    "decision": v.decision,
    "reason": v.reason,
    "plan_version": v.planVersion,
    "tree_id": v.treeId,
    "tree_hash": v.treeHash,
    "tree_ref": v.treeRef,
    "proof_freshness": v.freshness,
    "obligation_ids": v.obligations.mapIt(it.id),
    "missing": v.missing,
    "failed": v.failed,
    "unknown": v.unknown,
    "evidence": (if v.evidence.isNil: newJObject() else: v.evidence),
    "current_verdict_valid": (v.ok and v.freshness == "fresh"),
    "verdict_invalidated": (v.freshness == "stale" or not v.ok)
  }
  if not historical.isNil and historical.kind == JObject:
    result["historical_receipt"] = %true
    result["historical_verdict"] = historical{"verdict"}
    result["distinguished_from_historical"] = %true
    let histFresh = historical{"proof_freshness"}.getStr
    if histFresh.len > 0 and histFresh != v.freshness:
      result["freshness_vs_historical"] = %*{
        "historical": histFresh,
        "current": v.freshness
      }

proc sealBlockedByObligations*(v: DeliveryVerdict): bool =
  not v.ok or v.decision != "seal" or v.missing.len > 0 or
    v.failed.len > 0 or v.unknown.len > 0
