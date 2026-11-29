## Unit & integration tests for LocalExecutorPort and NimgraphExecutorAdapter
## (pure core DAG execution, fecDependencyCycle rejection, validateProjectStepDag,
## and strict isolation from nimgraph/{llm,tools,store}).

import std/[json, options, os, strutils]
import nimfactory/contracts/[ports, errors, result]
import nimfactory/adapters/nimgraph/executor_adapter
import core/[ids, types]

# 1. NimgraphExecutorAdapter executes a valid DAG via ExecutorPort.runGraph.
block validDagExecution:
  let startRunner = NodeRunner(
    run: proc(ctx: NodeContext): NodeOutcome {.gcsafe.} =
      NodeOutcome(
        outbound: @[Envelope(
          schemaVersion: CurrentSchemaVersion,
          id: "m1",
          kind: mkControl,
          channelId: ChannelId("ch"),
          fromNode: ctx.node.id,
          toNode: some(NodeId("step1")),
          step: ctx.step,
          payload: newJNull(),
          interlocutorId: ctx.node.interlocutorId,
          meta: newJNull()
        )]
      )
  )
  let stepRunner = NodeRunner(
    run: proc(ctx: NodeContext): NodeOutcome {.gcsafe.} =
      NodeOutcome(
        deltas: @[Delta(
          slotId: SlotId("counter"),
          op: doSet,
          value: %42,
          reason: "computed"
        )],
        outbound: @[Envelope(
          schemaVersion: CurrentSchemaVersion,
          id: "m2",
          kind: mkControl,
          channelId: ChannelId("ch"),
          fromNode: ctx.node.id,
          toNode: some(NodeId("end")),
          step: ctx.step,
          payload: newJNull(),
          interlocutorId: ctx.node.interlocutorId,
          meta: newJNull()
        )]
      )
  )
  let adapter = newNimgraphExecutorAdapter(registry = @[
    ("start_f", startRunner),
    ("step_f", stepRunner)
  ])
  let port: ExecutorPort = adapter
  let graphJson = %*{
    "schemaVersion": "1.0",
    "id": "g-ok",
    "name": "Valid DAG",
    "entryNode": "start",
    "maxSteps": 10,
    "conflictPolicy": "fail_closed",
    "slots": [
      {"id": "counter", "slotType": "int", "required": false, "defaultValue": 0}
    ],
    "channels": [
      {"id": "ch", "semantics": "direct", "capacity": 0, "allowedKinds": ["control"]}
    ],
    "nodes": [
      {"id": "start", "category": "start", "factoryId": "start_f"},
      {"id": "step1", "category": "tool", "factoryId": "step_f", "writes": ["counter"]},
      {"id": "end", "category": "end"}
    ],
    "edges": [
      {"id": "e1", "fromNode": "start", "toNode": "step1", "kind": "control", "channelId": "ch"},
      {"id": "e2", "fromNode": "step1", "toNode": "end", "kind": "control", "channelId": "ch"}
    ]
  }
  let res = port.runGraph(graphJson, "run-ng-1", %*{"counter": 1})
  doAssert res{"ok"}.getBool
  doAssert res{"status"}.getStr == "completed"
  doAssert res{"state"}{"slots"}{"counter"}.getInt == 42, $res{"state"}
  echo "nimgraph_adapter_valid_dag: ok"

# 2. Cyclic GraphDef raises fecDependencyCycle.
block cyclicGraphRejected:
  let adapter = newNimgraphExecutorAdapter()
  let port: ExecutorPort = adapter
  let cyclicJson = %*{
    "schemaVersion": "1.0",
    "id": "g-cycle",
    "name": "Cyclic DAG",
    "entryNode": "start",
    "maxSteps": 10,
    "conflictPolicy": "fail_closed",
    "slots": [],
    "channels": [
      {"id": "ch", "semantics": "direct", "capacity": 0, "allowedKinds": ["control"]}
    ],
    "nodes": [
      {"id": "start", "category": "start"},
      {"id": "a", "category": "tool", "factoryId": "f"},
      {"id": "b", "category": "tool", "factoryId": "f"},
      {"id": "end", "category": "end"}
    ],
    "edges": [
      {"id": "e1", "fromNode": "start", "toNode": "a", "kind": "control", "channelId": "ch"},
      {"id": "e2", "fromNode": "a", "toNode": "b", "kind": "control", "channelId": "ch"},
      {"id": "e3", "fromNode": "b", "toNode": "a", "kind": "control", "channelId": "ch"},
      {"id": "e4", "fromNode": "b", "toNode": "end", "kind": "control", "channelId": "ch"}
    ]
  }
  var caughtCycle = false
  try:
    discard port.runGraph(cyclicJson, "run-ng-cyc", newJObject())
  except FactoryError as e:
    doAssert e.code == fecDependencyCycle, $e.code & ": " & e.msg
    caughtCycle = true
  doAssert caughtCycle, "cyclic graph must raise fecDependencyCycle"
  echo "nimgraph_adapter_cycle_rejected: ok"

# 3. validateProjectStepDag computes topological order & detects cycles.
block stepDagValidation:
  let valid = validateProjectStepDag(@[
    (id: "step_b", dependsOn: @["step_a"]),
    (id: "step_c", dependsOn: @["step_b"]),
    (id: "step_a", dependsOn: @[])
  ])
  doAssert valid.res.status == rsOk, valid.res.errorReason
  doAssert valid.order == @["step_a", "step_b", "step_c"], $valid.order

  let cyc = validateProjectStepDag(@[
    (id: "x", dependsOn: @["y"]),
    (id: "y", dependsOn: @["x"])
  ])
  doAssert cyc.res.status == rsFailed
  doAssert cyc.res.errorCode == $fecDependencyCycle, cyc.res.errorCode
  echo "nimgraph_adapter_step_dag: ok"

# 4. Adapter source strictly imports core/* only (never nimgraph/{llm,tools,store}).
block adapterBoundaryGuard:
  let src = readFile("src/nimfactory/adapters/nimgraph/executor_adapter.nim")
  for line in src.splitLines():
    let t = line.strip()
    if t.startsWith("import ") or t.startsWith("from "):
      doAssert "llm" notin t and "tools" notin t and "store" notin t,
        "forbidden nimgraph import in executor_adapter: " & t
  echo "nimgraph_adapter_boundary: ok"

echo "test_nimgraph_executor_adapter: ok"
