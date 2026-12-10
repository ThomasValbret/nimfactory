## Step sizing: plan bounding and deterministic mono-file splits when a step
## would exceed the effective provider output budget (Lot C).
## Pure project domain — no NimAgentLibrary, nimgraph, SQLite, or HTTP.

import std/[json, strutils, sequtils, algorithm, os]
import ../contracts/[planning, output_budget]
import ./types

export output_budget

const
  StepSizingBoundEvent* = "plan.step_sizing_bound"
  BoundedTruncationReviseEvent* = "supervisor.bounded_truncation_revise"

type
  StepSizingSplit* = object
    sourceStepId*: string
    code*: string
    reason*: string
    fileCount*: int
    estimatedTokens*: int
    budgetTokens*: int
    producedStepIds*: seq[string]

  BoundPlanResult* = object
    steps*: seq[ProjectStep]
    splits*: seq[StepSizingSplit]
    changed*: bool

  TruncationBoundRevision* = object
    applyLocal*: bool
    reason*: string
    steps*: seq[ProjectStep]
    splits*: seq[StepSizingSplit]
    payload*: JsonNode

proc filesLikelyFromMandate*(mandate: JsonNode): seq[string] =
  result = @[]
  if mandate.isNil or mandate.kind != JObject:
    return
  let fl = mandate{"files_likely"}
  if fl.isNil or fl.kind != JArray:
    return
  for n in fl:
    let p = n.getStr.strip().replace('\\', '/')
    if p.len > 0 and p notin result:
      result.add(p)

proc filesFromStepNode*(step: JsonNode): seq[string] =
  ## Explicit per-step file lists when the planner emitted them.
  result = @[]
  if step.isNil or step.kind != JObject:
    return
  for key in ["target_files", "files", "files_likely", "paths"]:
    let arr = step{key}
    if arr.isNil or arr.kind != JArray:
      continue
    for n in arr:
      let p = n.getStr.strip().replace('\\', '/')
      if p.len > 0 and p notin result:
        result.add(p)
  let single = step{"target_file"}.getStr.strip().replace('\\', '/')
  if single.len > 0 and single notin result:
    result.add(single)

proc filesFromCriteria*(criteria: seq[string]): seq[string] =
  result = @[]
  for c in criteria:
    let cl = c.strip()
    for prefix in ["file_exists:", "file_created:", "non_empty_file:",
                   "non_comment_code:", "code_defines:"]:
      if cl.toLowerAscii.startsWith(prefix):
        var path = cl[prefix.len .. ^1].strip()
        # code_defines:path:symbol → keep path only
        if prefix == "code_defines:":
          let colon = path.find(':')
          if colon > 0: path = path[0 ..< colon]
        path = path.replace('\\', '/')
        if path.len > 0 and ('/' in path or path.endsWith(".py") or
           path.endsWith(".nim") or path.endsWith(".go") or
           path.endsWith(".ts") or path.endsWith(".js") or
           path.endsWith(".rs") or path == "README.md" or path.endsWith(".md")):
          if path notin result:
            result.add(path)
        break

proc inferStepFiles*(
    step: ProjectStep;
    stepRaw: JsonNode = nil;
    mandateFiles: seq[string] = @[];
    soleStep = false): seq[string] =
  ## Prefer explicit step files, then criteria paths, then mandate files_likely
  ## when this is the only pending-sized step (typical oversized plan).
  ## A sole step with multi-file mandate wins over a single file_exists criterion
  ## (Mission A shape: one catch-all step, many files_likely).
  result = step.targetFiles
  if result.len == 0: result = filesFromStepNode(stepRaw)
  if result.len == 0 and soleStep and mandateFiles.len > 1:
    return mandateFiles
  if result.len == 0:
    result = filesFromCriteria(step.criteria)
  if result.len == 0 and soleStep and mandateFiles.len > 0:
    result = mandateFiles
  elif result.len == 0 and mandateFiles.len == 1:
    result = mandateFiles
  elif result.len <= 1 and soleStep and mandateFiles.len > 1:
    result = mandateFiles

proc splitPayload*(s: StepSizingSplit): JsonNode =
  %*{
    "code": s.code,
    "reason": s.reason,
    "source_step_id": s.sourceStepId,
    "file_count": s.fileCount,
    "estimated_tokens": s.estimatedTokens,
    "budget_tokens": s.budgetTokens,
    "produced_step_ids": s.producedStepIds
  }

