## M11 Étape 6 — workflow draft composer + versioned candidate file edit.
## Offline-first: validate ports/edges, persist draft, publish via typed recipe,
## apply user edits as engine effects with revision / base-hash control.

import std/[os, json, strutils, sequtils, tables, algorithm]
import nimfactory/contracts/[ports, errors, typed_recipe]
import ./types
import ./store
import ./tree_id
import ./pipeline
import ./product_commands

const
  WorkflowDraftSchema* = "nimfactory.workflow-draft/0.1"
  WriterKinds = ["coder"]

type
  DraftValidation* = object
    ok*: bool
    errors*: seq[string]
    invalidEdges*: seq[JsonNode]
    writeConcurrencyBlocked*: bool

proc draftBaseVersion*(draft: JsonNode): int =
  if draft.isNil or draft.kind != JObject: return -1
  result = draft{"base_plan_version"}.getInt(-1)
  if result < 0:
    result = draft{"expected_plan_version"}.getInt(-1)

proc kindOf(node: JsonNode): string =
  node{"kind"}.getStr.strip().toLowerAscii()

proc isWriter(kind: string): bool =
  kind in WriterKinds

proc validateWorkflowDraft*(draft: JsonNode): DraftValidation =
  ## Refuse illegal edges / kinds / cycles / unsequenced writers before publish.
  result.ok = true
  result.errors = @[]
  result.invalidEdges = @[]
  result.writeConcurrencyBlocked = false
  if draft.isNil or draft.kind != JObject:
    result.ok = false
    result.errors.add("draft must be a JSON object")
    return
  let nodes = draft{"nodes"}
  if nodes.isNil or nodes.kind != JArray or nodes.len == 0:
    result.ok = false
    result.errors.add("draft.nodes required (non-empty array)")
    return
  var byId = initTable[string, JsonNode]()
  var writers: seq[string] = @[]
  for n in nodes:
    if n.kind != JObject:
      result.ok = false
      result.errors.add("each node must be an object")
      continue
    let id = n{"id"}.getStr.strip()
    if id.len == 0:
      result.ok = false
      result.errors.add("node.id required")
      continue
    if byId.hasKey(id):
      result.ok = false
      result.errors.add("duplicate node id: " & id)
      continue
    let kind = kindOf(n)
    try:
      discard parseTypedNodeKind(kind)
    except CatchableError:
      result.ok = false
      result.errors.add("unknown node kind for " & id & ": " & kind)
      let edge = %*{"from": id, "to": id, "reason": "unknown_kind"}
      result.invalidEdges.add(edge)
      continue
    byId[id] = n
    if isWriter(kind):
      writers.add(id)

  ## Edge validity: depends_on must exist; decision may not feed prep/coder;
  ## verify may not depend on decision; no self-loop.
  for id, n in byId.pairs:
    let kind = kindOf(n)
    let deps = n{"depends_on"}
    if deps.isNil or deps.kind != JArray: continue
    for d in deps:
      let dep = d.getStr.strip()
      if dep.len == 0: continue
      if dep == id:
        result.ok = false
        result.errors.add("self-dependency forbidden: " & id)
        result.invalidEdges.add(%*{"from": id, "to": dep, "reason": "self_loop"})
        continue
      if not byId.hasKey(dep):
        result.ok = false
        result.errors.add("unknown dependency " & dep & " for " & id)
        result.invalidEdges.add(%*{"from": dep, "to": id, "reason": "unknown_node"})
        continue
      let depKind = kindOf(byId[dep])
      if depKind == "decision" and kind in ["prep", "coder", "verify"]:
        result.ok = false
        result.errors.add("illegal edge decision→" & kind & " (" & dep & "→" & id & ")")
        result.invalidEdges.add(%*{"from": dep, "to": id, "reason": "decision_feeds_upstream"})
      if kind == "prep" and depKind == "verify":
        result.ok = false
        result.errors.add("illegal edge verify→prep (" & dep & "→" & id & ")")
        result.invalidEdges.add(%*{"from": dep, "to": id, "reason": "verify_to_prep"})

  ## Cycle detection (DFS).
  var visiting = initTable[string, bool]()
  var visited = initTable[string, bool]()
  proc dfs(id: string): bool =
    if visiting.getOrDefault(id, false): return true
    if visited.getOrDefault(id, false): return false
    visiting[id] = true
    let deps = byId[id]{"depends_on"}
    if deps != nil and deps.kind == JArray:
      for d in deps:
        let dep = d.getStr.strip()
        if dep.len > 0 and byId.hasKey(dep):
          if dfs(dep): return true
    visiting[id] = false
    visited[id] = true
    false
  for id in byId.keys:
    if dfs(id):
      result.ok = false
      result.errors.add("cycle detected involving " & id)
      result.invalidEdges.add(%*{"from": id, "to": id, "reason": "cycle"})
      break

  ## Join node must list every parallel branch it closes.
  for id, n in byId.pairs:
    if kindOf(n) != "decision": continue
    let deps = n{"depends_on"}
    if deps.isNil or deps.kind != JArray or deps.len < 1:
      result.ok = false
      result.errors.add("decision join " & id & " requires at least one dependency")
      result.invalidEdges.add(%*{"from": "", "to": id, "reason": "join_missing_upstream"})

  ## Unsequenced writers: two coder nodes with neither depending (transitively)
  ## on the other → block until write concurrency is qualified.
  if writers.len >= 2:
    proc reaches(src, dst: string): bool =
      var stack = @[src]
      var seen = initTable[string, bool]()
      while stack.len > 0:
        let cur = stack.pop()
        if seen.getOrDefault(cur, false): continue
        seen[cur] = true
        if cur == dst: return true
        let deps = byId[cur]{"depends_on"}
        if deps != nil and deps.kind == JArray:
          for d in deps:
            let dep = d.getStr.strip()
            if dep.len > 0 and byId.hasKey(dep):
              stack.add(dep)
      false
    for i in 0 ..< writers.len:
      for j in i + 1 ..< writers.len:
        let a = writers[i]
        let b = writers[j]
        if not reaches(a, b) and not reaches(b, a):
          result.writeConcurrencyBlocked = true
          result.ok = false
          result.errors.add(
            "unsequenced writers " & a & " and " & b &
            " (write concurrency not qualified; declare sequencing)")
          result.invalidEdges.add(%*{
            "from": a, "to": b, "reason": "unsequenced_writers"
          })

  ## Optional: try full typed-recipe parse when schema present.
  if draft{"schema"}.getStr == TypedRecipeSchema or
     draft{"recipe_id"}.getStr.len > 0:
    try:
      let recipe = typedRecipeFromJson(draft)
      validateTypedRecipe(recipe)
    except CatchableError as e:
      result.ok = false
      result.errors.add("typed_recipe: " & e.msg)

