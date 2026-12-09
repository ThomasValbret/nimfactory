## Normative v0.2 planning, changeset, reflection, and recipe contracts:
## TaskIntent, FileOp/ChangeSetProposal, RevisionProposal/ReflectionPolicy, ProjectRecipe.
## Plus ObjectiveContract (nimfactory.objective/0.1) for structured mission acceptance.
## Pure contract types and strict JSON codecs (std/* only).

import std/[json, strutils, tables]
import ./ids
import ./errors
import ./validate
import ./checks
import ./command_cases

const
  TaskIntentSchema* = "nimfactory.task-intent/0.2"
  ChangeSetProposalSchema* = "nimfactory.changeset/0.2"
  RevisionProposalSchema* = "nimfactory.revision-proposal/0.2"
  RecipeSchema* = "nimfactory.recipe/0.2"
  ObjectiveContractSchema* = "nimfactory.objective/0.1"

type
  RequirementItem* = object
    id*: RequirementId
    text*: string
    required*: bool

  ExpectedOutput* = object
    path*: string
    channel*: string
    description*: string

  TaskIntent* = object
    schema*: string
    taskId*: TaskId
    goal*: string
    requirements*: seq[RequirementItem]
    exclusions*: seq[string]          ## paths/patterns the step must not touch (optional)
    expectedOutputs*: seq[ExpectedOutput]
    acceptanceChecks*: seq[CheckId]
    sourceRefs*: seq[ArtifactRef]

  FileOpKind* = enum
    foCreate = "create"
    foReplace = "replace"
    foPatch = "patch"

  FileOp* = object
    kind*: FileOpKind
    path*: string
    base*: TreeId
    content*: string
    hasContent*: bool
    contentRef*: ArtifactRef
    search*: string
    replace*: string
    anchorOp*: string

  ChangeSetProposal* = object
    schema*: string
    stepId*: StepId
    ops*: seq[FileOp]
    postconditions*: seq[CheckId]
    rationale*: string

  PlanStepSpec* = object
    id*: StepId
    title*: string
    dependsOn*: seq[StepId]
    postconditions*: seq[string]

  PlanDelta* = object
    added*: seq[PlanStepSpec]
    modified*: seq[PlanStepSpec]
    removed*: seq[StepId]

  RevisionProposal* = object
    schema*: string
    revisionId*: RevisionId
    motivation*: string
    planDelta*: PlanDelta
    invalidates*: seq[StepId]
    progressClaim*: string

  ReflectionExhaustedAction* = enum
    reaEscalateUser = "escalate_user"
    reaBlock = "block"

  ReflectionPolicy* = object
    maxIdenticalRevises*: int
    maxAttempts*: int
    onExhausted*: ReflectionExhaustedAction

  RecipeDetect* = object
    files*: seq[string]
    language*: string

  ProjectRecipe* = object
    schema*: string
    recipeId*: RecipeRef
    detect*: RecipeDetect
    scaffold*: JsonNode
    build*: seq[string]
    run*: seq[string]
    checks*: seq[CheckSpec]
    env*: Table[string, string]

  ObjectiveContract* = object
    ## Structured mission acceptance negotiated at plan time.
    ## checks are executable tokens / check_ids (no free-form prose).
    schema*: string
    goal*: string
    checks*: seq[string]
    expectedFiles*: seq[string]
    excludedPaths*: seq[string]
    toolchain*: string

const
  RequirementItemRequiredFields = ["id", "text", "required"]
  RequirementItemAllowedFields = ["id", "text", "required"]
  ExpectedOutputRequiredFields = ["path", "channel", "description"]
  ExpectedOutputAllowedFields = ["path", "channel", "description"]
  TaskIntentRequiredFields = [
    "schema", "task_id", "goal", "requirements",
    "expected_outputs", "acceptance_checks", "source_refs"
  ]
  TaskIntentAllowedFields = [
    "schema", "task_id", "goal", "requirements", "exclusions",
    "expected_outputs", "acceptance_checks", "source_refs"
  ]
  FileOpRequiredFields = ["kind", "path"]
  FileOpAllowedFields = [
    "kind", "path", "base", "content", "content_ref",
    "search", "replace", "anchor_op"
  ]
  ChangeSetProposalRequiredFields = ["schema", "step_id", "ops"]
  ChangeSetProposalAllowedFields = [
    "schema", "step_id", "ops", "postconditions", "rationale"
  ]
  PlanStepSpecRequiredFields = ["id", "title"]
  PlanStepSpecAllowedFields = ["id", "title", "depends_on", "postconditions"]
  PlanDeltaRequiredFields = ["added", "modified", "removed"]
  PlanDeltaAllowedFields = ["added", "modified", "removed"]
  RevisionProposalRequiredFields = [
    "schema", "revision_id", "motivation", "plan_delta",
    "invalidates", "progress_claim"
  ]
  RevisionProposalAllowedFields = RevisionProposalRequiredFields
  ReflectionPolicyRequiredFields = [
    "max_identical_revises", "max_attempts", "on_exhausted"
  ]
  ReflectionPolicyAllowedFields = ReflectionPolicyRequiredFields
  RecipeDetectRequiredFields = ["files", "language"]
  RecipeDetectAllowedFields = ["files", "language"]
  ProjectRecipeRequiredFields = [
    "schema", "recipe_id", "detect", "build", "run", "checks", "env"
  ]
  ProjectRecipeAllowedFields = [
    "schema", "recipe_id", "detect", "scaffold", "build", "run", "checks", "env"
  ]
  ObjectiveContractRequiredFields = [
    "schema", "goal", "checks", "expected_files", "excluded_paths", "toolchain"
  ]
  ObjectiveContractAllowedFields = ObjectiveContractRequiredFields

