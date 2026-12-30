## Project mission document persisted in SqliteRunStore.state_json.

import std/[json, strutils, tables]
import ../contracts/[pricing, planning, agent_skills]

type
  StepStatus* = enum
    ssPending = "pending"
    ssRunning = "running"
    ssInterrupted = "interrupted"
    ssDone = "done"
    ssBlocked = "blocked"

  UsageRollup* = object
    promptTokens*: int
    completionTokens*: int
    cachedTokens*: int
    reasoningTokens*: int
    calls*: int
    estimatedUsd*: float
    costMicroUsd*: int64
    costKnown*: bool
    accountingKind*: string
    provider*: string
    model*: string

  ConfirmRecord* = object
    commandId*: string
    requestId*: string
    stepId*: string
    toolName*: string
    approved*: bool
    reason*: string
    respondedAt*: string
    planVersion*: int

  HumanGateRecord* = object
    ## Provenance of a Studio/CLI human gate decision (approve_step / reject_step).
    commandId*: string
    gateId*: string
    stepId*: string
    approved*: bool
    reason*: string
    respondedAt*: string
    planVersion*: int
    source*: string             ## "studio" | "cli" | "api" | opaque

  ProjectStep* = object
    id*: string
    title*: string
    dependsOn*: seq[string]
    status*: StepStatus
    mandateKey*: string
    assignedRole*: string
    assignedTo*: string
    groupPath*: seq[string]      ## hierarchical functional grouping, leaves execute in DAG
    targetFiles*: seq[string]    ## explicit task-local write scope, not obligations
    taskGoal*: string            ## task-local goal in addition to mission goal
    executionMode*: string       ## json_patch | tooled | deterministic_verify
    agentProfile*: JsonNode      ## optional restrictive native-agent profile
    criteria*: seq[string]       ## acceptance checks attached to the step
    result*: JsonNode

  PlanVersion* = object
    version*: int
    summary*: string
    hypothesis*: string
    steps*: seq[ProjectStep]
    raw*: JsonNode

  ProjectDoc* = object
    kind*: string
    projectId*: string
    cwd*: string
    objective*: string
    refinements*: seq[string]
    planVersions*: seq[PlanVersion]
    currentPlanVersion*: int
    steps*: seq[ProjectStep]
    mandates*: JsonNode          ## key -> mandate object
    usageByRole*: Table[string, UsageRollup]
    usageByTask*: Table[string, Table[string, UsageRollup]] ## task_id → role → rollup
    worktree*: string
    acceptedTreeRef*: string     ## absolute path of last accepted tree snapshot
    acceptedTreeHash*: string
    acceptedStepId*: string
    lastVerdict*: string
    lastDiff*: string
    blockedReason*: string
    nextAction*: string
    paused*: bool
    pauseRequested*: bool
    aborted*: bool
    abortReason*: string
    finalTree*: string
    mandatoryCheckIds*: seq[string]
    objectiveContract*: ObjectiveContract ## structured mission acceptance (plan-time)
    objectiveAmendments*: seq[JsonNode] ## host-accepted amendment receipts; not model plan data
    confirmations*: seq[ConfirmRecord]
    pendingConfirmations*: seq[JsonNode]
    humanGates*: seq[HumanGateRecord]
    pendingHumanGates*: seq[JsonNode]
    revisePlanPending*: bool     ## implementer signaled a plan prerequisite
    revisePlanReason*: string
    revisePlanStepId*: string
    revisePlanAtVersion*: int    ## plan version that blocked
    recoveryExhausted*: bool     ## one recovery turn used; must change decision
    recoveryExhaustedStepId*: string
    recoveryExhaustedReason*: string
    recoveryExhaustedFingerprint*: string
    reflectionAttempts*: int
    identicalReviseCount*: int
    lastRevisionFingerprint*: string
    reflectionPolicy*: ReflectionPolicy
    typedRecipe*: JsonNode           ## nimfactory.typed-recipe/0.1 when loaded
    qualifiedExecution*: JsonNode    ## last QualifiedExecution projection
    tooledCandidate*: JsonNode       ## M10 Lot B: durable candidate identity for resume/reconcile
    candidateHistory*: JsonNode      ## durable observations, independent of plan and accepted tip
    localDelivery*: JsonNode         ## M10 Lot D: inspect/preview/accept/deliver seal
    verifierRepair*: JsonNode       ## Host-only durable single-cycle claim, never model input.
    deliveryEffect*: JsonNode        ## durable pre-effect journal, independent of the seal
    catalogMemory*: JsonNode         ## M10 Lot D: facts / conventions / promotions
    deliveryPolicy*: string          ## M11 §2.3: build_and_verify | deliver_local_on_success
    deliveryBaseRef*: string         ## initial pre-effect snapshot for cumulative delivery
    deliveryBaseHash*: string
    workflowDraft*: JsonNode         ## M11 §6.1: composer draft (nodes/edges/validation)