proc ensureDraftEnvelope(draft: JsonNode; basePlanVersion: int): JsonNode =
  result = if draft.isNil: newJObject() else: draft.copy()
  if result{"schema"}.getStr.len == 0:
    result["schema"] = %WorkflowDraftSchema
  if not result.hasKey("base_plan_version"):
    result["base_plan_version"] = %basePlanVersion
  if not result.hasKey("draft_revision"):
    result["draft_revision"] = %1
  else:
    result["draft_revision"] = %(result{"draft_revision"}.getInt(0) + 1)

proc projectSaveWorkflowDraft*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "save_workflow_draft") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    var draft = req.workflowDraftJson
    if draft.isNil or draft.kind != JObject:
      result.ok = false
      result.verdict = "invalid"
      result.message = "save_workflow_draft requires payload.workflow_draft object"
      result.doc = doc
      result.report = dReport("save_workflow_draft", doc)
      return
    if req.expectPlanVersion and
       draftBaseVersion(draft) >= 0 and
       draftBaseVersion(draft) != doc.currentPlanVersion:
      result.ok = false
      result.verdict = "stale_plan_version"
      result.message = "draft base_plan_version=" & $draftBaseVersion(draft) &
        " but project is at v" & $doc.currentPlanVersion
      result.doc = doc
      result.report = dReport("save_workflow_draft", doc)
      return
    let existing = doc.workflowDraft
    if existing != nil and existing.kind == JObject and
       req.expectPlanVersion and
       existing{"draft_revision"}.getInt(0) > 0 and
       draft{"expected_draft_revision"}.getInt(-1) >= 0 and
       draft{"expected_draft_revision"}.getInt != existing{"draft_revision"}.getInt:
      result.ok = false
      result.verdict = "stale_draft"
      result.message = "expected draft_revision=" &
        $draft{"expected_draft_revision"}.getInt &
        " but stored=" & $existing{"draft_revision"}.getInt
      result.doc = doc
      result.report = dReport("save_workflow_draft", doc)
      return
    let validation = validateWorkflowDraft(draft)
    draft = ensureDraftEnvelope(draft, doc.currentPlanVersion)
    draft["validation_ok"] = %validation.ok
    draft["validation_errors"] = %validation.errors
    draft["invalid_edges"] = %validation.invalidEdges
    draft["write_concurrency_blocked"] = %validation.writeConcurrencyBlocked
    doc.workflowDraft = draft
    doc.lastVerdict = if validation.ok: "draft_saved" else: "draft_invalid"
    doc.nextAction = if validation.ok: "publish_workflow_draft" else: "save_workflow_draft"
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "project.workflow_draft_saved",
      eventPayload = %*{
        "draft_revision": draft{"draft_revision"}.getInt,
        "validation_ok": validation.ok,
        "command_id": req.commandId
      })
    result.ok = validation.ok
    result.verdict = if validation.ok: "draft_saved" else: "draft_invalid"
    result.message =
      if validation.ok: "workflow draft saved"
      else: validation.errors.join("; ")
    result.doc = doc
    result.report = dReport("save_workflow_draft", doc)
    result.report["workflow_draft"] = draft
    result.report["validation_ok"] = %validation.ok
    result.report["invalid_edges"] = %validation.invalidEdges

