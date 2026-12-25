## M10 Lot D public commands: inspect/preview/accept/deliver/rollback + catalog.
## Uses RunStore leases; zero provider spend.

import std/[os, json, strutils, sequtils, tables]
import nimfactory/contracts/[ports, errors, recipe_improvement, race_receipt]
import ./types
import ./store
import ./local_delivery
import ./tree_id
import ./catalog_memory
import ./catalog_compare
import ./recipe_improvement
import ./delivery
import ./race_receipt
import ./pipeline  ## ProjectRequest / ProjectReport

proc dReport*(cmd: string; doc: ProjectDoc): JsonNode =
  result = %*{
    "command": "project",
    "sub": cmd,
    "project_id": doc.projectId,
    "cwd": doc.cwd,
    "current_plan_version": doc.currentPlanVersion,
    "next_action": doc.nextAction,
    "accepted_tree_ref": doc.acceptedTreeRef,
    "accepted_tree_hash": doc.acceptedTreeHash,
    "last_verdict": doc.lastVerdict,
    "provider_calls_this_command": 0,
    "api_calls_this_command": 0,
    "local_delivery": (if doc.localDelivery.isNil: newJObject() else: doc.localDelivery),
    "catalog_memory": (if doc.catalogMemory.isNil: newJObject() else: doc.catalogMemory)
  }
  for k, v in deliveryProjection(doc): result[k] = v

proc withLease*(store: RunStore; projectId, sub: string;
               body: proc(doc: var ProjectDoc; key: ActivationKey; lease: Lease): ProjectReport): ProjectReport =
  result.command = sub
  result.projectId = projectId
  result.providerCallsThisCommand = 0
  result.apiCallsThisCommand = 0
  if store.isNil or projectId.strip().len == 0:
    result.ok = false
    result.verdict = "invalid"
    result.message = sub & " requires --store and --project-id"
    return
  let loaded = loadProject(store, projectId)
  if not loaded.ok:
    result.ok = false
    result.verdict = "missing"
    result.message = loaded.err
    return
  var doc = loaded.doc
  if doc.aborted:
    result.ok = false
    result.verdict = "aborted"
    result.message = "project is aborted: " & doc.abortReason
    result.doc = doc
    return
  let ttlMs = defaultStepLeaseTtlMs()
  # Composer and delivery mutations share the run fence, preventing concurrent
  # saves/publication/edits and racing automatic delivery.
  let key = if sub in ["save_workflow_draft", "publish_workflow_draft", "edit_candidate_file",
                       "inspect_candidate", "preview_candidate", "accept_candidate", "deliver_local", "rollback_local",
                       "reconcile_delivery", "restore_delivery"]:
              runActivationKey(projectId)
            else: controlActivationKey(projectId, sub)
  let acq = store.acquire(key, ttlMs, makeLeaseOwner(sub))
  if acq.kind == aqBusy:
    result.ok = false
    result.verdict = "already_running"
    result.message = sub & " busy owner=" & acq.lease.owner
    result.doc = doc
    return
  var held = true
  var outcome = aoReleased
  defer:
    if held:
      try: store.release(key, acq.lease, outcome)
      except CatchableError: discard
  try:
    let fresh = loadProject(store, projectId)
    if not fresh.ok:
      result.verdict = "missing"
      result.message = fresh.err
      return
    doc = fresh.doc
    if deliveryRecoveryRequired(doc) and sub notin ["reconcile_delivery", "restore_delivery"]:
      result.verdict = "delivery_reconciliation_required"
      result.message = "delivery effect requires reconciliation; inspect journal before another mutation"
      result.doc = doc
      result.report = dReport(sub, doc)
      return
    if doc.aborted:
      result.verdict = "aborted"
      result.doc = doc
      return
    for s in doc.steps:
      if store.peekLease(stepActivationKey(projectId, doc.currentPlanVersion, s.id)).active:
        result.verdict = "already_running"
        result.message = "active step; mutation refused"
        result.doc = doc
        return
    result = body(doc, key, acq.lease)
    result.command = sub
    result.projectId = projectId
    if result.ok: outcome = aoSucceeded
    else: outcome = aoFailed
  except FactoryError as e:
    outcome = aoFailed
    result.ok = false
    result.command = sub
    result.projectId = projectId
    result.verdict = if e.code == fecPlanVersionConflict: "stale_plan_version" else: "refused"
    result.message = e.msg
    let latest = loadProject(store, projectId)
    if latest.ok and deliveryRecoveryRequired(latest.doc):
      doc = latest.doc
      result.verdict = "delivery_reconciliation_required"
      outcome = aoUnknown
    result.doc = doc
    result.report = dReport(sub, doc)
    result.report["error"] = %e.msg
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0

