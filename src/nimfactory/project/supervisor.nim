## Pure project supervisor: detect global ObjectiveContract satisfaction and
## classify ReflectionLoop failure taxonomy. Zero NimAgentLibrary, nimgraph,
## SQLite, or HTTP imports — only contracts + project domain modules.

import std/[json, os, strutils, sequtils]
import ../contracts/[ids, planning, checks, ports, output_budget]
import ./[types, verify, recipe, step_sizing, objective_guard]

const
  SupervisorObjectiveMetEvent* = "supervisor.objective_met"
  SupervisorNeedsReflectionEvent* = "supervisor.needs_reflection"
  SupervisorDiagnosticEvent* = "supervisor.diagnostic"

type
  SupervisorKind* = enum
    skContinue = "continue"
    skObjectiveMet = "objective_met"
    skNeedsReflection = "needs_reflection"
    skDiagnostic = "diagnostic"

  ReflectionTaxonomy* = enum
    rtNone = "none"
    rtApplyFailed = "apply_failed"
    rtVerifyFailed = "verify_failed"
    rtTruncatedOutput = "truncated_output"
    rtModelFailed = "model_failed"
    rtIdenticalNoopUnproven = "identical_noop_unproven"
    rtRecoveryExhausted = "recovery_exhausted"
    rtObjectiveGap = "objective_gap"
    rtReviseEquivalent = "revise_equivalent"
    rtReflectionExhausted = "reflection_exhausted"

  SupervisorVerdict* = object
    kind*: SupervisorKind
    taxonomy*: ReflectionTaxonomy
    reason*: string
    treeRef*: string
    checksOk*: bool
    objectiveChecks*: seq[string]
    satisfiedPendingStepIds*: seq[string]
    verify*: ProjectVerifyResult
    eventKind*: string
    payload*: JsonNode

proc `$`*(t: ReflectionTaxonomy): string =
  case t
  of rtNone: "none"
  of rtApplyFailed: "apply_failed"
  of rtVerifyFailed: "verify_failed"
  of rtTruncatedOutput: "truncated_output"
  of rtModelFailed: "model_failed"
  of rtIdenticalNoopUnproven: "identical_noop_unproven"
  of rtRecoveryExhausted: "recovery_exhausted"
  of rtObjectiveGap: "objective_gap"
  of rtReviseEquivalent: "revise_equivalent"
  of rtReflectionExhausted: "reflection_exhausted"

proc `$`*(k: SupervisorKind): string =
  case k
  of skContinue: "continue"
  of skObjectiveMet: "objective_met"
  of skNeedsReflection: "needs_reflection"
  of skDiagnostic: "diagnostic"

proc reflectionTaxonomyFromStr*(s: string): ReflectionTaxonomy =
  case s.strip().toLowerAscii()
  of "apply_failed": rtApplyFailed
  of "verify_failed": rtVerifyFailed
  of "truncated_output", "output_truncated": rtTruncatedOutput
  of "model_failed": rtModelFailed
  of "identical_noop_unproven": rtIdenticalNoopUnproven
  of "recovery_exhausted": rtRecoveryExhausted
  of "objective_gap": rtObjectiveGap
  of "revise_equivalent": rtReviseEquivalent
  of "reflection_exhausted": rtReflectionExhausted
  else: rtNone

proc objectiveChecksFor*(doc: ProjectDoc): seq[string] =
  ## Prefer structured ObjectiveContract checks; fall back to mandatory ids.
  if hasObjectiveContract(doc.objectiveContract):
    return doc.objectiveContract.checks
  if doc.mandatoryCheckIds.len > 0:
    return doc.mandatoryCheckIds
  @[]

proc pendingStepIds*(doc: ProjectDoc; excludeStepId = ""): seq[string] =
  for s in doc.steps:
    if excludeStepId.len > 0 and s.id == excludeStepId:
      continue
    if s.status in {ssPending, ssInterrupted, ssRunning, ssBlocked}:
      result.add(s.id)

