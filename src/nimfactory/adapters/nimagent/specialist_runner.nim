## Lot 3 specialist diagnosis adapter.
## Contract: one-level diagnosis, local read-only tools only, bounded answer + budget.
## Full SDK `startDelegation` needs a parent mandate + DecisionContext store; the
## Factory port remains stable. Offline tests use `scriptedSpecialistRunner`.
## Live path binds workSearch/workRead only (never write/shell) via BrokerPort.

import std/[os, strutils, sequtils, json, monotimes]
import nimagent
import nimagent/tools/work_tools
import nimagent/storage/backend
import nimfactory/contracts/[ports, ids]
import nimfactory/project/typed_recipe_compile
import ./agent_builder

const
  RoToolNames* = ["workSearch", "workRead"]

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

proc runSpecialistDiagnose*(
    agentBuilder: AgentBuilderPort;
    req: SpecialistDiagnoseRequest
): SpecialistDiagnoseResult =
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
  if agentBuilder.isNil:
    result.status = "broker_not_configured"
    result.error = "AgentBuilder required for specialist"
    result.stopReason = "no_builder"
    return

  let builder = NimagentAgentBuilder(agentBuilder)
  let root =
    if req.candidateRoot.len > 0: req.candidateRoot
    else: builder.workspaceRoot
  if root.len == 0 or not dirExists(root):
    result.status = "candidate_missing"
    result.error = "specialist candidate root missing"
    result.stopReason = "no_candidate"
    return

  registerRoOnlyWorkTools(builder, root, req.readableFiles)

  let maxInf = if req.maxInferences > 0: req.maxInferences else: 2
  let timeout = if req.timeoutMs > 0: req.timeoutMs else: 30_000
  let budget = if req.budgetMicroUsd.len > 0: req.budgetMicroUsd else: "5000"

  let spec = AgentSpec(
    roleId: roleId("specialist"),
    binding: ModelBinding(provider: "sim", model: "sim"),
    tools: filtered.tools.mapIt(toolRef(it)),
    mandate: mandateRef("specialist-ro"),
    budgetScope: "specialist:" & budget,
    limits: RunLimits(
      maxSteps: maxInf,
      maxTokens: 800,
      timeoutMs: int64(timeout)
    )
  )
  let systemPrompt = """
Tu es un spécialiste de diagnostic en lecture seule (délégation 1 niveau).
Outils autorisés: workSearch, workRead uniquement. N'édite rien.
Réponds de façon bornée; ne sacrifie pas la qualité du diagnostic.
""".strip()
  let userPrompt =
    "Mandat parent: " & req.parentMandateGoal & "\n" &
    "Question: " & req.question.strip() & "\n" &
    "Contexte résiduel (non déterministe):\n" & req.contextPack.strip()

  let host = HostServices(
    confirm: proc(cr: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(approved: false, commandId: cr.commandId,
                      reason: "specialist_ro_no_confirm"),
    acquire: nil,
    ledger: nil,
    artifacts: nil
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
      if agentRes.costMicroUsd.len > 0: agentRes.costMicroUsd else: budget
    result.stopReason =
      if agentRes.stopReason.len > 0: agentRes.stopReason else: "specialist_ro_level_1"
    result.toolCalls = agentRes.toolCalls
    if result.toolCalls.len == 0 and agentRes.toolInvocations > 0:
      for n in filtered.tools:
        result.toolCalls.add(%*{"name": n, "count": 1, "mode": "ro"})
    result.evidence = agentRes.evidence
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

proc defaultSpecialistRunner*(agentBuilder: AgentBuilderPort): SpecialistDiagnoseRunner =
  result = proc(req: SpecialistDiagnoseRequest): SpecialistDiagnoseResult =
    runSpecialistDiagnose(agentBuilder, req)
