## Normative typed execution recipe contract (nimfactory.typed-recipe/0.1).
## Identity+version, prep/coder/verify/decision nodes, dependency + evidence ports,
## per-node mandate/limits. Pure std/* + contracts helpers only.

import std/[json, strutils, tables, algorithm]
import ./ids
import ./errors
import ./validate
import ./canonical

const
  TypedRecipeSchema* = "nimfactory.typed-recipe/0.1"
  QualifiedExecutionSchema* = "nimfactory.qualified-execution/0.1"

type
  TypedNodeKind* = enum
    tnkPrep = "prep"
    tnkCoder = "coder"
    tnkVerify = "verify"
    tnkDecision = "decision"

  RecipePortDecl* = object
    name*: string
    schema*: string
    required*: bool

  NodeMandate* = object
    goal*: string
    capabilities*: seq[string]
    constraints*: seq[string]
    filesLikely*: seq[string]
    exclusions*: seq[string]
    executionMode*: string ## tooled | json_patch | specialist_ro | ""

  NodeLimits* = object
    maxSteps*: int
    maxTokens*: int
    timeoutMs*: int64
    budgetMicroUsd*: string ## integer string; "0" = none reserved at node

  TypedRecipeNode* = object
    id*: string
    kind*: TypedNodeKind
    title*: string
    dependsOn*: seq[string]
    mandate*: NodeMandate
    limits*: NodeLimits
    dependencyPorts*: seq[RecipePortDecl] ## inputs expected from upstream
    evidencePorts*: seq[RecipePortDecl]   ## evidence this node delivers
    needsSpecialist*: bool                ## coder may ask RO specialist (1 level)
    framingQuestions*: seq[string]        ## unanswered → block qualify
    hypothesis*: string                   ## retained when execution may continue
    answeredQuestions*: seq[string]       ## cleared framing after clarify

  TypedRecipe* = object
    schema*: string
    recipeId*: string
    version*: int
    objective*: string
    nodes*: seq[TypedRecipeNode]
    bindings*: Table[string, string] ## capability/port → binding id
    reservedBudgetMicroUsd*: string
    clarificationNotes*: string

  TopologyNode* = object
    id*: string
    kind*: string
    dependsOn*: seq[string]

  NodeObservation* = object
    nodeId*: string
    kind*: string
    status*: string
    mandateGoal*: string
    toolCalls*: seq[JsonNode]
    diff*: string
    evidence*: seq[JsonNode]
    costMicroUsd*: string
    stopReason*: string
    inputFingerprint*: string
    resultValid*: bool

  QualifyStatus* = enum
    qsReady = "ready"
    qsBlockedFraming = "blocked_framing"
    qsBindingsUnresolved = "bindings_unresolved"
    qsPortsUnsatisfied = "ports_unsatisfied"
    qsBudgetExceeded = "budget_exceeded"
    qsInvalid = "invalid"

  QualifiedExecution* = object
    schema*: string
    recipeId*: string
    recipeVersion*: int
    planVersion*: int
    status*: QualifyStatus
    framingQuestions*: seq[string]
    retainedHypothesis*: string
    topology*: seq[TopologyNode]
    observations*: seq[NodeObservation]
    unresolvedBindings*: seq[string]
    unsatisfiedPorts*: seq[string]
    stopReason*: string
    reservedBudgetMicroUsd*: string
    fingerprint*: string ## canonical SHA of recipe used

const
  RecipePortRequiredFields = ["name", "schema", "required"]
  RecipePortAllowedFields = RecipePortRequiredFields
  NodeMandateRequiredFields = ["goal"]
  NodeMandateAllowedFields = [
    "goal", "capabilities", "constraints", "files_likely",
    "exclusions", "execution_mode"
  ]
  NodeLimitsAllowedFields = [
    "max_steps", "max_tokens", "timeout_ms", "budget_microusd"
  ]
  TypedRecipeNodeRequiredFields = ["id", "kind", "title"]
  TypedRecipeNodeAllowedFields = [
    "id", "kind", "title", "depends_on", "mandate", "limits",
    "dependency_ports", "evidence_ports", "needs_specialist",
    "framing_questions", "hypothesis", "answered_questions"
  ]
  TypedRecipeRequiredFields = [
    "schema", "recipe_id", "version", "objective", "nodes"
  ]
  TypedRecipeAllowedFields = [
    "schema", "recipe_id", "version", "objective", "nodes",
    "bindings", "reserved_budget_microusd", "clarification_notes"
  ]

