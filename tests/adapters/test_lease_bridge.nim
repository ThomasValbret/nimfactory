## Acceptance: DAG runs consume nimgraph LeaseStore via the executor adapter.

import std/[json, options]
import nimfactory/contracts/[ports, stubs]
import nimfactory/adapters/nimgraph/[executor_adapter, lease_bridge]
import core/[ids, types, lease]

block defaultGraphLeaseStoreInstalls:
  let packed = withGraphLease()
  doAssert packed.store.isSome
  doAssert packed.ttlMs == DefaultLeaseTtlMs
  let ls = packed.store.get()
  let id = ActivationId(runId: RunId("run-a"), nodeId: NodeId("n1"), branch: "main", attempt: 0)
  let acq = ls.acquire(id, nowMs = 1_000, ttlMs = 5_000)
  doAssert acq.status == lasAcquired
  let busy = ls.acquire(id, nowMs = 1_500, ttlMs = 5_000)
  doAssert busy.status == lasBusy

block executorWiresLeaseAndLedger:
  let startRunner = NodeRunner(
    run: proc(ctx: NodeContext): NodeOutcome {.gcsafe.} =
      NodeOutcome(
        outbound: @[Envelope(
          schemaVersion: CurrentSchemaVersion,
          id: "m1",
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
  let ledger = newMemoryBudgetLedger(ceilingMicroUsd = 50_000)
  let adapter = newNimgraphExecutorAdapter(
    registry = @[("start_f", startRunner)],
    accountingLedger = ledger,
    accountingCeilingMicroUsd = 50_000
  )
  let graphJson = %*{
    "schemaVersion": "1.0",
    "id": "g-lease",
    "name": "Lease wire",
    "entryNode": "start",
    "maxSteps": 10,
    "conflictPolicy": "fail_closed",
    "slots": [],
    "channels": [
      {"id": "ch", "semantics": "direct", "capacity": 0, "allowedKinds": ["control"]}
    ],
    "nodes": [
      {"id": "start", "category": "start", "factoryId": "start_f"},
      {"id": "end", "category": "end"}
    ],
    "edges": [
      {"id": "e1", "fromNode": "start", "toNode": "end", "kind": "control", "channelId": "ch"}
    ]
  }
  let res = adapter.runGraph(graphJson, "run-lease-1", newJObject())
  doAssert res["ok"].getBool, $res
  doAssert not adapter.accountingLedger.isNil

echo "test_lease_bridge: ok"
