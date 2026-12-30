## Shared project write commands (Studio + CLI). Idempotent by command_id.
import std/[json, tables, os, sequtils, strutils]
import nimfactory/contracts/[ports, errors]
import nimfactory/project/[pipeline, types, store, tree_id, product_commands,
                           workflow_composer, local_delivery]

export ports.CommandPhase, ports.CommandRecord, ports.CommandEnvelope, ports.CommandEnvelopeSchema

const
  CommandSchema* = CommandEnvelopeSchema
  CreateProjectCommand* = "create_project"
  AskPlanCommand* = "ask_plan"
  RevisePlanCommand* = "revise_plan"
  StepCommand* = "step"
  RunCommand* = "run"
  PauseCommand* = "pause"
  PauseAfterStepCommand* = "pause_after_step"
  ResumeCommand* = "resume"
  AbortCommand* = "abort"
  ReassignStepCommand* = "reassign_step"
  ConfirmResponseCommand* = "confirm_response"
  ApproveStepCommand* = "approve_step"
  RejectStepCommand* = "reject_step"
  AttachTypedRecipeCommand* = "attach_typed_recipe"
  ClarifyFramingCommand* = "clarify_framing"
  PublishRevisionCommand* = "publish_revision"
  InspectCandidateCommand* = "inspect_candidate"
  PreviewCandidateCommand* = "preview_candidate"
  AcceptCandidateCommand* = "accept_candidate"
  DeliverLocalCommand* = "deliver_local"
  RollbackLocalCommand* = "rollback_local"
  ReconcileDeliveryCommand* = "reconcile_delivery"
  RestoreDeliveryCommand* = "restore_delivery"
  CompareTracksCommand* = "compare_tracks"
  PromoteRecipeCommand* = "promote_recipe"
  InvalidateConventionCommand* = "invalidate_convention"
  SaveWorkflowDraftCommand* = "save_workflow_draft"
  PublishWorkflowDraftCommand* = "publish_workflow_draft"
  EditCandidateFileCommand* = "edit_candidate_file"

proc commandTransitionId*(commandId: string): string =
  "project.cmd:" & commandId

proc loadCommandRecord*(store: RunStore; projectId, commandId: string): CommandRecord =
  if store.isNil:
    return CommandRecord(phase: cpAbsent, body: newJNull())
  store.loadCommand(projectId, commandId)

proc loadCommandReceipt*(store: RunStore; projectId, commandId: string): JsonNode =
  ## Readonly-friendly receipt lookup for Studio GET.
  let rec = loadCommandRecord(store, projectId, commandId)
  if rec.phase == cpAbsent:
    return newJNull()
  result = rec.body.copy()
  result["phase"] = %($rec.phase)

proc claimCommandActive*(
    store: RunStore; projectId, commandId, command: string;
    expectedPlanVersion: int; refinement: string): CommandRecord =
  if store.isNil or commandId.len == 0:
    return CommandRecord(phase: cpAbsent, body: newJNull())
  let env = CommandEnvelope(
    schema: CommandSchema,
    commandId: commandId,
    kind: command,
    projectId: projectId,
    expectedPlanVersion: expectedPlanVersion,
    hasExpectedPlanVersion: expectedPlanVersion >= 0,
    payload: %*{"refinement": refinement}
  )
  store.beginCommand(env)

proc finishCommandRecord*(
    store: RunStore; env: CommandEnvelope; receipt: JsonNode) =
  if store.isNil or env.commandId.len == 0:
    return
  store.finishCommand(env, receipt)

proc finishCommandRecord*(
    store: RunStore; projectId, commandId: string; receipt: JsonNode) =
  if store.isNil or commandId.len == 0:
    return
  let env = CommandEnvelope(
    schema: CommandSchema,
    commandId: commandId,
    projectId: projectId
  )
  store.finishCommand(env, receipt)

proc executeCommand*(store: RunStore; env: CommandEnvelope;
                     baseReq: ProjectRequest = defaultProjectRequest();
                     onAdmitted: proc() = nil): ProjectReport

proc planDelta*(before, after: seq[ProjectStep]): JsonNode =
  var beforeSet = initTable[string, ProjectStep]()
  var afterSet = initTable[string, ProjectStep]()
  for s in before: beforeSet[s.id] = s
  for s in after: afterSet[s.id] = s
  var added = newJArray()
  var removed = newJArray()
  var kept = newJArray()
  var droppedAccepted = newJArray()
  for s in after:
    if s.id in beforeSet:
      kept.add(%*{"id": s.id, "title": s.title})
    else:
      added.add(%*{"id": s.id, "title": s.title})
  for s in before:
    if s.id notin afterSet:
      removed.add(%*{"id": s.id, "title": s.title, "status": $s.status})
      if s.status == ssDone:
        let tree = if s.result.isNil: "" else: s.result{"accepted_tree_hash"}.getStr
        droppedAccepted.add(%*{"id": s.id, "title": s.title, "accepted_tree_hash": tree})
  result = %*{
    "added": added,
    "removed": removed,
    "kept": kept,
    "accepted_steps_dropped": droppedAccepted
  }

proc annotateSpend*(receipt: JsonNode; newProvider, newApi: int; replayed: bool) =
  let historicalProvider = if replayed: receipt{"provider_calls"}.getInt(newProvider) else: 0
  let historicalApi = if replayed: receipt{"api_calls"}.getInt(newApi) else: 0
  if replayed:
    receipt["historical_provider_calls"] = %historicalProvider
    receipt["historical_api_calls"] = %historicalApi
    receipt["new_provider_calls"] = %0
    receipt["new_api_calls"] = %0
    receipt["provider_calls"] = %historicalProvider
    receipt["api_calls"] = %historicalApi
  else:
    receipt["historical_provider_calls"] = %0
    receipt["historical_api_calls"] = %0
    receipt["new_provider_calls"] = %newProvider
    receipt["new_api_calls"] = %newApi
    receipt["provider_calls"] = %newProvider
    receipt["api_calls"] = %newApi
  receipt["replayed"] = %replayed