proc makeMonoFileStep*(
    base: ProjectStep;
    filePath: string;
    index, total: int;
    prevId = ""): ProjectStep =
  result = base
  let stem = splitFile(filePath).name
  let safeStem = stem.replace(' ', '_').replace('.', '_')
  if total == 1:
    result.id = base.id
  else:
    result.id = base.id & "__" & safeStem & "_" & $index
  let titleBase =
    if base.title.strip().len > 0: base.title.strip()
    else: base.id
  result.title = titleBase & " [" & filePath & "]"
  if base.targetFiles.len > 0: result.targetFiles = @[filePath]
  result.status = ssPending
  # Deep-copy result: ProjectStep.result is a shared JsonNode ref.
  if base.result.isNil or base.result.kind != JObject:
    result.result = newJObject()
  else:
    result.result = base.result.copy()
  result.result["target_file"] = %filePath
  result.result["sized_from"] = %base.id
  result.result["sizing_code"] = %StepExceedsOutputBudgetCode
  # Keep prior deps; chain splits so file i depends on file i-1.
  if prevId.len > 0 and prevId notin result.dependsOn:
    result.dependsOn.add(prevId)
  # Prefer a file_exists criterion for the target when absent.
  let want = "file_exists:" & filePath
  var hasFileCrit = false
  for c in result.criteria:
    if c.toLowerAscii.startsWith("file_exists:") and filePath in c:
      hasFileCrit = true
      break
  if not hasFileCrit:
    result.criteria = @[want] & result.criteria.filterIt(
      not it.toLowerAscii.startsWith("file_exists:"))

proc splitStepForBudget*(
    step: ProjectStep;
    files: seq[string];
    budget: int;
    avgFileBytes = 0;
    forceMonoFile = false): tuple[split: bool; steps: seq[ProjectStep];
                                  info: StepSizingSplit] =
  result.split = false
  result.steps = @[step]
  result.info = StepSizingSplit(
    sourceStepId: step.id,
    code: StepExceedsOutputBudgetCode,
    fileCount: files.len,
    estimatedTokens: estimateStepOutputTokens(files.len, avgFileBytes),
    budgetTokens: budget,
    producedStepIds: @[step.id]
  )
  if files.len == 0:
    result.info.reason = "no target files to size"
    return
  if not stepExceedsOutputBudget(files.len, budget, avgFileBytes,
                                 forceMonoFile = forceMonoFile):
    # Still annotate single-file target when known.
    if files.len == 1:
      var annotated = step
      if annotated.result.isNil: annotated.result = newJObject()
      else: annotated.result = annotated.result.copy()
      if annotated.result{"target_file"}.getStr.len == 0:
        annotated.result["target_file"] = %files[0]
      result.steps = @[annotated]
    result.info.reason = "within output budget"
    return

  result.split = true
  result.info.reason =
    "step_exceeds_output_budget: " & $files.len &
    " files / est " & $result.info.estimatedTokens &
    " tokens > budget " & $budget & "; split to mono-file steps"
  var outSteps: seq[ProjectStep] = @[]
  var prev = ""
  # Preserve original depends_on on the first split only.
  for i, f in files:
    var piece = makeMonoFileStep(step, f, i + 1, files.len, prev)
    if i > 0:
      # Drop inherited deps other than the chain link (avoid duplicate work gates).
      piece.dependsOn = @[prev]
    outSteps.add(piece)
    prev = piece.id
  result.steps = outSteps
  result.info.producedStepIds = outSteps.mapIt(it.id)

proc boundPlanSteps*(
    steps: seq[ProjectStep];
    mandateFiles: seq[string] = @[];
    budget = 0;
    provider = "";
    model = "";
    stepRaws: seq[JsonNode] = @[];
    coderMode = "";
    mandate: JsonNode = nil): BoundPlanResult =
  ## Split any step whose inferred file set exceeds the effective output budget.
  let effBudget =
    if budget > 0: budget
    else: effectiveOutputBudgetTokens(provider, model, role = "implementer")
  result.steps = @[]
  result.splits = @[]
  result.changed = false
  let sole = steps.len == 1
  for i, st in steps:
    if isDeterministicVerification(st) or stepUsesNativeCoder(st, mandate, coderMode):
      result.steps.add(st)
      continue
    let raw =
      if i < stepRaws.len: stepRaws[i]
      else: nil
    let files = inferStepFiles(st, raw, mandateFiles, soleStep = sole)
    let (didSplit, pieces, info) = splitStepForBudget(st, files, effBudget)
    if didSplit:
      result.changed = true
      result.splits.add(info)
    for p in pieces:
      result.steps.add(p)
  # Retarget downstream edges when a budget split replaces an id.
  for st in result.steps.mitems:
    for dep in st.dependsOn.mitems:
      for sp in result.splits:
        if dep == sp.sourceStepId and sp.producedStepIds.len > 0:
          dep = sp.producedStepIds[^1]
          break