proc parseTypedNodeKind*(s: string): TypedNodeKind =
  case s.strip().toLowerAscii
  of "prep": tnkPrep
  of "coder": tnkCoder
  of "verify": tnkVerify
  of "decision": tnkDecision
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown typed recipe node kind: " & s, phase = "typed_recipe")

proc `$`*(k: TypedNodeKind): string =
  case k
  of tnkPrep: "prep"
  of tnkCoder: "coder"
  of tnkVerify: "verify"
  of tnkDecision: "decision"

proc `$`*(s: QualifyStatus): string =
  case s
  of qsReady: "ready"
  of qsBlockedFraming: "blocked_framing"
  of qsBindingsUnresolved: "bindings_unresolved"
  of qsPortsUnsatisfied: "ports_unsatisfied"
  of qsBudgetExceeded: "budget_exceeded"
  of qsInvalid: "invalid"

proc parseQualifyStatus*(s: string): QualifyStatus =
  case s.strip().toLowerAscii
  of "ready": qsReady
  of "blocked_framing": qsBlockedFraming
  of "bindings_unresolved": qsBindingsUnresolved
  of "ports_unsatisfied": qsPortsUnsatisfied
  of "budget_exceeded": qsBudgetExceeded
  of "invalid": qsInvalid
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown qualify status: " & s, phase = "typed_recipe")

proc isNonNegativeMicroUsd*(s: string): bool =
  let t = s.strip()
  if t.len == 0: return false
  for ch in t:
    if ch notin {'0'..'9'}: return false
  true

proc parseMicroUsd*(s: string): int64 =
  let t = s.strip()
  if not isNonNegativeMicroUsd(t):
    raise newFactoryError(fecValidationFailed,
      "budget_microusd must be a non-negative integer string", phase = "typed_recipe")
  result = parseBiggestInt(t)

proc recipePortToJson*(p: RecipePortDecl): JsonNode =
  %*{"name": p.name, "schema": p.schema, "required": p.required}

proc recipePortFromJson*(node: JsonNode; path = "port"): RecipePortDecl =
  requireObject(node, path)
  rejectUnknownKeys(node, RecipePortAllowedFields, path)
  for req in RecipePortRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "typed_recipe")
  result.name = requireTrimmedId(node, "name", path)
  result.schema = requireNonEmptyString(node, "schema", path)
  result.required = requireBoolField(node, "required", path)

proc nodeMandateToJson*(m: NodeMandate): JsonNode =
  result = %*{
    "goal": m.goal,
    "capabilities": m.capabilities,
    "constraints": m.constraints,
    "files_likely": m.filesLikely,
    "exclusions": m.exclusions,
    "execution_mode": m.executionMode
  }

proc optionalStringSeq(node: JsonNode; field, path: string): seq[string] =
  if not node.hasKey(field):
    return @[]
  requireStringSeqField(node, field, path)

proc nodeMandateFromJson*(node: JsonNode; path = "mandate"): NodeMandate =
  requireObject(node, path)
  rejectUnknownKeys(node, NodeMandateAllowedFields, path)
  for req in NodeMandateRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "typed_recipe")
  result.goal = requireNonEmptyString(node, "goal", path)
  result.capabilities = optionalStringSeq(node, "capabilities", path)
  result.constraints = optionalStringSeq(node, "constraints", path)
  result.filesLikely = optionalStringSeq(node, "files_likely", path)
  result.exclusions = optionalStringSeq(node, "exclusions", path)
  if node.hasKey("execution_mode"):
    requireField(node, "execution_mode", {JString}, path)
    result.executionMode = node["execution_mode"].getStr("").strip()
  else:
    result.executionMode = ""

proc nodeLimitsToJson*(l: NodeLimits): JsonNode =
  %*{
    "max_steps": l.maxSteps,
    "max_tokens": l.maxTokens,
    "timeout_ms": l.timeoutMs,
    "budget_microusd": (if l.budgetMicroUsd.len > 0: l.budgetMicroUsd else: "0")
  }