proc reportFromReceipt*(receipt: JsonNode): ProjectReport =
  ## Historical replay of a finished command_id: zero new spend; surface limits.
  result.command = receipt{"command"}.getStr
  result.projectId = receipt{"project_id"}.getStr
  result.ok = receipt{"ok"}.getBool
  result.verdict = receipt{"verdict"}.getStr
  result.message = receipt{"message"}.getStr
  result.providerCallsThisCommand = receipt{"provider_calls"}.getInt
  result.apiCallsThisCommand = receipt{"api_calls"}.getInt
  result.report = receipt.copy()
  annotateSpend(result.report, 0, 0, true)
  result.report["historical_receipt"] = %true
  var limits = newJArray()
  if not result.report.hasKey("controls_executed"):
    limits.add(%"pre_controls_v2")
  else:
    var legacy = false
    for c in result.report{"controls_executed"}:
      if c{"status"}.getStr.endsWith("_legacy") or
         c.hasKey("receipt_limits"):
        legacy = true
      if not c.hasKey("file_fingerprints"):
        limits.add(%"missing_file_fingerprints")
        break
    if legacy: limits.add(%"pre_per_control_observations")
  if limits.len > 0:
    result.report["receipt_limits"] = limits
  # Resolve tree path/hash from top-level, delivered_*, or attempt (legacy receipts).
  let body = result.report
  proc pickStr(node: JsonNode; keys: openArray[string]): string =
    for k in keys:
      if node.hasKey(k) and node[k].kind == JString:
        let s = node[k].getStr
        if s.len > 0: return s
    ""
  # A delivered destination is not the historical candidate proof.
  var tree = pickStr(body, ["accepted_tree_ref", "proof_tree_ref"])
  var proofHash = pickStr(body, ["accepted_tree_hash", "proof_tree_hash"])
  if body{"delivered_tree_kind"}.getStr != "destination":
    if tree.len == 0: tree = pickStr(body, ["delivered_tree"])
    if proofHash.len == 0: proofHash = pickStr(body, ["delivered_hash"])
  let attempt = body{"attempt"}
  if attempt != nil and attempt.kind == JObject:
    if tree.len == 0: tree = attempt{"accepted_tree_ref"}.getStr
    if proofHash.len == 0: proofHash = attempt{"accepted_tree_hash"}.getStr
  body["proof_tree_ref"] = %tree
  body["proof_tree_hash"] = %proofHash
  if tree.len > 0 and not body.hasKey("accepted_tree_ref"):
    body["accepted_tree_ref"] = %tree
  if proofHash.len > 0 and not body.hasKey("accepted_tree_hash"):
    body["accepted_tree_hash"] = %proofHash
  if tree.len > 0 and dirExists(tree):
    body["proof_tree_present"] = %true
    let live = treeFingerprint(tree)
    body["files_current_hash"] = %live
    body["proof_matches_files"] = %(proofHash.len > 0 and live == proofHash)
    body["proof_freshness"] =
      %(if proofHash.len > 0 and live == proofHash: "fresh" else: "stale")
    if proofHash.len > 0 and live != proofHash:
      body["proof_freshness_motif"] = %(
        "historical proof hash " & proofHash & " ≠ current files " & live)
  else:
    body["proof_tree_present"] = %false
    body["proof_matches_files"] = %false
    body["proof_freshness"] = %"absent"
  body["distinguished_from_current_files"] = %true
  # Historical receipt is immutable. A former preview-only success is not
  # current mission proof, even if its old destination_verified flag was true.
  if body.hasKey("destination_verified"):
    let dest = body{"destination_tree"}.getStr
    let hash = body{"destination_hash"}.getStr
    let proof = body{"destination_proof"}
    var current = false
    if proof{"ok"}.getBool and proof{"root"}.getStr == dest and
       proof{"tree_hash"}.getStr == hash and dest.len > 0 and hash.len > 0:
      try: current = dirExists(dest) and treeFingerprint(dest) == hash
      except CatchableError: current = false
    body["current_destination_preview_verified"] = %(current and
      (proof{"proof_scope"}.getStr != "mission_obligations" or
       proof{"preview_verified"}.getBool))
    body["current_destination_verified"] = %(current and
      body{"destination_verified"}.getBool and
      proof{"candidate_tree_hash"}.getStr == proofHash and hasMissionDestinationProof(proof))
    body["current_destination_verification_scope"] = %"historical_contract_and_live_tree"

proc reportFromStoredReceipt(store: RunStore; receipt: JsonNode): ProjectReport =
  result = reportFromReceipt(receipt)
  if result.report{"current_destination_verified"}.getBool:
    let loaded = loadProject(store, result.projectId)
    var current = false
    if loaded.ok:
      let projection = deliveryProjection(loaded.doc)
      current = projection{"destination_verified"}.getBool and
        projection{"destination_proof", "mission_binding"} ==
          result.report{"destination_proof", "mission_binding"} and
        projection{"destination_hash"}.getStr == result.report{"destination_hash"}.getStr and
        projection{"destination_tree"}.getStr == result.report{"destination_tree"}.getStr
    result.report["current_destination_verified"] = %current
    result.report["current_destination_verification_scope"] = %"active_contract_and_live_tree"

proc buildReviseReceipt*(
    req: ProjectRequest; prep: ProjectReport; fromVersion: int;
    beforeSteps: seq[ProjectStep]; replayed: bool): JsonNode =
  let toVersion =
    if prep.doc.currentPlanVersion > 0: prep.doc.currentPlanVersion
    else: fromVersion
  result = %*{
    "schema": CommandSchema,
    "command": RevisePlanCommand,
    "command_id": req.commandId,
    "project_id": req.projectId,
    "ok": prep.ok,
    "verdict": prep.verdict,
    "message": prep.message,
    "from_version": fromVersion,
    "to_version": toVersion,
    "expected_plan_version": req.expectedPlanVersion,
    "refinement": req.refinement,
    "plan_delta": planDelta(beforeSteps, prep.doc.steps),
    "next_action": prep.doc.nextAction,
    "current_plan_version": prep.doc.currentPlanVersion,
    "last_verdict": prep.doc.lastVerdict,
    "blocked_reason": prep.doc.blockedReason,
    "revise_plan_pending": prep.doc.revisePlanPending
  }
  annotateSpend(result, prep.providerCallsThisCommand, prep.apiCallsThisCommand, replayed)
  if prep.verdict == "stale_plan_version":
    result["code"] = %($fecPlanVersionConflict)
  if prep.report != nil:
    for key in ["provider", "artifacts", "untested", "usage_by_role", "usage_by_task", "steps",
                "plan_versions", "refinements", "optional_questions", "proof_kept", "proof_dropped", "code",
                "reflection_exhausted", "reflection_attempts", "identical_revise_count",
                "reflection_policy", "requirements", "objective_amendment",
                "objective_contract", "objective_contract_policy"]:
      if prep.report.hasKey(key):
        result[key] = prep.report[key]

