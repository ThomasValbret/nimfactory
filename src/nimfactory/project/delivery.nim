## Final delivery obligations: derive from versioned plan / ObjectiveContract,
## distinguish step postconditions from final checks, run finals on a frozen
## candidate (tree identity + plan version), publish verdict with evidence and
## freshness. Missing / failed / unknown obligations block the seal.
##
## M10 A1: separate explicit obligations, framing assumptions, and files_likely.
## Absence of a path in files_likely may influence coder context only — it must
## not alter obligations or final controls. Heuristic prose filenames are filtered
## at synthesizeObjectiveContract time, not here.

import std/[json, os, sequtils, strutils, tables, times]
import ../contracts/[ids, checks, planning, ports, command_cases]
import ./[types, verify, recipe, tree_id, objective_guard, objective_requirements]

type
  ObligationKind* = enum
    okFinalCheck = "final_check"
    okExpectedFile = "expected_file"

  FinalObligation* = object
    id*: string
    kind*: ObligationKind
    source*: string
    planVersion*: int

  ObligationCause* = object
    id*: string
    cause*: string             ## missing | failed | unknown | absent_tree | stale
    detail*: string

  ActiveRequirements* = object
    ## Stable requirements projection for the active revision.
    revisionId*: string        ## plan_version identity (legacy projection)
    requirementsRevision*: string ## content identity independent of plan version
    projectId*: string
    amendments*: seq[JsonNode]
    planVersion*: int
    explicitObligations*: seq[FinalObligation]
    framingAssumptions*: seq[string]
    filesLikely*: seq[string]  ## coder context only; never seal inputs
    stepLikelyFiles*: seq[string]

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
    causes*: seq[ObligationCause]
    evidence*: JsonNode
    ledger*: VerdictLedger
    verify*: ProjectVerifyResult
    candidateOnly*: bool       ## tip still candidate; not sealed delivery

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
  ## Versioned plan `mandate_sketch.files_likely` (current plan only). Used for
  ## coder context / sizing — not for filtering final obligations (M10 A1).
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

proc framingAssumptionsFromPlan*(doc: ProjectDoc): seq[string] =
  ## Hypothesis / optional framing text — not seal obligations.
  let pv = doc.currentPlanVersion
  for plan in doc.planVersions:
    if plan.version != pv:
      continue
    let node = plan.raw
    if node.isNil or node.kind != JObject:
      return
    let hyp = plan.hypothesis.strip()
    if hyp.len > 0:
      result.add(hyp)
    let oq = node{"optional_question"}.getStr("").strip()
    if oq.len > 0:
      result.add(oq)
    let cn = node{"change_notes"}.getStr("").strip()
    if cn.len > 0:
      result.add(cn)
    return

proc stepLikelyFilesFromDoc*(doc: ProjectDoc): seq[string] =
  ## Probable step files from step metadata / criteria paths — context only.
  var seen = initTable[string, bool]()
  for s in doc.steps:
    for key in ["target_files", "files", "files_likely"]:
      if s.result.isNil: continue
      let arr = s.result{key}
      if arr.isNil or arr.kind != JArray: continue
      for item in arr:
        let p = item.getStr("").strip().replace('\\', '/')
        if p.len == 0 or p in seen: continue
        seen[p] = true
        result.add(p)
  if result.len == 0:
    result = planGroundedExpectedFiles(doc)

proc filePathFromCheckId(id: string): string =
  const prefixes = ["file_exists:", "file_created:", "non_empty_file:"]
  for pref in prefixes:
    if id.startsWith(pref):
      return id[pref.len .. ^1].strip().replace('\\', '/')
  ""

