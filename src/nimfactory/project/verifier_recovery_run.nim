## Included by pipeline_runtime: bounded opt-in recovery over the existing
## engine. One durable host command per project, independent of plan aliases.
import ./[verifier_recovery, verifier_repair_scope]

const
  VerifierRepairAuthorization* = "deterministic_repair_once"
  VerifierRepairCommandPrefix* = "host:deterministic-repair:0.1:"
  VerifierRepairSchema = "nimfactory.verifier-repair/0.1"

proc verifierRepairCommandId*(projectId: string): string =
  VerifierRepairCommandPrefix & sha256Hex(projectId)

proc verifierAdmissionRefusal(reason: string): JsonNode =
  %*{"schema":"nimfactory.verifier-repair-admission/0.1",
    "status":"refused_before_claim","reason":reason,"claimed":false,"provider_calls":0}

proc verifierRepairStop(doc: ProjectDoc; code: string; reason = ""): ProjectReport =
  result = ProjectReport(command: "run", projectId: doc.projectId,
    doc: doc, verdict: code, message: code, report: reportBase("run", doc))
  result.report["provider_calls_this_command"] = %0
  result.report["api_calls_this_command"] = %0
  result.report["interventions"] = newJArray()
  if reason.len > 0: result.report["verifier_repair_admission"] = verifierAdmissionRefusal(reason)

proc verifierRepairHold(doc: ProjectDoc): string =
  if doc.aborted: return "aborted"
  if doc.paused or doc.pauseRequested: return "paused"
  if deliveryRecoveryRequired(doc): return "delivery_reconciliation_required"
  if automaticProviderRecoveryRequired(doc): return "reconciliation_required"
  if activeCheckRecovery(doc).kind != JNull: return "check_recovery_required"
  if doc.pendingConfirmations.len > 0 or doc.pendingHumanGates.len > 0:
    return "approval_required"
  if doc.revisePlanPending or doc.recoveryExhausted: return "revise_plan_needed"

proc verifierRepairBudget(req: ProjectRequest): bool =
  ## Fail closed for non-inspectable ledgers. Reservation/quote/settlement still
  ## belong to callPlannedWithLedger, including all ancestor scope ceilings.
  if not (req.budgetLedger of FileBudgetLedger): return false
  let want = projectScope(req.projectId, req.budgetSeries)
  let broker = getDefaultBroker()
  let profile = lookupBuiltinAgentProfileV1("direct", DirectProfileVersionV1)
  if broker.isNil or not profile.found: return false
  let bound = withEffectiveOutputBudget(resolveRoleBinding("repair").binding, "repair")
  let quote = broker.quoteCost(bound, profile.entry.profile.limits.maxInputTokens, bound.maxTokens)
  if not quote.costKnown or quote.accountingKind notin ["reported", "estimated"]:
    return false
  let maximum = parseBigIntStr(quote.costMicroUsd)
  if maximum < 0: return false
  let snap = FileBudgetLedger(req.budgetLedger).snapshot()
  for reservation in snap{"reservations"}.getElems:
    let scope = reservation{"scope_path"}.getStr
    if (scope == want or scope.startsWith(want & "/") or want.startsWith(scope & "/")) and
        reservation{"state"}.getStr != "settled": return false
  for prefix in scopeChain(want):
    var found = false
    for row in snap{"scopes"}.getElems:
      if row{"scope"}.getStr != prefix: continue
      found = true
      let available = parseBigIntStr(row{"ceiling_microusd"}.getStr) -
        parseBigIntStr(row{"spent_microusd"}.getStr) - parseBigIntStr(row{"reserved_microusd"}.getStr)
      if available < maximum or available < 0 or
          row{"max_sends"}.getInt <= row{"sends_spent"}.getInt + row{"sends_reserved"}.getInt:
        return false
    if not found: return false
  true