proc projectInspectCandidate*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "inspect_candidate") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    let cand =
      if req.candidateTreeRef.len > 0: req.candidateTreeRef
      elif doc.acceptedTreeRef.len > 0: doc.acceptedTreeRef
      elif doc.localDelivery != nil and doc.localDelivery{"candidate_tree_ref"}.getStr.len > 0:
        doc.localDelivery{"candidate_tree_ref"}.getStr
      elif doc.tooledCandidate != nil: doc.tooledCandidate{"candidate_root"}.getStr
      else: ""
    let base = if req.cwd.len > 0: req.cwd else: doc.cwd
    let state = inspectCandidateTree(doc, cand, base)
    storeDeliveryState(doc, state)
    doc.nextAction = "preview_candidate"
    doc.lastDiff = state.diffs.mapIt(it.change & " " & it.path).join("\n")
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "local_delivery.inspected",
      eventPayload = %*{
        "candidate_id": state.candidateId,
        "candidate_tree_hash": state.candidateTreeHash,
        "diff_count": state.diffs.len,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = "inspected"
    result.message = "candidate inspected; " & $state.diffs.len & " file diffs"
    result.doc = doc
    result.command = "inspect_candidate"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("inspect_candidate", doc)
    result.report["seal"] = %($state.seal)
    result.report["diffs"] = %state.diffs.mapIt(diffEntryToJson(it))
    result.report["candidate_tree_hash"] = %state.candidateTreeHash
    result.report["requirements_links"] = %state.diffs.mapIt(%*{
      "path": it.path, "obligation_ids": it.obligationIds, "step_id": it.stepId
    })

proc projectPreviewCandidate*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "preview_candidate") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    var state = loadDeliveryState(doc)
    if state.seal == ssNone and req.candidateTreeRef.len > 0:
      state = inspectCandidateTree(doc, req.candidateTreeRef,
        if req.cwd.len > 0: req.cwd else: doc.cwd)
    let previewed = previewCandidateTree(
      state, req.oraclePath, req.previewCommand, req.exampleInput)
    storeDeliveryState(doc, previewed)
    doc.nextAction =
      if previewed.seal == ssExecuted: "accept_candidate" else: "preview_candidate"
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "local_delivery.previewed",
      eventPayload = %*{
        "seal": $previewed.seal,
        "oracle_ok": previewed.preview.oracleOk,
        "tree_hash_at_preview": previewed.preview.treeHashAtPreview,
        "command_id": req.commandId
      })
    result.ok = previewed.preview.ok
    result.verdict = if previewed.seal == ssExecuted: "executed" else: "preview_failed"
    result.message =
      if previewed.preview.ok: "preview ok vs oracle"
      elif "empty preview" in previewed.preview.oracleOutput:
        "empty preview remains inspection; seal not advanced"
      else: "preview failed: " & previewed.preview.oracleOutput
    result.doc = doc
    result.command = "preview_candidate"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("preview_candidate", doc)
    result.report["seal"] = %($previewed.seal)
    result.report["preview"] = previewToJson(previewed.preview)
    result.report["tree_hash_at_preview"] = %previewed.preview.treeHashAtPreview