proc isUnsafeRelPath(path: string): bool =
  if '\0' in path:
    return true
  let norm = path.replace('\\', '/')
  if norm in ["", "."] or norm.startsWith("/") or norm.endsWith("/") or
     norm.endsWith("/.") or (norm.len >= 2 and norm[1] == ':'):
    return true
  for seg in norm.split('/'):
    if seg == "..":
      return true
  false

proc parseFileOpKind*(s: string): FileOpKind =
  case s
  of "create": foCreate
  of "replace": foReplace
  of "patch": foPatch
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown file_op kind: " & s, phase = "planning")

proc parseReflectionExhaustedAction*(s: string): ReflectionExhaustedAction =
  case s
  of "escalate_user": reaEscalateUser
  of "block": reaBlock
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown reflection exhausted action: " & s, phase = "planning")

# --- TaskIntent ---

proc validateTaskIntent*(t: TaskIntent; path = "task_intent") =
  acceptSchema(t.schema, TaskIntentSchema)
  let tid = $t.taskId
  if tid.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".task_id must be non-empty", phase = "planning")
  if tid != tid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".task_id must not have surrounding whitespace", phase = "planning")
  if t.goal.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".goal must be non-empty", phase = "planning")
  for idx, r in t.requirements:
    let rid = $r.id
    if rid.strip().len == 0 or rid != rid.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".requirements[" & $idx & "].id must be a trimmed non-empty id",
        phase = "planning")
    if r.text.strip().len == 0:
      raise newFactoryError(fecValidationFailed,
        path & ".requirements[" & $idx & "].text must be non-empty",
        phase = "planning")
  for idx, o in t.expectedOutputs:
    if o.channel.strip().len == 0:
      raise newFactoryError(fecValidationFailed,
        path & ".expected_outputs[" & $idx & "].channel must be non-empty",
        phase = "planning")
    if o.path.len > 0 and isUnsafeRelPath(o.path):
      raise newFactoryError(fecValidationFailed,
        path & ".expected_outputs[" & $idx & "].path is unsafe: " & o.path,
        phase = "planning")
  for idx, cid in t.acceptanceChecks:
    let cs = $cid
    if cs.strip().len == 0 or cs != cs.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".acceptance_checks[" & $idx & "] must be a trimmed non-empty id",
        phase = "planning")
  for idx, sref in t.sourceRefs:
    let ss = $sref
    if ss.strip().len == 0 or ss != ss.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".source_refs[" & $idx & "] must be a trimmed non-empty ref",
        phase = "planning")
  for idx, ex in t.exclusions:
    let es = ex.strip()
    if es.len == 0 or es != ex:
      raise newFactoryError(fecValidationFailed,
        path & ".exclusions[" & $idx & "] must be a trimmed non-empty path",
        phase = "planning")
    if isUnsafeRelPath(es):
      raise newFactoryError(fecValidationFailed,
        path & ".exclusions[" & $idx & "] is unsafe: " & es, phase = "planning")

proc requirementItemToJson*(r: RequirementItem): JsonNode =
  %*{"id": $r.id, "text": r.text, "required": r.required}

proc requirementItemFromJson*(node: JsonNode; path = "requirement"): RequirementItem =
  requireObject(node, path)
  rejectUnknownKeys(node, RequirementItemAllowedFields, path)
  for req in RequirementItemRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.id = requirementId(requireTrimmedId(node, "id", path))
  result.text = requireNonEmptyString(node, "text", path)
  result.required = requireBoolField(node, "required", path)

proc expectedOutputToJson*(o: ExpectedOutput): JsonNode =
  %*{"path": o.path, "channel": o.channel, "description": o.description}

proc expectedOutputFromJson*(node: JsonNode; path = "expected_output"): ExpectedOutput =
  requireObject(node, path)
  rejectUnknownKeys(node, ExpectedOutputAllowedFields, path)
  for req in ExpectedOutputRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  requireField(node, "path", {JString}, path)
  result.path = node["path"].getStr()
  result.channel = requireNonEmptyString(node, "channel", path)
  requireField(node, "description", {JString}, path)
  result.description = node["description"].getStr()