proc verifiedFailure(req: ProjectRequest; doc: ProjectDoc;
                     step: ProjectStep): ProjectVerifyResult =
  ## Reconstruct and validate the native receipt; the projection's Boolean is
  ## not an authority. Resolve immutable observations before any model send.
  let raw = step.result{"verify"}
  let evidence = raw{"details", "deterministic_recovery"}
  if raw.isNil or raw{"ok"}.isNil or raw["ok"].kind != JBool or raw["ok"].getBool or
      req.artifactStore.isNil:
    raise newException(ValueError, "unproven_failure")
  result = ProjectVerifyResult(ok: false, kind: raw{"kind"}.getStr,
    treeId: treeId(raw{"tree_id"}.getStr), details: raw{"details"})
  for item in raw{"check_results"}.getElems:
    let cr = checkResultFromJson(item)
    let observation = req.artifactStore.read(cr.observation)
    if $cr.observation != "art-sha256-" & sha256Hex(observation):
      raise newException(ValueError, "observation_integrity")
    result.checkResults.add(cr)
  let rebuilt = deterministicRecoveryEvidence(doc, step, result,
    doc.acceptedTreeHash, evidence{"integrity_verified"}.getBool)
  if not rebuilt{"revision_candidate"}.getBool or rebuilt != evidence:
    raise newException(ValueError, "failure_binding_changed")

proc verifierRepairWriter(doc: ProjectDoc; verifier: ProjectStep;
                          failure: ProjectVerifyResult): ProjectStep =
  ## Only a unique direct writer dependency with a declared single source is
  ## eligible. Imported modules, test runners and ambiguous scopes are refused.
  var matches = 0
  for writer in doc.steps:
    if writer.id notin verifier.dependsOn or writer.status != ssDone or
        isDeterministicVerification(writer) or writer.targetFiles.len != 1 or
        writer.assignedTo.len > 0 or writer.agentProfile != nil or
        writer.assignedRole notin ["", "coder", "implementer"]: continue
    let target = writer.targetFiles[0]
    let parts = target.replace('\\', '/').split('/')
    let name = parts[^1].toLowerAscii
    if parts.anyIt(it.toLowerAscii in ["test", "tests", "oracles", "fixtures", ".git", ".nimfactory"]) or
        name.startsWith("test_") or name.startsWith("test.") or
        "_test." in name or ".test." in name or ".spec." in name:
      continue
    var scope = writer
    scope.criteria = verifier.criteria
    if localRepairDecision(scope, failure, target, @[target]){"eligible"}.getBool:
      inc matches
      result = scope
  if matches != 1: result = ProjectStep()