proc projectAcceptCandidate*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "accept_candidate") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    let state = loadDeliveryState(doc)
    let accepted = acceptCandidateTree(state)
    storeDeliveryState(doc, accepted)
    doc.acceptedTreeRef = accepted.candidateTreeRef
    doc.acceptedTreeHash = accepted.candidateTreeHash
    doc.blockedReason = ""
    doc.lastVerdict = "accepted"
    doc.nextAction = "deliver_local"
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "local_delivery.accepted",
      eventPayload = %*{
        "candidate_tree_hash": accepted.candidateTreeHash,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = "accepted"
    result.message = "exact candidate accepted"
    result.doc = doc
    result.command = "accept_candidate"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("accept_candidate", doc)
    result.report["seal"] = %($accepted.seal)
    result.report["candidate_tree_hash"] = %accepted.candidateTreeHash

proc projectDeliverLocal*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "deliver_local") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    let state = loadDeliveryState(doc)
    let target = if req.cwd.len > 0: req.cwd else: doc.cwd
    let journal = newDeliveryEffectJournal(store, doc.projectId, doc.currentPlanVersion,
      key, lease, req.commandId)
    let delivered = deliverLocalTree(state, target, req.deliveryBranch,
      missionDoc = doc, runner = req.checkRunner, artifactStore = req.artifactStore,
      journal = journal)
    storeDeliveryState(doc, delivered)
    finishDeliveryEffect(doc, journal, completed = true)
    doc.nextAction = "status"
    let projection = deliveryProjection(doc)
    let verified = projection{"destination_verified"}.getBool
    let previewOnly = finalObligationIds(doc).len == 0 and
      projection{"delivery_status"}.getStr == "delivered_preview_only"
    doc.lastVerdict = if verified: "delivered_local"
                      elif previewOnly: "delivered_preview_only"
                      else: "delivery_pending"
    if not verified and not previewOnly: doc.nextAction = "inspect_candidate"
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "local_delivery.delivered",
      eventPayload = %*{
        "delivered_commit": delivered.deliveredCommit,
        "delivered_branch": delivered.deliveredBranch,
        "candidate_tree_hash": delivered.candidateTreeHash,
        "command_id": req.commandId
      })
    result.ok = verified or previewOnly
    result.verdict = if verified: "delivered"
                     elif previewOnly: "delivered_preview_only"
                     else: "delivery_stale"
    result.message = if verified: "mission-verified local delivery committed " & delivered.deliveredCommit
                     elif previewOnly: "local delivery committed after preview only; mission not verified"
                     else: "commit exists but destination proof no longer matches"
    result.doc = doc
    result.command = "deliver_local"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("deliver_local", doc)
    result.report["seal"] = %($delivered.seal)
    result.report["delivered_commit"] = %delivered.deliveredCommit
    result.report["delivered_branch"] = %delivered.deliveredBranch
    result.report["user_protections"] = delivered.userProtections