proc taskIntentToJson*(t: TaskIntent): JsonNode =
  var reqs = newJArray()
  for r in t.requirements: reqs.add(requirementItemToJson(r))
  var outs = newJArray()
  for o in t.expectedOutputs: outs.add(expectedOutputToJson(o))
  var chks = newJArray()
  for c in t.acceptanceChecks: chks.add(%($c))
  var refs = newJArray()
  for sr in t.sourceRefs: refs.add(%($sr))
  var excl = newJArray()
  for e in t.exclusions: excl.add(%e)
  result = %*{
    "schema": (if t.schema.len > 0: t.schema else: TaskIntentSchema),
    "task_id": $t.taskId,
    "goal": t.goal,
    "requirements": reqs,
    "expected_outputs": outs,
    "acceptance_checks": chks,
    "source_refs": refs
  }
  if t.exclusions.len > 0:
    result["exclusions"] = excl

proc taskIntentFromJson*(node: JsonNode; path = "task_intent"): TaskIntent =
  requireObject(node, path)
  rejectUnknownKeys(node, TaskIntentAllowedFields, path)
  for req in TaskIntentRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, TaskIntentSchema)
  result.taskId = taskId(requireTrimmedId(node, "task_id", path))
  result.goal = requireNonEmptyString(node, "goal", path)
  requireField(node, "requirements", {JArray}, path)
  for idx, item in node["requirements"].getElems():
    result.requirements.add(requirementItemFromJson(item, path & ".requirements[" & $idx & "]"))
  result.exclusions = @[]
  if node.hasKey("exclusions"):
    requireField(node, "exclusions", {JArray}, path)
    for idx, item in node["exclusions"].getElems():
      if item.kind != JString:
        raise newFactoryError(fecValidationFailed,
          path & ".exclusions[" & $idx & "] must be string", phase = "planning")
      result.exclusions.add(item.getStr())
  requireField(node, "expected_outputs", {JArray}, path)
  for idx, item in node["expected_outputs"].getElems():
    result.expectedOutputs.add(expectedOutputFromJson(item, path & ".expected_outputs[" & $idx & "]"))
  for cid in requireStringSeqField(node, "acceptance_checks", path):
    result.acceptanceChecks.add(checkId(cid))
  for sref in requireStringSeqField(node, "source_refs", path):
    result.sourceRefs.add(artifactRef(sref))
  validateTaskIntent(result, path)

proc taskIntentFromJsonStrict*(raw: string): TaskIntent =
  taskIntentFromJson(parseJsonStrict(raw))

# --- FileOp & ChangeSetProposal ---

proc validateFileOp*(op: FileOp; path = "file_op") =
  if op.path.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".path must be non-empty", phase = "planning")
  if op.path != op.path.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".path must not have surrounding whitespace", phase = "planning")
  if isUnsafeRelPath(op.path):
    raise newFactoryError(fecValidationFailed,
      path & ".path must be relative without '..': " & op.path, phase = "planning")
  let baseStr = $op.base
  if baseStr != baseStr.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".base must not have surrounding whitespace", phase = "planning")
  let crefStr = $op.contentRef
  if crefStr != crefStr.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".content_ref must not have surrounding whitespace", phase = "planning")
  case op.kind
  of foCreate, foReplace:
    if not op.hasContent and op.content.len == 0 and crefStr.len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        path & " (" & $op.kind & ") requires content or content_ref",
        phase = "planning")
  of foPatch:
    if op.search.len == 0 and crefStr.len == 0:
      raise newFactoryError(fecMissingRequiredInput,
        path & " (patch) requires non-empty search or content_ref",
        phase = "planning")

proc validateChangeSetProposal*(c: ChangeSetProposal; path = "changeset") =
  acceptSchema(c.schema, ChangeSetProposalSchema)
  let sid = $c.stepId
  if sid.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".step_id must be non-empty", phase = "planning")
  if sid != sid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".step_id must not have surrounding whitespace", phase = "planning")
  if c.ops.len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".ops must contain at least one file operation", phase = "planning")
  for idx, op in c.ops:
    validateFileOp(op, path & ".ops[" & $idx & "]")
  for idx, cid in c.postconditions:
    let cs = $cid
    if cs.strip().len == 0 or cs != cs.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".postconditions[" & $idx & "] must be a trimmed non-empty id",
        phase = "planning")

proc fileOpToJson*(op: FileOp): JsonNode =
  result = %*{
    "kind": $op.kind,
    "path": op.path
  }
  if ($op.base).len > 0:
    result["base"] = %($op.base)
  if op.hasContent or op.content.len > 0:
    result["content"] = %op.content
  if ($op.contentRef).len > 0:
    result["content_ref"] = %($op.contentRef)
  if op.search.len > 0 or op.kind == foPatch:
    result["search"] = %op.search
    result["replace"] = %op.replace
  if op.anchorOp.len > 0:
    result["anchor_op"] = %op.anchorOp