type DeliveryEffectJournal* = ref object
  effectId*: string
  record*: JsonNode
  persist*: proc(record: JsonNode) {.closure.}

proc deliveryEffectPending*(record: JsonNode): bool =
  ## Unknown or malformed non-empty journals fail closed.
  if record.isNil or record.kind == JNull: return false
  if record.kind != JObject: return true
  record{"schema"}.getStr != "nimfactory.delivery-effect/0.1" or
    record{"effect_id"}.getStr.len == 0 or
    record{"phase"}.getStr notin ["completed", "compensated", "reconciled_preimage",
      "reconciled_commit", "reconciled_delta"]

proc deliveryRecoveryRequired*(doc: ProjectDoc): bool =
  deliveryEffectPending(doc.deliveryEffect)

proc checkpointDeliveryEffect*(journal: DeliveryEffectJournal; record: JsonNode) =
  if journal.isNil: return
  var next = record.copy()
  next["schema"] = %"nimfactory.delivery-effect/0.1"
  next["effect_id"] = %journal.effectId
  if journal.persist.isNil:
    raise newException(IOError, "delivery journal has no durable writer")
  journal.persist(next)
  journal.record = next

proc finishDeliveryEffect*(doc: var ProjectDoc; journal: DeliveryEffectJournal;
                           completed: bool) =
  ## Completion is saved together with the final project receipt by the caller.
  ## Never independently clear the durable hold before that transaction.
  if journal.isNil or journal.record.isNil: return
  doc.deliveryEffect = journal.record.copy()
  if completed:
    doc.deliveryEffect["phase"] = %"completed"

proc rememberCandidate*(doc: var ProjectDoc; observation: JsonNode) =
  if observation.isNil or observation.kind != JObject: return
  let root = observation{"candidate_root"}.getStr
  if root.len == 0: return
  let key = root & ":" & observation{"candidate_tree_hash"}.getStr
  if doc.candidateHistory.isNil or doc.candidateHistory.kind != JObject:
    doc.candidateHistory = newJObject()
  doc.candidateHistory[key] = observation.copy()

proc rememberAcceptedCandidate*(doc: var ProjectDoc) =
  if doc.acceptedTreeRef.len == 0 or doc.acceptedTreeHash.len == 0: return
  doc.rememberCandidate(%*{
    "candidate_root": doc.acceptedTreeRef,
    "candidate_tree_hash": doc.acceptedTreeHash,
    "step_id": doc.acceptedStepId,
    "plan_version": doc.currentPlanVersion,
    "observation": "historically_accepted"
  })

proc defaultReflectionPolicy*(): ReflectionPolicy =
  ReflectionPolicy(
    maxIdenticalRevises: 1,
    maxAttempts: 3,
    onExhausted: reaBlock
  )

proc ensureReflectionPolicy*(p: ReflectionPolicy): ReflectionPolicy =
  result = p
  if result.maxIdenticalRevises < 1:
    result.maxIdenticalRevises = 1
  if result.maxAttempts < 1:
    result.maxAttempts = 3

proc projectRunId*(projectId: string): string =
  "project:" & projectId

proc emptyUsage*(): UsageRollup =
  UsageRollup(
    promptTokens: 0,
    completionTokens: 0,
    cachedTokens: 0,
    reasoningTokens: 0,
    calls: 0,
    estimatedUsd: 0.0,
    costMicroUsd: 0'i64,
    costKnown: true,
    accountingKind: "reported",
    provider: "",
    model: ""
  )

proc estimateUsd*(prompt, completion: int; model = ""; provider = ""): float =
  let effModel = if model.len > 0: model else: "gpt-4o-mini"
  let est = estimateCostMicroUsd(provider, effModel, prompt, completion)
  if est.known:
    float(est.microUsd) / float(MicroUsdPerUsd)
  else:
    0.0

