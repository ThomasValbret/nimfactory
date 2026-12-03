## Typed-recipe public workflow helpers (domain-pure).
## Materialize sequential graph → project steps, deterministic prep,
## reuse eligibility, AGENTS.md nesting. No adapters / SDK / nimgraph.

import std/[json, os, strutils, tables, algorithm, sequtils, times]
import ../contracts/[typed_recipe, canonical, errors, planning]
import ./[types, typed_recipe_compile, plan_context]

type
  PrepPack* = object
    ok*: bool
    nodeId*: string
    agentsMdPresent*: bool
    agentsMdBytes*: int
    agentsMdExcerpt*: string
    manifestPaths*: seq[string]
    baseFingerprint*: string
    compactRefs*: seq[JsonNode]
    evidence*: JsonNode
    error*: string

  MaterializedPlan* = object
    ok*: bool
    steps*: seq[ProjectStep]
    planVersion*: PlanVersion
    mandateKey*: string
    mandate*: JsonNode
    topologyOrder*: seq[string]
    error*: string

proc roleForKind*(k: TypedNodeKind): string =
  case k
  of tnkPrep: "preparer"
  of tnkCoder: "implementer"
  of tnkVerify: "verifier"
  of tnkDecision: "decider"

proc criteriaForNode*(n: TypedRecipeNode): seq[string] =
  result = @[]
  for p in n.evidencePorts:
    if p.required:
      result.add("evidence:" & p.name)
  for c in n.mandate.constraints:
    let cs = c.strip()
    if cs.len > 0 and cs notin result:
      result.add(cs)
  for f in n.mandate.filesLikely:
    let p = f.strip().replace('\\', '/')
    if p.len > 0:
      let token = "file_exists:" & p
      if token notin result:
        result.add(token)

proc detectCycle*(topology: seq[TopologyNode]): tuple[ok: bool; error: string] =
  ## Pure cycle / unknown-dep check (no nimgraph). Illegal graphs rejected before spend.
  var byId = initTable[string, TopologyNode]()
  for t in topology:
    if t.id in byId:
      return (false, "duplicate_node:" & t.id)
    byId[t.id] = t
  for t in topology:
    for d in t.dependsOn:
      if d notin byId:
        return (false, "unknown_dependency:" & t.id & "←" & d)
  var visiting = initTable[string, bool]()
  var done = initTable[string, bool]()
  var stack: seq[string] = @[]
  proc dfs(id: string): bool =
    if id in done: return true
    if id in visiting:
      stack.add(id)
      return false
    visiting[id] = true
    stack.add(id)
    if id in byId:
      for d in byId[id].dependsOn:
        if not dfs(d): return false
    discard visiting.hasKey(id) # keep
    visiting.del(id)
    done[id] = true
    discard stack.pop()
    true
  for t in topology:
    stack = @[]
    if not dfs(t.id):
      return (false, "cycle:" & stack.join("→"))
  (true, "")

proc topoOrder*(topology: seq[TopologyNode]): seq[string] =
  var byId = initTable[string, TopologyNode]()
  var indeg = initTable[string, int]()
  for t in topology:
    byId[t.id] = t
    if t.id notin indeg: indeg[t.id] = 0
  for t in topology:
    for d in t.dependsOn:
      indeg[t.id] = indeg.getOrDefault(t.id, 0) + 1
  var q: seq[string] = @[]
  for id, deg in indeg.pairs:
    if deg == 0: q.add(id)
  q.sort()
  result = @[]
  while q.len > 0:
    let cur = q[0]
    q.delete(0)
    result.add(cur)
    for t in topology:
      if cur in t.dependsOn:
        indeg[t.id] = indeg[t.id] - 1
        if indeg[t.id] == 0:
          q.add(t.id)
          q.sort()

