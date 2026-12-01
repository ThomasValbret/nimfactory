## ExecutorPort adapter backed by vendor/nimgraph pure core DAG/runtime.
## Imports ONLY std/*, nimfactory/contracts/*, adapters/nimgraph bridges, and
## core/{ids,types,graph,validate,runtime} (NEVER nimgraph/{llm,tools,store}).

import std/[json, options, tables, algorithm, strutils]
import ../../contracts/[ports, errors, result]
import core/[ids, types, graph, validate, runtime]
import ./[lease_bridge, accounting_bridge, human_bridge]

export NodeRegistry, NodeRegistryEntry, NodeRunner, NodeContext, NodeOutcome
export NodeId, ChannelId, SlotId, EdgeId, RunId
export GraphDef, NodeDef, EdgeDef, ChannelDef, SlotDecl, Delta, Envelope
export RunResult, RunStatus, RuntimeError, ValidationResult
export LeaseStore, AccountingSink, defaultGraphLeaseStore, budgetLedgerAsAccountingSink
export HumanInputPort, HumanDecisionStore, defaultGraphHumanStore, withGraphHumanPort,
       humanPortFromStore, submitHumanDecision

type
  NimgraphExecutorAdapter* = ref object of ExecutorPort
    registry*: NodeRegistry
    strictErrorPaths*: bool
    concurrent*: bool
    maxWorkers*: int
    leaseStore*: Option[LeaseStore]
    leaseTtlMs*: int64
    accountingSink*: Option[AccountingSink]
    accountingLedger*: BudgetLedger
    accountingCeilingMicroUsd*: int64
    humanStore*: Option[HumanDecisionStore]
    humanPort*: Option[HumanInputPort]

proc newNimgraphExecutorAdapter*(
    registry: NodeRegistry = @[];
    strictErrorPaths = false;
    concurrent = false;
    maxWorkers = 4;
    leaseStore: Option[LeaseStore] = none(LeaseStore);
    leaseTtlMs: int64 = 0;
    accountingSink: Option[AccountingSink] = none(AccountingSink);
    accountingLedger: BudgetLedger = nil;
    accountingCeilingMicroUsd: int64 = 1_000_000'i64;
    humanStore: Option[HumanDecisionStore] = none(HumanDecisionStore);
    humanPort: Option[HumanInputPort] = none(HumanInputPort)): NimgraphExecutorAdapter =
  NimgraphExecutorAdapter(
    registry: registry,
    strictErrorPaths: strictErrorPaths,
    concurrent: concurrent,
    maxWorkers: maxWorkers,
    leaseStore: leaseStore,
    leaseTtlMs: leaseTtlMs,
    accountingSink: accountingSink,
    accountingLedger: accountingLedger,
    accountingCeilingMicroUsd: accountingCeilingMicroUsd,
    humanStore: humanStore,
    humanPort: humanPort
  )

proc buildInitialValues(g: GraphDef; inputs: JsonNode): seq[tuple[slotId: SlotId, value: JsonNode]] =
  result = @[]
  if inputs.isNil or inputs.kind != JObject:
    return
  var declared = initTable[string, bool]()
  for s in g.slots:
    declared[$s.id] = true
  for k, v in inputs.pairs:
    if k in declared:
      result.add((slotId: SlotId(k), value: v))

method runGraph*(
    e: NimgraphExecutorAdapter;
    graphJson: JsonNode;
    runId: string;
    inputs: JsonNode): JsonNode =
  let parsed = graphFromJson(graphJson)
  if parsed.issue.isSome:
    let iss = parsed.issue.get()
    raise newFactoryError(fecValidationFailed, iss.code & ": " & iss.message, phase = "nimgraph_adapter")

  let g = parsed.graph
  let valRes = validateGraph(g, e.strictErrorPaths)
  if valRes.hasCycles:
    raise newFactoryError(fecDependencyCycle,
      "nimgraph DAG validation detected a cycle in graph " & g.id,
      phase = "nimgraph_adapter")
  if not valRes.ok:
    let first = valRes.issues[0]
    raise newFactoryError(fecValidationFailed,
      first.code & ": " & first.message, phase = "nimgraph_adapter")

  let exec =
    if e.concurrent: concurrentExecutor(e.maxWorkers)
    else: sequentialExecutor()
  let leaseCfg = withGraphLease(e.leaseStore, e.leaseTtlMs)
  let sink =
    if e.accountingSink.isSome: e.accountingSink
    elif not e.accountingLedger.isNil:
      some(budgetLedgerAsAccountingSink(e.accountingLedger, e.accountingCeilingMicroUsd))
    else:
      none(AccountingSink)
  let humanCfg = withGraphHumanPort(e.humanStore, e.humanPort)
  e.humanStore = humanCfg.store
  e.humanPort = humanCfg.port
  let cfg = RunConfig(
    runId: RunId(if runId.strip().len > 0: runId.strip() else: "run-1"),
    executor: exec,
    channelRouter: some(directControlRouter()),
    initialValues: buildInitialValues(g, inputs),
    strictErrorPaths: e.strictErrorPaths,
    leaseStore: leaseCfg.store,
    leaseTtlMs: leaseCfg.ttlMs,
    accountingSink: sink,
    humanPort: humanCfg.port
  )
  let runRes = runtime.runGraph(g, e.registry, cfg)
  let errNode =
    if runRes.error.isSome: runtimeErrorToJson(runRes.error.get())
    else: newJNull()
  %*{
    "ok": (runRes.status == rsCompleted),
    "status": $runRes.status,
    "run_id": $cfg.runId,
    "graph_id": g.id,
    "graph_hash": runRes.trace.graphHash,
    "state": stateToJson(runRes.finalState),
    "trace_count": runRes.trace.records.len,
    "error": errNode
  }