proc nodeLimitsFromJson*(node: JsonNode; path = "limits"): NodeLimits =
  if node.isNil or node.kind == JNull:
    return NodeLimits(maxSteps: 0, maxTokens: 0, timeoutMs: 0, budgetMicroUsd: "0")
  requireObject(node, path)
  rejectUnknownKeys(node, NodeLimitsAllowedFields, path)
  if node.hasKey("max_steps"):
    result.maxSteps = int(requireIntField(node, "max_steps", path, minVal = 0))
  if node.hasKey("max_tokens"):
    result.maxTokens = int(requireIntField(node, "max_tokens", path, minVal = 0))
  if node.hasKey("timeout_ms"):
    result.timeoutMs = requireIntField(node, "timeout_ms", path, minVal = 0)
  if node.hasKey("budget_microusd"):
    result.budgetMicroUsd = requireNonEmptyString(node, "budget_microusd", path)
    if not isNonNegativeMicroUsd(result.budgetMicroUsd):
      raise newFactoryError(fecValidationFailed,
        path & ".budget_microusd must be non-negative integer string", phase = "typed_recipe")
  else:
    result.budgetMicroUsd = "0"

proc typedRecipeNodeToJson*(n: TypedRecipeNode): JsonNode =
  var deps = newJArray()
  for d in n.dependsOn: deps.add(%d)
  var dports = newJArray()
  for p in n.dependencyPorts: dports.add(recipePortToJson(p))
  var eports = newJArray()
  for p in n.evidencePorts: eports.add(recipePortToJson(p))
  var fq = newJArray()
  for q in n.framingQuestions: fq.add(%q)
  var aq = newJArray()
  for q in n.answeredQuestions: aq.add(%q)
  result = %*{
    "id": n.id,
    "kind": $n.kind,
    "title": n.title,
    "depends_on": deps,
    "mandate": nodeMandateToJson(n.mandate),
    "limits": nodeLimitsToJson(n.limits),
    "dependency_ports": dports,
    "evidence_ports": eports,
    "needs_specialist": n.needsSpecialist,
    "framing_questions": fq,
    "hypothesis": n.hypothesis,
    "answered_questions": aq
  }

proc typedRecipeNodeFromJson*(node: JsonNode; path = "node"): TypedRecipeNode =
  requireObject(node, path)
  rejectUnknownKeys(node, TypedRecipeNodeAllowedFields, path)
  for req in TypedRecipeNodeRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "typed_recipe")
  result.id = requireTrimmedId(node, "id", path)
  result.kind = parseTypedNodeKind(requireNonEmptyString(node, "kind", path))
  result.title = requireNonEmptyString(node, "title", path)
  result.dependsOn = optionalStringSeq(node, "depends_on", path)
  if node.hasKey("mandate"):
    result.mandate = nodeMandateFromJson(node["mandate"], path & ".mandate")
  else:
    result.mandate = NodeMandate(goal: result.title)
  if node.hasKey("limits"):
    result.limits = nodeLimitsFromJson(node["limits"], path & ".limits")
  else:
    result.limits = NodeLimits(budgetMicroUsd: "0")
  if node.hasKey("dependency_ports"):
    requireField(node, "dependency_ports", {JArray}, path)
    for idx, item in node["dependency_ports"].getElems:
      result.dependencyPorts.add(
        recipePortFromJson(item, path & ".dependency_ports[" & $idx & "]"))
  if node.hasKey("evidence_ports"):
    requireField(node, "evidence_ports", {JArray}, path)
    for idx, item in node["evidence_ports"].getElems:
      result.evidencePorts.add(
        recipePortFromJson(item, path & ".evidence_ports[" & $idx & "]"))
  if node.hasKey("needs_specialist"):
    result.needsSpecialist = requireBoolField(node, "needs_specialist", path)
  result.framingQuestions = optionalStringSeq(node, "framing_questions", path)
  if node.hasKey("hypothesis"):
    result.hypothesis = node{"hypothesis"}.getStr("")
  result.answeredQuestions = optionalStringSeq(node, "answered_questions", path)