proc recoverVerifierOnce(store: RunStore; req: ProjectRequest;
                         prior: ProjectReport): ProjectReport =
  result = verifierRepairStop(prior.doc, "verifier_recovery_refused", "request_ineligible")
  if req.explicitAuthorization != VerifierRepairAuthorization or req.route != "api" or
      req.replayFirstPath.len > 0 or req.pauseAfterStep: return
  let key = runActivationKey(req.projectId)
  let ttl = max(defaultRunLeaseTtlMs(), 150_000'i64)
  let acq = store.acquire(key, ttl, makeLeaseOwner("verifier-repair"))
  if acq.kind == aqBusy:
    return verifierRepairStop(prior.doc, "already_running", "lease_busy")
  var leaseHeld = true
  var outcome = aoReleased
  defer:
    if leaseHeld:
      try: store.release(key, acq.lease, outcome)
      except CatchableError: discard
  let trace = startProjectTrace(req.projectId, req.commandId, "verifier_repair", key, acq.lease)
  defer:
    finishProjectTrace(trace, result.ok, result.verdict,
      result.providerCallsThisCommand, result.apiCallsThisCommand,
      result.doc.currentPlanVersion, result.doc.acceptedTreeHash, $outcome)
  let loaded = loadProject(store, req.projectId)
  if not loaded.ok: return verifierRepairStop(prior.doc, "verifier_recovery_refused", "project_missing")
  var doc = loaded.doc
  result = verifierRepairStop(doc, "verifier_recovery_refused", "objective_ineligible")
  let hold = verifierRepairHold(doc)
  if hold.len > 0: return verifierRepairStop(doc, hold, "project_hold")
  if doc.currentPlanVersion != prior.doc.currentPlanVersion or
      (req.expectPlanVersion and req.expectedPlanVersion != doc.currentPlanVersion):
    return verifierRepairStop(doc, "stale_plan_version", "plan_changed")
  if not hasExplicitObjectivePlan(doc) or not doc.typedRecipe.isNil or
      doc.lastVerdict != "deterministic_verify_failed": return
  let oldClaim = store.loadCommand(req.projectId, verifierRepairCommandId(req.projectId))
  if oldClaim.phase != cpAbsent:
    return verifierRepairStop(doc, (if oldClaim.phase == cpActive or oldClaim.body{"unknown"}.getBool:
      "reconciliation_required" else: "verifier_recovery_exhausted"), "prior_claim")
  for step in doc.steps:
    if store.peekLease(stepActivationKey(doc.projectId, doc.currentPlanVersion, step.id)).active:
      return verifierRepairStop(doc, "already_running", "step_lease_busy")
  var vi = -1
  for i, step in doc.steps:
    if step.status == ssBlocked and isDeterministicVerification(step):
      if vi >= 0: return verifierRepairStop(doc, "verifier_recovery_refused", "multiple_blocked_verifiers")
      vi = i
  if vi < 0: return verifierRepairStop(doc, "verifier_recovery_refused", "blocked_verifier_missing")
  let verifier = doc.steps[vi]
  let source = doc.acceptedTreeRef
  let sourceHash = doc.acceptedTreeHash
  if source.len == 0 or not dirExists(source) or treeFingerprint(source) != sourceHash:
    return verifierRepairStop(doc, "verifier_recovery_stale_source", "source_changed")
  var original: ProjectVerifyResult
  try:
    original = verifiedFailure(req, doc, verifier)
    if not verifierRepairBudget(req):
      return verifierRepairStop(doc, "verifier_recovery_budget_blocked", "budget_blocked")
  except CatchableError:
    return verifierRepairStop(doc, "verifier_recovery_evidence_refused", "evidence_refused")
  # Reconfirm the physical failure before charging for a repair. An environment
  # failure or newly passing check is not permission to edit the source.
  let preflight = createTempDir("nf-repair-preflight-", "")
  var fresh: ProjectVerifyResult
  try:
    fresh = verifyDeterministicStep(doc, verifier, source, preflight / "tree",
      runner = req.checkRunner, artifactStore = req.artifactStore)
  finally:
    if dirExists(preflight): removeDir(preflight)
  if not fresh.details{"deterministic_recovery", "revision_candidate"}.getBool:
    return verifierRepairStop(doc, "verifier_recovery_recheck_refused", "recheck_refused")
  var scope = buildVerifierRepairScope(doc, verifier, fresh, source)
  let direct = verifierRepairWriter(doc, verifier, fresh)
  # Preserve the old narrow prompt for the already qualified direct route.
  # Only unsupported non-Python cases may fall back to the old route; a
  # failed Python cone admission is never bypassed by direct localization.
  if direct.id.len > 0:
    let target = direct.targetFiles[0]
    let narrow = scope.context.ok and scope.targets == @[target]
    let legacy = not scope.context.ok and scope.reason == "scope_unsupported_command" and
      not target.endsWith(".py") and repairSourceAllowed(doc, direct, target, source, repairProtectedPaths(doc))
    if narrow or legacy:
      let mandate = scopedStepMandate(doc.mandates{direct.mandateKey}, direct)
      let local = localRepairDecision(direct, fresh, target, @[target])
      let ctx = buildLocalBehaviorRepairContext(source, direct, mandate, local, fresh)
      if not ctx.ok:
        return verifierRepairStop(doc, "verifier_recovery_refused", "scope_context_unavailable")
      scope.targets = @[target]
      scope.writers = {target: direct}.toTable
      scope.mandates = {target: mandate}.toTable
      scope.context = ctx
      scope.kind = "direct"
      scope.reason = ""
  if not scope.context.ok:
    return verifierRepairStop(doc, "verifier_recovery_refused", scope.reason)
  let ctx = scope.context
  var scopeBinding = newJArray()
  for target in scope.targets:
    scopeBinding.add(%*{"path":target,"writer_id":scope.writers[target].id,
      "mandate":scope.mandates[target]})
  let version = doc.currentPlanVersion
  let baseline = planCanonical.canonicalJson(docToJson(doc))
  proc guard(): string =
    if not store.heartbeat(key, acq.lease, ttl): return "lease_conflict"
    let live = loadProject(store, req.projectId)
    if not live.ok: return "missing"
    let held = verifierRepairHold(live.doc)
    if held.len > 0: return held
    if planCanonical.canonicalJson(docToJson(live.doc)) != baseline:
      return "stale_project_state"
    if not dirExists(source) or treeFingerprint(source) != sourceHash:
      return "verifier_recovery_stale_source"
  let initialGuard = guard()
  if initialGuard.len > 0: return verifierRepairStop(doc, initialGuard, "state_changed")
  let envelope = CommandEnvelope(schema: CommandEnvelopeSchema,
    commandId: verifierRepairCommandId(req.projectId), kind: "run",
    projectId: req.projectId, expectedPlanVersion: version, hasExpectedPlanVersion: true,
    payload: %*{"schema":VerifierRepairSchema, "authorization":VerifierRepairAuthorization,
      "limit":1, "source_hash":sourceHash, "step_id":verifier.id,
      "scope_kind":scope.kind, "scope_sha256":sha256Hex(planCanonical.canonicalJson(scopeBinding)),
      "evidence_sha256":verifier.result{"verify","details","deterministic_recovery","evidence_sha256"}})
  let claim = store.beginCommand(envelope)
  if claim.phase != cpFresh:
    return verifierRepairStop(doc, "verifier_recovery_exhausted", "prior_claim")
  ## beginCommand is the durable pre-send claim. A crash or uncertain exit
  ## leaves it active, so even a new outer command_id cannot spend again.
  var receipt = envelope.payload.copy()
  receipt["attempts"] = %1
  receipt["parent_command_id"] = %req.commandId
  receipt["source_tree"] = %source
  receipt["repair_scope"] = scopeBinding.copy()
  receipt["original_failure"] = verifier.result.copy()
  receipt["preflight"] = verifyToJson(fresh)
  receipt["prior_steps"] = newJArray()
  for oldStep in doc.steps:
    receipt["prior_steps"].add(stepToJson(oldStep).copy())
  var finalCode = "verifier_recovery_refused"
  var unknown = false
  var verified = initTable[string, ProjectVerifyResult]()
  var repaired: ApplyResult
  try:
    block attempt:
      let beforeSend = guard()
      if beforeSend.len > 0:
        finalCode = beforeSend
        break attempt
      result.repairTriggered = true
      result.repairReason = "deterministic_behavior_failure"
      result.repairProvider = invokeCompileRepair(req, ctx.systemPrompt, ctx.userPrompt)
      let sent = result.repairProvider.directProfileReceipt{"broker_invoked"}.getBool and
        result.repairProvider.code notin BrokerPreSendRejectionCodes
      result.providerCallsThisCommand = if sent: 1 else: 0
      result.apiCallsThisCommand = result.providerCallsThisCommand
      result.repairAttempted = sent
      recordUsage(doc, "verifier_repair", result.repairProvider, verifier.id)
      receipt["provider"] = providerToJson(result.repairProvider)
      if sent and not result.repairProvider.costKnown:
        unknown = true
        finalCode = "reconciliation_required"
        break attempt
      if not result.repairProvider.ok:
        finalCode = "verifier_recovery_provider_failed"
        break attempt
      let afterSend = guard()
      if afterSend.len > 0:
        finalCode = afterSend
        break attempt
      var node: JsonNode
      try: node = parseProfiledPlanObject(result.repairProvider.rawText)
      except CatchableError:
        finalCode = "verifier_recovery_patch_refused"
        break attempt
      if node.isNil or node.kind != JObject:
        finalCode = "verifier_recovery_patch_refused"
        break attempt
      for field in node.keys:
        if field notin ["target_file", "decision", "patched_content", "edits"]:
          finalCode = "verifier_recovery_patch_refused"
          break attempt
      if node.hasKey("patched_content") == node.hasKey("edits"):
        finalCode = "verifier_recovery_patch_refused"
        break attempt
      let decision = parseFixDecision($node)
      if not decision.parseOk or decision.targetFile notin scope.writers:
        finalCode = "verifier_recovery_patch_refused"
        break attempt
      let target = decision.targetFile
      let writer = scope.writers[target]
      let mandate = scope.mandates[target]
      # Content fingerprints alone do not authorize a path that became a
      # link or special file while the model was running.
      if not repairSourceAllowed(doc, writer, target, source, repairProtectedPaths(doc)):
        finalCode = "verifier_recovery_identity_refused"
        break attempt
      receipt["selected_target"] = %target
      receipt["selected_writer"] = %writer.id
      var exclusions = doc.objectiveContract.excludedPaths
      for item in mandate{"exclusions"}.getElems:
        if item.kind == JString and item.getStr notin exclusions: exclusions.add(item.getStr)
      let parentBase = if req.artifactDir.len > 0: req.artifactDir / "verifier_repair"
                       else: getTempDir()
      createDir(parentBase)
      let parent = createTempDir("attempt-", "", parentBase)
      receipt["candidate_parent"] = %parent
      repaired = applyDecision(source, parent / "candidate", decision, true, exclusions = exclusions)
      if not repaired.ok or repaired.changedFiles != @[target]:
        finalCode = "verifier_recovery_patch_refused"
        break attempt
      let repairedHash = treeFingerprint(repaired.worktree)
      receipt["candidate_tree"] = %repaired.worktree
      receipt["candidate_hash"] = %repairedHash
      let overlay = {target: repaired.worktree / target}.toTable
      if repairedHash == sourceHash or treeFingerprint(source) != sourceHash or
          not fileExists(repaired.worktree / target) or symlinkExists(repaired.worktree / target) or
          treeFingerprintOverlay(source, overlay) != repairedHash:
        finalCode = "verifier_recovery_identity_refused"
        break attempt
      let loadedRecipe = tryLoadProjectRecipe(doc.cwd)
      for step in doc.steps:
        if step.status != ssDone and step.id != verifier.id: continue
        let scratch = createTempDir("nf-repair-recheck-", "")
        try:
          copyVerificationTree(repaired.worktree, scratch / "tree")
          var v = verifyStepCriteria(loadedRecipe, scratch / "tree", doc.cwd,
            step.criteria, finalStep = false, runner = req.checkRunner,
            artifactStore = req.artifactStore)
          if step.id == writer.id:
            enforceNonCommentDiff(v, source, repaired.worktree, @[target], target, req.artifactStore)
          if not v.ok or v.treeId != treeId("tree-sha256-" & repairedHash) or
              not proofCoversCriteria(verifyToJson(v), step.criteria) or
              treeFingerprint(scratch / "tree") != repairedHash:
            receipt["failed_recheck"] = verifyToJson(v)
            finalCode = "verifier_recovery_verification_failed"
            break attempt
          for cr in v.checkResults:
            if cr.status != csExecuted or cr.outcome != coPass or cr.treeRef != v.treeId or
                ($cr.observation).len == 0:
              finalCode = "verifier_recovery_identity_refused"
              break attempt
            let observed = req.artifactStore.read(cr.observation)
            if $cr.observation != "art-sha256-" & sha256Hex(observed):
              finalCode = "verifier_recovery_identity_refused"
              break attempt
          verified[step.id] = v
        finally:
          if dirExists(scratch): removeDir(scratch)
      let beforeAccept = guard()
      if beforeAccept.len > 0:
        finalCode = beforeAccept
        break attempt
      if treeFingerprint(repaired.worktree) != repairedHash:
        finalCode = "verifier_recovery_identity_refused"
        break attempt
      let snap = snapshotAcceptedTree(req.artifactDir, "repair-" & verifier.id, repaired.worktree)
      if snap.hash != repairedHash or treeFingerprint(source) != sourceHash:
        finalCode = "verifier_recovery_identity_refused"
        break attempt
      receipt["outcome"] = %"verified"
      receipt["accepted_tree_ref"] = %snap.path
      receipt["accepted_tree_hash"] = %snap.hash
      doc.rememberAcceptedCandidate()
      for step in doc.steps.mitems:
        if step.id notin verified: continue
        let v = verified[step.id]
        recordVerifyVerdicts(store, doc.projectId, v.treeId, v.checkResults)
        step.status = ssDone
        step.result = %*{"verify":verifyToJson(v), "criteria":step.criteria,
          "accepted_tree_ref":snap.path, "accepted_tree_hash":snap.hash,
          "proof_origin":"verifier_repair_recheck", "provider_attempt":{"status":"not_required"}}
      doc.acceptedTreeRef = snap.path
      doc.acceptedTreeHash = snap.hash
      doc.acceptedStepId = verifier.id
      doc.worktree = repaired.worktree
      doc.rememberAcceptedCandidate()
      doc.lastVerdict = "step_pass"
      doc.blockedReason = ""
      doc.nextAction = if nextPendingStep(doc).found: "step" else: "verify_done"
      finalCode = "verifier_recovery_pass"
      result.ok = true
    receipt["outcome"] = %finalCode
    receipt["unknown"] = %unknown
    receipt["provider_calls"] = %result.providerCallsThisCommand
    ## Re-read controls before committing. A fenced result never replaces the
    ## live document. Its original durable claim remains blocked if uncertain.
    let latest = loadProject(store, req.projectId)
    if not store.heartbeat(key, acq.lease, ttl):
      leaseHeld = false
      result.ok = false
      finalCode = "lease_conflict"
      unknown = true
    elif latest.ok and planCanonical.canonicalJson(docToJson(latest.doc)) == baseline and
        dirExists(source) and treeFingerprint(source) == sourceHash and
        (not result.ok or (dirExists(doc.acceptedTreeRef) and
          treeFingerprint(doc.acceptedTreeRef) == doc.acceptedTreeHash)):
      doc.steps[vi].result["verifier_repair"] = receipt.copy()
      commitProjectDoc(store, doc, key, acq.lease, version,
        "project.verifier_repair", receipt)
      result.doc = doc
    else:
      result.ok = false
      finalCode = "stale_project_state"
      if latest.ok: result.doc = latest.doc
    if not unknown:
      receipt["ok"] = %result.ok
      receipt["outcome"] = %finalCode
      store.finishCommand(envelope, receipt)
    outcome = if unknown: aoUnknown elif result.ok: aoSucceeded else: aoFailed
  except CatchableError:
    ## Do not turn a possibly billed exception into zero/retryable work.
    unknown = true
    outcome = aoUnknown
    result.ok = false
    finalCode = "reconciliation_required"
  # The journal acknowledges a pending operator pause when the last live
  # execution releases its lease. Do not serialize a fenced failure from
  # the pre-release snapshot, nor overwrite the concurrently committed state.
  # The deferred release remains a fallback for early exits and release errors.
  if not result.ok and leaseHeld:
    try:
      store.release(key, acq.lease, outcome)
      leaseHeld = false
      let persisted = loadProject(store, req.projectId)
      if persisted.ok: result.doc = persisted.doc
    except CatchableError: discard
  result.verdict = finalCode
  result.message = finalCode
  result.apply = repaired
  if verifier.id in verified: result.verify = verified[verifier.id]
  result.report = reportBase("run", result.doc)
  if unknown:
    result.report["provider_attempt_status"] = %"unknown"
    result.report["cost_known"] = %false
  result.report["repair_attempted"] = %result.repairAttempted
  result.report["repair_reason"] = %result.repairReason
  result.report["provider_calls_this_command"] = %result.providerCallsThisCommand
  result.report["api_calls_this_command"] = %result.apiCallsThisCommand
  result.report["interventions"] = %*[{"kind":"repair:deterministic", "ok":result.ok,
    "verdict":result.verdict, "provider_calls":result.providerCallsThisCommand,
    "api_calls":result.apiCallsThisCommand, "diagnostic":{"stage":"verification",
      "code":result.verdict, "attempts":1, "limit":1, "unknown":unknown,
      "scope_kind":scope.kind, "target_count":scope.targets.len}}]

proc projectRunRecovering*(store: RunStore; req: ProjectRequest): ProjectReport =
  if store.isNil: return projectRun(store, req)
  let loaded = loadProject(store, req.projectId)
  let claim = store.loadCommand(req.projectId, verifierRepairCommandId(req.projectId))
  if loaded.ok and (claim.phase == cpActive or claim.body{"unknown"}.getBool):
    return verifierRepairStop(loaded.doc, "reconciliation_required", "prior_claim")
  let authorized = req.explicitAuthorization == VerifierRepairAuthorization
  var initial: ProjectReport
  if authorized and loaded.ok and loaded.doc.lastVerdict == "deterministic_verify_failed":
    initial = verifierRepairStop(loaded.doc, "deterministic_verify_failed")
  else:
    initial = projectRun(store, req)
  if not authorized or initial.verdict != "deterministic_verify_failed": return initial
  let maximum = if req.maxSteps > 0: req.maxSteps else: 8
  # Reopening an already failed project performs no initial intervention.
  # getElems handles an absent field without dereferencing a nil JsonNode;
  # never synthesize an executed step or reset the remaining action ceiling.
  let initialInterventions = initial.report{"interventions"}.getElems
  let used = initialInterventions.len
  # Count recovery as an additional workflow action; never reset this run's
  # ceiling when entering the coordinator or continuing after the repair.
  if used >= maximum:
    if initial.report.isNil: initial.report = reportBase("run", initial.doc)
    initial.report["verifier_repair_admission"] = verifierAdmissionRefusal("action_ceiling")
    return initial
  var recoveryReq = req
  if used > 0 and req.expectPlanVersion:
    recoveryReq.expectedPlanVersion = initial.doc.currentPlanVersion
  let repair = recoverVerifierOnce(store, recoveryReq, initial)
  result = repair
  var interventions = newJArray()
  for row in initialInterventions: interventions.add(row)
  for row in repair.report{"interventions"}.getElems: interventions.add(row)
  var total = initial.providerCallsThisCommand + repair.providerCallsThisCommand
  var api = initial.apiCallsThisCommand + repair.apiCallsThisCommand
  let remaining = maximum - used - 1
  if repair.ok and remaining > 0:
    var continuation = recoveryReq
    continuation.maxSteps = remaining
    result = projectRun(store, continuation)
    total += result.providerCallsThisCommand
    api += result.apiCallsThisCommand
    for row in result.report{"interventions"}.getElems: interventions.add(row)
  result.repairAttempted = repair.repairAttempted
  result.repairReason = repair.repairReason
  result.providerCallsThisCommand = total
  result.apiCallsThisCommand = api
  if result.report.isNil: result.report = reportBase("run", result.doc)
  result.report["provider_calls_this_command"] = %total
  result.report["api_calls_this_command"] = %api
  result.report["interventions"] = interventions
  result.report["repair_attempted"] = %repair.repairAttempted
  result.report["repair_reason"] = %repair.repairReason
  result.report["max_workflow_steps"] = %maximum