proc applyBoundPlanToDoc*(
    doc: var ProjectDoc;
    mandateKey: string;
    provider = "";
    model = "";
    coderMode = ""): BoundPlanResult =
  ## Mutate doc.steps / tip plan version steps after ask or revise parse.
  var mandateFiles: seq[string] = @[]
  if not doc.mandates.isNil and doc.mandates.hasKey(mandateKey):
    mandateFiles = filesLikelyFromMandate(doc.mandates[mandateKey])
  elif hasObjectiveContract(doc.objectiveContract):
    mandateFiles = doc.objectiveContract.expectedFiles
  result = boundPlanSteps(
    doc.steps, mandateFiles,
    budget = effectiveOutputBudgetTokens(provider, model),
    provider = provider, model = model, coderMode = coderMode,
    mandate = doc.mandates{mandateKey})
  if not result.changed:
    return
  doc.steps = result.steps
  if doc.planVersions.len > 0:
    let tip = doc.planVersions.len - 1
    doc.planVersions[tip].steps = result.steps
    if not doc.planVersions[tip].raw.isNil and
       doc.planVersions[tip].raw.kind == JObject:
      var arr = newJArray()
      for s in result.steps:
        arr.add(stepToJson(s))
      doc.planVersions[tip].raw["steps"] = arr
      doc.planVersions[tip].raw["step_sizing_applied"] = %true

proc boundedRevisionAfterTruncation*(
    doc: ProjectDoc;
    stepId: string;
    providerMessage = "";
    provider = "";
    model = ""): TruncationBoundRevision =
  ## Deterministic mono-file split of the truncated step when target files
  ## are known; otherwise a revise hint that forces a bounded plan.
  result.applyLocal = false
  result.reason = ""
  result.steps = doc.steps
  result.splits = @[]
  result.payload = newJObject()
  var target: ProjectStep
  var found = false
  for s in doc.steps:
    if s.id == stepId:
      target = s
      found = true
      break
  if not found:
    result.reason = "truncated_output: unknown step " & stepId
    result.payload["code"] = %StepExceedsOutputBudgetCode
    result.payload["reason"] = %result.reason
    return

  var mandateFiles: seq[string] = @[]
  if not doc.mandates.isNil:
    for k, v in doc.mandates.pairs:
      let fl = filesLikelyFromMandate(v)
      for f in fl:
        if f notin mandateFiles: mandateFiles.add(f)
  if mandateFiles.len == 0 and hasObjectiveContract(doc.objectiveContract):
    mandateFiles = doc.objectiveContract.expectedFiles

  var files = inferStepFiles(target, nil, mandateFiles, soleStep = doc.steps.len == 1)
  if files.len == 0:
    let tf = if not target.result.isNil: target.result{"target_file"}.getStr else: ""
    if tf.len > 0: files = @[tf]

  let budget = effectiveOutputBudgetTokens(provider, model)
  if files.len <= 1:
    result.reason =
      "truncated_output: revise with a smaller mono-file ChangeSet for step " &
      stepId & " (budget=" & $budget & "); do not re-emit the full seed"
    if providerMessage.len > 0:
      result.reason = result.reason & ": " & providerMessage
    result.payload = %*{
      "code": StepExceedsOutputBudgetCode,
      "taxonomy": "truncated_output",
      "step_id": stepId,
      "budget_tokens": budget,
      "apply_local": false,
      "reason": result.reason
    }
    return

  # Truncation path: force mono-file even when the token estimate still fits.
  let (didSplit, pieces, info) = splitStepForBudget(
    target, files, budget, forceMonoFile = true)
  if not didSplit:
    result.reason =
      "truncated_output: keep step " & stepId & " but emit a lean mono-file ChangeSet"
    result.payload = %*{
      "code": StepExceedsOutputBudgetCode,
      "taxonomy": "truncated_output",
      "step_id": stepId,
      "budget_tokens": budget,
      "apply_local": false,
      "reason": result.reason
    }
    return

  # Replace the truncated step in the plan with mono-file pieces; preserve others.
  var rebuilt: seq[ProjectStep] = @[]
  for s in doc.steps:
    if s.id == stepId:
      for p in pieces: rebuilt.add(p)
    else:
      # Retarget deps that pointed at the old step onto the last piece.
      var copy = s
      var deps: seq[string] = @[]
      for d in copy.dependsOn:
        if d == stepId:
          deps.add(pieces[^1].id)
        else:
          deps.add(d)
      copy.dependsOn = deps
      rebuilt.add(copy)

  result.applyLocal = true
  result.steps = rebuilt
  result.splits = @[info]
  result.reason = info.reason & " after truncated_output on " & stepId
  if providerMessage.len > 0:
    result.reason = result.reason & ": " & providerMessage
  result.payload = %*{
    "code": StepExceedsOutputBudgetCode,
    "taxonomy": "truncated_output",
    "step_id": stepId,
    "budget_tokens": budget,
    "apply_local": true,
    "reason": result.reason,
    "split": splitPayload(info)
  }