proc emptySupervisorVerdict*(kind = skContinue; taxonomy = rtNone;
                             reason = ""): SupervisorVerdict =
  SupervisorVerdict(
    kind: kind,
    taxonomy: taxonomy,
    reason: reason,
    treeRef: "",
    checksOk: false,
    objectiveChecks: @[],
    satisfiedPendingStepIds: @[],
    verify: ProjectVerifyResult(ok: false, kind: "supervisor", message: reason,
                                details: newJObject()),
    eventKind: "",
    payload: newJObject()
  )

proc supervisorPayload*(v: SupervisorVerdict): JsonNode =
  result =
    if v.payload.isNil or v.payload.kind != JObject: newJObject()
    else: v.payload.copy()
  result["kind"] = %($v.kind)
  result["taxonomy"] = %($v.taxonomy)
  result["reason"] = %v.reason
  result["tree_ref"] = %v.treeRef
  result["checks_ok"] = %v.checksOk
  result["objective_checks"] = %v.objectiveChecks
  result["satisfied_pending_step_ids"] = %v.satisfiedPendingStepIds
  if not v.verify.details.isNil:
    result["verify_kind"] = %v.verify.kind
    result["verify_message"] = %v.verify.message
  var crs = newJArray()
  for cr in v.verify.checkResults:
    crs.add(%*{
      "check_id": $cr.checkId,
      "status": $cr.status,
      "outcome": $cr.outcome
    })
  result["check_results"] = crs

proc classifyReflectionTaxonomy*(
    refuseCode = "";
    stepVerdict = "";
    providerCode = "";
    providerMessage = "";
    providerStatus = "";
    recoveryExhausted = false;
    identicalUnproven = false;
    truncated = false): ReflectionTaxonomy =
  ## Map observed failure motifs onto the ReflectionLoop taxonomy.
  if truncated or providerCode == "output_truncated" or
     "truncated" in providerMessage.toLowerAscii() or
     providerStatus.strip().toLowerAscii() in ["partial", "rspartial"]:
    return rtTruncatedOutput
  if identicalUnproven or refuseCode == "identical":
    return rtIdenticalNoopUnproven
  if recoveryExhausted or stepVerdict == "recovery_exhausted":
    return rtRecoveryExhausted
  if stepVerdict == "revise_equivalent" or refuseCode == "revise_equivalent":
    return rtReviseEquivalent
  if stepVerdict == "reflection_exhausted":
    return rtReflectionExhausted
  if stepVerdict == "verify_failed" or refuseCode == "verify_failed":
    return rtVerifyFailed
  if stepVerdict == "apply_failed" or refuseCode.len > 0:
    return rtApplyFailed
  if stepVerdict == "model_failed" or providerCode.len > 0:
    return rtModelFailed
  if stepVerdict == "blocked":
    return rtObjectiveGap
  rtNone

proc taxonomyReviseHint*(t: ReflectionTaxonomy): string =
  case t
  of rtTruncatedOutput:
    "truncated_output: split into a smaller mono-file ChangeSet; do not re-emit the full seed"
  of rtIdenticalNoopUnproven:
    "identical apply without proven objective; change the remaining gap or drop the redundant step"
  of rtApplyFailed:
    "apply_failed: propose a different edit that produces an effective ChangeSet"
  of rtVerifyFailed:
    "verify_failed: repair the implementation or revise its strategy; preserve active objective checks"
  of rtRecoveryExhausted:
    "recovery exhausted: change decision class (plan split / different edit)"
  of rtModelFailed:
    "model_failed: reduce step scope or revise the plan"
  of rtObjectiveGap:
    "objective still unmet after scheduler idle; revise plan toward remaining checks"
  of rtReviseEquivalent:
    "revise_equivalent: previous revision did not progress; propose a structurally different plan"
  of rtReflectionExhausted:
    "reflection attempts exhausted"
  of rtNone:
    ""