proc draftToTypedRecipeJson(draft: JsonNode): JsonNode =
  ## Promote a validated composer draft into typed-recipe shape for attach/publish.
  result = draft.copy()
  result["schema"] = %TypedRecipeSchema
  if result{"recipe_id"}.getStr.len == 0:
    result["recipe_id"] = %("composer-" & $result{"draft_revision"}.getInt(1))
  if not result.hasKey("version"):
    result["version"] = %1
  if result{"objective"}.getStr.len == 0:
    result["objective"] = %"Composer draft"
  ## Ensure each node carries a minimal mandate for typed-recipe validation.
  if result{"nodes"}.kind == JArray:
    for n in result["nodes"]:
      if n{"mandate"} == nil or n{"mandate"}.kind != JObject:
        n["mandate"] = %*{"goal": n{"title"}.getStr(n{"id"}.getStr)}
      elif n{"mandate","goal"}.getStr.len == 0:
        n["mandate"]["goal"] = %n{"title"}.getStr(n{"id"}.getStr)
  ## Strip composer-only fields before typed parse.
  for k in ["base_plan_version", "draft_revision", "expected_draft_revision",
            "validation_ok", "validation_errors", "invalid_edges",
            "write_concurrency_blocked", "expected_plan_version", "published",
            "published_recipe_id", "published_recipe_version"]:
    if result.hasKey(k): result.delete(k)