proc addUsage*(u: var UsageRollup; prompt, completion: int; model: string;
               provider = ""; cachedTokens = 0; costKnown = true;
               reasoningTokens = 0) =
  u.promptTokens += prompt
  u.completionTokens += completion
  u.cachedTokens += max(0, cachedTokens)
  u.reasoningTokens += max(0, reasoningTokens)
  u.calls += 1
  if model.len > 0:
    u.model = model
  if provider.len > 0:
    if u.provider.len == 0:
      u.provider = provider
    elif u.provider != provider:
      u.provider = "mixed"
  let effModel = if model.len > 0: model elif u.model.len > 0: u.model else: "gpt-4o-mini"
  let est = estimateCostMicroUsd(provider, effModel, prompt, completion, cachedTokens)
  if u.accountingKind == "unknown":
    u.costKnown = false
  elif costKnown and est.known:
    if u.calls == 1:
      u.costKnown = true
      u.accountingKind = est.accountingKind
    elif u.accountingKind != "unknown" and est.accountingKind == "estimated":
      u.accountingKind = "estimated"
    u.costMicroUsd += est.microUsd
    u.estimatedUsd = float(u.costMicroUsd) / float(MicroUsdPerUsd)
  else:
    u.costKnown = false
    u.accountingKind = "unknown"

proc addUsageReceipt*(u: var UsageRollup; prompt, completion: int;
                      model, provider, costMicroUsd: string;
                      costKnown: bool; accountingKind: string;
                      cachedTokens = 0; reasoningTokens = 0) =
  ## Accumulate the broker's exact receipt. The projection must not price a
  ## model again: an identical model ID can cost differently on another host.
  u.promptTokens += max(0, prompt)
  u.completionTokens += max(0, completion)
  u.cachedTokens += max(0, cachedTokens)
  u.reasoningTokens += max(0, reasoningTokens)
  inc u.calls
  if model.len > 0: u.model = model
  if provider.len > 0:
    if u.provider.len == 0: u.provider = provider
    elif u.provider != provider: u.provider = "mixed"
  var amount = 0'i64
  var valid = costKnown and accountingKind in ["reported", "estimated"] and
    costMicroUsd.len > 0 and costMicroUsd.allCharsInSet({'0'..'9'})
  if valid:
    try: amount = parseBiggestInt(costMicroUsd).int64
    except ValueError: valid = false
  if not valid or amount > high(int64) - u.costMicroUsd:
    u.costKnown = false
    u.accountingKind = "unknown"
    return
  u.costMicroUsd += amount
  u.estimatedUsd = float(u.costMicroUsd) / float(MicroUsdPerUsd)
  # A later known receipt cannot settle an earlier unknown provider outcome.
  if u.accountingKind == "unknown":
    u.costKnown = false
  elif accountingKind == "estimated":
    u.accountingKind = "estimated"

proc stepStatusFromStr*(s: string): StepStatus =
  case s
  of "running": ssRunning
  of "interrupted": ssInterrupted
  of "done": ssDone
  of "blocked": ssBlocked
  else: ssPending

proc `$`*(s: StepStatus): string =
  case s
  of ssPending: "pending"
  of ssRunning: "running"
  of ssInterrupted: "interrupted"
  of ssDone: "done"
  of ssBlocked: "blocked"

proc usageToJson*(u: UsageRollup): JsonNode =
  let costStr =
    if u.calls > 0 and not u.costKnown: "unknown"
    else: $u.costMicroUsd
  let acctKind =
    if u.accountingKind.len > 0: u.accountingKind
    elif u.calls == 0: "reported"
    elif u.costKnown: "estimated"
    else: "unknown"
  result = %*{
    "prompt_tokens": u.promptTokens,
    "completion_tokens": u.completionTokens,
    "cached_tokens": u.cachedTokens,
    "reasoning_tokens": u.reasoningTokens,
    "total_tokens": u.promptTokens + u.completionTokens,
    "calls": u.calls,
    "estimated_usd": u.estimatedUsd,
    "cost_microusd": costStr,
    "known_subtotal_microusd": $u.costMicroUsd,
    "accounting_kind": acctKind,
    "model": u.model
  }
  if u.provider.len > 0:
    result["provider"] = %u.provider