proc projectReconcileDelivery*(store: RunStore; req: ProjectRequest): ProjectReport =
  ## Explicit operator decision: acknowledge a restored preimage or adopt
  ## an exactly attributable commit. No file/Git mutation or provider retry.
  withLease(store, req.projectId, "reconcile_delivery") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    result.doc = doc
    result.report = dReport("reconcile_delivery", doc)
    if not deliveryRecoveryRequired(doc):
      result.verdict = "nothing_to_reconcile"
      result.message = "no unresolved delivery effect"
      return
    let record = doc.deliveryEffect
    if req.expectedEffectId.len > 0 and record{"effect_id"}.getStr != req.expectedEffectId:
      result.verdict = "stale_delivery_effect"
      result.message = "delivery effect changed since inspection"
      return
    let observed = deliveryRecoveryObservation(doc)
    result.report["delivery_recovery"] = observed
    if record{"schema"}.getStr != "nimfactory.delivery-effect/0.1" or
       record{"project_id"}.getStr != doc.projectId or
       record{"plan_version"}.getInt(-1) != doc.currentPlanVersion or
       (record{"backup_ref"}.getStr.len > 0 and not observed{"backup_matches"}.getBool):
      result.verdict = "delivery_reconciliation_required"
      result.message = "journal identity or backup differs; no recovery"
      return
    if req.expectPlanVersion and req.expectedPlanVersion != doc.currentPlanVersion:
      result.verdict = "stale_plan_version"
      result.message = "plan changed before reconciliation"
      return
    if not observed{"preimage_matches"}.getBool:
      if record{"phase"}.getStr notin ["commit_ready", "git_committed"]:
        result.verdict = "delivery_reconciliation_required"
        result.message = "preimage differs; inspect or explicitly restore a supported partial delta"
        return
      let recovered = recoverCommittedDelivery(doc)
      var next = record.copy()
      next["phase"] = %"reconciled_commit"
      next["reconciliation"] = recovered.observation
      next["reconciliation"]["command_id"] = %req.commandId
      storeDeliveryState(doc, recovered.state)
      doc.deliveryEffect = next
      doc.blockedReason = ""
      if record{"operation"}.getStr == "rollback":
        doc.acceptedTreeRef = ""
        doc.acceptedTreeHash = ""
        doc.acceptedStepId = ""
        doc.lastVerdict = "rolled_back"
        doc.nextAction = "inspect_candidate"
      else:
        let projection = deliveryProjection(doc)
        if projection{"destination_verified"}.getBool:
          doc.lastVerdict = "delivered_local"
        elif projection{"delivery_status"}.getStr == "delivered_preview_only":
          doc.lastVerdict = "delivered_preview_only"
        else:
          raise newFactoryError(fecValidationFailed, "recovered delivery proof stale", phase = "local_delivery")
        doc.nextAction = "status"
      commitProjectDoc(store, doc, key, lease, doc.currentPlanVersion,
        "local_delivery.reconciled_commit", next["reconciliation"])
      result.ok = true
      result.verdict = "delivery_commit_reconciled"
      result.message = "existing commit reconciled without replay"
      result.doc = doc
      result.report = dReport("reconcile_delivery", doc)
      result.report["reconciliation"] = next["reconciliation"]
      return
    # Retain the full original intent; record the explicit acknowledgement.
    var next = record.copy()
    next["phase"] = %"reconciled_preimage"
    next["reconciliation"] = %*{
      "preimage_matches": true, "current_tree_hash": observed{"current_tree_hash"},
      "current_git": observed{"current_git"}, "command_id": req.commandId,
      "meaning": "observed local preimage restored; no claim about opaque external effects"}
    doc.deliveryEffect = next
    doc.lastVerdict = "delivery_pending"
    doc.nextAction = "inspect_candidate"
    doc.blockedReason = "preimage reconciled; inspect candidate before any new delivery"
    commitProjectDoc(store, doc, key, lease, doc.currentPlanVersion,
      "local_delivery.reconciled_preimage", next["reconciliation"])
    result.ok = true
    result.verdict = "delivery_preimage_reconciled"
    result.message = doc.blockedReason
    result.doc = doc
    result.report = dReport("reconcile_delivery", doc)
    result.report["reconciliation"] = next["reconciliation"]