proc nestAgentsMdInMandate*(mandate: JsonNode; agentsMd: string): JsonNode =
  ## Nested AGENTS.md excerpt inside the node/project mandate (compact + deepenable).
  result = if mandate.isNil or mandate.kind != JObject: newJObject() else: mandate.copy()
  let excerpt =
    if agentsMd.len > 4_000: agentsMd[0 ..< 4_000] & "\n... (AGENTS.md truncated)"
    else: agentsMd
  result["agents_md_excerpt"] = %excerpt
  result["agents_md_present"] = %(agentsMd.len > 0)
  result["agents_md_bytes"] = %agentsMd.len
  result["agents_md_ref"] = %"AGENTS.md"

proc listManifestPaths*(cwd: string): seq[string] =
  result = @[]
  const candidates = [
    "recipe.json", "nimble.toml", "package.json", "pyproject.toml",
    "Cargo.toml", "go.mod", "Makefile", "AGENTS.md"
  ]
  for c in candidates:
    let p = cwd / c
    if fileExists(p) and not symlinkExists(p):
      result.add(c)
  result.sort()

proc compactRef*(kind, path, note: string; deepenable = true): JsonNode =
  %*{
    "kind": kind,
    "path": path,
    "note": note,
    "deepenable": deepenable
  }

proc buildDeterministicPrepPack*(
    cwd: string;
    node: TypedRecipeNode;
    recipe: TypedRecipe
): PrepPack =
  ## Deterministic preparation: manifests, AGENTS.md, base fingerprint, compact refs.
  ## No provider spend; no writes outside evidence assembly.
  result.nodeId = node.id
  result.ok = false
  if cwd.len == 0 or not dirExists(cwd):
    result.error = "prep cwd missing: " & cwd
    return
  let agents = loadAgentsMd(cwd)
  result.agentsMdPresent = agents.len > 0
  result.agentsMdBytes = agents.len
  result.agentsMdExcerpt =
    if agents.len > 2_000: agents[0 ..< 2_000] & "\n..."
    else: agents
  result.manifestPaths = listManifestPaths(cwd)
  ## Base fingerprint: sorted rel paths + sizes (deterministic, cheap).
  var entries: seq[string] = @[]
  for kind, path in walkDir(cwd):
    if kind != pcFile: continue
    let name = path.extractFilename
    if name.startsWith('.') or name in ["store.sqlite"]: continue
    try:
      entries.add(name & ":" & $getFileSize(path))
    except CatchableError:
      entries.add(name & ":?")
  entries.sort()
  result.baseFingerprint = sha256Hex(canonicalJson(%entries))
  result.compactRefs = @[
    compactRef("agents_md", "AGENTS.md",
      if result.agentsMdPresent: "present" else: "absent"),
    compactRef("base_state", ".", "fingerprint=" & result.baseFingerprint[0 .. min(11, result.baseFingerprint.high)]),
    compactRef("recipe", recipe.recipeId, "v" & $recipe.version)
  ]
  for m in result.manifestPaths:
    if m != "AGENTS.md":
      result.compactRefs.add(compactRef("manifest", m, "detected"))
  result.evidence = %*{
    "kind": "prep_pack",
    "schema": "nimfactory.prep-order/0.2",
    "node_id": node.id,
    "recipe_id": recipe.recipeId,
    "recipe_version": recipe.version,
    "agents_md_present": result.agentsMdPresent,
    "agents_md_bytes": result.agentsMdBytes,
    "agents_md_excerpt": result.agentsMdExcerpt,
    "manifest_paths": result.manifestPaths,
    "base_fingerprint": result.baseFingerprint,
    "compact_refs": result.compactRefs,
    "mandate_goal": node.mandate.goal,
    "deterministic": true,
    "provider_spend": false
  }
  result.ok = true