proc evaluateObjectiveOnTree*(
    doc: ProjectDoc; treeRef: string;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil): SupervisorVerdict =
  ## Execute ObjectiveContract checks on `treeRef`. Never invents a pass.
  result = emptySupervisorVerdict()
  result.treeRef = treeRef
  result.objectiveChecks = objectiveChecksFor(doc)
  result.payload = newJObject()
  if result.objectiveChecks.len == 0:
    result.kind = skContinue
    result.taxonomy = rtNone
    result.reason = "no objective contract / mandatory checks to supervise"
    result.eventKind = SupervisorDiagnosticEvent
    result.payload = supervisorPayload(result)
    return
  if treeRef.len == 0 or not dirExists(treeRef):
    result.kind = skContinue
    result.taxonomy = rtObjectiveGap
    result.reason = "supervisor tree missing: " & treeRef
    result.eventKind = SupervisorDiagnosticEvent
    result.payload = supervisorPayload(result)
    return
  let recipe = tryLoadProjectRecipe(doc.cwd)
  result.verify = verifyStepCriteria(
    recipe, treeRef, doc.cwd, result.objectiveChecks, finalStep = true,
    runner = runner, artifactStore = artifactStore)
  let gap = objectiveBehavioralGap(doc, result.verify, result.objectiveChecks)
  if gap.len > 0:
    result.verify.ok = false
    result.verify.message = gap
  result.checksOk = result.verify.ok
  if result.verify.ok:
    result.kind = skObjectiveMet
    result.taxonomy = rtNone
    result.reason = "objective_met: executed checks passed on " & treeRef
    result.satisfiedPendingStepIds = pendingStepIds(doc)
    result.eventKind = SupervisorObjectiveMetEvent
  else:
    result.kind = skContinue
    result.taxonomy = rtObjectiveGap
    result.reason = "objective unmet: " & result.verify.message
    result.eventKind = SupervisorDiagnosticEvent
  result.payload = supervisorPayload(result)

proc superviseAfterStep*(
    doc: ProjectDoc; treeRef: string;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil): SupervisorVerdict =
  ## Call site: after a successful step acceptance.
  if activeCheckRecovery(doc).kind != JNull:
    return emptySupervisorVerdict(skContinue, rtObjectiveGap, "check recovery hold")
  if pendingDeterministicVerification(doc):
    return emptySupervisorVerdict(skContinue, rtNone, "defer to planned deterministic verification")
  result = evaluateObjectiveOnTree(doc, treeRef, runner, artifactStore)
  if result.kind == skObjectiveMet:
    # Current step is already done; only remaining pending steps are satisfied.
    result.satisfiedPendingStepIds = pendingStepIds(doc)

proc isHardRefuseCode*(refuseCode: string): bool =
  ## Safety / structural refuses must not be rewritten to objective_met or revise.
  let c = refuseCode.strip().toLowerAscii()
  c in ["unsafe_target", "multi_proposal", "cannot_fix", "revise_plan",
        "path_escape", "excluded_path", "forbidden_path"]

proc pendingStepsHaveUnsatisfiedDeps*(doc: ProjectDoc): bool =
  ## True when a still-open step names a dependency that is missing or not done.
  ## Prevents sealing Witness T3 / blocked-dependency resumes as objective_met
  ## just because the cwd already satisfies a weak synthesized contract.
  for s in doc.steps:
    if s.status notin {ssPending, ssInterrupted, ssRunning, ssBlocked}:
      continue
    for dep in s.dependsOn:
      var foundDone = false
      for o in doc.steps:
        if o.id == dep and o.status == ssDone:
          foundDone = true
          break
      if not foundDone:
        return true
  false

proc objectiveCoversPendingCriteria*(doc: ProjectDoc; objectiveChecks: seq[string]): bool =
  ## Refuse to seal when a pending step still names a criterion outside the
  ## objective set (avoids weak synthesized contracts short-circuiting a gap).
  ## A pending/blocked step with no criteria cannot be proven covered — blocks
  ## vacuous seals (e.g. Witness T3 blocked-dependency resume).
  var pendingSeen = false
  # A planned verification must carry its own executed receipt.
  if pendingDeterministicVerification(doc) or activeCheckRecovery(doc).kind != JNull or
     doc.nextAction == "fix_check_config": return false
  if objectiveChecks.len == 0:
    return false
  for s in doc.steps:
    if s.status notin {ssPending, ssInterrupted, ssRunning, ssBlocked}:
      continue
    pendingSeen = true
    var named = 0
    for c in s.criteria:
      let tok = c.strip()
      if tok.len == 0:
        continue
      inc named
      if tok notin objectiveChecks:
        return false
    if named == 0:
      return false
  if not pendingSeen:
    return true
  true

