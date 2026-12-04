## M11 Étape 6 — workflow draft composer + versioned candidate file edit.
## Offline-first: validate ports/edges, persist draft, publish via typed recipe,
## apply user edits as engine effects with revision / base-hash control.

import std/[os, json, strutils, sequtils, tables, algorithm, tempfiles]
import nimfactory/contracts/[ports, errors, typed_recipe]
import ./types
import ./store
import ./tree_id
import ./local_delivery
import ../artifacts/sha256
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

proc draftToTypedRecipeJson(draft: JsonNode): JsonNode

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
  if draft{"composer_layout"} != nil and nodes.len > 128:
    result.ok = false
    result.errors.add("visual workflow exceeds 128 nodes")
    return
  var byId = initTable[string, JsonNode]()
  var writers: seq[string] = @[]
  for n in nodes:
    if n.kind != JObject:
      result.ok = false
      result.errors.add("each node must be an object")
      continue
    let id = n{"id"}.getStr.strip()
    if id.len == 0 or id != n{"id"}.getStr:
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
    if deps.isNil or deps.kind != JArray:
      result.ok = false
      result.errors.add("depends_on must be an array: " & id)
      continue
    var seenDeps: seq[string] = @[]
    for d in deps:
      let dep = d.getStr.strip()
      if d.kind != JString or dep.len == 0 or dep != d.getStr or dep in seenDeps:
        result.ok = false
        result.errors.add("invalid or duplicate dependency for " & id)
        continue
      seenDeps.add(dep)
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

  # Every terminal decision must close its upstream branches. A graph may
  # contain multiple decisions, but every non-decision node must reach one.
  var covered = initTable[string, bool]()
  var stack: seq[string] = @[]
  for id, n in byId.pairs:
    if kindOf(n) == "decision": stack.add(id)
  if stack.len == 0:
    result.ok = false
    result.errors.add("workflow requires a decision node")
  while stack.len > 0:
    let id = stack.pop()
    if covered.getOrDefault(id, false): continue
    covered[id] = true
    let deps = byId[id]{"depends_on"}
    if deps != nil and deps.kind == JArray:
      for d in deps:
        let dep = d.getStr
        if byId.hasKey(dep): stack.add(dep)
  for id in byId.keys:
    if not covered.getOrDefault(id, false):
      result.ok = false
      result.errors.add("branch not covered by a decision: " & id)
      result.invalidEdges.add(%*{"from": id, "to": "", "reason": "join_incomplete"})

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

  # Visual metadata is included in the draft hash, never in the executable recipe.
  let layout = draft{"composer_layout"}
  if layout != nil:
    if layout.kind != JObject or layout.len > 128 or nodes.len > 128:
      result.ok = false
      result.errors.add("invalid or oversized composer_layout")
    else:
      for id, pos in layout:
        if id notin byId or pos.kind != JObject or pos.len != 2 or
           pos{"x"} == nil or pos{"y"} == nil or pos{"x"}.kind != JInt or pos{"y"}.kind != JInt or
           pos{"x"}.getInt notin 0..40000 or pos{"y"}.getInt notin 0..40000:
          result.ok = false
          result.errors.add("invalid composer position: " & id)

  ## Visual drafts must satisfy the full executable contract before showing
  ## validation OK. Preserve the historical bare topology-only API.
  if layout != nil or draft{"schema"}.getStr == TypedRecipeSchema or
     draft{"recipe_id"}.getStr.len > 0:
    try:
      let recipe = typedRecipeFromJson(draftToTypedRecipeJson(draft))
      validateTypedRecipe(recipe)
    except CatchableError as e:
      result.ok = false
      result.errors.add("typed_recipe: " & e.msg)

proc draftContent(draft: JsonNode): JsonNode =
  result = draft.copy()
  for k in ["draft_revision", "expected_draft_revision", "draft_hash",
            "expected_draft_hash", "validation_ok", "validation_errors",
            "invalid_edges", "write_concurrency_blocked", "expected_plan_version",
            "published", "published_recipe_id", "published_recipe_version"]:
    if result.hasKey(k): result.delete(k)

proc draftHash(draft: JsonNode): string =
  sha256Hex($draftContent(draft))

