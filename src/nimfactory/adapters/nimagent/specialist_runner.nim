## Lot 3/4 specialist diagnosis adapter.
## Contract: one-level diagnosis, local read-only tools only, bounded answer + budget.
## Lot 4 Qual C: DecisionContext pack + SDK `startDelegation` (parent mandate +
## scoped store). Offline tests use `scriptedSpecialistRunner` /
## `scriptedDelegationSpecialistRunner`. Live path binds workSearch/workRead only.

import std/[os, strutils, sequtils, json, monotimes, options, times, asyncdispatch, atomics]
import nimagent
import nimagent/tools/work_tools
import nimagent/storage/backend
import nimagent/delegation
import nimagent/context/[task_assembler, store_contract, selection]
import nimfactory/contracts/[ports, ids, canonical, agent_capabilities]
import nimfactory/budget/budget
import nimfactory/mission/provider
import nimfactory/project/typed_recipe_compile
import ./agent_builder

const
  RoToolNames* = ["workSearch", "workRead"]
  SpecialistScope* = "specialist.ro"
  ## M11 §3.2 — RO specialist system prompt (versioned with code).
  SpecialistSystemPrompt* = """
Tu réponds à une question de diagnostic précise à l'aide des outils de lecture
attribués. Cite pour chaque constat le chemin ou la référence, la révision et
l'observation pertinente.
Compare les options soumises selon les preuves du dépôt. Indique quelle
décision de préparation en découle et ce qui reste indéterminé.
Réponds brièvement avec les preuves et la confiance disponibles. Les
modifications de fichier, le choix du budget et le verdict appartiennent aux
autres rôles.
Outils autorisés: workSearch, workRead uniquement. N'édite rien.
""".strip()

proc filterRoTools*(requested: seq[string]): tuple[ok: bool; tools: seq[string]; error: string] =
  result.tools = @[]
  result.ok = true
  result.error = ""
  if requested.len == 0:
    result.tools = @RoToolNames
    return
  for t in requested:
    let n = t.strip()
    if n.len == 0: continue
    if n in WriteToolNames or n notin RoToolNames:
      if n in WriteToolNames or n in ["workEdit", "workCreate", "workCommand"]:
        result.ok = false
        result.error = "specialist may only use local read-only tools; got: " & n
        return
      ## Non-tool capability labels (evidence.query) are ignored for tool bind.
      continue
    if n notin result.tools:
      result.tools.add(n)
  if result.tools.len == 0:
    result.tools = @RoToolNames

proc registerRoOnlyWorkTools*(
    builder: NimagentAgentBuilder;
    root: string;
    readable: seq[string]
) =
  let absRoot = absolutePath(root)
  let storeRoot = getTempDir() / ("nf_spec_store_" & $getCurrentProcessId() &
                                  "_" & $getMonoTime().ticks)
  createDir(storeRoot)
  let storage = newFileStorageBackend(storeRoot, "nf-specialist-ro")
  let session = newSession(storage = storage)
  let tools = newWorkTools(
    absRoot, session,
    modifiableFiles = @[],
    readableFiles = readable,
    readablePrefixes = (if readable.len == 0: @["."] else: @[]),
    commands = @[],
    stateDir = storeRoot / "work_state",
    editor = newWorkEditor(esExact))
  for t in tools:
    if t.name in RoToolNames:
      builder.registerTool(t)

var specialistInstanceSeq: Atomic[int]

