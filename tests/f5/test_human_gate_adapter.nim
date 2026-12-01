## F5: HumanInputPort wired through NimgraphExecutorAdapter (M8 lot D).

import std/[json, options]
import nimfactory/adapters/nimgraph/[human_bridge, executor_adapter]
import core/[ids, types]

block storePollConfirm:
  resetSharedProjectHumanStore()
  let st = newHumanDecisionStore()
  submitHumanDecision(st, "run-a", "gate",
    approveStepPayload("ok"), approved = true, reason = "ok")
  let port = humanPortFromStore(st)
  let polled = port.poll(RunId("run-a"), NodeId("gate"))
  doAssert polled.found
  doAssert polled.payload{"approved"}.getBool
  let conf = port.confirm(RunId("run-a"), NodeId("gate"), polled.payload)
  doAssert conf.approved
  doAssert conf.reason == "ok"

block denyConfirmFailClosed:
  let st = newHumanDecisionStore()
  submitHumanDecision(st, "run-b", "gate",
    rejectStepPayload("no"), approved = false, reason = "no")
  let port = humanPortFromStore(st)
  let conf = port.confirm(RunId("run-b"), NodeId("gate"), %*{"approved": false})
  doAssert not conf.approved
  doAssert conf.reason == "no"

block withGraphHumanPortDefaults:
  let packed = withGraphHumanPort()
  doAssert packed.store.isSome
  doAssert packed.port.isSome
  submitHumanDecision(packed.store.get(), "r", "n", %*{"approved": true})
  let got = packed.port.get().poll(RunId("r"), NodeId("n"))
  doAssert got.found

block executorWiresHumanPortWaitingThenResume:
  ## Minimal ncHuman graph: waiting without input, completes after approve payload.
  resetSharedProjectHumanStore()
  let st = newHumanDecisionStore()
  let adapter = newNimgraphExecutorAdapter(humanStore = some(st))
  let graphJson = %*{
    "schemaVersion": "1.1",
    "id": "g-human",
    "name": "Human gate wire",
    "entryNode": "start",
    "maxSteps": 8,
    "conflictPolicy": "fail_closed",
    "slots": [
      {"id": "decision", "slotType": "object", "required": false, "defaultValue": {}}
    ],
    "channels": [
      {"id": "ch", "semantics": "direct", "capacity": 0, "allowedKinds": ["control", "data"]}
    ],
    "nodes": [
      {"id": "start", "category": "start"},
      {"id": "gate", "category": "human", "writes": ["decision"],
       "config": {"outputSlot": "decision"}},
      {"id": "end", "category": "end"}
    ],
    "edges": [
      {"id": "e1", "fromNode": "start", "toNode": "gate", "kind": "control", "channelId": "ch"},
      {"id": "e2", "fromNode": "gate", "toNode": "end", "kind": "data", "channelId": "ch"}
    ]
  }
  let waiting = adapter.runGraph(graphJson, "run-h1", newJObject())
  doAssert waiting{"status"}.getStr == "waiting", $waiting
  submitHumanDecision(st, "run-h1", "gate",
    %*{"approved": true, "reviewer": "studio"}, approved = true, reason = "studio")
  # Re-run same graph id with input present → completed (continuous path).
  let done = adapter.runGraph(graphJson, "run-h1", newJObject())
  doAssert done{"ok"}.getBool, $done
  doAssert done{"status"}.getStr == "completed", $done

echo "test_human_gate_adapter: ok"