proc projectRestoreDelivery*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "restore_delivery") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    result.doc = doc
    result.report = dReport("restore_delivery", doc)
    if not deliveryRecoveryRequired(doc):
      result.verdict = "nothing_to_reconcile"
      result.message = "no unresolved delivery effect"
      return
    if req.expectPlanVersion and req.expectedPlanVersion != doc.currentPlanVersion:
      result.verdict = "stale_plan_version"
      result.message = "plan changed before recovery"
      return
    let record = doc.deliveryEffect
    if req.expectedEffectId.len > 0 and record{"effect_id"}.getStr != req.expectedEffectId:
      result.verdict = "stale_delivery_effect"
      result.message = "delivery effect changed since inspection"
      return
    # Capture immutable values, not the var ProjectDoc parameter, in the
    # synchronous authorization/fence callbacks.
    let initial = doc
    let fence = proc() =
      if not store.heartbeat(key, lease, defaultStepLeaseTtlMs()):
        raise newFactoryError(fecLeaseConflict, "recovery lease lost", phase = "local_delivery")
    let authorize = proc(observation: JsonNode) =
      fence()
      var staged = initial
      staged.deliveryEffect = record.copy()
      staged.deliveryEffect["phase"] = %"restoring_preimage"
      staged.deliveryEffect["restore_intent"] = %*{
        "lease_owner": lease.owner, "lease_attempt_id": lease.attemptId,
        "lease_epoch": lease.epoch, "command_id": req.commandId, "observation": observation}
      commitProjectDoc(store, staged, key, lease, staged.currentPlanVersion,
        "local_delivery.restore_intent", observation)
    let observed = restoreInterruptedDelta(initial, authorize, fence)
    let fresh = loadProject(store, initial.projectId)
    if not fresh.ok or fresh.doc.deliveryEffect{"effect_id"}.getStr != record{"effect_id"}.getStr:
      raise newFactoryError(fecLeaseConflict, "recovery journal changed", phase = "local_delivery")
    doc = fresh.doc
    doc.deliveryEffect = fresh.doc.deliveryEffect.copy()
    doc.deliveryEffect["phase"] = %"reconciled_delta"
    doc.deliveryEffect["reconciliation"] = observed
    var prior = localDeliveryFromJson(record{"delivery_state_before"})
    if record{"operation"}.getStr == "deliver":
      prior.seal = ssInspected
      prior.preview = default(PreviewResult)
      prior.executedAt = ""
      prior.acceptedAt = ""
    storeDeliveryState(doc, prior)
    doc.lastVerdict = "delivery_pending"
    doc.nextAction = "inspect_candidate"
    doc.blockedReason = "managed pre-delta content restored; branch retained; inspect before next effect"
    commitProjectDoc(store, doc, key, lease, doc.currentPlanVersion,
      "local_delivery.reconciled_delta", observed)
    result.ok = true
    result.verdict = "delivery_delta_restored"
    result.message = doc.blockedReason
    result.doc = doc
    result.report = dReport("restore_delivery", doc)
    result.report["reconciliation"] = observed

