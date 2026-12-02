## Map typed-recipe topology onto nimgraph GraphDef (reuse existing DAG validator).
## Adapters only — project/ never imports nimgraph.

import std/[json, tables, strutils]
import ../../contracts/[typed_recipe, result]
import ./executor_adapter

proc typedRecipeTopologyToStepDag*(
    topology: seq[TopologyNode]
): seq[tuple[id: string; dependsOn: seq[string]]] =
  result = @[]
  for t in topology:
    result.add((id: t.id, dependsOn: t.dependsOn))

proc validateTypedRecipeTopology*(
    topology: seq[TopologyNode]
): tuple[ok: bool; order: seq[string]; error: string; graphMeta: JsonNode] =
  ## Reuses validateProjectStepDag → GraphDef + nimgraph validateGraph.
  let steps = typedRecipeTopologyToStepDag(topology)
  let (res, order) = validateProjectStepDag(steps)
  result.order = order
  result.graphMeta = %*{
    "backend": "nimgraph",
    "schema": "GraphDef",
    "node_count": topology.len,
    "order": order
  }
  if res.status != rsOk:
    result.ok = false
    result.error = res.errorReason
    result.graphMeta["ok"] = %false
    result.graphMeta["error"] = %res.errorReason
  else:
    result.ok = true
    result.error = ""
    result.graphMeta["ok"] = %true

proc attachGraphValidation*(q: var QualifiedExecution): JsonNode =
  let v = validateTypedRecipeTopology(q.topology)
  result = v.graphMeta
  if not v.ok and q.status == qsReady:
    ## Topology failure blocks spend even if framing/bindings were fine.
    q.status = qsInvalid
    q.stopReason = "topology_invalid: " & v.error