proc usageFromJson*(j: JsonNode): UsageRollup =
  if j.isNil or j.kind != JObject:
    return emptyUsage()
  result.promptTokens = j{"prompt_tokens"}.getInt
  result.completionTokens = j{"completion_tokens"}.getInt
  result.cachedTokens = j{"cached_tokens"}.getInt
  result.reasoningTokens = j{"reasoning_tokens"}.getInt
  result.calls = j{"calls"}.getInt
  result.estimatedUsd = j{"estimated_usd"}.getFloat
  result.model = j{"model"}.getStr
  result.provider = j{"provider"}.getStr
  result.accountingKind = j{"accounting_kind"}.getStr
  let microNode = j{"cost_microusd"}
  if microNode != nil:
    if microNode.kind == JInt:
      result.costMicroUsd = microNode.getBiggestInt().int64
      result.costKnown = true
    elif microNode.kind == JString:
      let s = microNode.getStr().strip()
      if s == "unknown":
        result.costKnown = false
        if result.accountingKind.len == 0:
          result.accountingKind = "unknown"
      elif s.len > 0:
        try:
          result.costMicroUsd = parseBiggestInt(s).int64
          result.costKnown = true
        except ValueError:
          result.costKnown = false
  else:
    result.costMicroUsd = int64(result.estimatedUsd * float(MicroUsdPerUsd) + 0.5)
    result.costKnown = result.calls == 0 or result.accountingKind != "unknown"
  # Preserve the integer subtotal through pause/resume even when the total
  # remains unknown. Never reconstruct new receipts from the float display.
  let subtotalNode = j{"known_subtotal_microusd"}
  if not subtotalNode.isNil:
    let raw = if subtotalNode.kind == JString: subtotalNode.getStr else: ""
    var valid = raw.len > 0 and raw.allCharsInSet({'0'..'9'})
    var subtotal = 0'i64
    if valid:
      try: subtotal = parseBiggestInt(raw).int64
      except ValueError: valid = false
    if valid and (not result.costKnown or subtotal == result.costMicroUsd):
      result.costMicroUsd = subtotal
      result.estimatedUsd = float(subtotal) / float(MicroUsdPerUsd)
    else:
      result.costKnown = false
      result.accountingKind = "unknown"
  if result.accountingKind.len == 0:
    result.accountingKind =
      if result.calls == 0: "reported"
      elif result.costKnown: "estimated"
      else: "unknown"

proc confirmRecordToJson*(c: ConfirmRecord): JsonNode =
  %*{
    "command_id": c.commandId,
    "request_id": c.requestId,
    "step_id": c.stepId,
    "tool_name": c.toolName,
    "approved": c.approved,
    "reason": c.reason,
    "responded_at": c.respondedAt,
    "plan_version": c.planVersion
  }

proc confirmRecordFromJson*(j: JsonNode): ConfirmRecord =
  if j.isNil or j.kind != JObject:
    return
  result.commandId = j{"command_id"}.getStr("")
  result.requestId = j{"request_id"}.getStr("")
  result.stepId = j{"step_id"}.getStr("")
  result.toolName = j{"tool_name"}.getStr("")
  result.approved = j{"approved"}.getBool(false)
  result.reason = j{"reason"}.getStr("")
  result.respondedAt = j{"responded_at"}.getStr("")
  result.planVersion = j{"plan_version"}.getInt(0)

proc humanGateRecordToJson*(c: HumanGateRecord): JsonNode =
  %*{
    "command_id": c.commandId,
    "gate_id": c.gateId,
    "step_id": c.stepId,
    "approved": c.approved,
    "reason": c.reason,
    "responded_at": c.respondedAt,
    "plan_version": c.planVersion,
    "source": c.source
  }

proc humanGateRecordFromJson*(j: JsonNode): HumanGateRecord =
  if j.isNil or j.kind != JObject:
    return
  result.commandId = j{"command_id"}.getStr("")
  result.gateId = j{"gate_id"}.getStr("")
  result.stepId = j{"step_id"}.getStr("")
  result.approved = j{"approved"}.getBool(false)
  result.reason = j{"reason"}.getStr("")
  result.respondedAt = j{"responded_at"}.getStr("")
  result.planVersion = j{"plan_version"}.getInt(0)
  result.source = j{"source"}.getStr("")

proc stepToJson*(s: ProjectStep): JsonNode =
  var deps = newJArray()
  for d in s.dependsOn: deps.add(%d)
  var crit = newJArray()
  for c in s.criteria: crit.add(%c)
  result = %*{
    "id": s.id,
    "title": s.title,
    "depends_on": deps,
    "status": $s.status,
    "mandate_key": s.mandateKey,
    "criteria": crit,
    "result": if s.result.isNil: newJObject() else: s.result
  }
  if s.groupPath.len > 0: result["group_path"] = %s.groupPath
  if s.targetFiles.len > 0: result["target_files"] = %s.targetFiles
  if s.taskGoal.len > 0: result["task_goal"] = %s.taskGoal
  if s.executionMode.len > 0: result["execution_mode"] = %s.executionMode
  if s.agentProfile != nil: result["agent_profile"] = s.agentProfile
  if s.assignedRole.len > 0:
    result["assigned_role"] = %s.assignedRole
  if s.assignedTo.len > 0:
    result["assigned_to"] = %s.assignedTo