proc fileOpFromJson*(node: JsonNode; path = "file_op"): FileOp =
  requireObject(node, path)
  rejectUnknownKeys(node, FileOpAllowedFields, path)
  for req in FileOpRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.kind = parseFileOpKind(requireNonEmptyString(node, "kind", path))
  result.path = requireTrimmedId(node, "path", path)
  if node.hasKey("base"):
    requireField(node, "base", {JString}, path)
    result.base = treeId(node["base"].getStr())
  if node.hasKey("content"):
    requireField(node, "content", {JString}, path)
    result.content = node["content"].getStr()
    result.hasContent = true
  if node.hasKey("content_ref"):
    requireField(node, "content_ref", {JString}, path)
    result.contentRef = artifactRef(node["content_ref"].getStr())
  if node.hasKey("search"):
    requireField(node, "search", {JString}, path)
    result.search = node["search"].getStr()
  if node.hasKey("replace"):
    requireField(node, "replace", {JString}, path)
    result.replace = node["replace"].getStr()
  if node.hasKey("anchor_op"):
    requireField(node, "anchor_op", {JString}, path)
    result.anchorOp = node["anchor_op"].getStr()
  validateFileOp(result, path)

proc changeSetProposalToJson*(c: ChangeSetProposal): JsonNode =
  var opsArr = newJArray()
  for op in c.ops: opsArr.add(fileOpToJson(op))
  var postArr = newJArray()
  for p in c.postconditions: postArr.add(%($p))
  %*{
    "schema": (if c.schema.len > 0: c.schema else: ChangeSetProposalSchema),
    "step_id": $c.stepId,
    "ops": opsArr,
    "postconditions": postArr,
    "rationale": c.rationale
  }

proc changeSetProposalFromJson*(node: JsonNode; path = "changeset"): ChangeSetProposal =
  requireObject(node, path)
  rejectUnknownKeys(node, ChangeSetProposalAllowedFields, path)
  for req in ChangeSetProposalRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, ChangeSetProposalSchema)
  result.stepId = stepId(requireTrimmedId(node, "step_id", path))
  requireField(node, "ops", {JArray}, path)
  for idx, item in node["ops"].getElems():
    result.ops.add(fileOpFromJson(item, path & ".ops[" & $idx & "]"))
  if node.hasKey("postconditions"):
    for cid in requireStringSeqField(node, "postconditions", path):
      result.postconditions.add(checkId(cid))
  if node.hasKey("rationale"):
    requireField(node, "rationale", {JString}, path)
    result.rationale = node["rationale"].getStr()
  validateChangeSetProposal(result, path)

proc changeSetProposalFromJsonStrict*(raw: string): ChangeSetProposal =
  changeSetProposalFromJson(parseJsonStrict(raw))

proc firstStringField(node: JsonNode; names: openArray[string]): tuple[found: bool; val: string] =
  for name in names:
    if node.hasKey(name):
      if node[name].kind != JString:
        raise newFactoryError(fecValidationFailed,
          "expected string for field " & name, phase = "planning")
      return (true, node[name].getStr())
  (false, "")

proc parseLenientFileOpKind(s: string): FileOpKind =
  case s
  of "create", "foCreate": foCreate
  of "replace", "foReplace": foReplace
  of "patch", "foPatch": foPatch
  else:
    raise newFactoryError(fecValidationFailed,
      "unknown file_op kind: " & s, phase = "planning")

proc normalizeFileOp(node: JsonNode; path: string): FileOp =
  requireObject(node, path)
  result.kind = parseLenientFileOpKind(requireNonEmptyString(node, "kind", path))
  result.path = requireTrimmedId(node, "path", path)
  if node.hasKey("base"):
    requireField(node, "base", {JString}, path)
    result.base = treeId(node["base"].getStr())
  if node.hasKey("content"):
    requireField(node, "content", {JString}, path)
    result.content = node["content"].getStr()
    result.hasContent = true
  if node.hasKey("content_ref"):
    requireField(node, "content_ref", {JString}, path)
    result.contentRef = artifactRef(node["content_ref"].getStr())
  if node.hasKey("search"):
    requireField(node, "search", {JString}, path)
    result.search = node["search"].getStr()
  if node.hasKey("replace"):
    requireField(node, "replace", {JString}, path)
    result.replace = node["replace"].getStr()
  if node.hasKey("anchor_op"):
    requireField(node, "anchor_op", {JString}, path)
    result.anchorOp = node["anchor_op"].getStr()
  validateFileOp(result, path)