proc buildGenericReceipt*(
    command: string; req: ProjectRequest; prep: ProjectReport; replayed: bool): JsonNode =
  result = %*{
    "schema": CommandSchema,
    "command": command,
    "command_id": req.commandId,
    "project_id": req.projectId,
    "ok": prep.ok,
    "verdict": prep.verdict,
    "message": prep.message,
    "next_action": prep.doc.nextAction,
    "current_plan_version": prep.doc.currentPlanVersion,
    "last_verdict": prep.doc.lastVerdict,
    "blocked_reason": prep.doc.blockedReason,
    "pause_after_step": req.pauseAfterStep
  }
  ## M10 A2: optional fields present as null — Studio must not throw.
  result["plan_delta"] = newJNull()
  result["active_step"] = newJNull()
  annotateSpend(result, prep.providerCallsThisCommand, prep.apiCallsThisCommand, replayed)
  if prep.verdict == "stale_plan_version":
    result["code"] = %($fecPlanVersionConflict)
  if prep.report != nil:
    for key in ["provider", "artifacts", "untested", "usage_by_role", "usage_by_task", "steps",
                "plan_versions", "refinements", "optional_questions", "interventions", "blocked",
                "proof_kept", "proof_dropped", "paused_after_step", "resume",
                "provider_calls_this_command", "api_calls_this_command",
                "diff_origin", "attempt", "controls_requested",
                "controls_executed", "observations", "delivered_tree",
                "delivered_hash", "delivered_tree_kind", "proof_tree_ref", "proof_tree_hash",
                "delivery_policy", "delivery_seal", "local_delivery", "delivery_status",
                "candidate_only", "materialized_local", "destination_tree",
                "destination_hash", "destination_verified", "destination_proof",
                "destination_preview_verified", "destination_proof_scope", "delivery_recovery", "provider_recovery",
                "materialization", "delivery_verdict", "max_workflow_steps", "verifier_repair",
                "max_agent_iterations", "tooled_candidate", "candidate_history",
                "tool_invocations", "broker_sends", "accounting_kind", "cost_known",
                "cost_microusd", "effect_status", "session_continuity",
                "agent_status", "agent_stop_reason", "verify_suspended_candidate",
                "files_current_hash", "proof_matches_files", "proof_freshness",
                "proof_freshness_motif", "verify_recheck",
                "source_tree", "readable_diff", "verify", "apply", "mandate_path",
                "accepted_tree_ref", "accepted_tree_hash", "accepted_step_id",
                "last_diff", "lease_conflict", "owner", "attempt_id", "epoch",
                "expires_at", "code", "via_recovery", "via_compile_repair",
                "recovery_triggered", "recovery_attempted", "recovery_reason",
                "repair_triggered", "repair_attempted", "repair_reason",
                "recovery_provider", "repair_provider", "historical_provenance",
                "already_running", "revise_plan", "confirmation", "human_gate",
                "reassigned_step",
                "preview", "paused", "pause_requested", "aborted", "abort_reason",
                "confirmations", "pending_confirmations",
                "human_gates", "pending_human_gates", "cwd", "objective",
                "worktree", "sub", "provider_attempt_status", "refuse_code",
                "compile_diagnosis", "rejected_candidate", "first_faulty_raw",
                "first_faulty_decision", "reflection_exhausted",
                "reflection_attempts", "identical_revise_count",
                "reflection_policy", "requirements", "objective_amendment",
                "objective_contract", "objective_contract_policy"]:
      if prep.report.hasKey(key):
        result[key] = prep.report[key]

proc beginOrReplay(
    store: RunStore; req: ProjectRequest; command: string): tuple[
    early: bool; report: ProjectReport] =
  result.early = false
  if req.commandId.len == 0:
    return
  let claimed = claimCommandActive(
    store, req.projectId, req.commandId, command,
    req.expectedPlanVersion, req.refinement)
  case claimed.phase
  of cpDone:
    result.early = true
    result.report = reportFromStoredReceipt(store, claimed.body)
  of cpActive:
    result.early = true
    result.report.ok = false
    result.report.command = command
    result.report.projectId = req.projectId
    result.report.verdict = "command_active"
    result.report.message = "command_id already active or outcome unknown: " & req.commandId
    result.report.providerCallsThisCommand = 0
    result.report.report = claimed.body.copy()
    result.report.report["ok"] = %false
    result.report.report["verdict"] = %"command_active"
    result.report.report["message"] = %result.report.message
    annotateSpend(result.report.report, 0, 0, true)
  of cpFresh, cpAbsent:
    discard