proc projectRollbackLocal*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "rollback_local") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    let state = loadDeliveryState(doc)
    let target = if req.cwd.len > 0: req.cwd else: doc.cwd
    ## Detect advanced branch before attempting.
    if branchAdvancedPastDelivery(target, state.deliveredCommit) and not req.forceRollback:
      result.ok = false
      result.verdict = "remit_verification"
      result.message = "branch advanced past delivery — refuse rollback; remit to verification"
      result.doc = doc
      result.command = "rollback_local"
      result.projectId = req.projectId
      result.providerCallsThisCommand = 0
      result.apiCallsThisCommand = 0
      result.report = dReport("rollback_local", doc)
      result.report["seal"] = %($state.seal)
      result.report["remit"] = %true
      return result
    let journal = newDeliveryEffectJournal(store, doc.projectId, doc.currentPlanVersion,
      key, lease, req.commandId)
    let rolled = rollbackLocalDelivery(state, target, req.forceRollback, journal = journal)
    storeDeliveryState(doc, rolled)
    finishDeliveryEffect(doc, journal, completed = true)
    doc.acceptedTreeRef = ""
    doc.acceptedTreeHash = ""
    doc.acceptedStepId = ""
    doc.nextAction = "inspect_candidate"
    let restoredHash = treeFingerprint(target)
    doc.lastVerdict = "rolled_back"
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "local_delivery.rolled_back",
      eventPayload = %*{
        "restored_hash": restoredHash,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = "rolled_back"
    result.message = "rolled back managed delta; restored destination requires verification"
    result.doc = doc
    result.command = "rollback_local"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("rollback_local", doc)
    result.report["seal"] = %($rolled.seal)
    result.report["restored_hash"] = %restoredHash
    result.report["user_protections"] = rolled.userProtections

proc projectCompareTracks*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "compare_tracks") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    var tracks: seq[TrackObservationInput] = @[]
    if req.trackObservations != nil and req.trackObservations.kind == JArray:
      for t in req.trackObservations:
        var obs = parseTrackObservation(t)
        ## Production path: resolve durable ids / proofs from store when present.
        enrichTrackFromStore(store, doc.projectId, obs)
        if obs.observationSource.len == 0:
          obs.observationSource = "client"
          ## Legacy offline fixtures treat oracle/verified flags as proof.
          if not obs.finalProofPresent:
            obs.finalProofPresent =
              obs.oraclePass or obs.independentlyVerified or obs.checks.len > 0
        tracks.add(obs)
    let ceilingOk = verifySameCeiling(tracks)
    annotateTrackStatuses(tracks)
    var anyReal = false
    for t in tracks:
      if t.realProvider: anyReal = true
    let receipt = compareTracksHonest(
      doc.projectId,
      if req.briefId.len > 0: req.briefId else: doc.projectId,
      req.oraclePath,
      tracks,
      sameCeiling = ceilingOk,
      simulatedProvider = not anyReal)
    var cat = loadCatalogFromDoc(doc)
    cat.compareReceiptId = receipt.receiptId
    storeCatalog(doc, cat)
    if doc.qualifiedExecution.isNil or doc.qualifiedExecution.kind != JObject:
      doc.qualifiedExecution = newJObject()
    doc.qualifiedExecution["race_receipt"] = raceReceiptToJson(receipt)
    var statusArr = newJArray()
    for t in tracks:
      statusArr.add(%*{
        "track_id": t.trackId,
        "comparison_status": t.comparisonStatus,
        "observation_source": t.observationSource,
        "budget_ceiling_microusd": t.budgetCeilingMicroUsd,
        "send_ids": t.sendIds,
        "final_proof_present": t.finalProofPresent,
        "specialist_calls": t.specialistCalls,
        "strategy_gain_claimed": t.strategyGainClaimed,
        "real_provider": t.realProvider
      })
    doc.qualifiedExecution["compare_track_status"] = statusArr
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "catalog.compare",
      eventPayload = %*{
        "receipt_id": receipt.receiptId,
        "tracks": tracks.len,
        "same_ceiling": ceilingOk,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = (if ceilingOk: "compared" else: "compared_non_comparable")
    result.message =
      if ceilingOk: "honest A/B/C comparison recorded"
      else: "comparison recorded with non-comparable budgets"
    result.doc = doc
    result.command = "compare_tracks"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("compare_tracks", doc)
    result.report["race_receipt"] = raceReceiptToJson(receipt)
    result.report["same_ceiling"] = %ceilingOk
    result.report["track_status"] = statusArr

proc projectPromoteRecipe*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "promote_recipe") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    if req.explicitAuthorization.strip().len == 0:
      result.ok = false
      result.verdict = "promotion_refused"
      result.message = "explicit authorization required; fingerprint alone is not permission"
      result.doc = doc
      result.command = "promote_recipe"
      result.projectId = req.projectId
      result.providerCallsThisCommand = 0
      result.apiCallsThisCommand = 0
      result.report = dReport("promote_recipe", doc)
      return result
    if req.recipeImprovementJson.isNil or req.recipeImprovementJson.kind != JObject:
      raise newFactoryError(fecMissingRequiredInput,
        "promote_recipe requires recipe_improvement payload", phase = "catalog_memory")
    let clientProposal = recipeImprovementFromJson(req.recipeImprovementJson)
    let proposalId = clientProposal.proposalId
    ## Prefer server-immutable evaluated copy when registered.
    var proposal: RecipeImprovement
    let storedNode = loadEvaluatedImprovement(doc, proposalId)
    if storedNode != nil:
      proposal = recipeImprovementFromJson(storedNode)
    else:
      ## First registration: client body must already be evaluated + holdout.
      proposal = clientProposal
      let expectedFp = req.expectedImprovementFingerprint
      if expectedFp.len > 0 and refusePromotionWhenTampered(proposal, expectedFp):
        result.ok = false
        result.verdict = "promotion_refused"
        result.message = "recipe/proof modified since evaluation — promotion refused"
        result.doc = doc
        result.command = "promote_recipe"
        result.projectId = req.projectId
        result.providerCallsThisCommand = 0
        result.apiCallsThisCommand = 0
        result.report = dReport("promote_recipe", doc)
        return result
      if proposal.status != isEvaluated:
        result.ok = false
        result.verdict = "promotion_refused"
        result.message = "only evaluated proposals may be registered/promoted"
        result.doc = doc
        result.command = "promote_recipe"
        result.projectId = req.projectId
        result.providerCallsThisCommand = 0
        result.apiCallsThisCommand = 0
        result.report = dReport("promote_recipe", doc)
        return result
      if proposal.evaluation.caseId.strip().len == 0 or
         not proposal.evaluation.distinctFromPilot or
         not proposal.evaluation.independentlyVerified or
         not proposal.evaluation.oraclePass:
        result.ok = false
        result.verdict = "promotion_refused"
        result.message = "holdout evaluation required before promotion"
        result.doc = doc
        result.command = "promote_recipe"
        result.projectId = req.projectId
        result.providerCallsThisCommand = 0
        result.apiCallsThisCommand = 0
        result.report = dReport("promote_recipe", doc)
        return result
      ## Register immutable server copy (fingerprint recomputed server-side).
      proposal.fingerprint = recipeImprovementFingerprint(proposal)
      storeEvaluatedImprovement(doc, recipeImprovementToJson(proposal))
    ## Optional client fingerprint is advisory only — server fingerprint wins.
    let expectedFp = req.expectedImprovementFingerprint
    if expectedFp.len > 0 and proposal.fingerprint != expectedFp and
       refusePromotionWhenTampered(proposal, expectedFp):
      result.ok = false
      result.verdict = "promotion_refused"
      result.message = "server proposal fingerprint mismatch — promotion refused"
      result.doc = doc
      result.command = "promote_recipe"
      result.projectId = req.projectId
      result.providerCallsThisCommand = 0
      result.apiCallsThisCommand = 0
      result.report = dReport("promote_recipe", doc)
      return result
    ## Promote from server copy only (ignore later client body tampering).
    proposal = promoteImprovement(proposal, req.explicitAuthorization)
    var cat = loadCatalogFromDoc(doc)
    let decision = persistPromotionDecision(cat, proposal, req.explicitAuthorization)
    storeCatalog(doc, cat)
    if doc.qualifiedExecution.isNil or doc.qualifiedExecution.kind != JObject:
      doc.qualifiedExecution = newJObject()
    doc.qualifiedExecution["recipe_improvement"] = recipeImprovementToJson(proposal)
    doc.qualifiedExecution["promotion_decision"] = promotionToJson(decision)
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "catalog.promoted",
      eventPayload = %*{
        "decision_id": decision.decisionId,
        "proposal_id": proposal.proposalId,
        "command_id": req.commandId,
        "server_immutable": true
      })
    result.ok = true
    result.verdict = "promoted"
    result.message = "explicit promotion persisted from server-evaluated proposal"
    result.doc = doc
    result.command = "promote_recipe"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("promote_recipe", doc)
    result.report["promotion_decision"] = promotionToJson(decision)
    result.report["recipe_improvement"] = recipeImprovementToJson(proposal)
    result.report["active_context"] = activeContextPayload(cat)
    result.report["server_immutable"] = %true

proc projectInvalidateConvention*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "invalidate_convention") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    var cat = loadCatalogFromDoc(doc)
    let conv = invalidateConvention(cat, req.conventionId, req.abortReason)
    storeCatalog(doc, cat)
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "catalog.convention_invalidated",
      eventPayload = %*{
        "convention_id": conv.conventionId,
        "reason": conv.invalidationReason,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = "invalidated"
    result.message = "convention invalidated; no longer in active context"
    result.doc = doc
    result.command = "invalidate_convention"
    result.projectId = req.projectId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = dReport("invalidate_convention", doc)
    result.report["convention"] = conventionToJson(conv)
    result.report["active_context"] = activeContextPayload(cat)
    ## Ensure invalidated id is absent from active payload.
    for c in result.report{"active_context","conventions"}:
      if c{"convention_id"}.getStr == conv.conventionId:
        raise newFactoryError(fecValidationFailed,
          "invalidated convention still in active context", phase = "catalog_memory")