proc reuseEligible*(
    obs: NodeObservation;
    node: TypedRecipeNode;
    recipeVersion: int;
    depFingerprints: Table[string, string];
    policyHash = "";
    recipeCodeHash = "";
    baseFingerprint = ""
): bool =
  ## Eligibility = real node inputs: deps fingerprints, scope, policy, recipe code, bases.
  if not obs.resultValid and obs.status notin ["done", "preserved"]:
    return false
  let expected = nodeInputFingerprint(node, recipeVersion)
  if obs.inputFingerprint.len == 0 or obs.inputFingerprint != expected:
    return false
  ## Dependency fingerprints must match recorded evidence when present.
  if obs.evidence.len > 0:
    for e in obs.evidence:
      if e{"kind"}.getStr == "deps_fingerprint":
        let depsNode = e{"deps"}
        if not depsNode.isNil and depsNode.kind == JObject:
          for k, v in depsNode.pairs:
            if depFingerprints.getOrDefault(k, "") != v.getStr:
              return false
      if policyHash.len > 0 and e{"kind"}.getStr == "policy" and
         e{"hash"}.getStr.len > 0 and e{"hash"}.getStr != policyHash:
        return false
      if recipeCodeHash.len > 0 and e{"kind"}.getStr == "recipe_code" and
         e{"hash"}.getStr.len > 0 and e{"hash"}.getStr != recipeCodeHash:
        return false
      if baseFingerprint.len > 0 and e{"kind"}.getStr == "prep_pack" and
         e{"base_fingerprint"}.getStr.len > 0 and
         e{"base_fingerprint"}.getStr != baseFingerprint:
        return false
  true

proc invalidateDownstream*(
    q: var QualifiedExecution;
    changedNodeIds: openArray[string]
): seq[string] =
  ## Reactivate / invalidate observations that depend (transitively) on changed nodes.
  result = @[]
  var changed = initTable[string, bool]()
  for id in changedNodeIds: changed[id] = true
  var byId = initTable[string, TopologyNode]()
  for t in q.topology: byId[t.id] = t
  var progress = true
  while progress:
    progress = false
    for t in q.topology:
      if t.id in changed: continue
      for d in t.dependsOn:
        if d in changed:
          changed[t.id] = true
          progress = true
          break
  for i in 0 ..< q.observations.len:
    let id = q.observations[i].nodeId
    if id in changed and id notin changedNodeIds:
      if q.observations[i].status in ["done", "preserved", "pending"]:
        q.observations[i].status = "invalidated"
        q.observations[i].resultValid = false
        q.observations[i].stopReason = "upstream_changed"
        result.add(id)

proc ambiguityNeedsSpecialist*(
    node: TypedRecipeNode;
    ambiguitySignals: openArray[string]
): bool =
  ## Ambiguous build/test → RO specialist allowed; deterministic cases skip.
  if not node.needsSpecialist: return false
  if ambiguitySignals.len == 0: return false
  for s in ambiguitySignals:
    let low = s.strip().toLowerAscii
    if "test" in low or "build" in low or "ambiguous" in low or "incert" in low:
      return true
  false