proc ensureDraftEnvelope(draft: JsonNode; basePlanVersion, revision: int): JsonNode =
  result = draftContent(draft)
  if result{"schema"}.getStr.len == 0:
    result["schema"] = %WorkflowDraftSchema
  result["base_plan_version"] = %basePlanVersion
  result["draft_revision"] = %revision
  result["draft_hash"] = %draftHash(result)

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
    if draftBaseVersion(draft) >= 0 and
       draftBaseVersion(draft) != doc.currentPlanVersion:
      result.ok = false
      result.verdict = "stale_plan_version"
      result.message = "draft base_plan_version=" & $draftBaseVersion(draft) &
        " but project is at v" & $doc.currentPlanVersion
      result.doc = doc
      result.report = dReport("save_workflow_draft", doc)
      return
    let existing = doc.workflowDraft
    let revision = existing{"draft_revision"}.getInt(0)
    let expected = draft{"expected_draft_revision"}
    if (expected == nil and revision > 0) or
       (expected != nil and (expected.kind != JInt or expected.getInt != revision)):
      result.ok = false
      result.verdict = "stale_draft"
      result.message = "draft revision conflict; stored=" & $revision
      result.doc = doc
      result.report = dReport("save_workflow_draft", doc)
      result.report["workflow_draft"] = existing
      return
    draft = ensureDraftEnvelope(draft, doc.currentPlanVersion, revision + 1)
    let validation = validateWorkflowDraft(draft)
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
            "draft_hash", "expected_draft_hash",
            "validation_ok", "validation_errors", "invalid_edges",
            "write_concurrency_blocked", "expected_plan_version", "published",
            "published_recipe_id", "published_recipe_version", "composer_layout"]:
    if result.hasKey(k): result.delete(k)

proc projectPublishWorkflowDraft*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "publish_workflow_draft") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    let draft = doc.workflowDraft
    if draft.isNil or draft.kind != JObject:
      result.ok = false
      result.verdict = "invalid"
      result.message = "no workflow draft to publish"
      result.doc = doc
      result.report = dReport("publish_workflow_draft", doc)
      return
    if draftBaseVersion(draft) >= 0 and
       draftBaseVersion(draft) != doc.currentPlanVersion:
      result.ok = false
      result.verdict = "stale_plan_version"
      result.message = "cannot publish draft based on v" & $draftBaseVersion(draft) &
        " while project is at v" & $doc.currentPlanVersion
      result.doc = doc
      result.report = dReport("publish_workflow_draft", doc)
      return
    let assertion = req.workflowDraftJson
    let expectedRevision = assertion{"expected_draft_revision"}
    let expectedHash = assertion{"expected_draft_hash"}.getStr
    if expectedRevision == nil or expectedRevision.kind != JInt or
       expectedRevision.getInt != draft{"draft_revision"}.getInt or
       expectedHash.len == 0 or expectedHash != draft{"draft_hash"}.getStr or
       expectedHash != draftHash(draft) or
       (assertion.hasKey("nodes") and draftContent(assertion) != draftContent(draft)):
      result.ok = false
      result.verdict = "stale_draft"
      result.message = "publish requires exact saved draft revision and hash; save changes first"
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
  if path.len == 0 or path.isAbsolute or path.startsWith("~") or
     path.find({'\\', ':', '\0'}) >= 0 or pathSkipped(path): return false
  for part in path.split('/'):
    if part in ["", ".", ".."]: return false
  true

proc safeCandidateCopy(src, dst: string) =
  ## Reject symlinks, special paths and excluded metadata rather than copying
  ## them into an editable snapshot. Preserve the original proof tree.
  if symlinkExists(src):
    raise newFactoryError(fecValidationFailed, "candidate symlink root refused", phase = "candidate_edit")
  createDir(dst)
  for kind, path in walkDir(src):
    let name = extractFilename(path)
    if pathSkipped(name): continue
    case kind
    of pcDir: safeCandidateCopy(path, dst / name)
    of pcFile: copyFile(path, dst / name)
    else:
      raise newFactoryError(fecValidationFailed, "candidate symlink refused: " & path, phase = "candidate_edit")