proc stepFromJson*(j: JsonNode): ProjectStep =
  result.id = j{"id"}.getStr
  result.title = j{"title"}.getStr
  result.status = stepStatusFromStr(j{"status"}.getStr("pending"))
  result.mandateKey = j{"mandate_key"}.getStr
  result.assignedRole = j{"assigned_role"}.getStr
  result.assignedTo = j{"assigned_to"}.getStr
  result.taskGoal = j{"task_goal"}.getStr
  result.executionMode = j{"execution_mode"}.getStr
  result.agentProfile = j{"agent_profile"}
  for n in j{"group_path"}.getElems: result.groupPath.add(n.getStr)
  for n in j{"target_files"}.getElems: result.targetFiles.add(n.getStr)
  result.result = j{"result"}
  if result.result.isNil: result.result = newJObject()
  result.dependsOn = @[]
  let deps = j{"depends_on"}
  if deps != nil and deps.kind == JArray:
    for d in deps: result.dependsOn.add(d.getStr)
  result.criteria = @[]
  let crit = j{"criteria"}
  if crit != nil and crit.kind == JArray:
    for c in crit: result.criteria.add(c.getStr)
  # Planner postconditions map onto step criteria when criteria omitted.
  if result.criteria.len == 0:
    let post = j{"postconditions"}
    if post != nil and post.kind == JArray:
      for c in post: result.criteria.add(c.getStr)

proc planToJson*(p: PlanVersion): JsonNode =
  var steps = newJArray()
  for s in p.steps: steps.add(stepToJson(s))
  %*{
    "version": p.version,
    "summary": p.summary,
    "hypothesis": p.hypothesis,
    "steps": steps,
    "raw": if p.raw.isNil: newJObject() else: p.raw
  }

proc planFromJson*(j: JsonNode): PlanVersion =
  result.version = j{"version"}.getInt
  result.summary = j{"summary"}.getStr
  result.hypothesis = j{"hypothesis"}.getStr
  result.raw = j{"raw"}
  if result.raw.isNil: result.raw = newJObject()
  result.steps = @[]
  let steps = j{"steps"}
  if steps != nil and steps.kind == JArray:
    for s in steps: result.steps.add(stepFromJson(s))

proc docToJson*(d: ProjectDoc): JsonNode =
  var plans = newJArray()
  for p in d.planVersions: plans.add(planToJson(p))
  var steps = newJArray()
  for s in d.steps: steps.add(stepToJson(s))
  var refinements = newJArray()
  for r in d.refinements: refinements.add(%r)
  var usage = newJObject()
  for k, v in d.usageByRole: usage[k] = usageToJson(v)
  var usageTask = newJObject()
  for taskId, roles in d.usageByTask:
    var roleObj = newJObject()
    for role, roll in roles:
      roleObj[role] = usageToJson(roll)
    usageTask[taskId] = roleObj
  var confs = newJArray()
  for c in d.confirmations: confs.add(confirmRecordToJson(c))
  var pendConfs = newJArray()
  for pc in d.pendingConfirmations: pendConfs.add(pc)
  var hGates = newJArray()
  for hg in d.humanGates: hGates.add(humanGateRecordToJson(hg))
  var pendHGates = newJArray()
  for ph in d.pendingHumanGates: pendHGates.add(ph)
  result = %*{
    "kind": d.kind,
    "project_id": d.projectId,
    "cwd": d.cwd,
    "objective": d.objective,
    "refinements": refinements,
    "plan_versions": plans,
    "current_plan_version": d.currentPlanVersion,
    "steps": steps,
    "mandates": if d.mandates.isNil: newJObject() else: d.mandates,
    "usage_by_role": usage,
    "usage_by_task": usageTask,
    "worktree": d.worktree,
    "accepted_tree_ref": d.acceptedTreeRef,
    "accepted_tree_hash": d.acceptedTreeHash,
    "accepted_step_id": d.acceptedStepId,
    "last_verdict": d.lastVerdict,
    "last_diff": d.lastDiff,
    "blocked_reason": d.blockedReason,
    "next_action": d.nextAction,
    "paused": d.paused,
    "pause_requested": d.pauseRequested,
    "aborted": d.aborted,
    "abort_reason": d.abortReason,
    "confirmations": confs,
    "pending_confirmations": pendConfs,
    "human_gates": hGates,
    "pending_human_gates": pendHGates,
    "revise_plan_pending": d.revisePlanPending,
    "revise_plan_reason": d.revisePlanReason,
    "revise_plan_step_id": d.revisePlanStepId,
    "revise_plan_at_version": d.revisePlanAtVersion,
    "recovery_exhausted": d.recoveryExhausted,
    "recovery_exhausted_step_id": d.recoveryExhaustedStepId,
    "recovery_exhausted_reason": d.recoveryExhaustedReason,
    "recovery_exhausted_fingerprint": d.recoveryExhaustedFingerprint,
    "reflection_attempts": d.reflectionAttempts,
    "identical_revise_count": d.identicalReviseCount,
    "last_revision_fingerprint": d.lastRevisionFingerprint,
    "reflection_policy": reflectionPolicyToJson(ensureReflectionPolicy(d.reflectionPolicy))
  }
  if d.finalTree.len > 0:
    result["final_tree"] = %d.finalTree
  if d.mandatoryCheckIds.len > 0:
    result["mandatory_check_ids"] = %d.mandatoryCheckIds
  if hasObjectiveContract(d.objectiveContract):
    result["objective_contract"] = objectiveContractToJson(d.objectiveContract)
  if d.objectiveAmendments.len > 0:
    result["objective_amendments"] = %d.objectiveAmendments
  if not d.typedRecipe.isNil and d.typedRecipe.kind == JObject:
    result["typed_recipe"] = d.typedRecipe
  if not d.qualifiedExecution.isNil and d.qualifiedExecution.kind == JObject:
    result["qualified_execution"] = d.qualifiedExecution
  if not d.tooledCandidate.isNil and d.tooledCandidate.kind == JObject:
    result["tooled_candidate"] = d.tooledCandidate
  if not d.candidateHistory.isNil and d.candidateHistory.kind == JObject:
    result["candidate_history"] = d.candidateHistory
  if not d.localDelivery.isNil and d.localDelivery.kind == JObject:
    result["local_delivery"] = d.localDelivery
  if not d.verifierRepair.isNil and d.verifierRepair.kind != JNull:
    result["verifier_repair"] = d.verifierRepair
  if not d.deliveryEffect.isNil and d.deliveryEffect.kind != JNull:
    result["delivery_effect"] = d.deliveryEffect
  if not d.catalogMemory.isNil and d.catalogMemory.kind == JObject:
    result["catalog_memory"] = d.catalogMemory
  if not d.workflowDraft.isNil and d.workflowDraft.kind == JObject:
    result["workflow_draft"] = d.workflowDraft
  let pol =
    if d.deliveryPolicy.len > 0: d.deliveryPolicy else: "build_and_verify"
  result["delivery_policy"] = %pol
  if d.deliveryBaseRef.len > 0:
    result["delivery_base_ref"] = %d.deliveryBaseRef
    result["delivery_base_hash"] = %d.deliveryBaseHash