proc superviseBeforeFailure*(
    doc: ProjectDoc; treeRef: string;
    refuseCode = "";
    stepVerdict = "";
    providerCode = "";
    providerMessage = "";
    providerStatus = "";
    recoveryExhausted = false;
    identicalUnproven = false;
    truncated = false;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil): SupervisorVerdict =
  ## Call site: before emit apply_failed / blocked. Prefer objective_met when proven.
  let tax = classifyReflectionTaxonomy(
    refuseCode = refuseCode,
    stepVerdict = stepVerdict,
    providerCode = providerCode,
    providerMessage = providerMessage,
    providerStatus = providerStatus,
    recoveryExhausted = recoveryExhausted,
    identicalUnproven = identicalUnproven,
    truncated = truncated)
  let tree =
    if treeRef.len > 0: treeRef
    elif doc.acceptedTreeRef.len > 0: doc.acceptedTreeRef
    else: doc.cwd
  result = evaluateObjectiveOnTree(doc, tree, runner, artifactStore)
  if isHardRefuseCode(refuseCode):
    result.kind = skContinue
    result.taxonomy = tax
    result.checksOk = false
    result.reason = "hard refuse preserved: " & refuseCode
    result.eventKind = SupervisorDiagnosticEvent
    result.payload = supervisorPayload(result)
    return
  # Dependency / structural blocks must not be rewritten to objective_met even
  # when a weak contract already passes on cwd (Witness T3).
  if stepVerdict.strip().toLowerAscii() == "blocked" or
     pendingStepsHaveUnsatisfiedDeps(doc):
    result.kind = skContinue
    result.taxonomy = if tax != rtNone: tax else: rtObjectiveGap
    result.checksOk = false
    result.reason =
      if stepVerdict.strip().toLowerAscii() == "blocked":
        "blocked step preserved; objective seal refused"
      else:
        "unsatisfied step dependencies; objective seal refused"
    result.eventKind = SupervisorDiagnosticEvent
    result.payload = supervisorPayload(result)
    return
  if result.kind == skObjectiveMet:
    if objectiveCoversPendingCriteria(doc, result.objectiveChecks):
      result.satisfiedPendingStepIds = pendingStepIds(doc)
      result.reason = "objective_met before failure (" & stepVerdict & "/" &
                      refuseCode & "): " & result.reason
      return
    # Checks pass but pending step criteria escape the contract — not a seal.
    result.kind = skContinue
    result.taxonomy = if tax != rtNone: tax else: rtIdenticalNoopUnproven
    result.reason =
      "objective checks passed but pending step criteria remain outside contract"
    result.eventKind = SupervisorDiagnosticEvent
    result.payload = supervisorPayload(result)
    return
  # Only motifs that require a plan change enter needs_reflection.
  # Hard apply refuses (unsafe_target, etc.) stay diagnostic so refuseNow
  # preserves apply_failed / refuse_code.
  let hasContract = result.objectiveChecks.len > 0
  let forceReflect =
    tax in {rtTruncatedOutput, rtRecoveryExhausted, rtReviseEquivalent,
            rtReflectionExhausted} or
    (hasContract and tax == rtIdenticalNoopUnproven)
  if forceReflect:
    result.kind = skNeedsReflection
    result.taxonomy = tax
    let hint = taxonomyReviseHint(tax)
    result.reason =
      if hint.len > 0: hint & " | " & result.reason
      else: result.reason
    result.eventKind = SupervisorNeedsReflectionEvent
  else:
    result.kind = skContinue
    result.taxonomy = tax
    result.eventKind = SupervisorDiagnosticEvent
  result.payload = supervisorPayload(result)