proc normalizeChangeSetProposal*(node: JsonNode; defaultStepId = "step-1"): ChangeSetProposal =
  ## Normalize canonical `nimfactory.changeset/0.2` (`ops`) as well as legacy/mock
  ## LLM shapes (`changes`, `edits`, `patched_content` + `target_file`).
  requireObject(node, "changeset")
  if node.hasKey("ops") and node["ops"].kind == JArray and node["ops"].len > 0:
    if node.hasKey("schema") and not node.hasKey("target_file") and
       not node.hasKey("changes") and not node.hasKey("edits") and
       not node.hasKey("decision") and not node.hasKey("schema_version"):
      return changeSetProposalFromJson(node)
    var ops: seq[FileOp] = @[]
    requireField(node, "ops", {JArray}, "changeset")
    for idx, item in node["ops"].getElems():
      ops.add(normalizeFileOp(item, "changeset.ops[" & $idx & "]"))
    let sid = node{"step_id"}.getStr(defaultStepId)
    result = ChangeSetProposal(
      schema: ChangeSetProposalSchema,
      stepId: stepId(if sid.strip().len > 0: sid.strip() else: defaultStepId),
      ops: ops,
      rationale: node{"rationale"}.getStr(node{"decision"}.getStr(""))
    )
    if node.hasKey("postconditions"):
      for cid in requireStringSeqField(node, "postconditions", "changeset"):
        result.postconditions.add(checkId(cid))
    validateChangeSetProposal(result)
    return

  let sidRaw = node{"step_id"}.getStr(defaultStepId).strip()
  let sid = if sidRaw.len > 0: sidRaw else: defaultStepId
  var ops: seq[FileOp] = @[]

  let changesNode = node{"changes"}
  if not changesNode.isNil and changesNode.kind == JArray and changesNode.len > 0:
    for idx, item in changesNode.getElems():
      let p = "changeset.changes[" & $idx & "]"
      requireObject(item, p)
      let fpath = requireTrimmedId(item, "path", p)
      let kindStr = item{"kind"}.getStr("replace")
      let k = parseLenientFileOpKind(kindStr)
      if k == foPatch:
        let s = firstStringField(item, ["search", "oldText", "old_text"])
        let r = firstStringField(item, ["replace", "newText", "new_text", "text"])
        ops.add(FileOp(
          kind: foPatch,
          path: fpath,
          search: s.val,
          replace: r.val,
          anchorOp: item{"op"}.getStr("replace")
        ))
      else:
        requireField(item, "content", {JString}, p)
        ops.add(FileOp(
          kind: k,
          path: fpath,
          content: item["content"].getStr(),
          hasContent: true
        ))
  elif node.hasKey("edits") and node["edits"].kind == JArray and node["edits"].len > 0:
    let defaultTarget = node{"target_file"}.getStr("").strip()
    for idx, item in node["edits"].getElems():
      let p = "changeset.edits[" & $idx & "]"
      requireObject(item, p)
      let fpath =
        if item.hasKey("path"): requireTrimmedId(item, "path", p)
        else: defaultTarget
      let newF = firstStringField(item, ["newText", "new_text", "replace", "text"])
      if not newF.found:
        raise newFactoryError(fecMissingRequiredInput,
          p & " missing replacement text (newText/replace)", phase = "planning")
      let lineBefore = firstStringField(item, ["insertLineBefore", "insert_line_before"])
      let lineAfter = firstStringField(item, ["insertLineAfter", "insert_line_after"])
      let insBefore = firstStringField(item, ["insertBefore", "insert_before"])
      let insAfter = firstStringField(item, ["insertAfter", "insert_after"])
      var searchText = ""
      var anchorOp = item{"op"}.getStr("replace")
      if lineBefore.found:
        searchText = lineBefore.val
        anchorOp = "insert_line_before"
      elif lineAfter.found:
        searchText = lineAfter.val
        anchorOp = "insert_line_after"
      elif insBefore.found:
        searchText = insBefore.val
        anchorOp = "insert_before"
      elif insAfter.found:
        searchText = insAfter.val
        anchorOp = "insert_after"
      else:
        let oldF = firstStringField(item, ["oldText", "old_text", "search"])
        if not oldF.found:
          raise newFactoryError(fecMissingRequiredInput,
            p & " missing search anchor (oldText/search)", phase = "planning")
        searchText = oldF.val
      ops.add(FileOp(
        kind: foPatch,
        path: fpath,
        search: searchText,
        replace: newF.val,
        anchorOp: anchorOp
      ))
  elif node.hasKey("patched_content"):
    let fpath = requireTrimmedId(node, "target_file", "changeset")
    requireField(node, "patched_content", {JString}, "changeset")
    ops.add(FileOp(
      kind: foReplace,
      path: fpath,
      content: node["patched_content"].getStr(),
      hasContent: true
    ))

  result = ChangeSetProposal(
    schema: ChangeSetProposalSchema,
    stepId: stepId(sid),
    ops: ops,
    rationale: node{"rationale"}.getStr(node{"decision"}.getStr(""))
  )
  if node.hasKey("postconditions") and node["postconditions"].kind == JArray:
    for cid in requireStringSeqField(node, "postconditions", "changeset"):
      result.postconditions.add(checkId(cid))
  validateChangeSetProposal(result)