proc deriveFinalObligations*(doc: ProjectDoc): seq[FinalObligation] =
  ## Prefer ObjectiveContract checks + expected_files; else plan_version final_criteria;
  ## never invent from intermediate step postconditions alone.
  ## Explicit obligations are independent of files_likely (M10 A1).
  let pv = doc.currentPlanVersion
  let filesLikely = planGroundedExpectedFiles(doc)
  if hasObjectiveContract(doc.objectiveContract):
    ## expected_files first so file presence obligations stay tagged as such
    ## even when the same path also appears in checks.
    for f in doc.objectiveContract.expectedFiles:
      let path = f.strip().replace('\\', '/')
      if path.len == 0:
        continue
      addUniqueObligation(result, "file_exists:" & path, "expected_files",
                          okExpectedFile, pv)
    for c in doc.objectiveContract.checks:
      let tok = c.strip()
      if tok.len == 0:
        continue
      let fpath = filePathFromCheckId(tok)
      if fpath.len > 0:
        ## Prefer expected_file kind when the check is a path existence token.
        addUniqueObligation(result, tok,
          (if tok.startsWith("file_exists:"): "expected_files" else: "objective_contract"),
          (if tok.startsWith("file_exists:"): okExpectedFile else: okFinalCheck), pv)
      else:
        addUniqueObligation(result, tok, "objective_contract", okFinalCheck, pv)
    if result.len > 0:
      return
  if doc.mandatoryCheckIds.len > 0:
    for c in doc.mandatoryCheckIds:
      let tok = c.strip()
      if tok.len == 0:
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
        if tok.len == 0:
          continue
        ## Expand bare file_exists against plan files_likely when available
        ## (context expansion of an explicit bare token — not a filter).
        if tok in ["file_exists", "file_created"] and filesLikely.len > 0:
          for g in filesLikely:
            addUniqueObligation(result, "file_exists:" & g, "plan_final_criteria",
                                okExpectedFile, pv)
          continue
        let fpath = filePathFromCheckId(tok)
        if fpath.len > 0 and tok.startsWith("file_exists:"):
          addUniqueObligation(result, tok, "plan_final_criteria",
                              okExpectedFile, pv)
        else:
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

proc buildActiveRequirements*(doc: ProjectDoc): ActiveRequirements =
  ## Atomic projection of the active revision's requirements identity.
  result.planVersion = doc.currentPlanVersion
  result.revisionId = "plan_v" & $doc.currentPlanVersion
  result.projectId = doc.projectId
  result.requirementsRevision = objectiveRequirementsRevision(doc)
  result.amendments = doc.objectiveAmendments
  result.explicitObligations = deriveFinalObligations(doc)
  result.framingAssumptions = framingAssumptionsFromPlan(doc)
  result.filesLikely = planGroundedExpectedFiles(doc)
  result.stepLikelyFiles = stepLikelyFilesFromDoc(doc)

proc activeRequirementsToJson*(r: ActiveRequirements): JsonNode =
  result = %*{
    "schema": "nimfactory.active-requirements/0.1",
    "revision_id": r.revisionId,
    "requirements_revision": r.requirementsRevision,
    "objective_amendments": r.amendments,
    "plan_version": r.planVersion,
    "explicit_obligations": newJArray(),
    "framing_assumptions": %r.framingAssumptions,
    "files_likely": %r.filesLikely,
    "step_likely_files": %r.stepLikelyFiles
  }
  for o in r.explicitObligations:
    result["explicit_obligations"].add(%*{
      "id": o.id, "requirement_id": objectiveRequirementId(r.projectId, o.id),
      "kind": $o.kind, "source": o.source,
      "plan_version": o.planVersion
    })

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