proc materializePlanFromRecipe*(
    recipe: TypedRecipe;
    q: QualifiedExecution;
    projectId: string;
    cwd: string;
    planVersion: int
): MaterializedPlan =
  ## Sequential graph with real depends_on → ProjectSteps + mandate + plan version.
  result.ok = false
  result.mandateKey = "typed:" & recipe.recipeId & ":v" & $recipe.version
  let cycle = detectCycle(q.topology)
  if not cycle.ok:
    result.error = cycle.error
    return
  result.topologyOrder = topoOrder(q.topology)
  var nodeBy = initTable[string, TypedRecipeNode]()
  for n in recipe.nodes: nodeBy[n.id] = n
  let agents = loadAgentsMd(cwd)
  var mandate = %*{
    "goal": recipe.objective,
    "recipe_id": recipe.recipeId,
    "recipe_version": recipe.version,
    "qualified_status": $q.status,
    "fingerprint": q.fingerprint,
    "plan_version": planVersion,
    "provenance": "typed_recipe_publish",
    "hypothesis": q.retainedHypothesis,
    "files_likely": newJArray(),
    "constraints": newJArray(),
    "execution_mode": "tooled"
  }
  mandate = nestAgentsMdInMandate(mandate, agents)
  var filesLikely = newJArray()
  for n in recipe.nodes:
    for f in n.mandate.filesLikely:
      filesLikely.add(%f)
  mandate["files_likely"] = filesLikely
  result.mandate = mandate
  result.steps = @[]
  for id in result.topologyOrder:
    if id notin nodeBy: continue
    let n = nodeBy[id]
    var st = ProjectStep(
      id: n.id,
      title: n.title,
      dependsOn: n.dependsOn,
      status: ssPending,
      mandateKey: result.mandateKey,
      assignedRole: roleForKind(n.kind),
      assignedTo: "",
      criteria: criteriaForNode(n),
      result: %*{
        "typed_kind": $n.kind,
        "needs_specialist": n.needsSpecialist,
        "execution_mode": n.mandate.executionMode,
        "hypothesis": n.hypothesis
      }
    )
    ## Preserve valid reused observations as done when eligible.
    for o in q.observations:
      if o.nodeId == n.id and reuseEligible(o, n, recipe.version, initTable[string, string]()):
        st.status = ssDone
        st.result["reused"] = %true
        st.result["observation_status"] = %o.status
        break
    result.steps.add(st)
  if result.steps.len == 0:
    result.error = "no_steps_materialized"
    return
  result.planVersion = PlanVersion(
    version: planVersion,
    summary: "typed recipe " & recipe.recipeId & " v" & $recipe.version,
    hypothesis: q.retainedHypothesis,
    steps: result.steps,
    raw: %*{
      "summary": "typed recipe " & recipe.recipeId & " v" & $recipe.version,
      "hypothesis": q.retainedHypothesis,
      "provenance": "typed_recipe",
      "recipe_id": recipe.recipeId,
      "recipe_version": recipe.version,
      "fingerprint": q.fingerprint,
      "steps": result.steps.mapIt(%*{
        "id": it.id, "title": it.title, "depends_on": it.dependsOn,
        "postconditions": it.criteria, "role": it.assignedRole
      })
    }
  )
  result.ok = true

proc parseClarifyAnswers*(node: JsonNode): seq[ClarifyAnswer] =
  result = @[]
  if node.isNil: return
  if node.kind == JArray:
    for item in node:
      let q = item{"question"}.getStr.strip()
      let a = item{"answer"}.getStr.strip()
      if q.len > 0:
        result.add(ClarifyAnswer(question: q, answer: a))
  elif node.kind == JObject:
    for k, v in node.pairs:
      result.add(ClarifyAnswer(question: k, answer: v.getStr))

proc recipeCodeHash*(recipe: TypedRecipe): string =
  typedRecipeFingerprint(recipe)

proc markPrepObservation*(
    q: var QualifiedExecution;
    node: TypedRecipeNode;
    recipe: TypedRecipe;
    pack: PrepPack
) =
  let fp = nodeInputFingerprint(node, recipe.version)
  for i in 0 ..< q.observations.len:
    if q.observations[i].nodeId == node.id:
      q.observations[i].status = "done"
      q.observations[i].resultValid = pack.ok
      q.observations[i].inputFingerprint = fp
      q.observations[i].evidence = @[pack.evidence]
      q.observations[i].costMicroUsd = "0"
      q.observations[i].stopReason = (if pack.ok: "deterministic_prep" else: pack.error)
      q.observations[i].mandateGoal = node.mandate.goal
      return
  q.observations.add(NodeObservation(
    nodeId: node.id,
    kind: $node.kind,
    status: "done",
    mandateGoal: node.mandate.goal,
    toolCalls: @[],
    diff: "",
    evidence: @[pack.evidence],
    costMicroUsd: "0",
    stopReason: (if pack.ok: "deterministic_prep" else: pack.error),
    inputFingerprint: fp,
    resultValid: pack.ok
  ))

proc findRecipeNode*(recipe: TypedRecipe; id: string): tuple[found: bool; node: TypedRecipeNode] =
  for n in recipe.nodes:
    if n.id == id:
      return (true, n)
  (false, TypedRecipeNode())