# --- RevisionProposal & ReflectionPolicy ---

proc validatePlanStepSpec*(s: PlanStepSpec; path = "step") =
  let sid = $s.id
  if sid.strip().len == 0 or sid != sid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".id must be a trimmed non-empty step_id", phase = "planning")
  if s.title.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".title must be non-empty", phase = "planning")
  for idx, dep in s.dependsOn:
    let ds = $dep
    if ds.strip().len == 0 or ds != ds.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".depends_on[" & $idx & "] must be a trimmed non-empty step_id",
        phase = "planning")

proc planStepSpecToJson*(s: PlanStepSpec): JsonNode =
  var deps = newJArray()
  for d in s.dependsOn: deps.add(%($d))
  %*{
    "id": $s.id,
    "title": s.title,
    "depends_on": deps,
    "postconditions": s.postconditions
  }

proc planStepSpecFromJson*(node: JsonNode; path = "step"): PlanStepSpec =
  requireObject(node, path)
  rejectUnknownKeys(node, PlanStepSpecAllowedFields, path)
  for req in PlanStepSpecRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.id = stepId(requireTrimmedId(node, "id", path))
  result.title = requireNonEmptyString(node, "title", path)
  if node.hasKey("depends_on"):
    for d in requireStringSeqField(node, "depends_on", path):
      result.dependsOn.add(stepId(d))
  if node.hasKey("postconditions"):
    result.postconditions = requireStringSeqField(node, "postconditions", path)
  validatePlanStepSpec(result, path)

proc planDeltaToJson*(d: PlanDelta): JsonNode =
  var added = newJArray()
  for s in d.added: added.add(planStepSpecToJson(s))
  var modified = newJArray()
  for s in d.modified: modified.add(planStepSpecToJson(s))
  var removed = newJArray()
  for r in d.removed: removed.add(%($r))
  %*{
    "added": added,
    "modified": modified,
    "removed": removed
  }

proc planDeltaFromJson*(node: JsonNode; path = "plan_delta"): PlanDelta =
  requireObject(node, path)
  rejectUnknownKeys(node, PlanDeltaAllowedFields, path)
  for req in PlanDeltaRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  requireField(node, "added", {JArray}, path)
  for idx, item in node["added"].getElems():
    result.added.add(planStepSpecFromJson(item, path & ".added[" & $idx & "]"))
  requireField(node, "modified", {JArray}, path)
  for idx, item in node["modified"].getElems():
    result.modified.add(planStepSpecFromJson(item, path & ".modified[" & $idx & "]"))
  for r in requireStringSeqField(node, "removed", path):
    result.removed.add(stepId(r))

proc validateRevisionProposal*(r: RevisionProposal; path = "revision_proposal") =
  acceptSchema(r.schema, RevisionProposalSchema)
  let rid = $r.revisionId
  if rid.strip().len == 0 or rid != rid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".revision_id must be a trimmed non-empty id", phase = "planning")
  if r.motivation.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".motivation must be non-empty", phase = "planning")
  if r.progressClaim.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".progress_claim must be non-empty", phase = "planning")
  for idx, s in r.planDelta.added:
    validatePlanStepSpec(s, path & ".plan_delta.added[" & $idx & "]")
  for idx, s in r.planDelta.modified:
    validatePlanStepSpec(s, path & ".plan_delta.modified[" & $idx & "]")
  for idx, sid in r.planDelta.removed:
    let ss = $sid
    if ss.strip().len == 0 or ss != ss.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".plan_delta.removed[" & $idx & "] must be trimmed non-empty",
        phase = "planning")
  for idx, sid in r.invalidates:
    let ss = $sid
    if ss.strip().len == 0 or ss != ss.strip():
      raise newFactoryError(fecValidationFailed,
        path & ".invalidates[" & $idx & "] must be trimmed non-empty",
        phase = "planning")

proc revisionProposalToJson*(r: RevisionProposal): JsonNode =
  var inv = newJArray()
  for sid in r.invalidates: inv.add(%($sid))
  %*{
    "schema": (if r.schema.len > 0: r.schema else: RevisionProposalSchema),
    "revision_id": $r.revisionId,
    "motivation": r.motivation,
    "plan_delta": planDeltaToJson(r.planDelta),
    "invalidates": inv,
    "progress_claim": r.progressClaim
  }