proc executeRevisePlan*(store: RunStore; req: ProjectRequest): ProjectReport =
  if store.isNil:
    result.ok = false
    result.command = "revise"
    result.verdict = "invalid"
    result.message = "revise requires --store"
    result.report = %*{
      "schema": CommandSchema, "command": RevisePlanCommand, "ok": false,
      "verdict": "invalid", "message": result.message
    }
    return
  if req.commandId.len > 0:
    var p = newJObject()
    if req.refinement.len > 0: p["refinement"] = %req.refinement
    if req.route.len > 0: p["route"] = %req.route
    if req.artifactDir.len > 0: p["artifact_dir"] = %req.artifactDir
    if req.cwd.len > 0: p["cwd"] = %req.cwd
    let env = CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: req.commandId,
      kind: RevisePlanCommand,
      projectId: req.projectId,
      expectedPlanVersion: req.expectedPlanVersion,
      hasExpectedPlanVersion: req.expectPlanVersion,
      payload: p
    )
    return executeCommand(store, env, req)

  let gate = beginOrReplay(store, req, RevisePlanCommand)
  if gate.early: return gate.report

  let loaded = loadProject(store, req.projectId)
  if not loaded.ok:
    result.ok = false
    result.command = "revise"
    result.projectId = req.projectId
    result.verdict = "missing"
    result.message = loaded.err
    result.report = %*{
      "schema": CommandSchema, "command": RevisePlanCommand, "ok": false,
      "verdict": "missing", "message": result.message, "command_id": req.commandId
    }
    annotateSpend(result.report, 0, 0, false)
    if req.commandId.len > 0:
      finishCommandRecord(store, req.projectId, req.commandId, result.report)
    return

  let fromVersion = loaded.doc.currentPlanVersion
  let beforeSteps = loaded.doc.steps
  if req.expectPlanVersion and fromVersion != req.expectedPlanVersion:
    result.ok = false
    result.command = "revise"
    result.projectId = req.projectId
    result.verdict = "stale_plan_version"
    result.message = "expected plan v" & $req.expectedPlanVersion &
      " but project is at v" & $fromVersion
    result.doc = loaded.doc
    result.report = buildReviseReceipt(req, result, fromVersion, beforeSteps, false)
    result.report["ok"] = %false
    result.report["verdict"] = %result.verdict
    result.report["message"] = %result.message
    if req.commandId.len > 0:
      finishCommandRecord(store, req.projectId, req.commandId, result.report)
    return

  let work = req
  result = projectRevise(store, work)
  let receipt = buildReviseReceipt(work, result, fromVersion, beforeSteps, false)
  result.report = receipt
  if work.commandId.len > 0:
    finishCommandRecord(store, work.projectId, work.commandId, receipt)

proc executeAskPlan*(store: RunStore; req: ProjectRequest): ProjectReport =
  ## Nouveau projet → demande → aperçu local (plan v1, sans step).
  if store.isNil or req.projectId.len == 0:
    result.ok = false
    result.command = AskPlanCommand
    result.verdict = "invalid"
    result.message = "ask_plan requires --store and --project-id"
    result.report = %*{
      "schema": CommandSchema, "command": AskPlanCommand, "ok": false,
      "verdict": "invalid", "message": result.message
    }
    return
  if req.objective.len == 0:
    result.ok = false
    result.command = AskPlanCommand
    result.verdict = "invalid"
    result.message = "ask_plan requires an objective"
    result.report = %*{
      "schema": CommandSchema, "command": AskPlanCommand, "ok": false,
      "verdict": "invalid", "message": result.message
    }
    return
  if req.commandId.len > 0:
    var p = %*{"objective": req.objective}
    if req.cwd.len > 0: p["cwd"] = %req.cwd
    if req.route.len > 0: p["route"] = %req.route
    if req.artifactDir.len > 0: p["artifact_dir"] = %req.artifactDir
    let env = CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: req.commandId,
      kind: AskPlanCommand,
      projectId: req.projectId,
      expectedPlanVersion: req.expectedPlanVersion,
      hasExpectedPlanVersion: req.expectPlanVersion,
      payload: p
    )
    return executeCommand(store, env, req)
  let gate = beginOrReplay(store, req, AskPlanCommand)
  if gate.early: return gate.report
  let work = req
  result = projectAsk(store, work)
  result.command = AskPlanCommand
  let receipt = buildGenericReceipt(AskPlanCommand, work, result, false)
  if result.ok:
    receipt["preview"] = %*{
      "plan_version": result.doc.currentPlanVersion,
      "steps": result.doc.steps.mapIt(%*{
        "id": it.id, "title": it.title, "depends_on": it.dependsOn,
        "criteria": it.criteria
      }),
      "next_action": result.doc.nextAction,
      "summary":
        if result.doc.planVersions.len > 0: result.doc.planVersions[^1].summary
        else: ""
    }
  result.report = receipt
  if work.commandId.len > 0:
    finishCommandRecord(store, work.projectId, work.commandId, receipt)

proc resumeMayContinue(report: ProjectReport): bool =
  if not report.ok or report.doc.aborted or report.doc.paused or
     deliveryRecoveryRequired(report.doc) or automaticProviderRecoveryRequired(report.doc):
    return false
  let resume = report.report{"resume"}
  let action = resume{"action"}.getStr
  if resume{"provider_attempt_unknown"}.getBool or
     (not resume{"automatic_relaunch"}.isNil and not resume{"automatic_relaunch"}.getBool) or
     action in ["retry_step", "reconcile_candidate", "wait"]:
    return false
  report.verdict in ["ok", "ready", "resumed", ""] and
    (report.doc.nextAction in ["step", "revise_or_step", "verify_done"] or action == "run_step")

proc performProjectCommand*(store: RunStore; command: string; req: ProjectRequest): ProjectReport =
  ## Engine work only — caller owns claim/finish for command_id.
  var work = req
  if command == PauseAfterStepCommand:
    work.pauseAfterStep = true
    if work.maxSteps == 0: work.maxSteps = 1
  case command
  of AskPlanCommand:
    result = projectAsk(store, work)
    result.command = command
  of ResumeCommand:
    result = projectResume(store, work)
    if work.resumeAndRun and resumeMayContinue(result):
      var cont = work
      cont.pauseAfterStep = work.pauseAfterStep
      let continued = projectRun(store, cont)
      let priorProvider = result.providerCallsThisCommand
      let priorApi = result.apiCallsThisCommand
      result = continued
      result.providerCallsThisCommand = priorProvider + continued.providerCallsThisCommand
      result.apiCallsThisCommand = priorApi + continued.apiCallsThisCommand
    result.command = command
  of RunCommand, PauseAfterStepCommand:
    result = projectRun(store, work)
    result.command = command
  of RevisePlanCommand:
    let cur = loadProject(store, work.projectId)
    if cur.ok:
      if work.expectPlanVersion and cur.doc.currentPlanVersion != work.expectedPlanVersion:
        result.ok = false
        result.command = command
        result.projectId = work.projectId
        result.verdict = "stale_plan_version"
        result.message = "expected plan v" & $work.expectedPlanVersion &
          " but project is at v" & $cur.doc.currentPlanVersion
        result.doc = cur.doc
        return
    result = projectRevise(store, work)
    result.command = command
  else:
    result.ok = false
    result.command = command
    result.verdict = "unsupported_command"
    result.message = "unsupported command: " & command