proc superviseBeforeClosure*(
    doc: ProjectDoc;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil): SupervisorVerdict =
  ## Call site: before tryMarkDone / blocked-at-idle. Re-check objective on tip tree.
  ## Does not force ReflectionLoop revise — incompletePlanReason / tryMarkDone remain
  ## the authoritative closure gates.
  ##
  ## When no steps remain pending, skip re-execution here: compile recipes (nim/go)
  ## would otherwise write binaries into the accepted tip and trip proof-staleness
  ## before tryMarkDone's own recheck.
  if activeCheckRecovery(doc).kind != JNull or doc.nextAction == "fix_check_config":
    return emptySupervisorVerdict(skContinue, rtObjectiveGap, "check recovery hold")
  if pendingDeterministicVerification(doc):
    return emptySupervisorVerdict(skContinue, rtObjectiveGap, "planned deterministic verification is unfinished")
  if pendingStepIds(doc).len == 0:
    result = emptySupervisorVerdict(
      skContinue, rtNone,
      "closure idle: defer proof recheck to tryMarkDone")
    return
  let tree =
    if doc.acceptedTreeRef.len > 0: doc.acceptedTreeRef
    else: doc.cwd
  result = evaluateObjectiveOnTree(doc, tree, runner, artifactStore)
  if result.kind == skObjectiveMet:
    if pendingStepsHaveUnsatisfiedDeps(doc):
      result.kind = skContinue
      result.taxonomy = rtObjectiveGap
      result.eventKind = SupervisorDiagnosticEvent
      result.reason = "closure: unsatisfied step dependencies; objective seal refused"
      result.payload = supervisorPayload(result)
    elif objectiveCoversPendingCriteria(doc, result.objectiveChecks) or
         pendingStepIds(doc).len == 0:
      result.satisfiedPendingStepIds = pendingStepIds(doc)
      result.reason = "objective_met at closure: " & result.reason
    else:
      result.kind = skContinue
      result.taxonomy = rtObjectiveGap
      result.eventKind = SupervisorDiagnosticEvent
      result.reason =
        "closure: objective checks passed but pending criteria remain outside contract"
      result.payload = supervisorPayload(result)
  elif result.objectiveChecks.len > 0 and not result.checksOk:
    result.kind = skContinue
    result.taxonomy = rtObjectiveGap
    result.eventKind = SupervisorDiagnosticEvent
    result.reason = "closure objective unmet: " & result.verify.message
    result.payload = supervisorPayload(result)

proc relayTruncatedOutput*(
    doc: ProjectDoc; stepId: string; providerMessage: string;
    provider = ""; model = ""): SupervisorVerdict =
  ## Lot B relay + Lot C bounded revision payload (mono-file split when possible).
  let bound = boundedRevisionAfterTruncation(
    doc, stepId, providerMessage, provider = provider, model = model)
  let hint =
    if bound.reason.len > 0: bound.reason
    else: taxonomyReviseHint(rtTruncatedOutput) & " on step " & stepId &
          ": " & providerMessage
  result = emptySupervisorVerdict(skNeedsReflection, rtTruncatedOutput, hint)
  result.treeRef = doc.acceptedTreeRef
  result.objectiveChecks = objectiveChecksFor(doc)
  result.eventKind = SupervisorNeedsReflectionEvent
  result.payload = supervisorPayload(result)
  result.payload["step_id"] = %stepId
  result.payload["provider_message"] = %providerMessage
  result.payload["code"] = %StepExceedsOutputBudgetCode
  result.payload["bounded_revision"] = bound.payload
  result.payload["apply_local_split"] = %bound.applyLocal
  if bound.applyLocal:
    result.payload["produced_step_ids"] = %bound.splits[0].producedStepIds