proc obligationsIndependentOfFilesLikely*(doc: ProjectDoc): bool =
  ## Sanity: toggling files_likely must not change obligation ids (A1 invariant).
  let base = finalObligationIds(doc)
  var mutated = doc
  ## Ensure a plan version exists so files_likely can be rewritten.
  if mutated.planVersions.len == 0:
    return true
  let pv = mutated.currentPlanVersion
  for i, plan in mutated.planVersions.mpairs:
    if plan.version != pv: continue
    var raw =
      if plan.raw.isNil or plan.raw.kind != JObject: newJObject()
      else: plan.raw.copy()
    var mandate =
      if raw{"mandate_sketch"}.isNil or raw{"mandate_sketch"}.kind != JObject:
        newJObject()
      else: raw{"mandate_sketch"}.copy()
    ## Invert membership: drop one path or inject a decoy.
    var fl = newJArray()
    let existing = planGroundedExpectedFiles(doc)
    if existing.len > 0:
      for p in existing[0 ..< max(0, existing.len - 1)]:
        fl.add(%p)
      fl.add(%"__decoy_not_an_obligation__.txt")
    else:
      fl.add(%"__decoy_not_an_obligation__.txt")
    mandate["files_likely"] = fl
    raw["mandate_sketch"] = mandate
    plan.raw = raw
    mutated.planVersions[i] = plan
    break
  finalObligationIds(mutated) == base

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
  let hostRecipe = tryLoadProjectRecipe(doc.cwd)
  var oracleIds: seq[string]
  if hostRecipe.found:
    for spec in hostRecipe.recipe.checks:
      if spec.kind == ckOracle: oracleIds.add($spec.checkId)
  for cr in verify.checkResults:
    if cr.kind == ckOracle and $cr.checkId notin oracleIds: oracleIds.add($cr.checkId)
  for id in obligationIds:
    mIds.add(checkId(id))
    # Every exact physical receipt is authoritative, not just command_case
    # and oracle receipts. Never replace its observation, exit code or kind
    # with a synthetic projection of a control summary.
    var exactFound = false
    for cr in verify.checkResults:
      if $cr.checkId == id and cr.treeRef == tid and
         (id notin oracleIds or cr.kind == ckOracle):
        results.add(cr)
        exactFound = true
    if exactFound or isCommandCase(id) or id in oracleIds:
      continue
    # Legacy aggregates without an exact receipt retain their old projection.
    # R0b's independent qualification explicitly refuses these synthetic refs.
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

proc collectObligationCauses(v: DeliveryVerdict): seq[ObligationCause] =
  for id in v.missing:
    result.add(ObligationCause(id: id, cause: "missing",
      detail: "required obligation absent from frozen tree / controls"))
  for id in v.failed:
    result.add(ObligationCause(id: id, cause: "failed",
      detail: "obligation control executed and failed"))
  for id in v.unknown:
    result.add(ObligationCause(id: id, cause: "unknown",
      detail: "obligation control unexecuted or unrecognized"))
  if v.freshness == "absent" and v.missing.len == 0 and v.obligations.len > 0:
    for o in v.obligations:
      result.add(ObligationCause(id: o.id, cause: "absent_tree",
        detail: "frozen candidate tree missing"))
  if v.freshness == "stale":
    result.add(ObligationCause(id: "<tree>", cause: "stale",
      detail: "proof hash diverges from live candidate tree"))