proc finishPerformedCommand*(
    command: string; req: ProjectRequest; prep: ProjectReport;
    beforeSteps: seq[ProjectStep] = @[]; fromVersion = -1): JsonNode =
  if command == RevisePlanCommand:
    let fv = if fromVersion >= 0: fromVersion else: prep.doc.currentPlanVersion
    result = buildReviseReceipt(req, prep, fv, beforeSteps, false)
  else:
    result = buildGenericReceipt(command, req, prep, false)

proc executeProjectCommand*(store: RunStore; command: string; req: ProjectRequest): ProjectReport =
  ## Studio/CLI entry for ask_plan, run, resume, pause_after_step, revise_plan.
  if command == RevisePlanCommand:
    return executeRevisePlan(store, req)
  if command == AskPlanCommand:
    return executeAskPlan(store, req)
  if command notin [RunCommand, PauseAfterStepCommand, ResumeCommand]:
    result.ok = false
    result.command = command
    result.verdict = "unsupported_command"
    result.message = "unsupported command: " & command
    result.report = %*{
      "schema": CommandSchema, "command": command, "ok": false,
      "verdict": "unsupported_command", "message": result.message
    }
    return

  if store.isNil:
    result.ok = false
    result.command = command
    result.verdict = "invalid"
    result.message = command & " requires --store"
    result.report = %*{
      "schema": CommandSchema, "command": command, "ok": false,
      "verdict": "invalid", "message": result.message
    }
    return

  var work = req
  if command == PauseAfterStepCommand:
    work.pauseAfterStep = true
    work.maxSteps = 1

  if work.commandId.len > 0:
    var p = newJObject()
    if command == ResumeCommand:
      p["execute"] = %true
    if work.pauseAfterStep:
      p["pause_after_step"] = %true
    if work.maxSteps > 0:
      p["max_steps"] = %work.maxSteps
    if work.maxAgentIterations > 0:
      p["max_agent_iterations"] = %work.maxAgentIterations
    if work.verifierRepair: p["verifier_repair"] = %true
    if work.refinement.len > 0:
      p["refinement"] = %work.refinement
    let env = CommandEnvelope(
      schema: CommandEnvelopeSchema,
      commandId: work.commandId,
      kind: command,
      projectId: work.projectId,
      expectedPlanVersion: work.expectedPlanVersion,
      hasExpectedPlanVersion: work.expectPlanVersion,
      payload: p
    )
    return executeCommand(store, env, work)

  let gate = beginOrReplay(store, work, command)
  if gate.early: return gate.report

  result = performProjectCommand(store, command, work)
  let receipt = finishPerformedCommand(command, work, result)
  result.report = receipt
  if work.commandId.len > 0:
    finishCommandRecord(store, work.projectId, work.commandId, receipt)

