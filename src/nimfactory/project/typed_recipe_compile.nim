## Compile / qualify / clarify typed recipes into QualifiedExecution.
## Domain-pure: contracts only — no adapters, no SDK, no nimgraph.

import std/[json, strutils, tables, algorithm, sequtils]
import ../contracts/[typed_recipe, canonical, errors]

export typed_recipe

type
  AvailableCapability* = object
    name*: string
    bindingId*: string

  ClarifyAnswer* = object
    question*: string
    answer*: string

  PriorNodeResult* = object
    nodeId*: string
    inputFingerprint*: string
    observation*: NodeObservation

const
  SpecialistRoCapabilities* = ["workSearch", "workRead", "evidence.query"]
  WriteToolNames* = ["workEdit", "workCreate", "workCommand", "workWrite"]

proc openFramingQuestions(n: TypedRecipeNode): seq[string] =
  result = @[]
  for q in n.framingQuestions:
    let qs = q.strip()
    if qs.len == 0: continue
    var answered = false
    for a in n.answeredQuestions:
      if a.strip() == qs:
        answered = true
        break
    if not answered:
      result.add(qs)

proc nodeInputFingerprint*(n: TypedRecipeNode; recipeVersion: int): string =
  ## Fingerprint of inputs that gate result validity across clarify.
  let payload = %*{
    "recipe_version": recipeVersion,
    "node_id": n.id,
    "kind": $n.kind,
    "depends_on": n.dependsOn,
    "mandate": nodeMandateToJson(n.mandate),
    "dependency_ports": n.dependencyPorts.mapIt(recipePortToJson(it)),
    "framing_open": openFramingQuestions(n),
    "hypothesis": n.hypothesis
  }
  sha256Hex(canonicalJson(payload))

proc buildTopology*(r: TypedRecipe): seq[TopologyNode] =
  result = @[]
  for n in r.nodes:
    result.add(TopologyNode(id: n.id, kind: $n.kind, dependsOn: n.dependsOn))

proc deliveredEvidence(r: TypedRecipe): Table[string, string] =
  ## port name → delivering node id (last writer wins; deps checked per node).
  result = initTable[string, string]()
  for n in r.nodes:
    for p in n.evidencePorts:
      result[p.name] = n.id

proc resolveBindings*(
    r: TypedRecipe;
    available: openArray[AvailableCapability]
): tuple[ok: bool; missing: seq[string]; resolved: Table[string, string]] =
  result.missing = @[]
  result.resolved = initTable[string, string]()
  var avail = initTable[string, string]()
  for a in available:
    avail[a.name] = a.bindingId
  for k, v in r.bindings.pairs:
    if k in avail:
      result.resolved[k] = avail[k]
    elif v.len > 0 and (k in avail or v == avail.getOrDefault(k, "")):
      result.resolved[k] = v
    else:
      ## Explicit binding value may name the concrete provider; accept if listed.
      var found = false
      for a in available:
        if a.bindingId == v or a.name == k:
          result.resolved[k] = a.bindingId
          found = true
          break
      if not found:
        result.missing.add(k)
  ## Required capabilities declared on nodes must also resolve.
  for n in r.nodes:
    for cap in n.mandate.capabilities:
      if cap in result.resolved: continue
      if cap in avail:
        result.resolved[cap] = avail[cap]
      elif cap in r.bindings:
        discard ## already counted missing above if unbound
      else:
        if cap notin result.missing:
          result.missing.add(cap)
  result.ok = result.missing.len == 0

proc checkPorts*(r: TypedRecipe): tuple[ok: bool; missing: seq[string]] =
  result.missing = @[]
  let delivered = deliveredEvidence(r)
  ## Build ancestor closure so a port is satisfied only if a dependency delivers it.
  var byId = initTable[string, TypedRecipeNode]()
  for n in r.nodes: byId[n.id] = n
  for n in r.nodes:
    var ancestors = initTable[string, bool]()
    var stack = n.dependsOn
    while stack.len > 0:
      let cur = stack.pop()
      if cur in ancestors: continue
      ancestors[cur] = true
      if cur in byId:
        for d in byId[cur].dependsOn:
          stack.add(d)
    for p in n.dependencyPorts:
      if not p.required: continue
      if p.name notin delivered:
        result.missing.add(n.id & "←" & p.name)
        continue
      let src = delivered[p.name]
      if src notin ancestors:
        result.missing.add(n.id & "←" & p.name & "@" & src)
  result.ok = result.missing.len == 0