proc applyBoundedTruncationRevision*(
    doc: var ProjectDoc; stepId: string; providerMessage = "";
    provider = ""; model = ""): TruncationBoundRevision =
  ## Apply a deterministic mono-file plan split after truncated_output when files known.
  result = boundedRevisionAfterTruncation(
    doc, stepId, providerMessage, provider = provider, model = model)
  if not result.applyLocal:
    return
  let newVersion = doc.currentPlanVersion + 1
  var plan = PlanVersion(
    version: newVersion,
    summary: "bounded truncation revise: split oversized step " & stepId,
    hypothesis: result.reason,
    steps: result.steps,
    raw: %*{
      "summary": "bounded truncation revise",
      "step_sizing_applied": true,
      "bounded_from_truncation": true,
      "source_step_id": stepId,
      "steps": result.steps.mapIt(stepToJson(it))
    }
  )
  doc.planVersions.add(plan)
  doc.currentPlanVersion = newVersion
  doc.steps = result.steps
  # Truncation split clears recovery-exhausted sticky state into a sized plan.
  doc.recoveryExhausted = false
  doc.recoveryExhaustedStepId = ""
  doc.recoveryExhaustedReason = ""
  doc.revisePlanPending = false
  doc.revisePlanReason = ""
  doc.revisePlanStepId = ""
  doc.revisePlanAtVersion = 0
  doc.nextAction = "step"
  doc.lastVerdict = "plan_v" & $newVersion & "_sized"

proc nativeRecoveryDirective*(agent: AgentResult; refuseCode, effectStatus: string): JsonNode =
  ## A directive is not a proof or a new retry engine. Existing project leases,
  ## candidate inspection and ReflectionLoop remain authoritative.
  let code = if refuseCode.len > 0: refuseCode else: agent.status
  let stop = agent.stopReason
  var action = "revise"
  var reason = "change_strategy"
  var unknown = false
  if code in ["scope_violation", "capability_denied", "tool_binding_missing",
              "agent_assembly_failed", "profile_admission_denied", "profile_tool_denied",
              "profile_tool_limit", "profile_inference_limit", "profile_timeout",
              "profile_input_budget_exceeded", "lease_conflict", "aborted",
              "stale_plan_version", "effect_guard_unavailable", "safety_gate_denied",
              "oracle_boundary_violation"] or
      stop in ["lease_conflict", "aborted", "stale_plan_version", "effect_guard_unavailable"]:
    action = "pause"
    reason = "authority_or_safety_refusal"
  elif code in ["candidate_identity_conflict", "candidate_identity_unknown",
                "candidate_reconciliation_required", "tool_bind_failed"] or
      (agent.brokerSends > 0 and not agent.costKnown and not agent.ok) or
      stop in ["provider_unknown", "ledger_settlement_failed"]:
    action = "reconcile"
    reason = "unresolved_effect_or_cost"
    unknown = true
  elif code in ["provider_unavailable", "broker_not_configured", "budget_exhausted"] or
      "budget" in stop.toLowerAscii:
    action = "pause"
    reason = "provider_or_budget_unavailable"
  elif stop == "max_steps_reached":
    reason = "iteration_ceiling_without_proof"
  elif effectStatus == "indeterminate":
    action = "reconcile"
    reason = "unresolved_effect"
    unknown = true
  elif code == "empty_response" or stop == "empty_response":
    # A billed reply without content establishes neither completion nor
    # a failing check to revise. Retain the candidate for inspection.
    action = "pause"
    reason = "empty_response_without_completion"
  %*{"schema": "nimfactory.native-recovery/0.1", "action": action,
    "reason": reason, "code": code, "stop_reason": stop,
    "effect_status": effectStatus, "provider_attempt_unknown": unknown,
    "automatic_relaunch": false, "broker_sends": agent.brokerSends,
    "cost_known": agent.costKnown, "cost_microusd": agent.costMicroUsd}

proc nativeRecoveryBlocksSeal*(directive: JsonNode): bool =
  directive{"action"}.getStr in ["pause", "reconcile"]

proc nativeRecoveryBlocksAutomaticRetry*(step: ProjectStep): bool =
  nativeRecoveryBlocksSeal(step.result{"native_recovery"})