proc applyEnvelopePayload*(env: CommandEnvelope; base: ProjectRequest): ProjectRequest =
  result = base
  if env.commandId.len > 0:
    result.commandId = env.commandId
  if env.projectId.len > 0:
    result.projectId = env.projectId
  if env.hasExpectedPlanVersion:
    result.expectedPlanVersion = env.expectedPlanVersion
    result.expectPlanVersion = true
  let p = env.payload
  if not p.isNil and p.kind == JObject:
    if p.hasKey("verifier_repair"):
      if p["verifier_repair"].kind != JBool or
          env.kind notin [RunCommand, ResumeCommand, PauseAfterStepCommand]:
        raise newFactoryError(fecValidationFailed,
          "verifier_repair requires a boolean on a run or resume command", phase = "command")
      result.verifierRepair = p["verifier_repair"].getBool
    if env.kind in [ReconcileDeliveryCommand, RestoreDeliveryCommand] and p.hasKey("expected_effect_id"):
      result.expectedEffectId = p{"expected_effect_id"}.getStr
      if result.expectedEffectId.strip().len == 0:
        raise newFactoryError(fecValidationFailed, "expected_effect_id must be a nonempty string", phase = "command")
    if p{"cwd"}.getStr("").len > 0: result.cwd = p{"cwd"}.getStr
    if p{"objective"}.getStr("").len > 0: result.objective = p{"objective"}.getStr
    if p{"refinement"}.getStr("").len > 0: result.refinement = p{"refinement"}.getStr
    if p{"route"}.getStr("").len > 0: result.route = p{"route"}.getStr
    if p{"replay_first_path"}.getStr("").len > 0:
      result.replayFirstPath = p{"replay_first_path"}.getStr
    elif p{"replay_first"}.getStr("").len > 0:
      result.replayFirstPath = p{"replay_first"}.getStr
    if p{"historical_provenance"}.getStr("").len > 0:
      result.historicalProvenance = p{"historical_provenance"}.getStr
    if p{"worktree"}.getStr("").len > 0: result.worktree = p{"worktree"}.getStr
    if p{"artifact_dir"}.getStr("").len > 0: result.artifactDir = p{"artifact_dir"}.getStr
    if p{"coder_mode"}.getStr("").len > 0: result.coderMode = p{"coder_mode"}.getStr
    elif p{"execution_mode"}.getStr("").len > 0: result.coderMode = p{"execution_mode"}.getStr
    if p{"typed_recipe_path"}.getStr("").len > 0:
      result.typedRecipePath = p{"typed_recipe_path"}.getStr
    elif p{"recipe_path"}.getStr("").len > 0:
      result.typedRecipePath = p{"recipe_path"}.getStr
    if p.hasKey("typed_recipe") and p{"typed_recipe"}.kind == JObject:
      result.typedRecipeJson = p{"typed_recipe"}
    if p.hasKey("clarify_answers"):
      result.clarifyAnswers = p{"clarify_answers"}
    elif p.hasKey("answers"):
      result.clarifyAnswers = p{"answers"}
    if p.hasKey("ambiguity_signals") and p{"ambiguity_signals"}.kind == JArray:
      result.ambiguitySignals = @[]
      for s in p{"ambiguity_signals"}:
        result.ambiguitySignals.add(s.getStr)
    if p{"force_publish"}.getBool(false):
      result.forcePublish = true
    if p{"candidate_tree_ref"}.getStr("").len > 0:
      result.candidateTreeRef = p{"candidate_tree_ref"}.getStr
    elif p{"candidate_tree"}.getStr("").len > 0:
      result.candidateTreeRef = p{"candidate_tree"}.getStr
    if p{"oracle_path"}.getStr("").len > 0:
      result.oraclePath = p{"oracle_path"}.getStr
    if p{"preview_command"}.getStr("").len > 0:
      result.previewCommand = p{"preview_command"}.getStr
    if p{"example_input"}.getStr("").len > 0:
      result.exampleInput = p{"example_input"}.getStr
    if p{"delivery_branch"}.getStr("").len > 0:
      result.deliveryBranch = p{"delivery_branch"}.getStr
    if p{"delivery_policy"}.getStr("").len > 0:
      result.deliveryPolicy = p{"delivery_policy"}.getStr
    elif p{"materialize_policy"}.getStr("").len > 0:
      result.deliveryPolicy = p{"materialize_policy"}.getStr
    if p{"force_rollback"}.getBool(false):
      result.forceRollback = true
    if p.hasKey("track_observations") and p{"track_observations"}.kind == JArray:
      result.trackObservations = p{"track_observations"}
    if p{"brief_id"}.getStr("").len > 0:
      result.briefId = p{"brief_id"}.getStr
    if p.hasKey("recipe_improvement") and p{"recipe_improvement"}.kind == JObject:
      result.recipeImprovementJson = p{"recipe_improvement"}
    if p{"expected_improvement_fingerprint"}.getStr("").len > 0:
      result.expectedImprovementFingerprint =
        p{"expected_improvement_fingerprint"}.getStr
    if p{"explicit_authorization"}.getStr("").len > 0:
      result.explicitAuthorization = p{"explicit_authorization"}.getStr
    elif p{"authorization"}.getStr("").len > 0:
      result.explicitAuthorization = p{"authorization"}.getStr
    if p{"convention_id"}.getStr("").len > 0:
      result.conventionId = p{"convention_id"}.getStr
    if p.hasKey("workflow_draft") and p{"workflow_draft"}.kind == JObject:
      result.workflowDraftJson = p{"workflow_draft"}
    elif p.hasKey("draft") and p{"draft"}.kind == JObject:
      result.workflowDraftJson = p{"draft"}
    if p{"path"}.getStr("").len > 0:
      result.editPath = p{"path"}.getStr
    elif p{"edit_path"}.getStr("").len > 0:
      result.editPath = p{"edit_path"}.getStr
    if p.hasKey("content") and p{"content"}.kind == JString:
      result.editContent = p{"content"}.getStr
    elif p.hasKey("edit_content") and p{"edit_content"}.kind == JString:
      result.editContent = p{"edit_content"}.getStr
    if p{"base_tree_hash"}.getStr("").len > 0:
      result.baseTreeHash = p{"base_tree_hash"}.getStr
    elif p{"expected_tree_hash"}.getStr("").len > 0:
      result.baseTreeHash = p{"expected_tree_hash"}.getStr
    if p{"pause_after_step"}.getBool(false):
      result.pauseAfterStep = true
      if result.maxSteps == 0: result.maxSteps = 1
    if p{"max_workflow_steps"}.getInt(0) > 0:
      result.maxSteps = p{"max_workflow_steps"}.getInt
    elif p{"max_steps"}.getInt(0) > 0:
      result.maxSteps = p{"max_steps"}.getInt
    if p{"max_agent_iterations"}.getInt(0) > 0:
      result.maxAgentIterations = p{"max_agent_iterations"}.getInt
    if p.hasKey("execute") and p["execute"].kind == JBool:
      result.resumeAndRun = p["execute"].getBool()
    elif env.kind == ResumeCommand:
      result.resumeAndRun = true
    if p{"reason"}.getStr("").len > 0:
      result.abortReason = p{"reason"}.getStr
      result.confirmReason = p{"reason"}.getStr
    if p{"step_id"}.getStr("").len > 0:
      result.targetStepId = p{"step_id"}.getStr
    if p{"mandate_key"}.getStr("").len > 0:
      result.reassignMandateKey = p{"mandate_key"}.getStr
    if p{"role"}.getStr("").len > 0:
      result.reassignRole = p{"role"}.getStr
    elif p{"assigned_role"}.getStr("").len > 0:
      result.reassignRole = p{"assigned_role"}.getStr
    if p{"assignee"}.getStr("").len > 0:
      result.reassignOwner = p{"assignee"}.getStr
    elif p{"assigned_to"}.getStr("").len > 0:
      result.reassignOwner = p{"assigned_to"}.getStr
    elif p{"owner"}.getStr("").len > 0:
      result.reassignOwner = p{"owner"}.getStr
    if p{"reset_status"}.getBool(false) or p{"reset"}.getBool(false):
      result.resetStepStatus = true
    if p.hasKey("approved") and p["approved"].kind == JBool:
      result.confirmApproved = p["approved"].getBool()
      result.hasConfirmApproved = true
    if p{"request_id"}.getStr("").len > 0:
      result.confirmRequestId = p{"request_id"}.getStr
    elif p{"confirm_id"}.getStr("").len > 0:
      result.confirmRequestId = p{"confirm_id"}.getStr
    if p{"tool_name"}.getStr("").len > 0:
      result.confirmToolName = p{"tool_name"}.getStr
  elif env.kind == ResumeCommand:
    result.resumeAndRun = true