proc checkBudgets*(r: TypedRecipe): tuple[ok: bool; nodeSum, reserved: int64] =
  result.reserved = parseMicroUsd(r.reservedBudgetMicroUsd)
  result.nodeSum = 0
  for n in r.nodes:
    result.nodeSum += parseMicroUsd(n.limits.budgetMicroUsd)
  result.ok = result.nodeSum <= result.reserved

proc collectFraming*(r: TypedRecipe): tuple[blocking: seq[string]; hypothesis: string] =
  result.blocking = @[]
  result.hypothesis = ""
  var hyps: seq[string] = @[]
  for n in r.nodes:
    for q in openFramingQuestions(n):
      result.blocking.add(q)
    let h = n.hypothesis.strip()
    if h.len > 0:
      hyps.add(n.id & ": " & h)
  result.hypothesis = hyps.join(" | ")

proc defaultObservations*(
    r: TypedRecipe;
    priors: openArray[PriorNodeResult] = @[]
): seq[NodeObservation] =
  var priorById = initTable[string, PriorNodeResult]()
  for p in priors: priorById[p.nodeId] = p
  result = @[]
  for n in r.nodes:
    let fp = nodeInputFingerprint(n, r.version)
    var obs = NodeObservation(
      nodeId: n.id,
      kind: $n.kind,
      status: "pending",
      mandateGoal: n.mandate.goal,
      toolCalls: @[],
      diff: "",
      evidence: @[],
      costMicroUsd: "0",
      stopReason: "",
      inputFingerprint: fp,
      resultValid: false
    )
    if n.id in priorById:
      let prior = priorById[n.id]
      if prior.inputFingerprint == fp and prior.observation.resultValid:
        obs = prior.observation
        obs.inputFingerprint = fp
        obs.resultValid = true
        obs.status = "preserved"
      else:
        obs.status = "invalidated"
        obs.stopReason = "inputs_changed"
    result.add(obs)

proc qualifyTypedRecipe*(
    r: TypedRecipe;
    available: openArray[AvailableCapability];
    planVersion = 0;
    priors: openArray[PriorNodeResult] = @[]
): QualifiedExecution =
  ## Resolve bindings, ports, budgets; surface framing blockers; retain hypothesis.
  result = QualifiedExecution(
    schema: QualifiedExecutionSchema,
    recipeId: r.recipeId,
    recipeVersion: r.version,
    planVersion: planVersion,
    reservedBudgetMicroUsd: r.reservedBudgetMicroUsd,
    fingerprint: typedRecipeFingerprint(r),
    topology: buildTopology(r),
    observations: defaultObservations(r, priors)
  )
  try:
    validateTypedRecipe(r)
  except FactoryError as e:
    result.status = qsInvalid
    result.stopReason = e.msg
    return

  let framing = collectFraming(r)
  result.framingQuestions = framing.blocking
  result.retainedHypothesis = framing.hypothesis

  let binds = resolveBindings(r, available)
  result.unresolvedBindings = binds.missing
  let ports = checkPorts(r)
  result.unsatisfiedPorts = ports.missing
  let budgets = checkBudgets(r)

  if not binds.ok:
    result.status = qsBindingsUnresolved
    result.stopReason = "unresolved_bindings: " & binds.missing.join(",")
  elif not ports.ok:
    result.status = qsPortsUnsatisfied
    result.stopReason = "unsatisfied_ports: " & ports.missing.join(",")
  elif not budgets.ok:
    result.status = qsBudgetExceeded
    result.stopReason =
      "node_budget_sum=" & $budgets.nodeSum & " > reserved=" & $budgets.reserved
  elif framing.blocking.len > 0:
    result.status = qsBlockedFraming
    result.stopReason = "framing_questions_open"
  else:
    result.status = qsReady
    if framing.hypothesis.len > 0:
      result.stopReason = "ready_with_hypothesis"
    else:
      result.stopReason = "ready"