proc projectEditCandidateFile*(store: RunStore; req: ProjectRequest): ProjectReport =
  withLease(store, req.projectId, "edit_candidate_file") do (
      doc: var ProjectDoc; key: ActivationKey; lease: Lease) -> ProjectReport:
    result.doc = doc
    result.report = dReport("edit_candidate_file", doc)
    let rel = req.editPath.strip()
    if not safeRelPath(rel):
      result.verdict = "invalid"
      result.message = "edit_candidate_file path refused: " & rel
      return
    if not req.expectPlanVersion or doc.currentPlanVersion != req.expectedPlanVersion:
      result.verdict = "stale_plan_version"
      result.message = "candidate edit requires current plan version"
      return
    let state = doc.localDelivery
    if state{"seal"}.getStr == "delivered":
      result.verdict = "refused"
      result.message = "delivered receipt must be preserved; inspect a new candidate before editing"
      return
    var cand = state{"candidate_tree_ref"}.getStr
    var recordedHash = state{"candidate_tree_hash"}.getStr
    if cand.len == 0:
      cand = doc.acceptedTreeRef
      recordedHash = doc.acceptedTreeHash
    if cand.len == 0:
      cand = doc.tooledCandidate{"candidate_root"}.getStr
      recordedHash = doc.tooledCandidate{"candidate_tree_hash"}.getStr
    if cand.len == 0 or not dirExists(cand):
      result.verdict = "missing"
      result.message = "no registered candidate tree available for edit"
      return
    if req.candidateTreeRef.len == 0 or req.baseTreeHash.len == 0 or
       normalizedPath(absolutePath(req.candidateTreeRef)) != normalizedPath(absolutePath(cand)) or
       recordedHash.len == 0 or req.baseTreeHash != recordedHash or
       normalizedPath(absolutePath(cand)) == normalizedPath(absolutePath(doc.cwd)):
      result.verdict = "stale_candidate"
      result.message = "candidate edit requires registered reference and matching hash"
      return
    if expandFilename(cand) != normalizedPath(absolutePath(cand)):
      result.verdict = "refused"
      result.message = "candidate path aliases refused"
      return
    let liveHash = recordedHash
    let scratch = createTempDir("nf-user-candidate-", "")
    var keep = false
    defer:
      if not keep and dirExists(scratch): removeDir(scratch)
    safeCandidateCopy(cand, scratch)
    if treeFingerprint(scratch) != liveHash or treeFingerprint(cand) != liveHash:
      result.verdict = "stale_candidate"
      result.message = "candidate changed while copying"
      return
    let dest = scratch / rel
    createDir(parentDir(dest))
    writeFile(dest, req.editContent)
    let afterHash = treeFingerprint(scratch)
    doc.rememberAcceptedCandidate()
    doc.rememberCandidate(%*{"candidate_root": cand, "candidate_tree_hash": liveHash,
      "observation": "before_user_edit"})
    let edited = LocalDeliveryState(schema: LocalDeliverySchema,
      candidateId: "cand-" & afterHash[0 ..< 12],
      candidateTreeRef: scratch, candidateTreeHash: afterHash,
      baseTreeRef: doc.cwd, seal: ssNone,
      userProtections: %*{"user_edit": {"path": rel, "parent_tree_ref": cand,
        "before_hash": liveHash, "after_hash": afterHash,
        "plan_version": doc.currentPlanVersion, "command_id": req.commandId}})
    storeDeliveryState(doc, edited)
    doc.rememberCandidate(%*{"candidate_root": scratch, "candidate_tree_hash": afterHash,
      "parent_tree_ref": cand, "parent_tree_hash": liveHash, "observation": "user_edited"})
    doc.acceptedTreeRef = ""
    doc.acceptedTreeHash = ""
    doc.acceptedStepId = ""
    doc.blockedReason = "candidate edited; re-inspect required"
    doc.lastVerdict = "candidate_edited"
    doc.nextAction = "inspect_candidate"
    doc.lastDiff = "user_edit " & rel
    # Retain scratch even if commit outcome becomes uncertain.
    keep = true
    commitProjectDoc(store, doc, key, lease,
      expectedPlanVersion = req.expectedPlanVersion,
      eventKind = "project.candidate_user_edit",
      eventPayload = %*{"path": rel, "before_hash": liveHash, "after_hash": afterHash,
        "candidate_tree_ref": scratch, "parent_tree_ref": cand, "command_id": req.commandId})
    result.ok = true
    result.verdict = "candidate_edited"
    result.message = "new candidate revision created: " & rel
    result.doc = doc
    result.report = dReport("edit_candidate_file", doc)
    result.report["path"] = %rel
    result.report["before_hash"] = %liveHash
    result.report["after_hash"] = %afterHash
    result.report["candidate_tree_ref"] = %scratch