proc makeDagOk(order: seq[string]): CommonResult =
  result = defaultResult(rsOk)
  result.outputs = %*{"order": order}

proc makeDagErr(code, reason: string): CommonResult =
  result = defaultResult(rsFailed)
  result.errorCode = code
  result.errorPhase = "nimgraph_adapter"
  result.errorReason = reason

proc validateProjectStepDag*(
    steps: seq[tuple[id: string; dependsOn: seq[string]]]): tuple[
    res: CommonResult; order: seq[string]] =
  ## Translates ProjectStep dependencies into a nimgraph core GraphDef, validates
  ## acyclicity via validateGraph, and returns deterministic topological order.
  if steps.len == 0:
    return (makeDagOk(@[]), @[])

  var idSet = initTable[string, bool]()
  for st in steps:
    let sid = st.id.strip()
    if sid.len == 0:
      return (makeDagErr($fecMissingRequiredInput, "empty step id"), @[])
    if sid in idSet:
      return (makeDagErr($fecValidationFailed, "duplicate step id: " & sid), @[])
    idSet[sid] = true

  for st in steps:
    for dep in st.dependsOn:
      if dep notin idSet:
        return (makeDagErr(
          $fecValidationFailed,
          "step '" & st.id & "' references missing dependency '" & dep & "'"
        ), @[])

  let startId = NodeId("__dag_start__")
  let endId = NodeId("__dag_end__")
  let ctrlChan = ChannelId("ch_ctrl")
  var nodes: seq[NodeDef] = @[
    NodeDef(id: startId, category: ncStart),
    NodeDef(id: endId, category: ncEnd)
  ]
  var hasDependents = initTable[string, bool]()
  for st in steps:
    for dep in st.dependsOn:
      hasDependents[dep] = true

  var edges: seq[EdgeDef] = @[]
  var edgeSeq = 0
  for st in steps:
    nodes.add(NodeDef(
      id: NodeId(st.id),
      category: ncTool,
      factoryId: "project_step"
    ))
    if st.dependsOn.len == 0:
      inc edgeSeq
      edges.add(EdgeDef(
        id: EdgeId("e_" & $edgeSeq),
        fromNode: startId,
        toNode: NodeId(st.id),
        kind: mkControl,
        channelId: ctrlChan
      ))
    else:
      for dep in st.dependsOn:
        inc edgeSeq
        edges.add(EdgeDef(
          id: EdgeId("e_" & $edgeSeq),
          fromNode: NodeId(dep),
          toNode: NodeId(st.id),
          kind: mkControl,
          channelId: ctrlChan
        ))
    if st.id notin hasDependents:
      inc edgeSeq
      edges.add(EdgeDef(
        id: EdgeId("e_" & $edgeSeq),
        fromNode: NodeId(st.id),
        toNode: endId,
        kind: mkControl,
        channelId: ctrlChan
      ))

  let g = GraphDef(
    schemaVersion: CurrentSchemaVersion,
    id: "project-step-dag",
    name: "ProjectStep DAG",
    entryNode: startId,
    maxSteps: max(16, steps.len * 4),
    conflictPolicy: cpFailClosed,
    slots: @[],
    channels: @[ChannelDef(
      id: ctrlChan,
      semantics: csDirect,
      capacity: 0,
      allowedKinds: @[mkControl]
    )],
    nodes: nodes,
    edges: edges,
    meta: newJNull()
  )
  let valRes = validateGraph(g)
  if valRes.hasCycles:
    return (makeDagErr($fecDependencyCycle, "step dependency cycle detected"), @[])
  if not valRes.ok:
    return (makeDagErr($fecValidationFailed, valRes.issues[0].message), @[])

  # Deterministic Kahn topological sort preserving slice order when ready.
  var inDeg = initTable[string, int]()
  var adj = initTable[string, seq[string]]()
  var orderIdx = initTable[string, int]()
  for idx, st in steps:
    inDeg[st.id] = st.dependsOn.len
    adj[st.id] = @[]
    orderIdx[st.id] = idx
  for st in steps:
    for dep in st.dependsOn:
      adj[dep].add(st.id)

  var ready: seq[string] = @[]
  for st in steps:
    if inDeg[st.id] == 0:
      ready.add(st.id)

  var topo: seq[string] = @[]
  while ready.len > 0:
    ready.sort(proc(a, b: string): int = cmp(orderIdx[a], orderIdx[b]))
    let cur = ready[0]
    ready.delete(0)
    topo.add(cur)
    for nxt in adj[cur]:
      inDeg[nxt] = inDeg[nxt] - 1
      if inDeg[nxt] == 0:
        ready.add(nxt)

  if topo.len != steps.len:
    return (makeDagErr($fecDependencyCycle, "step dependency cycle detected during topological sort"), @[])

  (makeDagOk(topo), topo)