proc docFromJson*(j: JsonNode): ProjectDoc =
  result.kind = j{"kind"}.getStr("project_mission")
  result.projectId = j{"project_id"}.getStr
  result.cwd = j{"cwd"}.getStr
  result.objective = j{"objective"}.getStr
  result.currentPlanVersion = j{"current_plan_version"}.getInt
  result.worktree = j{"worktree"}.getStr
  result.acceptedTreeRef = j{"accepted_tree_ref"}.getStr
  result.acceptedTreeHash = j{"accepted_tree_hash"}.getStr
  result.acceptedStepId = j{"accepted_step_id"}.getStr
  result.lastVerdict = j{"last_verdict"}.getStr
  result.lastDiff = j{"last_diff"}.getStr
  result.blockedReason = j{"blocked_reason"}.getStr
  result.nextAction = j{"next_action"}.getStr
  result.paused = j{"paused"}.getBool(false)
  result.pauseRequested = j{"pause_requested"}.getBool(false)
  result.aborted = j{"aborted"}.getBool(false)
  result.abortReason = j{"abort_reason"}.getStr("")
  result.finalTree = j{"final_tree"}.getStr("")
  result.mandatoryCheckIds = @[]
  let mcNode = j{"mandatory_check_ids"}
  if mcNode != nil and mcNode.kind == JArray:
    for item in mcNode:
      if item.kind == JString and item.getStr("").len > 0:
        result.mandatoryCheckIds.add(item.getStr())
  result.objectiveContract = ObjectiveContract()
  let ocNode = j{"objective_contract"}
  if ocNode != nil and ocNode.kind == JObject:
    try:
      result.objectiveContract = objectiveContractFromJson(ocNode)
      if result.mandatoryCheckIds.len == 0:
        result.mandatoryCheckIds = result.objectiveContract.checks
    except CatchableError:
      result.objectiveContract = ObjectiveContract()
  result.objectiveAmendments = @[]
  let amendments = j{"objective_amendments"}
  if not amendments.isNil and amendments.kind == JArray:
    for amendment in amendments:
      result.objectiveAmendments.add(amendment.copy())
  result.confirmations = @[]
  let confsNode = j{"confirmations"}
  if confsNode != nil and confsNode.kind == JArray:
    for c in confsNode: result.confirmations.add(confirmRecordFromJson(c))
  result.pendingConfirmations = @[]
  let pendNode = j{"pending_confirmations"}
  if pendNode != nil and pendNode.kind == JArray:
    for pc in pendNode: result.pendingConfirmations.add(pc)
  result.humanGates = @[]
  let hgNode = j{"human_gates"}
  if hgNode != nil and hgNode.kind == JArray:
    for c in hgNode: result.humanGates.add(humanGateRecordFromJson(c))
  result.pendingHumanGates = @[]
  let phgNode = j{"pending_human_gates"}
  if phgNode != nil and phgNode.kind == JArray:
    for pc in phgNode: result.pendingHumanGates.add(pc)
  result.revisePlanPending = j{"revise_plan_pending"}.getBool(false)
  result.revisePlanReason = j{"revise_plan_reason"}.getStr
  result.revisePlanStepId = j{"revise_plan_step_id"}.getStr
  result.revisePlanAtVersion = j{"revise_plan_at_version"}.getInt
  result.recoveryExhausted = j{"recovery_exhausted"}.getBool(false)
  result.recoveryExhaustedStepId = j{"recovery_exhausted_step_id"}.getStr
  result.recoveryExhaustedReason = j{"recovery_exhausted_reason"}.getStr
  result.recoveryExhaustedFingerprint = j{"recovery_exhausted_fingerprint"}.getStr
  result.reflectionAttempts = j{"reflection_attempts"}.getInt(0)
  result.identicalReviseCount = j{"identical_revise_count"}.getInt(0)
  result.lastRevisionFingerprint = j{"last_revision_fingerprint"}.getStr("")
  let polNode = j{"reflection_policy"}
  if not polNode.isNil and polNode.kind == JObject:
    try:
      result.reflectionPolicy = ensureReflectionPolicy(reflectionPolicyFromJson(polNode))
    except CatchableError:
      result.reflectionPolicy = defaultReflectionPolicy()
  else:
    result.reflectionPolicy = defaultReflectionPolicy()
  result.mandates = j{"mandates"}
  if result.mandates.isNil: result.mandates = newJObject()
  result.refinements = @[]
  let refs = j{"refinements"}
  if refs != nil and refs.kind == JArray:
    for r in refs: result.refinements.add(r.getStr)
  result.planVersions = @[]
  let plans = j{"plan_versions"}
  if plans != nil and plans.kind == JArray:
    for p in plans: result.planVersions.add(planFromJson(p))
  result.steps = @[]
  let steps = j{"steps"}
  if steps != nil and steps.kind == JArray:
    for s in steps: result.steps.add(stepFromJson(s))
  result.usageByRole = initTable[string, UsageRollup]()
  let usage = j{"usage_by_role"}
  if usage != nil and usage.kind == JObject:
    for k, v in usage.pairs:
      result.usageByRole[k] = usageFromJson(v)
  result.usageByTask = initTable[string, Table[string, UsageRollup]]()
  let usageTask = j{"usage_by_task"}
  if usageTask != nil and usageTask.kind == JObject:
    for taskId, rolesNode in usageTask.pairs:
      if rolesNode.isNil or rolesNode.kind != JObject:
        continue
      var roles = initTable[string, UsageRollup]()
      for role, rollNode in rolesNode.pairs:
        if role == "_total":
          continue
        roles[role] = usageFromJson(rollNode)
      result.usageByTask[taskId] = roles
  let tr = j{"typed_recipe"}
  if tr != nil and tr.kind == JObject:
    result.typedRecipe = tr
  let qe = j{"qualified_execution"}
  if qe != nil and qe.kind == JObject:
    result.qualifiedExecution = qe
  let tc = j{"tooled_candidate"}
  if tc != nil and tc.kind == JObject:
    result.tooledCandidate = tc
  let ch = j{"candidate_history"}
  if ch != nil and ch.kind == JObject:
    result.candidateHistory = ch
  let ld = j{"local_delivery"}
  if ld != nil and ld.kind == JObject:
    result.localDelivery = ld
  let vr = j{"verifier_repair"}
  if not vr.isNil and vr.kind != JNull:
    result.verifierRepair = vr
  let de = j{"delivery_effect"}
  if not de.isNil and de.kind != JNull:
    result.deliveryEffect = de
  let cm = j{"catalog_memory"}
  if cm != nil and cm.kind == JObject:
    result.catalogMemory = cm
  let wd = j{"workflow_draft"}
  if wd != nil and wd.kind == JObject:
    result.workflowDraft = wd
  result.deliveryBaseRef = j{"delivery_base_ref"}.getStr
  result.deliveryBaseHash = j{"delivery_base_hash"}.getStr
  result.deliveryPolicy = j{"delivery_policy"}.getStr("build_and_verify")
  if result.deliveryPolicy.len == 0:
    result.deliveryPolicy = "build_and_verify"