proc projectPublishWorkflowDraft*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "publish_workflow_draft") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    var draft =
      if req.workflowDraftJson != nil and req.workflowDraftJson.kind == JObject:
        req.workflowDraftJson
      else: doc.workflowDraft
    if draft.isNil or draft.kind != JObject:
      result.ok = false
      result.verdict = "invalid"
      result.message = "no workflow draft to publish"
      result.doc = doc
      result.report = dReport("publish_workflow_draft", doc)
      return
    if req.expectPlanVersion and
       draftBaseVersion(draft) >= 0 and
       draftBaseVersion(draft) != doc.currentPlanVersion:
      result.ok = false
      result.verdict = "stale_plan_version"
      result.message = "cannot publish draft based on v" & $draftBaseVersion(draft) &
        " while project is at v" & $doc.currentPlanVersion
      result.doc = doc
      result.report = dReport("publish_workflow_draft", doc)
      return
    let validation = validateWorkflowDraft(draft)
    if not validation.ok:
      result.ok = false
      result.verdict = "draft_invalid"
      result.message = validation.errors.join("; ")
      result.doc = doc
      result.report = dReport("publish_workflow_draft", doc)
      result.report["invalid_edges"] = %validation.invalidEdges
      return
    let recipeJson = draftToTypedRecipeJson(draft)
    var recipe: TypedRecipe
    try:
      recipe = typedRecipeFromJson(recipeJson)
      validateTypedRecipe(recipe)
    except CatchableError as e:
      result.ok = false
      result.verdict = "invalid"
      result.message = e.msg
      result.doc = doc
      result.report = dReport("publish_workflow_draft", doc)
      return
    doc.typedRecipe = typedRecipeToJson(recipe)
    doc.workflowDraft = draft
    doc.workflowDraft["published"] = %true
    doc.workflowDraft["published_recipe_id"] = %recipe.recipeId
    doc.workflowDraft["published_recipe_version"] = %recipe.version
    doc.lastVerdict = "workflow_draft_published"
    doc.nextAction = "publish_revision"
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "project.workflow_draft_published",
      eventPayload = %*{
        "recipe_id": recipe.recipeId,
        "recipe_version": recipe.version,
        "draft_revision": draft{"draft_revision"}.getInt,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = "workflow_draft_published"
    result.message = "workflow draft published as typed recipe"
    result.doc = doc
    result.report = dReport("publish_workflow_draft", doc)
    result.report["typed_recipe"] = doc.typedRecipe
    result.report["recipe_id"] = %recipe.recipeId
    result.report["recipe_version"] = %recipe.version

proc safeRelPath(path: string): bool =
  let p = path.replace('\\', '/')
  if p.len == 0 or p.startsWith("/") or p.contains("..") or p.startsWith("~"):
    return false
  for ch in p:
    if ch in {'\0', ':'}: return false
  true

proc projectEditCandidateFile*(store: RunStore; req: ProjectRequest): ProjectReport =
  ## Versioned user edit against the selected candidate tree (engine effect).
  withLease(store, req.projectId, "edit_candidate_file") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    let rel = req.editPath.strip()
    if not safeRelPath(rel):
      result.ok = false
      result.verdict = "invalid"
      result.message = "edit_candidate_file path refused: " & rel
      result.doc = doc
      result.report = dReport("edit_candidate_file", doc)
      return
    if req.expectPlanVersion and doc.currentPlanVersion != req.expectedPlanVersion:
      result.ok = false
      result.verdict = "stale_plan_version"
      result.message = "expected plan v" & $req.expectedPlanVersion &
        " but project is at v" & $doc.currentPlanVersion
      result.doc = doc
      result.report = dReport("edit_candidate_file", doc)
      return
    var cand =
      if req.candidateTreeRef.len > 0: req.candidateTreeRef
      elif doc.localDelivery != nil:
        doc.localDelivery{"candidate_tree_ref"}.getStr(
          doc.localDelivery{"candidate_tree"}.getStr(""))
      else: ""
    if cand.len == 0:
      cand = doc.acceptedTreeRef
    if cand.len == 0 or not dirExists(cand):
      result.ok = false
      result.verdict = "missing"
      result.message = "no candidate tree available for edit"
      result.doc = doc
      result.report = dReport("edit_candidate_file", doc)
      return
    let liveHash = treeFingerprint(cand)
    let expectedHash =
      if req.baseTreeHash.len > 0: req.baseTreeHash
      elif doc.localDelivery != nil:
        doc.localDelivery{"candidate_tree_hash"}.getStr(doc.acceptedTreeHash)
      else: doc.acceptedTreeHash
    if expectedHash.len > 0 and liveHash != expectedHash:
      result.ok = false
      result.verdict = "stale_candidate"
      result.message = "candidate tree hash mismatch (expected " & expectedHash &
        ", live " & liveHash & ")"
      result.doc = doc
      result.report = dReport("edit_candidate_file", doc)
      return
    let dest = cand / rel
    createDir(parentDir(dest))
    writeFile(dest, req.editContent)
    let afterHash = treeFingerprint(cand)
    ## Invalidate delivery seal / proof freshness — must re-inspect.
    if doc.localDelivery.isNil or doc.localDelivery.kind != JObject:
      doc.localDelivery = newJObject()
    doc.localDelivery["seal"] = %"user_edited"
    doc.localDelivery["candidate_tree_ref"] = %cand
    doc.localDelivery["candidate_tree_hash"] = %afterHash
    doc.localDelivery["user_edit"] = %*{
      "path": rel,
      "before_hash": liveHash,
      "after_hash": afterHash,
      "plan_version": doc.currentPlanVersion,
      "command_id": req.commandId
    }
    doc.acceptedTreeHash = ""  ## force revalidation; tip ref kept for browse
    doc.blockedReason = "candidate edited; re-inspect required"
    doc.lastVerdict = "candidate_edited"
    doc.nextAction = "inspect_candidate"
    doc.lastDiff = "user_edit " & rel
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = (if req.expectPlanVersion: req.expectedPlanVersion else: -1),
      eventKind = "project.candidate_user_edit",
      eventPayload = %*{
        "path": rel,
        "before_hash": liveHash,
        "after_hash": afterHash,
        "command_id": req.commandId
      })
    result.ok = true
    result.verdict = "candidate_edited"
    result.message = "candidate file edited: " & rel
    result.doc = doc
    result.report = dReport("edit_candidate_file", doc)
    result.report["path"] = %rel
    result.report["before_hash"] = %liveHash
    result.report["after_hash"] = %afterHash
    result.report["candidate_tree_ref"] = %cand