proc clarifyTypedRecipe*(
    r: TypedRecipe;
    answers: openArray[ClarifyAnswer];
    notes = ""
): TypedRecipe =
  ## Version the recipe/plan on clarification; mark questions answered.
  result = r
  inc result.version
  if notes.len > 0:
    if result.clarificationNotes.len > 0:
      result.clarificationNotes.add("\n")
    result.clarificationNotes.add(notes)
  for i in 0 ..< result.nodes.len:
    var answered = result.nodes[i].answeredQuestions
    for a in answers:
      let q = a.question.strip()
      if q.len == 0: continue
      for fq in result.nodes[i].framingQuestions:
        if fq.strip() == q and q notin answered:
          answered.add(q)
          ## Prefer concrete answer over prior hypothesis for that node.
          if a.answer.strip().len > 0:
            result.nodes[i].hypothesis = a.answer.strip()
    result.nodes[i].answeredQuestions = answered

proc preserveValidResults*(
    before: QualifiedExecution;
    afterRecipe: TypedRecipe;
    available: openArray[AvailableCapability];
    planVersion: int
): QualifiedExecution =
  ## Re-qualify after clarify, preserving observations whose input fingerprint matches.
  var priors: seq[PriorNodeResult] = @[]
  for o in before.observations:
    if o.resultValid or o.status == "preserved":
      priors.add(PriorNodeResult(
        nodeId: o.nodeId,
        inputFingerprint: o.inputFingerprint,
        observation: o
      ))
  result = qualifyTypedRecipe(afterRecipe, available, planVersion, priors)

proc specialistToolAllowlist*(): seq[string] =
  ## Local read-only tools only for Lot 3 specialist (SDK one-level delegation).
  @SpecialistRoCapabilities

proc rejectsWriteTools*(tools: openArray[string]): bool =
  for t in tools:
    if t in WriteToolNames: return true
  false

proc firstRecipePath*(nodes: seq[TypedRecipeNode]; kind: TypedNodeKind): string =
  for n in nodes:
    if n.kind == kind: return n.id
  ""

proc studioRecipeNodesView*(q: QualifiedExecution; r: TypedRecipe): JsonNode =
  ## Projection for Studio/CLI/replay — same canonical fields.
  result = newJArray()
  var obsBy = initTable[string, NodeObservation]()
  for o in q.observations: obsBy[o.nodeId] = o
  var nodeBy = initTable[string, TypedRecipeNode]()
  for n in r.nodes: nodeBy[n.id] = n
  for t in q.topology:
    var item = %*{
      "id": t.id,
      "kind": t.kind,
      "depends_on": t.dependsOn,
      "status": "pending",
      "mandate_goal": "",
      "tool_calls": newJArray(),
      "diff": "",
      "evidence": newJArray(),
      "cost_microusd": "0",
      "stop_reason": "",
      "needs_specialist": false,
      "limits": newJObject(),
      "hypothesis": "",
      "framing_questions": newJArray()
    }
    if t.id in nodeBy:
      let n = nodeBy[t.id]
      item["mandate_goal"] = %n.mandate.goal
      item["mandate"] = nodeMandateToJson(n.mandate)
      item["limits"] = nodeLimitsToJson(n.limits)
      item["needs_specialist"] = %n.needsSpecialist
      item["hypothesis"] = %n.hypothesis
      var fq = newJArray()
      for qn in openFramingQuestions(n): fq.add(%qn)
      item["framing_questions"] = fq
      item["title"] = %n.title
    if t.id in obsBy:
      let o = obsBy[t.id]
      item["status"] = %o.status
      item["tool_calls"] = %o.toolCalls
      item["diff"] = %o.diff
      item["evidence"] = %o.evidence
      item["cost_microusd"] = %o.costMicroUsd
      item["stop_reason"] = %o.stopReason
    result.add(item)

proc loadTypedRecipeFile*(path: string): TypedRecipe =
  typedRecipeFromJsonStrict(readFile(path))

proc defaultAvailableCapabilities*(): seq[AvailableCapability] =
  @[
    AvailableCapability(name: "broker", bindingId: "sim"),
    AvailableCapability(name: "evidence.query", bindingId: "local_ro"),
    AvailableCapability(name: "coder.tools", bindingId: "work_ro_plus_edit"),
    AvailableCapability(name: "repo_map", bindingId: "local"),
    AvailableCapability(name: "workSearch", bindingId: "local_ro"),
    AvailableCapability(name: "workRead", bindingId: "local_ro")
  ]