proc validateTypedRecipe*(r: TypedRecipe; path = "typed_recipe") =
  acceptSchema(r.schema, TypedRecipeSchema)
  if r.recipeId.strip().len == 0 or r.recipeId != r.recipeId.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".recipe_id must be trimmed non-empty", phase = "typed_recipe")
  if r.version < 1:
    raise newFactoryError(fecValidationFailed,
      path & ".version must be >= 1", phase = "typed_recipe")
  if r.objective.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".objective must be non-empty", phase = "typed_recipe")
  if r.nodes.len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".nodes must be non-empty", phase = "typed_recipe")
  if not isNonNegativeMicroUsd(r.reservedBudgetMicroUsd):
    raise newFactoryError(fecValidationFailed,
      path & ".reserved_budget_microusd must be non-negative integer string",
      phase = "typed_recipe")
  var ids = initTable[string, bool]()
  for idx, n in r.nodes:
    if n.id in ids:
      raise newFactoryError(fecValidationFailed,
        path & ".nodes[" & $idx & "] duplicate id: " & n.id, phase = "typed_recipe")
    ids[n.id] = true
    if n.mandate.goal.strip().len == 0:
      raise newFactoryError(fecValidationFailed,
        path & ".nodes[" & $idx & "].mandate.goal required", phase = "typed_recipe")
    if not isNonNegativeMicroUsd(n.limits.budgetMicroUsd):
      raise newFactoryError(fecValidationFailed,
        path & ".nodes[" & $idx & "].limits.budget_microusd invalid",
        phase = "typed_recipe")
    if n.needsSpecialist and n.kind != tnkCoder:
      raise newFactoryError(fecValidationFailed,
        path & ".nodes[" & $idx & "]: needs_specialist only allowed on coder",
        phase = "typed_recipe")
  for idx, n in r.nodes:
    for dep in n.dependsOn:
      if dep notin ids:
        raise newFactoryError(fecValidationFailed,
          path & ".nodes[" & $idx & "] missing dependency: " & dep,
          phase = "typed_recipe")

proc typedRecipeToJson*(r: TypedRecipe): JsonNode =
  var nodes = newJArray()
  for n in r.nodes:
    nodes.add(typedRecipeNodeToJson(n))
  var binds = newJObject()
  var keys: seq[string] = @[]
  for k in r.bindings.keys: keys.add(k)
  keys.sort()
  for k in keys:
    binds[k] = %r.bindings[k]
  result = %*{
    "schema": (if r.schema.len > 0: r.schema else: TypedRecipeSchema),
    "recipe_id": r.recipeId,
    "version": r.version,
    "objective": r.objective,
    "nodes": nodes,
    "bindings": binds,
    "reserved_budget_microusd": (
      if r.reservedBudgetMicroUsd.len > 0: r.reservedBudgetMicroUsd else: "0"),
    "clarification_notes": r.clarificationNotes
  }

proc typedRecipeFromJson*(node: JsonNode; path = "typed_recipe"): TypedRecipe =
  requireObject(node, path)
  rejectUnknownKeys(node, TypedRecipeAllowedFields, path)
  for req in TypedRecipeRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "typed_recipe")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, TypedRecipeSchema)
  result.recipeId = requireTrimmedId(node, "recipe_id", path)
  result.version = int(requireIntField(node, "version", path, minVal = 1))
  result.objective = requireNonEmptyString(node, "objective", path)
  requireField(node, "nodes", {JArray}, path)
  for idx, item in node["nodes"].getElems:
    result.nodes.add(typedRecipeNodeFromJson(item, path & ".nodes[" & $idx & "]"))
  result.bindings = initTable[string, string]()
  if node.hasKey("bindings"):
    requireObject(node["bindings"], path & ".bindings")
    for k, v in node["bindings"].pairs:
      if v.kind != JString:
        raise newFactoryError(fecValidationFailed,
          path & ".bindings." & k & " must be string", phase = "typed_recipe")
      result.bindings[k] = v.getStr
  if node.hasKey("reserved_budget_microusd"):
    result.reservedBudgetMicroUsd = requireNonEmptyString(
      node, "reserved_budget_microusd", path)
  else:
    result.reservedBudgetMicroUsd = "0"
  if node.hasKey("clarification_notes"):
    result.clarificationNotes = node{"clarification_notes"}.getStr("")
  validateTypedRecipe(result, path)

proc typedRecipeFromJsonStrict*(raw: string): TypedRecipe =
  typedRecipeFromJson(parseJsonStrict(raw))

proc typedRecipeFingerprint*(r: TypedRecipe): string =
  sha256Hex(canonicalJson(typedRecipeToJson(r)))

proc topologyNodeToJson*(t: TopologyNode): JsonNode =
  var deps = newJArray()
  for d in t.dependsOn: deps.add(%d)
  %*{"id": t.id, "kind": t.kind, "depends_on": deps}