proc revisionProposalFromJson*(node: JsonNode; path = "revision_proposal"): RevisionProposal =
  requireObject(node, path)
  rejectUnknownKeys(node, RevisionProposalAllowedFields, path)
  for req in RevisionProposalRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, RevisionProposalSchema)
  result.revisionId = revisionId(requireTrimmedId(node, "revision_id", path))
  result.motivation = requireNonEmptyString(node, "motivation", path)
  result.planDelta = planDeltaFromJson(node["plan_delta"], path & ".plan_delta")
  for sid in requireStringSeqField(node, "invalidates", path):
    result.invalidates.add(stepId(sid))
  result.progressClaim = requireNonEmptyString(node, "progress_claim", path)
  validateRevisionProposal(result, path)

proc revisionProposalFromJsonStrict*(raw: string): RevisionProposal =
  revisionProposalFromJson(parseJsonStrict(raw))

proc validateReflectionPolicy*(p: ReflectionPolicy; path = "reflection_policy") =
  if p.maxIdenticalRevises < 1:
    raise newFactoryError(fecValidationFailed,
      path & ".max_identical_revises must be >= 1", phase = "planning")
  if p.maxAttempts < 1:
    raise newFactoryError(fecValidationFailed,
      path & ".max_attempts must be >= 1", phase = "planning")

proc reflectionPolicyToJson*(p: ReflectionPolicy): JsonNode =
  %*{
    "max_identical_revises": p.maxIdenticalRevises,
    "max_attempts": p.maxAttempts,
    "on_exhausted": $p.onExhausted
  }

proc reflectionPolicyFromJson*(node: JsonNode; path = "reflection_policy"): ReflectionPolicy =
  requireObject(node, path)
  rejectUnknownKeys(node, ReflectionPolicyAllowedFields, path)
  for req in ReflectionPolicyRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.maxIdenticalRevises = int(
    requireIntField(node, "max_identical_revises", path, minVal = 1))
  result.maxAttempts = int(
    requireIntField(node, "max_attempts", path, minVal = 1))
  result.onExhausted = parseReflectionExhaustedAction(
    requireNonEmptyString(node, "on_exhausted", path))
  validateReflectionPolicy(result, path)

proc reflectionPolicyFromJsonStrict*(raw: string): ReflectionPolicy =
  reflectionPolicyFromJson(parseJsonStrict(raw))

# --- ProjectRecipe ---

proc validateProjectRecipe*(r: ProjectRecipe; path = "recipe") =
  acceptSchema(r.schema, RecipeSchema)
  let rid = $r.recipeId
  if rid.strip().len == 0 or rid != rid.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".recipe_id must be a trimmed non-empty id", phase = "planning")
  if r.detect.language.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".detect.language must be non-empty", phase = "planning")
  if not r.scaffold.isNil and
     r.scaffold.kind notin {JNull, JString, JArray, JObject}:
    raise newFactoryError(fecValidationFailed,
      path & ".scaffold must be null, string, array, or object", phase = "planning")
  for idx, chk in r.checks:
    if isCommandCase($chk.checkId):
      raise newFactoryError(fecValidationFailed,
        path & ".checks[" & $idx & "]: command_case prefix reserved for inline plan criteria",
        phase = "planning")
    validateCheckSpec(chk)
    discard idx

proc recipeDetectToJson*(d: RecipeDetect): JsonNode =
  %*{
    "files": d.files,
    "language": d.language
  }

proc recipeDetectFromJson*(node: JsonNode; path = "recipe.detect"): RecipeDetect =
  requireObject(node, path)
  rejectUnknownKeys(node, RecipeDetectAllowedFields, path)
  for req in RecipeDetectRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.files = requireStringSeqField(node, "files", path)
  result.language = requireNonEmptyString(node, "language", path)

proc projectRecipeToJson*(r: ProjectRecipe): JsonNode =
  var checksArr = newJArray()
  for c in r.checks:
    checksArr.add(checkSpecToJson(c))
  var envObj = newJObject()
  for k, v in r.env:
    envObj[k] = %v
  %*{
    "schema": (if r.schema.len > 0: r.schema else: RecipeSchema),
    "recipe_id": $r.recipeId,
    "detect": recipeDetectToJson(r.detect),
    "scaffold": (if r.scaffold.isNil: newJNull() else: r.scaffold),
    "build": r.build,
    "run": r.run,
    "checks": checksArr,
    "env": envObj
  }