proc currentPlan*(d: ProjectDoc): PlanVersion =
  for p in d.planVersions:
    if p.version == d.currentPlanVersion:
      return p
  if d.planVersions.len > 0:
    return d.planVersions[^1]
  PlanVersion(version: 0)

proc optionalFraming*(d: ProjectDoc): JsonNode =
  ## Questions belong to the active plan, never to the blocking typed recipe.
  let plan = currentPlan(d)
  result = newJArray()
  let questions = plan.raw{"optional_questions"}
  if questions != nil and questions.kind == JArray:
    return questions.copy()
  let legacy = plan.raw{"optional_question"}.getStr.strip()
  if legacy.len > 0:
    result.add(%*{"id": "legacy", "question": legacy,
      "assumption": plan.hypothesis})

proc validateAgentProfile*(profile: JsonNode): string =
  if profile.isNil: return ""
  if profile.kind != JObject: return "agent_profile must be an object"
  for k, value in profile:
    case k
    of "max_iterations":
      if value.kind != JInt or value.getInt notin 1..16:
        return "agent_profile.max_iterations must be 1..16"
    of "max_tool_calls":
      if value.kind != JInt or value.getInt notin 1..128:
        return "agent_profile.max_tool_calls must be 1..128"
    of "max_output_tokens":
      if value.kind != JInt or value.getInt notin 256..32768:
        return "agent_profile.max_output_tokens must be 256..32768"
    of "allow_shell":
      if value.kind != JBool: return "agent_profile.allow_shell must be boolean"
    of "skills", "required_skills":
      if value.kind != JArray or value.len > 8:
        return "agent_profile." & k & " must contain at most 8 skill names"
      for item in value:
        if item.kind != JString or not validSkillName(item.getStr):
          return "agent_profile." & k & " contains an invalid skill name"
    else: return "unknown agent_profile field: " & k
  ""