proc nodeObservationToJson*(o: NodeObservation): JsonNode =
  var tools = newJArray()
  for t in o.toolCalls: tools.add(t)
  var ev = newJArray()
  for e in o.evidence: ev.add(e)
  %*{
    "node_id": o.nodeId,
    "kind": o.kind,
    "status": o.status,
    "mandate_goal": o.mandateGoal,
    "tool_calls": tools,
    "diff": o.diff,
    "evidence": ev,
    "cost_microusd": o.costMicroUsd,
    "stop_reason": o.stopReason,
    "input_fingerprint": o.inputFingerprint,
    "result_valid": o.resultValid
  }

proc nodeObservationFromJson*(node: JsonNode; path = "observation"): NodeObservation =
  requireObject(node, path)
  result.nodeId = node{"node_id"}.getStr("")
  result.kind = node{"kind"}.getStr("")
  result.status = node{"status"}.getStr("")
  result.mandateGoal = node{"mandate_goal"}.getStr("")
  result.diff = node{"diff"}.getStr("")
  result.costMicroUsd = node{"cost_microusd"}.getStr("0")
  result.stopReason = node{"stop_reason"}.getStr("")
  result.inputFingerprint = node{"input_fingerprint"}.getStr("")
  result.resultValid = node{"result_valid"}.getBool(false)
  if node{"tool_calls"}.kind == JArray:
    for t in node["tool_calls"]: result.toolCalls.add(t)
  if node{"evidence"}.kind == JArray:
    for e in node["evidence"]: result.evidence.add(e)

proc qualifiedExecutionToJson*(q: QualifiedExecution): JsonNode =
  var topo = newJArray()
  for t in q.topology: topo.add(topologyNodeToJson(t))
  var obs = newJArray()
  for o in q.observations: obs.add(nodeObservationToJson(o))
  var fq = newJArray()
  for f in q.framingQuestions: fq.add(%f)
  var ub = newJArray()
  for b in q.unresolvedBindings: ub.add(%b)
  var up = newJArray()
  for p in q.unsatisfiedPorts: up.add(%p)
  %*{
    "schema": (if q.schema.len > 0: q.schema else: QualifiedExecutionSchema),
    "recipe_id": q.recipeId,
    "recipe_version": q.recipeVersion,
    "plan_version": q.planVersion,
    "status": $q.status,
    "framing_questions": fq,
    "retained_hypothesis": q.retainedHypothesis,
    "topology": topo,
    "observations": obs,
    "unresolved_bindings": ub,
    "unsatisfied_ports": up,
    "stop_reason": q.stopReason,
    "reserved_budget_microusd": q.reservedBudgetMicroUsd,
    "fingerprint": q.fingerprint
  }

proc qualifiedExecutionFromJson*(node: JsonNode; path = "qualified_execution"): QualifiedExecution =
  requireObject(node, path)
  result.schema = node{"schema"}.getStr(QualifiedExecutionSchema)
  result.recipeId = node{"recipe_id"}.getStr("")
  result.recipeVersion = node{"recipe_version"}.getInt(0)
  result.planVersion = node{"plan_version"}.getInt(0)
  result.status = parseQualifyStatus(node{"status"}.getStr("invalid"))
  result.retainedHypothesis = node{"retained_hypothesis"}.getStr("")
  result.stopReason = node{"stop_reason"}.getStr("")
  result.reservedBudgetMicroUsd = node{"reserved_budget_microusd"}.getStr("0")
  result.fingerprint = node{"fingerprint"}.getStr("")
  if node{"framing_questions"}.kind == JArray:
    for f in node["framing_questions"]: result.framingQuestions.add(f.getStr)
  if node{"unresolved_bindings"}.kind == JArray:
    for b in node["unresolved_bindings"]: result.unresolvedBindings.add(b.getStr)
  if node{"unsatisfied_ports"}.kind == JArray:
    for p in node["unsatisfied_ports"]: result.unsatisfiedPorts.add(p.getStr)
  if node{"topology"}.kind == JArray:
    for t in node["topology"]:
      var deps: seq[string] = @[]
      if t{"depends_on"}.kind == JArray:
        for d in t["depends_on"]: deps.add(d.getStr)
      result.topology.add(TopologyNode(
        id: t{"id"}.getStr(""), kind: t{"kind"}.getStr(""), dependsOn: deps))
  if node{"observations"}.kind == JArray:
    for o in node["observations"]:
      result.observations.add(nodeObservationFromJson(o, path & ".observations"))