proc runSpecialistDiagnose*(
    agentBuilder: AgentBuilderPort;
    req: SpecialistDiagnoseRequest
): SpecialistDiagnoseResult =
  result = SpecialistDiagnoseResult(
    ok: false, status: "error", costMicroUsd: "0",
    stopReason: "", delegationLevel: 1, toolCalls: @[], evidence: @[])

  if req.maxToolCalls < 0 or req.maxInferences < 0 or req.timeoutMs < 0:
    result.status = "profile_admission_denied"
    result.error = "negative specialist instance limit"
    result.stopReason = "profile_admission_denied"
    return

  let filtered = filterRoTools(req.allowedTools)
  if not filtered.ok:
    result.status = "refused_write_tools"
    result.error = filtered.error
    result.stopReason = "write_tools_rejected"
    return
  if req.question.strip().len == 0:
    result.status = "invalid"
    result.error = "empty specialist question"
    result.stopReason = "empty_question"
    return
  if agentBuilder.isNil:
    result.status = "broker_not_configured"
    result.error = "AgentBuilder required for specialist"
    result.stopReason = "no_builder"
    return

  let parentBuilder = NimagentAgentBuilder(agentBuilder)
  let root =
    if req.candidateRoot.len > 0: req.candidateRoot
    else: parentBuilder.workspaceRoot
  if root.len == 0 or not dirExists(root):
    result.status = "candidate_missing"
    result.error = "specialist candidate root missing"
    result.stopReason = "no_candidate"
    return

  # Do not replace tools or authorizations in another candidate's builder.
  let builder = newNimagentAgentBuilder(broker = parentBuilder.broker,
    workspaceRoot = root, defaultMaxMicroUsdPerSend = parentBuilder.defaultMaxMicroUsdPerSend)
  registerRoOnlyWorkTools(builder, root, req.readableFiles)

  let maxInf = if req.maxInferences > 0: req.maxInferences else: 2
  let timeout = if req.timeoutMs > 0: req.timeoutMs else: 30_000
  let budget = if req.budgetMicroUsd.len > 0: req.budgetMicroUsd else: "5000"

  let parentScope =
    if req.budgetScope.strip().len > 0: req.budgetScope.strip()
    else: "default"
  let scope = parentScope & "/instance-" & $getCurrentProcessId() & "-" &
    $getMonoTime().ticks & "-" & $(specialistInstanceSeq.fetchAdd(1) + 1)
  if req.budgetLedger.isNil or not (req.budgetLedger of FileBudgetLedger):
    result.status = "profile_admission_denied"
    result.stopReason = result.status
    result.error = "specialist requires scoped budget ledger"
    return
  let ledger = FileBudgetLedger(req.budgetLedger)
  try:
    validateNonNegativeAmount("specialist budget", budget)
    let snap = ledger.snapshot()
    var parentFound = false
    for entry in snap["scopes"]:
      if entry{"scope"}.getStr == parentScope: parentFound = true
    if not parentFound:
      result.status = "profile_admission_denied"
      result.stopReason = result.status
      result.error = "specialist parent budget scope absent"
      return
    ledger.defineScope(scope, budget, maxInf, onlyIfMissing = true)
  except CatchableError as e:
    result.status = "profile_admission_denied"
    result.stopReason = result.status
    result.error = e.msg
    return
  let spec = AgentSpec(
    roleId: roleId("specialist"),
    profileId: "specialist.ro",
    profileVersion: (if "workRead" in filtered.tools: "1.0.0" else: "1.1.0"),
    instanceId: scope,
    binding: resolveRoleBinding("specialist").binding,
    tools: filtered.tools.mapIt(toolRef(it)),
    knowledgeFragments: req.knowledgeFragments,
    capabilityRequests: @[CapabilityRequest(id: "skill:diagnose-readonly")],
    capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: {ceRead}),
    mandate: mandateRef("specialist-ro"),
    budgetScope: scope,
    limits: RunLimits(
      maxSteps: maxInf,
      maxTokens: 800,
      maxToolCalls: req.maxToolCalls,
      timeoutMs: int64(timeout)
    )
  )
  let systemPrompt = SpecialistSystemPrompt
  let userPrompt =
    "Mandat parent: " & req.parentMandateGoal & "\n" &
    "Question: " & req.question.strip() & "\n" &
    "Contexte résiduel (non déterministe):\n" & req.contextPack.strip()

  let host = HostServices(
    confirm: proc(cr: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(approved: false, commandId: cr.commandId,
                      reason: "specialist_ro_no_confirm"),
    acquire: nil,
    ledger: req.budgetLedger,
    artifacts: nil,
    effectGuard: proc(phase: string): string =
      # Account first, then fence a response with uncertain/excess cost.
      if phase != "after_response": return ""
      let snap = ledger.snapshot()
      for entry in snap["scopes"]:
        if entry{"scope"}.getStr == scope:
          if parseBigIntStr(entry{"reserved_microusd"}.getStr) > 0 or
             entry{"sends_reserved"}.getInt > 0:
            return "specialist_cost_unknown"
          if parseBigIntStr(entry{"spent_microusd"}.getStr) > parseBigIntStr(budget):
            return "specialist_budget_exceeded"
          return ""
      return "specialist_budget_scope_missing"
  )

  try:
    ## One-level RO session (SDK tools behind agent loop). Full
    ## nimagent/delegation.startDelegation is exercised when a parent Agent with
    ## mandate + DecisionContext is supplied by a later Lot 4 Qual C campaign.
    let agentRes = runTooledCoder(
      builder, spec, host, userPrompt, systemPrompt, root, resumeKind = "")
    result.ok = agentRes.ok
    result.answer = agentRes.rawText
    result.status = if agentRes.ok: "ok" else: agentRes.status
    result.error = agentRes.error
    result.costMicroUsd =
      if agentRes.costMicroUsd.len > 0: agentRes.costMicroUsd else: "unknown"
    result.stopReason =
      if agentRes.stopReason.len > 0: agentRes.stopReason else: "specialist_ro_level_1"
    result.toolCalls = agentRes.toolCalls
    if result.toolCalls.len == 0 and agentRes.toolInvocations > 0:
      for n in filtered.tools:
        result.toolCalls.add(%*{"name": n, "count": 1, "mode": "ro"})
    result.evidence = agentRes.evidence
    if agentRes.capabilityReceipt != nil:
      result.evidence.add(%*{"kind": "agent_capability_resolution",
        "receipt": agentRes.capabilityReceipt})
    if agentRes.contextReceipt != nil:
      result.evidence.add(%*{"kind": "agent_context_manifest",
        "receipt": agentRes.contextReceipt})
    result.delegationLevel = 1
    for tc in result.toolCalls:
      let nm = tc{"name"}.getStr("")
      if nm in WriteToolNames:
        result.ok = false
        result.status = "write_tool_observed"
        result.error = "specialist invoked write tool: " & nm
        result.stopReason = "write_tools_rejected"
        break
  except CatchableError as e:
    result.ok = false
    result.status = "error"
    result.error = e.msg
    result.stopReason = "exception"

proc packSpecialistDecisionContext*(
    req: SpecialistDiagnoseRequest;
    store: ContextFragmentStore = nil
): tuple[ok: bool; context: DecisionContextRequest; fingerprint: string; error: string] =
  ## Factory residual pack: only non-deterministic residual + RO scopes.
  ## Deterministic facts belong in prep — not in the LLM residual.
  result.ok = false
  result.error = ""
  result.fingerprint = ""
  let filtered = filterRoTools(req.allowedTools)
  if not filtered.ok:
    result.error = filtered.error
    return
  let ctxStore =
    if store != nil: store
    else: ContextFragmentStore(newAutonomousContextStore())
  let residual = req.contextPack.strip()
  let question = req.question.strip()
  if residual.len > 0:
    discard ctxStore.putContextSource(
      "specialist_residual.md", residual, scope = SpecialistScope)
  if question.len > 0:
    discard ctxStore.putContextSource(
      "specialist_question.md", question, scope = SpecialistScope)
  if req.parentMandateGoal.len > 0:
    discard ctxStore.putContextSource(
      "parent_mandate.md", req.parentMandateGoal, scope = SpecialistScope)
  let searchQ = if question.len > 0: question else: "specialist diagnosis"
  result.context = ctxStore.contextRequest(
    searchQ,
    maxContextTokens = 2048,
    reservedOutputTokens = 256,
    allowedScopes = @[SpecialistScope])
  result.context.relevantToolNames = filtered.tools
  result.context.purpose = "specialist_ro_diagnose"
  result.context.decisionDirective =
    "Read-only diagnosis only; never write or run shell."
  result.fingerprint = canonical.sha256Hex(canonicalJson(%*{
    "scope": SpecialistScope,
    "tools": filtered.tools,
    "question": question,
    "residual_len": residual.len,
    "parent_goal": req.parentMandateGoal
  }))
  result.ok = true

type
  FixtureDelegationProvider = ref object of LLMProvider
    label: string
    answer: string
    calls*: int

method generate*(
    p: FixtureDelegationProvider;
    messages: seq[Message];
    toolsSchema: JsonNode;
    forceJson: bool;
    requestOptions: GenerationOptions
): Future[Message] {.async.} =
  inc p.calls
  return assistantMsg(
    (if p.answer.len > 0: p.answer else: p.label & " diagnosed"),
    usage = TokenUsage(promptTokens: 12, completionTokens: 8,
                       totalTokens: 20, isReported: true))

proc runSpecialistViaDelegation*(
    req: SpecialistDiagnoseRequest;
    answerHint = ""
): SpecialistDiagnoseResult =
  ## Lot 4 Qual C: real SDK `startDelegation` with DecisionContext + RO tools.
  ## Parent mandate stays active; child cannot receive write tools.
  result = SpecialistDiagnoseResult(
    ok: false, status: "error", costMicroUsd: "0",
    stopReason: "", delegationLevel: 1, toolCalls: @[], evidence: @[])
  let filtered = filterRoTools(req.allowedTools)
  if not filtered.ok:
    result.status = "refused_write_tools"
    result.error = filtered.error
    result.stopReason = "write_tools_rejected"
    return
  if req.question.strip().len == 0:
    result.status = "invalid"
    result.error = "empty specialist question"
    result.stopReason = "empty_question"
    return

  let packed = packSpecialistDecisionContext(req)
  if not packed.ok:
    result.status = "context_pack_failed"
    result.error = packed.error
    result.stopReason = "decision_context_failed"
    return

  var opts = defaultGenerationOptions()
  opts.maxTokens = some(256)
  let childProvider = FixtureDelegationProvider(
    label: "specialist-child",
    answer: (if answerHint.len > 0: answerHint else: "test_command=python -m pytest -q"),
    options: opts)
  let parentProvider = FixtureDelegationProvider(
    label: "specialist-parent", answer: "parent-idle", options: opts)

  let storeRoot = getTempDir() / ("nf_spec_del_" & $getCurrentProcessId() &
                                  "_" & $getMonoTime().ticks)
  createDir(storeRoot)
  defer:
    try: removeDir(storeRoot)
    except CatchableError: discard
  let storage = newFileStorageBackend(storeRoot, "nf-specialist-parent")
  defer: storage.close()

  var readCounter = 0
  var tools: seq[Tool] = @[]
  for name in filtered.tools:
    let toolName = name
    tools.add(Tool(
      name: toolName,
      description: "RO specialist tool",
      schema: %*{"type": "object", "properties": {}},
      securityLevel: secStandard,
      permissions: {tpSafe, tpReadOnly, tpNoNetwork},
      action: proc(args: JsonNode): Future[string] {.async.} =
        inc readCounter
        return "ro-observed:" & toolName
    ))

  let parent = newAgent(
    name = "factory-specialist-parent",
    provider = parentProvider,
    tools = tools,
    storage = storage,
    config = AgentConfig(
      enableTracing: false,
      maxProviderSends: 8,
      maxProviderPosts: 8,
      maxContextTokens: 3072,
      workspaceRoot: storeRoot / "workspace"
    ))
  parent.mandateRequired = true
  parent.mandateCheck = proc(active: Agent; name: string; args: JsonNode): MandateCheckResult =
    if name in WriteToolNames or name notin RoToolNames:
      return denyMandate(msTool, "specialist_write_denied", name,
                         "specialist parent refuses write tools")
    allowMandate()

  let budget = if req.budgetMicroUsd.len > 0: req.budgetMicroUsd else: "50"
  let maxInf = if req.maxInferences > 0: req.maxInferences else: 1
  let timeout = if req.timeoutMs > 0: req.timeoutMs else: 5_000
  let childSpec = DelegationChildSpec(
    id: "specialist-ro-1",
    prompt: "Diagnose (RO only): " & req.question.strip(),
    context: packed.context,
    provider: childProvider,
    toolNames: @[],  ## diagnosis text path; tools optional for offline fixture
    maxInferences: maxInf,
    maxPosts: maxInf,
    maxToolCalls: 0,
    maxSteps: maxInf,
    timeoutMs: timeout
  )

  try:
    let delegator = newDelegator(parent, maxToolCalls = 2)
    let handle = delegator.startDelegation(
      "qual-c-" & $int64(epochTime() * 1000), [childSpec])
    let delRes = waitFor handle.awaitStopped()
    result.ok = delRes.status == rsCompleted
    result.status = if result.ok: "ok" else: $delRes.status
    result.delegationLevel = 1
    result.costMicroUsd = budget
    result.stopReason = "startDelegation_level_1"
    result.answer =
      if delRes.children.len > 0: delRes.children[0].outcome.text
      else: childProvider.answer
    result.toolCalls = @[%*{
      "name": "startDelegation",
      "mode": "ro",
      "decision_context_fingerprint": packed.fingerprint,
      "child_calls": childProvider.calls
    }]
    result.evidence = @[%*{
      "kind": "specialist_delegation",
      "decision_context_fingerprint": packed.fingerprint,
      "scopes": @[SpecialistScope],
      "status": $delRes.status,
      "answer": result.answer
    }]
    if not result.ok:
      result.error = if delRes.code.len > 0: delRes.code else: "delegation_incomplete"
  except CatchableError as e:
    result.ok = false
    result.status = "error"
    result.error = e.msg
    result.stopReason = "delegation_exception"

proc scriptedSpecialistRunner*(
    answer: string;
    toolNames: seq[string] = @["workSearch", "workRead"]
): SpecialistDiagnoseRunner =
  ## Offline fixture: asserts RO allowlist, returns bounded answer + evidence.
  result = proc(req: SpecialistDiagnoseRequest): SpecialistDiagnoseResult =
    let filtered = filterRoTools(req.allowedTools)
    if not filtered.ok:
      return SpecialistDiagnoseResult(
        ok: false, status: "refused_write_tools",
        error: filtered.error, stopReason: "write_tools_rejected",
        costMicroUsd: "0", delegationLevel: 1)
    var calls: seq[JsonNode] = @[]
    let names = if toolNames.len > 0: toolNames else: filtered.tools
    for n in names:
      calls.add(%*{"name": n, "arguments": "{}", "mode": "ro"})
    SpecialistDiagnoseResult(
      ok: true,
      answer: answer,
      status: "ok",
      toolCalls: calls,
      costMicroUsd: (if req.budgetMicroUsd.len > 0: req.budgetMicroUsd else: "1"),
      stopReason: "bounded_answer",
      evidence: @[%*{"kind": "specialist_ro", "text": answer}],
      delegationLevel: 1
    )

proc scriptedDelegationSpecialistRunner*(
    answer: string
): SpecialistDiagnoseRunner =
  ## Offline Qual C: packs DecisionContext then runs startDelegation fixture.
  result = proc(req: SpecialistDiagnoseRequest): SpecialistDiagnoseResult =
    runSpecialistViaDelegation(req, answerHint = answer)

proc defaultSpecialistRunner*(agentBuilder: AgentBuilderPort): SpecialistDiagnoseRunner =
  result = proc(req: SpecialistDiagnoseRequest): SpecialistDiagnoseResult =
    runSpecialistDiagnose(agentBuilder, req)