proc isDeterministicVerification*(step: ProjectStep): bool =
  step.executionMode == "deterministic_verify"

proc stepUsesNativeCoder*(step: ProjectStep; mandate: JsonNode; coderMode: string): bool =
  ## One route policy for sizing, reconciliation, and actual dispatch.
  if isDeterministicVerification(step): return false
  let mode = coderMode.strip().toLowerAscii()
  if mode == "json_patch": return false
  if mode == "tooled": return true
  if step.executionMode == "tooled": return true
  if step.executionMode == "json_patch": return false
  if not mandate.isNil and mandate.kind == JObject:
    let em = mandate{"execution_mode"}.getStr(
      mandate{"coder_mode"}.getStr("")).strip().toLowerAscii()
    if em == "tooled": return true
    if em == "json_patch": return false
  mode == "adaptive" or step.assignedRole.strip().toLowerAscii() in ["coder", "implementer_tooled", "agent", "tooled"]

proc pendingDeterministicVerification*(doc: ProjectDoc): bool =
  for step in doc.steps:
    if isDeterministicVerification(step) and step.status != ssDone: return true

proc activeCheckRecovery*(doc: ProjectDoc): JsonNode =
  for step in doc.steps:
    let recovery = step.result{"check_recovery"}
    if recovery != nil and recovery{"active"}.getBool:
      return recovery
  newJNull()

proc nextPendingStep*(d: ProjectDoc): tuple[found: bool; step: ProjectStep] =
  for s in d.steps:
    if s.status == ssPending:
      return (true, s)
  (false, ProjectStep())

proc nextActionableStep*(d: ProjectDoc): tuple[found: bool; step: ProjectStep; kind: string] =
  ## Prefer an interrupted/running attempt (explicit retry) over a fresh pending step.
  ## Among pending steps, prefer the first step whose dependsOn are all ssDone
  ## (topological ready selection), falling back to slice order if none are ready
  ## so missing/cyclic dependencies still enter depsSatisfied and block explicitly.
  for s in d.steps:
    if s.status in {ssRunning, ssInterrupted}:
      return (true, s, "retry")
  for s in d.steps:
    if s.status == ssPending and s.result{"check_recovery","active"}.getBool:
      return (true, s, "recheck")
  var doneSet = initTable[string, bool]()
  for s in d.steps:
    if s.status == ssDone:
      doneSet[s.id] = true
  for s in d.steps:
    if s.status == ssPending:
      var ready = true
      for dep in s.dependsOn:
        if dep notin doneSet:
          ready = false
          break
      if ready:
        return (true, s, "run")
  for s in d.steps:
    if s.status == ssPending:
      return (true, s, "run")
  (false, ProjectStep(), "")