proc projectRecipeFromJson*(node: JsonNode; path = "recipe"): ProjectRecipe =
  requireObject(node, path)
  rejectUnknownKeys(node, ProjectRecipeAllowedFields, path)
  for req in ProjectRecipeRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, RecipeSchema)
  result.recipeId = recipeRef(requireTrimmedId(node, "recipe_id", path))
  result.detect = recipeDetectFromJson(node["detect"], path & ".detect")
  if node.hasKey("scaffold"):
    if node["scaffold"].kind notin {JNull, JString, JArray, JObject}:
      raise newFactoryError(fecValidationFailed,
        path & ".scaffold must be null, string, array, or object", phase = "planning")
    result.scaffold = node["scaffold"]
  else:
    result.scaffold = newJNull()
  result.build = requireStringSeqField(node, "build", path)
  result.run = requireStringSeqField(node, "run", path)
  requireField(node, "checks", {JArray}, path)
  for idx, item in node["checks"].getElems():
    discard idx
    result.checks.add(checkSpecFromJson(item))
  requireField(node, "env", {JObject}, path)
  result.env = initTable[string, string]()
  for k, v in node["env"].pairs:
    if v.kind != JString:
      raise newFactoryError(fecValidationFailed,
        path & ".env." & k & " must be a string", phase = "planning")
    result.env[k] = v.getStr()
  validateProjectRecipe(result, path)

proc projectRecipeFromJsonStrict*(raw: string): ProjectRecipe =
  projectRecipeFromJson(parseJsonStrict(raw))

# --- ObjectiveContract ---

proc validateObjectiveContract*(c: ObjectiveContract; path = "objective_contract") =
  acceptSchema(c.schema, ObjectiveContractSchema)
  if c.goal.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".goal must be non-empty", phase = "planning")
  if c.goal != c.goal.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".goal must not have surrounding whitespace", phase = "planning")
  if c.checks.len == 0:
    raise newFactoryError(fecValidationFailed,
      path & ".checks must contain at least one executable check", phase = "planning")
  for idx, chk in c.checks:
    let cs = chk.strip()
    if cs.len == 0 or cs != chk:
      raise newFactoryError(fecValidationFailed,
        path & ".checks[" & $idx & "] must be a trimmed non-empty token",
        phase = "planning")
    let caseError = commandCaseError(chk)
    if caseError.len > 0:
      raise newFactoryError(fecValidationFailed, path & ".checks[" & $idx & "]: " & caseError,
        phase = "planning")
  for idx, pth in c.expectedFiles:
    let ps = pth.strip()
    if ps.len == 0 or ps != pth:
      raise newFactoryError(fecValidationFailed,
        path & ".expected_files[" & $idx & "] must be a trimmed non-empty path",
        phase = "planning")
    if isUnsafeRelPath(ps):
      raise newFactoryError(fecValidationFailed,
        path & ".expected_files[" & $idx & "] is unsafe: " & ps, phase = "planning")
  for idx, pth in c.excludedPaths:
    let ps = pth.strip()
    if ps.len == 0 or ps != pth:
      raise newFactoryError(fecValidationFailed,
        path & ".excluded_paths[" & $idx & "] must be a trimmed non-empty path",
        phase = "planning")
    if isUnsafeRelPath(ps):
      raise newFactoryError(fecValidationFailed,
        path & ".excluded_paths[" & $idx & "] is unsafe: " & ps, phase = "planning")
  if c.toolchain.strip().len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      path & ".toolchain must be non-empty", phase = "planning")
  if c.toolchain != c.toolchain.strip():
    raise newFactoryError(fecValidationFailed,
      path & ".toolchain must not have surrounding whitespace", phase = "planning")

proc objectiveContractToJson*(c: ObjectiveContract): JsonNode =
  var checks = newJArray()
  for chk in c.checks: checks.add(%chk)
  var expected = newJArray()
  for p in c.expectedFiles: expected.add(%p)
  var excluded = newJArray()
  for p in c.excludedPaths: excluded.add(%p)
  %*{
    "schema": (if c.schema.len > 0: c.schema else: ObjectiveContractSchema),
    "goal": c.goal,
    "checks": checks,
    "expected_files": expected,
    "excluded_paths": excluded,
    "toolchain": c.toolchain
  }

proc objectiveContractFromJson*(node: JsonNode; path = "objective_contract"): ObjectiveContract =
  requireObject(node, path)
  rejectUnknownKeys(node, ObjectiveContractAllowedFields, path)
  for req in ObjectiveContractRequiredFields:
    if not node.hasKey(req):
      raise newFactoryError(fecMissingRequiredInput,
        "missing " & path & "." & req, phase = "planning")
  result.schema = requireTrimmedId(node, "schema", path)
  acceptSchema(result.schema, ObjectiveContractSchema)
  result.goal = requireNonEmptyString(node, "goal", path)
  result.checks = requireStringSeqField(node, "checks", path)
  result.expectedFiles = requireStringSeqField(node, "expected_files", path)
  result.excludedPaths = requireStringSeqField(node, "excluded_paths", path)
  result.toolchain = requireNonEmptyString(node, "toolchain", path)
  validateObjectiveContract(result, path)

proc objectiveContractFromJsonStrict*(raw: string): ObjectiveContract =
  objectiveContractFromJson(parseJsonStrict(raw))

proc hasObjectiveContract*(c: ObjectiveContract): bool =
  c.schema == ObjectiveContractSchema and c.goal.strip().len > 0 and c.checks.len > 0