proc causesToJson(causes: seq[ObligationCause]): JsonNode =
  result = newJArray()
  for it in causes:
    result.add(%*{"id": it.id, "cause": it.cause, "detail": it.detail})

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
  result.causes = @[]
  result.candidateOnly = doc.lastVerdict != "done"
  let reqs = buildActiveRequirements(doc)
  result.evidence["requirements"] = activeRequirementsToJson(reqs)
  let ids = finalObligationIds(doc)
  result.evidence["obligation_ids"] = %ids
  result.evidence["obligations"] = newJArray()
  for o in result.obligations:
    result.evidence["obligations"].add(%*{
      "id": o.id, "kind": $o.kind, "source": o.source,
      "plan_version": o.planVersion
    })
  result.evidence["files_likely"] = %reqs.filesLikely
  result.evidence["framing_assumptions"] = %reqs.framingAssumptions
  if treeRef.len == 0 or not dirExists(treeRef):
    result.ok = false
    result.decision = "block"
    result.reason = "frozen candidate tree missing"
    result.freshness = "absent"
    result.missing = ids
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
    return
  # The caller's hash is an observation, not an authority over the filesystem.
  let live = treeFingerprint(treeRef)
  if liveHash.len > 0:
    result.evidence["caller_live_hash"] = %liveHash
  let proof =
    if proofHash.len > 0: proofHash
    elif doc.acceptedTreeHash.len > 0: doc.acceptedTreeHash
    else: live
  result.treeHash = proof
  result.treeId = $treeId("tree-sha256-" & proof)
  if live.len == 0 or live != proof or (liveHash.len > 0 and liveHash != live):
    result.freshness = "stale"
  else:
    result.freshness = "fresh"
  result.evidence["proof_tree_hash"] = %proof
  result.evidence["files_current_hash"] = %live
  result.evidence["proof_freshness"] = %result.freshness
  result.evidence["plan_version"] = %result.planVersion
  result.evidence["revision_id"] = %reqs.revisionId
  if ids.len == 0:
    result.ok = false
    result.decision = "block"
    result.reason = "no final obligations derived from plan"
    result.unknown = @["<empty_final_obligations>"]
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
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
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
    return
  let recipe = tryLoadProjectRecipe(doc.cwd)
  result.verify = verifyStepCriteria(
    recipe, treeRef, doc.cwd, ids, finalStep = true,
    runner = runner, artifactStore = artifactStore)
  let classified = classifyObligationOutcomes(ids, result.verify)
  result.missing.add(classified.missing)
  result.failed = classified.failed
  result.unknown = classified.unknown
  let after = treeFingerprint(treeRef)
  result.evidence["files_hash_after_checks"] = %after
  result.evidence["check_tree_identity"] = result.verify.details{"tree_identity"}
  if after.len == 0 or after != live or
     not result.verify.details{"tree_identity", "valid"}.getBool(false):
    result.freshness = "stale"
  result.evidence["proof_freshness"] = %result.freshness
  result.evidence["verify_ok"] = %result.verify.ok
  result.evidence["verify_message"] = %result.verify.message
  result.evidence["missing"] = %result.missing
  result.evidence["failed"] = %result.failed
  result.evidence["unknown"] = %result.unknown
  if result.freshness == "stale":
    result.ok = false
    result.decision = "block"
    result.reason = "proof stale vs frozen candidate; current verdict invalidated"
    result.candidateOnly = true
    result.verify.ok = false
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
    return
  result.ledger = buildDeliveryLedger(doc, treeRef, proof, result.verify, ids)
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
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
    return
  let gap = objectiveBehavioralGap(doc, result.verify, ids)
  if gap.len > 0:
    result.ok = false
    result.decision = "block"
    result.reason = gap
    result.unknown.add("behavioral_proof_required")
    result.verify.ok = false
    result.verify.message = gap
    result.evidence["behavioral_proof_gap"] = %gap
    result.evidence["unknown"] = %result.unknown
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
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
    result.causes = collectObligationCauses(result)
    result.evidence["causes"] = causesToJson(result.causes)
    return
  result.ok = true
  result.decision = "seal"
  result.reason = "final obligations satisfied on frozen candidate"
  result.candidateOnly = false
  result.causes = @[]
  result.evidence["causes"] = newJArray()

proc publishDeliveryVerdict*(v: DeliveryVerdict; historical: JsonNode = nil): JsonNode =
  ## Machine receipt: evidence + freshness, distinct from a historical command receipt.
  let causes =
    if v.causes.len > 0: v.causes
    else: collectObligationCauses(v)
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
    "candidate_only": v.candidateOnly,
    "evidence": (if v.evidence.isNil: newJObject() else: v.evidence),
    "current_verdict_valid": (v.ok and v.freshness == "fresh" and not v.candidateOnly),
    "verdict_invalidated": (v.freshness == "stale" or not v.ok)
  }
  result["causes"] = causesToJson(causes)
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