proc checkExpectedPlanVersionGate*(store: RunStore; env: CommandEnvelope): tuple[
    blocked: bool; report: ProjectReport; fromVersion: int; beforeSteps: seq[ProjectStep]] =
  result.blocked = false
  result.fromVersion = 0
  result.beforeSteps = @[]
  let cur = loadProject(store, env.projectId)
  if cur.ok:
    result.fromVersion = cur.doc.currentPlanVersion
    result.beforeSteps = cur.doc.steps
    if env.hasExpectedPlanVersion and cur.doc.currentPlanVersion != env.expectedPlanVersion:
      result.blocked = true
      result.report.ok = false
      result.report.command = env.kind
      result.report.projectId = env.projectId
      result.report.verdict = "stale_plan_version"
      result.report.message = "expected plan v" & $env.expectedPlanVersion &
        " but project is at v" & $cur.doc.currentPlanVersion
      result.report.doc = cur.doc
      result.report.providerCallsThisCommand = 0
      result.report.apiCallsThisCommand = 0
      var work = defaultProjectRequest()
      work.commandId = env.commandId
      work.projectId = env.projectId
      work.expectedPlanVersion = env.expectedPlanVersion
      work.expectPlanVersion = true
      if env.kind == RevisePlanCommand:
        result.report.report = buildReviseReceipt(
          work, result.report, cur.doc.currentPlanVersion, cur.doc.steps, false)
      else:
        result.report.report = buildGenericReceipt(env.kind, work, result.report, false)
      result.report.report["expected_plan_version"] = %env.expectedPlanVersion
      result.report.report["code"] = %($fecPlanVersionConflict)
      return
  elif env.hasExpectedPlanVersion:
    if env.kind in [CreateProjectCommand, AskPlanCommand, RunCommand, PauseAfterStepCommand]:
      if env.expectedPlanVersion != 0:
        result.blocked = true
        result.report.ok = false
        result.report.command = env.kind
        result.report.projectId = env.projectId
        result.report.verdict = "stale_plan_version"
        result.report.message = "expected plan v" & $env.expectedPlanVersion &
          " but project is at v0"
        result.report.providerCallsThisCommand = 0
        result.report.apiCallsThisCommand = 0
        var work = defaultProjectRequest()
        work.commandId = env.commandId
        work.projectId = env.projectId
        work.expectedPlanVersion = env.expectedPlanVersion
        work.expectPlanVersion = true
        result.report.report = buildGenericReceipt(env.kind, work, result.report, false)
        result.report.report["expected_plan_version"] = %env.expectedPlanVersion
        result.report.report["code"] = %($fecPlanVersionConflict)
        return
    else:
      result.blocked = true
      result.report.ok = false
      result.report.command = env.kind
      result.report.projectId = env.projectId
      result.report.verdict = "missing"
      result.report.message = cur.err
      result.report.providerCallsThisCommand = 0
      result.report.apiCallsThisCommand = 0
      var work = defaultProjectRequest()
      work.commandId = env.commandId
      work.projectId = env.projectId
      work.expectedPlanVersion = env.expectedPlanVersion
      work.expectPlanVersion = true
      result.report.report = buildGenericReceipt(env.kind, work, result.report, false)
      return

proc executeCommandWork*(store: RunStore; env: CommandEnvelope;
                         baseReq: ProjectRequest = defaultProjectRequest();
                         onAdmitted: proc() = nil): ProjectReport =
  ## Executes a claimed CommandEnvelope and populates result.report (caller owns begin/finishCommand).
  let gate = checkExpectedPlanVersionGate(store, env)
  if gate.blocked:
    return gate.report
  var work = applyEnvelopePayload(env, baseReq)
  # Transport notification only after a fresh durable claim and validation.
  if onAdmitted != nil: onAdmitted()
  case env.kind
  of CreateProjectCommand:
    result = createProject(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of AskPlanCommand:
    result = projectAsk(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k in ["typed_recipe", "recipe_id", "fingerprint", "qualify_status",
                "framing_questions", "retained_hypothesis", "stop_reason",
                "artifacts"]:
        if result.report.hasKey(k) and not receipt.hasKey(k):
          receipt[k] = result.report[k]
    if result.ok:
      receipt["preview"] = %*{
        "plan_version": result.doc.currentPlanVersion,
        "steps": result.doc.steps.mapIt(%*{
          "id": it.id, "title": it.title, "depends_on": it.dependsOn,
          "criteria": it.criteria
        }),
        "next_action": result.doc.nextAction,
        "summary":
          if result.doc.planVersions.len > 0: result.doc.planVersions[^1].summary
          else: ""
      }
    result.report = receipt
  of RevisePlanCommand:
    result = projectRevise(store, work)
    result.command = env.kind
    result.report = buildReviseReceipt(work, result, gate.fromVersion, gate.beforeSteps, false)
  of StepCommand:
    result = projectStep(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of RunCommand:
    result = projectRun(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of PauseAfterStepCommand:
    work.pauseAfterStep = true
    if work.maxSteps == 0: work.maxSteps = 1
    result = projectRun(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of PauseCommand:
    result = projectPause(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of ResumeCommand:
    result = projectResume(store, work)
    if work.resumeAndRun and resumeMayContinue(result):
      var cont = work
      cont.pauseAfterStep = work.pauseAfterStep
      let continued = projectRun(store, cont)
      let priorProvider = result.providerCallsThisCommand
      let priorApi = result.apiCallsThisCommand
      result = continued
      result.providerCallsThisCommand = priorProvider + continued.providerCallsThisCommand
      result.apiCallsThisCommand = priorApi + continued.apiCallsThisCommand
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of AbortCommand:
    result = projectAbort(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of ReassignStepCommand:
    result = projectReassignStep(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of ConfirmResponseCommand:
    result = projectConfirmResponse(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of ApproveStepCommand:
    result = projectApproveStep(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of RejectStepCommand:
    result = projectRejectStep(store, work)
    result.command = env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)
  of AttachTypedRecipeCommand:
    result = projectAttachTypedRecipe(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of ClarifyFramingCommand:
    result = projectClarifyFraming(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of PublishRevisionCommand:
    result = projectPublishRevision(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of InspectCandidateCommand:
    result = projectInspectCandidate(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of PreviewCandidateCommand:
    result = projectPreviewCandidate(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of AcceptCandidateCommand:
    result = projectAcceptCandidate(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of DeliverLocalCommand:
    result = projectDeliverLocal(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of RollbackLocalCommand:
    result = projectRollbackLocal(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of ReconcileDeliveryCommand:
    result = projectReconcileDelivery(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of RestoreDeliveryCommand:
    result = projectRestoreDelivery(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of CompareTracksCommand:
    result = projectCompareTracks(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of PromoteRecipeCommand:
    result = projectPromoteRecipe(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of InvalidateConventionCommand:
    result = projectInvalidateConvention(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of SaveWorkflowDraftCommand:
    result = projectSaveWorkflowDraft(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of PublishWorkflowDraftCommand:
    result = projectPublishWorkflowDraft(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  of EditCandidateFileCommand:
    result = projectEditCandidateFile(store, work)
    result.command = env.kind
    let receipt = buildGenericReceipt(env.kind, work, result, false)
    if result.report != nil and result.report.kind == JObject:
      for k, v in result.report.pairs:
        if not receipt.hasKey(k): receipt[k] = v
    result.report = receipt
  else:
    result.ok = false
    result.command = env.kind
    result.projectId = env.projectId
    result.verdict = "unsupported_command"
    result.message = "unsupported command: " & env.kind
    result.report = buildGenericReceipt(env.kind, work, result, false)

proc executeCommand*(store: RunStore; env: CommandEnvelope;
                     baseReq: ProjectRequest = defaultProjectRequest();
                     onAdmitted: proc() = nil): ProjectReport =
  ## Unified idempotent CommandEnvelope entrypoint covering all project commands.
  if store.isNil or env.commandId.strip().len == 0 or env.projectId.strip().len == 0:
    result.ok = false
    result.command = env.kind
    result.projectId = env.projectId
    result.verdict = "invalid"
    result.message = "executeCommand requires store, command_id, and project_id"
    result.report = %*{
      "schema": CommandSchema, "command": env.kind, "command_id": env.commandId,
      "project_id": env.projectId, "ok": false, "verdict": "invalid",
      "code": $fecValidationFailed, "message": result.message
    }
    annotateSpend(result.report, 0, 0, false)
    return
  if env.kind notin ValidCommandKinds:
    result.ok = false
    result.command = env.kind
    result.projectId = env.projectId
    result.verdict = "unsupported_command"
    result.message = "unsupported command: " & env.kind
    result.report = %*{
      "schema": CommandSchema, "command": env.kind, "command_id": env.commandId,
      "project_id": env.projectId, "ok": false, "verdict": "unsupported_command",
      "code": $fecValidationFailed, "message": result.message
    }
    annotateSpend(result.report, 0, 0, false)
    return

  var normEnv = env
  if normEnv.schema.len == 0:
    normEnv.schema = CommandEnvelopeSchema
  if normEnv.payload.isNil or normEnv.payload.kind != JObject:
    normEnv.payload = newJObject()

  var claimed: CommandRecord
  try:
    claimed = store.beginCommand(normEnv)
  except FactoryError as e:
    result.ok = false
    result.command = normEnv.kind
    result.projectId = normEnv.projectId
    result.verdict = "command_conflict"
    result.message = e.msg
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = %*{
      "schema": CommandSchema, "command": normEnv.kind,
      "command_id": normEnv.commandId, "project_id": normEnv.projectId,
      "ok": false, "verdict": "command_conflict", "code": $e.code,
      "message": e.msg
    }
    annotateSpend(result.report, 0, 0, false)
    return

  case claimed.phase
  of cpDone:
    return reportFromStoredReceipt(store, claimed.body)
  of cpActive:
    result.ok = false
    result.command = normEnv.kind
    result.projectId = normEnv.projectId
    result.verdict = "command_active"
    result.message = "command_id already active or outcome unknown: " & normEnv.commandId
    result.providerCallsThisCommand = 0
    result.apiCallsThisCommand = 0
    result.report = claimed.body.copy()
    result.report["ok"] = %false
    result.report["verdict"] = %"command_active"
    result.report["message"] = %result.message
    annotateSpend(result.report, 0, 0, true)
    return
  of cpFresh, cpAbsent:
    discard

  try:
    result = executeCommandWork(store, normEnv, baseReq, onAdmitted)
    store.finishCommand(normEnv, result.report)
  except CatchableError as e:
    let errReceipt = %*{
      "schema": CommandSchema,
      "command": normEnv.kind,
      "command_id": normEnv.commandId,
      "project_id": normEnv.projectId,
      "ok": false,
      "verdict": "command_failed",
      "code": (if e of FactoryError: $((ref FactoryError)(e).code) else: "command_failed"),
      "message": e.msg
    }
    annotateSpend(errReceipt, 0, 0, false)
    try: store.finishCommand(normEnv, errReceipt)
    except CatchableError: discard
    raise

proc coerceCommandEnvelopeSchema(raw: string): string =
  ## Studio historically emitted nimfactory.command/0.2; service codec is
  ## nimfactory.command-envelope/0.2. Rewrite known aliases; leave unknowns.
  let s = raw.strip()
  if s.len == 0 or s == "nimfactory.command/0.2" or s == "nimfactory.command/0.1":
    return CommandEnvelopeSchema
  s

proc normalizeToCommandEnvelope*(body: JsonNode; defaultProjectId = ""): CommandEnvelope =
  ## Normalizes either strict nimfactory.command-envelope/0.2 or legacy Studio JSON.
  if body.isNil or body.kind != JObject:
    raise newFactoryError(fecValidationFailed, "command body must be JSON object", phase = "ports")
  if body.hasKey("kind") and not body.hasKey("command"):
    var obj = body.copy()
    obj["schema"] = %coerceCommandEnvelopeSchema(obj{"schema"}.getStr(""))
    if (not obj.hasKey("project_id") or obj{"project_id"}.getStr("").len == 0) and defaultProjectId.len > 0:
      obj["project_id"] = %defaultProjectId
    return commandEnvelopeFromJson(obj)

  let cmdKind =
    if body.hasKey("kind") and body{"kind"}.getStr("").len > 0: body{"kind"}.getStr("")
    else: body{"command"}.getStr("")
  let pid =
    if body{"project_id"}.getStr("").len > 0: body{"project_id"}.getStr("")
    else: defaultProjectId
  var payload =
    if body.hasKey("payload") and body["payload"].kind == JObject: body["payload"].copy()
    else: newJObject()
  const EnvelopeTopKeys = [
    "schema", "command_id", "kind", "command", "project_id",
    "expected_plan_version", "payload"
  ]
  for k, v in body.pairs:
    if k notin EnvelopeTopKeys and not payload.hasKey(k):
      payload[k] = v.copy()
  var norm = %*{
    "schema": coerceCommandEnvelopeSchema(body{"schema"}.getStr("")),
    "command_id": body{"command_id"}.getStr(""),
    "kind": cmdKind,
    "project_id": pid,
    "payload": payload
  }
  if body.hasKey("expected_plan_version"):
    norm["expected_plan_version"] = body["expected_plan_version"]
  commandEnvelopeFromJson(norm)

proc parseStudioCommand*(body: JsonNode; base: ProjectRequest): ProjectRequest =
  let env = normalizeToCommandEnvelope(body, base.projectId)
  applyEnvelopePayload(env, base)
