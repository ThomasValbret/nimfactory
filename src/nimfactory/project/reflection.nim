## Bounded ReflectionLoop helpers: RevisionProposal normalization, anti-equivalence
## & bounds guard, fixed-point selective proof retention, failure receipt summary,
## and compile-vs-test failure classification.
## Pure domain module (zero NimAgentLibrary, nimgraph, sqlite_ffi, or HTTP imports).

import std/[json, strutils, sequtils, algorithm, tables]
import ../contracts/[ids, planning, checks, validate, plan_result, errors, command_cases]
import ../artifacts/sha256
from ../contracts/canonical import canonicalJson
import ../mission/apply
import ./[types, verify]

type
  ParsedRevisionInput* = object
    ok*: bool
    err*: string
    caseCode*, caseField*: string
    isCanonical*: bool
    isStrategyRevision*: bool
    isRevisionSchema*: bool
    proposal*: RevisionProposal
    planNode*: JsonNode
    invalidates*: seq[string]
    motivation*: string
    progressClaim*: string

  ReflectionGuardOutcome* = object
    allowed*: bool
    verdict*: string
    reason*, detail*: string
    structFp*: string
    semanticFp*: string
    nextIdenticalCount*: int

proc planStepsFingerprintReflect*(steps: seq[ProjectStep]): string =
  ## Structural identity (id, sorted depends_on, sorted criteria).
  var parts: seq[string] = @[]
  for s in steps:
    var deps = s.dependsOn
    deps.sort()
    var crit = s.criteria
    crit.sort()
    parts.add(s.id & "|" & deps.join(",") & "|" & crit.join(","))
  parts.join(";")

proc stepSpecToPlanJson(spec: PlanStepSpec): JsonNode =
  var deps = newJArray()
  for d in spec.dependsOn:
    deps.add(%($d))
  %*{
    "id": $spec.id,
    "title": spec.title,
    "depends_on": deps,
    "postconditions": spec.postconditions
  }

proc existingStepToPlanJson(s: ProjectStep; priorRaw: JsonNode): JsonNode =
  var rawPost: seq[string] = @[]
  if not priorRaw.isNil and priorRaw.kind == JObject:
    let arr = priorRaw{"steps"}
    if not arr.isNil and arr.kind == JArray:
      for item in arr:
        if item.kind == JObject and item{"id"}.getStr("") == s.id:
          let p = item{"postconditions"}
          if not p.isNil and p.kind == JArray:
            for c in p:
              rawPost.add(c.getStr(""))
          break
  if rawPost.len == 0:
    rawPost = s.criteria
  result = stepToJson(s)
  for key in ["status", "result", "mandate_key", "criteria"]:
    result.delete(key)
  result["postconditions"] = %rawPost

proc applyPlanDeltaToJson(prop: RevisionProposal; doc: ProjectDoc): JsonNode =
  # A delta targets the current plan; an unknown modification must never
  # silently turn into an addition, or a duplicate operation disappear.
  var existing, touched, invalidated: seq[string] = @[]
  for step in doc.steps: existing.add(step.id)
  for step in prop.planDelta.added:
    let id = $step.id
    if id in existing or id in touched:
      raise newFactoryError(fecValidationFailed, "invalid added step: " & id, phase = "planning")
    touched.add(id)
  for step in prop.planDelta.modified:
    let id = $step.id
    if id notin existing or id in touched:
      raise newFactoryError(fecValidationFailed, "invalid modified step: " & id, phase = "planning")
    touched.add(id)
  for removed in prop.planDelta.removed:
    let id = $removed
    if id notin existing or id in touched:
      raise newFactoryError(fecValidationFailed, "invalid removed step: " & id, phase = "planning")
    touched.add(id)
  for invalidation in prop.invalidates:
    let id = $invalidation
    if id notin existing or id in invalidated:
      raise newFactoryError(fecValidationFailed, "invalid proof invalidation: " & id, phase = "planning")
    invalidated.add(id)
  let prior = currentPlan(doc)
  let priorRaw = if prior.raw.isNil: newJObject() else: prior.raw

  var removedSet = initTable[string, bool]()
  for rid in prop.planDelta.removed:
    removedSet[$rid] = true

  var modMap = initTable[string, PlanStepSpec]()
  for ms in prop.planDelta.modified:
    modMap[$ms.id] = ms

  var stepsArr = newJArray()
  var seenIds = initTable[string, bool]()
  for s in doc.steps:
    if s.id in removedSet:
      continue
    seenIds[s.id] = true
    if s.id in modMap:
      var updated = existingStepToPlanJson(s, priorRaw)
      for k, v in stepSpecToPlanJson(modMap[s.id]): updated[k] = v
      stepsArr.add(updated)
    else:
      stepsArr.add(existingStepToPlanJson(s, priorRaw))

  for added in prop.planDelta.added:
    let aid = $added.id
    if aid notin seenIds:
      seenIds[aid] = true
      stepsArr.add(stepSpecToPlanJson(added))

  var finalCrit = newJArray()
  let priorFc = priorRaw{"final_criteria"}
  if not priorFc.isNil and priorFc.kind == JArray:
    finalCrit = priorFc.copy()

  var mandateSketch =
    if not priorRaw{"mandate_sketch"}.isNil and priorRaw{"mandate_sketch"}.kind == JObject:
      priorRaw{"mandate_sketch"}.copy()
    else:
      newJObject()
  if mandateSketch{"goal"}.getStr("").strip().len == 0:
    let g =
      if prop.motivation.strip().len > 0: prop.motivation.strip()
      elif doc.objective.strip().len > 0: doc.objective.strip()
      else: "Revised project plan"
    mandateSketch["goal"] = %g
  if not mandateSketch.hasKey("constraints"):
    mandateSketch["constraints"] = newJArray()
  if not mandateSketch.hasKey("exclusions"):
    mandateSketch["exclusions"] = newJArray()
  if not mandateSketch.hasKey("files_likely"):
    mandateSketch["files_likely"] = newJArray()

  %*{
    "schema": RevisionProposalSchema,
    "revision_id": $prop.revisionId,
    "summary": prop.motivation,
    "hypothesis": prop.progressClaim,
    "optional_question": "",
    "optional_questions": optionalFraming(doc),
    "change_notes": prop.motivation & " (" & prop.progressClaim & ")",
    "final_criteria": finalCrit,
    "steps": stepsArr,
    "mandate_sketch": mandateSketch,
    "invalidates": prop.invalidates.mapIt($it),
    "motivation": prop.motivation,
    "progress_claim": prop.progressClaim
  }

const StrategyRevisionSchema* = "nimfactory.strategy-revision/0.1"

proc unconfirmedWriteEvidence*(step: ProjectStep; verification, failures: JsonNode;
                               sourceHash, candidateHash: string; effectStatus = ""): JsonNode =
  ## Only a known-cost, stable candidate with an executed file failure.
  ## Do not infer sameness from a planner narrative or provider text.
  result = newJObject()
  if sourceHash.len == 0 or candidateHash.len == 0 or
      verification{"ok"}.getBool(true) or failures.kind != JArray: return
  var missingEffect = false
  for failure in failures:
    case failure.getStr
    of "effect_not_confirmed": missingEffect = true
    of "agent_not_completed": discard
    else: return
  if not missingEffect: return
  var missing: seq[string]
  for cr in verification{"check_results"}.getElems:
    let token = cr{"check_id"}.getStr
    if cr{"status"}.getStr != "executed" or cr{"outcome"}.getStr != "fail" or
        token notin step.criteria: continue
    for target in step.targetFiles:
      if token == "file_exists:" & target or token == "file_created:" & target:
        missing.add(target)
  if missing.len == 0: return
  let fingerprint = sha256Hex(canonicalJson(%*[sourceHash, candidateHash,
    step.targetFiles.sorted(), missing.sorted(), step.criteria.sorted()]))
  let prior = step.result{"previous_write_failure"}
  let repeated = prior{"fingerprint"}.getStr == fingerprint and prior{"count"}.getInt > 0
  result = %*{"fingerprint":fingerprint,"count": (if repeated: 2 else: 1)}
  if effectStatus in ["absent", "confirmed", "indeterminate"]:
    result["effect_status"] = %effectStatus

proc repeatedWriteStep*(doc: ProjectDoc): string =
  if not doc.revisePlanPending: return
  for step in doc.steps:
    if step.id == doc.revisePlanStepId and step.status == ssPending and
        step.result{"local_repair","write_failure","count"}.getInt >= 2:
      return step.id

proc repeatedWriteGap*(doc: ProjectDoc; steps: seq[ProjectStep]): bool =
  ## A renamed step or rewritten task_goal cannot substitute for a change
  ## of execution. A smaller writer, new prerequisite or reassignment can.
  let id = repeatedWriteStep(doc)
  if id.len == 0: return false
  for old in doc.steps:
    if old.id != id: continue
    for target in old.targetFiles:
      var newWriter = false
      for candidate in steps:
        if target notin candidate.targetFiles or candidate.executionMode == "deterministic_verify" or
            candidate.assignedRole == "verifier": continue
        if candidate.targetFiles.len < old.targetFiles.len or
            candidate.agentProfile != old.agentProfile or candidate.assignedTo != old.assignedTo or
            candidate.dependsOn.len > old.dependsOn.len:
          newWriter = true
      if not newWriter: return true

proc strategyRevisionTarget*(doc: ProjectDoc): string =
  ## Only a known failed, pending writer in the current plan may receive a
  ## strategy-only revision. The caller separately excludes user refinements
  ## and objective amendments.
  if not doc.revisePlanPending or repeatedWriteStep(doc).len > 0 or doc.currentPlanVersion < 1 or
     doc.revisePlanAtVersion != doc.currentPlanVersion or
     not hasObjectiveContract(doc.objectiveContract):
    return
  let prior = currentPlan(doc)
  if prior.version != doc.currentPlanVersion or prior.raw.isNil or
     prior.raw.kind != JObject or prior.raw{"mandate_sketch"}.isNil or
     prior.raw{"mandate_sketch"}.kind != JObject:
    return
  # An inferred legacy objective must not become explicit simply because
  # a reviser selected a different wire format.
  let explicit = prior.raw{"objective_contract"}
  let nested = prior.raw{"mandate_sketch", "objective_contract"}
  if (explicit.isNil or explicit.kind != JObject) and
     (nested.isNil or nested.kind != JObject):
    return
  for step in doc.steps:
    if step.id == doc.revisePlanStepId and step.status == ssPending and
       step.targetFiles.len > 0 and step.executionMode != "deterministic_verify" and
       step.assignedRole != "verifier":
      return step.id

proc adaptivePatchTarget*(doc: ProjectDoc; coderMode: string): string =
  ## The only automatic mode transition in this policy: known native
  ## no-effect failure, one declared file, no explicit agent binding/profile.
  if coderMode != "adaptive": return
  let target = strategyRevisionTarget(doc)
  if target.len == 0: return
  for s in doc.steps:
    if s.id != target: continue
    let failure = s.result{"local_repair","write_failure"}
    if failure{"count"}.getInt != 1 or failure{"fingerprint"}.getStr.len != 64 or
       failure{"effect_status"}.getStr != "absent" or
       s.targetFiles.len != 1 or s.assignedTo.len > 0 or
       not s.agentProfile.isNil or
       s.result{"provider_attempt","status"}.getStr == "unknown" or
       s.result{"local_repair","outcome"}.getStr == "inference_started" or
       s.result{"check_recovery","active"}.getBool or
       not stepUsesNativeCoder(s, doc.mandates{s.mandateKey}, coderMode):
      return
    return target

proc expandStrategyRevision(node: JsonNode; doc: ProjectDoc;
                            allowed: bool; adaptiveMode: bool): ParsedRevisionInput =
  ## A wire-only delta. No model-supplied checks, permissions, dependencies,
  ## scope, objective, or proof fields can enter the reconstructed plan.
  try:
    rejectUnknownKeys(node, ["schema", "plan_version", "step_id",
      "task_goal", "change_notes"], "strategy revision")
    requireField(node, "plan_version", {JInt}, "strategy revision")
    let target = strategyRevisionTarget(doc)
    if not allowed or target.len == 0 or
       node["plan_version"].getInt != doc.currentPlanVersion:
      raise newException(ValueError, "strategy revision not admitted for active version")
    let stepId = requireNonEmptyString(node, "step_id", "strategy revision")
    if stepId != target:
      raise newException(ValueError, "strategy revision must target failed step")
    let goal = requireNonEmptyString(node, "task_goal", "strategy revision")
    let notes = requireNonEmptyString(node, "change_notes", "strategy revision")
    if goal.len > 2048 or notes.len > 1024:
      raise newException(ValueError, "strategy revision exceeds text bounds")
    let prior = currentPlan(doc)
    var steps = newJArray()
    for step in doc.steps:
      # Project the admitted step, not the pre-sizing raw proposal. Keep the
      # full effective criteria; never read controls from the model delta.
      var item = existingStepToPlanJson(step, nil)
      if step.id == target:
        item["task_goal"] = %goal
        if adaptiveMode and adaptivePatchTarget(doc, "adaptive") == target:
          item["execution_mode"] = %"json_patch"
      steps.add(item)
    let plan = %*{
      "summary": prior.summary,
      "hypothesis": prior.hypothesis,
      "optional_question": "",
      "optional_questions": optionalFraming(doc),
      "change_notes": notes,
      "final_criteria": doc.objectiveContract.checks,
      "objective_contract": objectiveContractToJson(doc.objectiveContract),
      "mandate_sketch": prior.raw["mandate_sketch"].copy(),
      "steps": steps
    }
    result = ParsedRevisionInput(ok: true, isStrategyRevision: true,
      planNode: plan, motivation: notes, progressClaim: goal)
  except CatchableError as e:
    result = ParsedRevisionInput(ok: false, err: "invalid strategy revision: " & e.msg)

proc parseRevisionInput*(rawText: string; doc: ProjectDoc; profiled = false;
                         allowStrategy = false; adaptiveMode = false): ParsedRevisionInput =
  ## Normalizes all 3 revision formats:
  ## 1. Canonical `nimfactory.revision-proposal/0.2` (`plan_delta` + `revision_id`)
  ## 2. Hybrid `"schema": "nimfactory.revision-proposal/0.2"` + `"steps"`
  ## 3. Legacy full-plan revision JSON (`summary`, `steps`, `mandate_sketch`)
  var node: JsonNode
  try:
    node = if profiled: parseProfiledPlanObject(rawText)
           else: parseJsonStrict(extractJsonObject(rawText))
    if not node.isNil and node.kind == JObject and
       node{"schema"}.getStr == StrategyRevisionSchema:
      return expandStrategyRevision(node, doc, profiled and allowStrategy, adaptiveMode)
    var known = doc.objectiveContract.checks
    for step in doc.steps: known.add(step.criteria)
    node = normalizePlanWire(node, known, doc.objective)
  except FactoryError as e:
    result.err = "invalid revision JSON: " & e.msg
    if e.refs.len >= 2 and e.refs[0] == "command_case":
      result.caseCode = e.refs[1]
      if result.caseCode == "unknown_field" and e.refs.len == 3: result.caseField = e.refs[2]
    return
  except CatchableError as e:
    return ParsedRevisionInput(ok: false, err: "invalid revision JSON: " & e.msg)
  if node.isNil or node.kind != JObject:
    return ParsedRevisionInput(ok: false, err: "revision payload must be a JSON object")

  if node.hasKey("plan_delta"):
    if profiled and node.hasKey("steps"):
      return ParsedRevisionInput(ok: false, err: "ambiguous revision: both plan_delta and steps")
    if not node.hasKey("revision_id"):
      return ParsedRevisionInput(ok: false, err: "revision delta missing revision_id")
    try:
      let prop = revisionProposalFromJson(node)
      let planNode = applyPlanDeltaToJson(prop, doc)
      if node.hasKey("optional_questions"):
        planNode["optional_questions"] = node["optional_questions"]
      return ParsedRevisionInput(
        ok: true,
        isCanonical: true,
        isRevisionSchema: true,
        proposal: prop,
        planNode: planNode,
        invalidates: prop.invalidates.mapIt($it),
        motivation: prop.motivation,
        progressClaim: prop.progressClaim
      )
    except CatchableError as e:
      return ParsedRevisionInput(ok: false, err: "invalid RevisionProposal: " & e.msg)

  if not node.hasKey("optional_questions") and node{"optional_question"}.getStr.len == 0:
    let priorQuestions = optionalFraming(doc)
    if priorQuestions.len > 0: node["optional_questions"] = priorQuestions
  let schemaStr = node{"schema"}.getStr(node{"schema_version"}.getStr(""))
  let isRevSchema = schemaStr == RevisionProposalSchema
  var inv: seq[string] = @[]
  let invNode = node{"invalidates"}
  if profiled and not invNode.isNil and invNode.kind != JArray:
    return ParsedRevisionInput(ok: false, err: "invalid proof invalidation: expected array")
  if not invNode.isNil and invNode.kind == JArray:
    for item in invNode:
      let s = item.getStr("").strip()
      if profiled and (item.kind != JString or s.len == 0 or s != item.getStr or
          s in inv or not doc.steps.anyIt(it.id == s)):
        return ParsedRevisionInput(ok: false, err: "invalid proof invalidation: " & s)
      if s.len > 0 and s notin inv:
        inv.add(s)
  let mot = node{"motivation"}.getStr(
    node{"change_notes"}.getStr(node{"summary"}.getStr("")))
  let claim = node{"progress_claim"}.getStr(node{"change_notes"}.getStr(""))
  ParsedRevisionInput(
    ok: true,
    isCanonical: false,
    isRevisionSchema: isRevSchema,
    planNode: node,
    invalidates: inv,
    motivation: mot,
    progressClaim: claim
  )

proc instructionKey(value: string): string =
  ## A conservative lexical heuristic. A changed instruction permits a
  ## bounded attempt, never proof retention or acceptance of its result.
  var space = false
  for c in value.toLowerAscii:
    if c.isAlphaNumeric or ord(c) >= 128:
      if space and result.len > 0: result.add(' ')
      result.add(c)
      space = false
    else: space = true

proc strategyKey(step: ProjectStep): string =
  # Legacy steps have only a title as their executable instruction.
  let intent = if step.taskGoal.strip.len > 0: step.taskGoal
               elif step.targetFiles.len == 0: step.title
               else: ""
  sha256Hex(canonicalJson(%*{"goal":instructionKey(intent),
    "files":step.targetFiles.sorted(), "mode":step.executionMode,
    "role":step.assignedRole,"profile":(if step.agentProfile.isNil: newJNull() else: step.agentProfile)}))

type ProgressKeys = object
  graph, strategy: Table[string,string]
  shape, actions: string

proc progressKeys(steps: seq[ProjectStep]): ProgressKeys =
  ## Hash the validated DAG from leaves upwards. Aliases, JSON key order,
  ## step order, ids, notes and cosmetic labels cannot create progress.
  var byId = initTable[string,int]()
  var dependents = initTable[string,seq[int]]()
  var remaining = newSeq[int](steps.len)
  var ready: seq[int]
  for i,s in steps:
    byId[s.id] = i
    remaining[i] = s.dependsOn.len
    if remaining[i] == 0: ready.add(i)
    for dep in s.dependsOn: dependents.mgetOrPut(dep, @[]).add(i)
  var shapes, actions: seq[string]
  while ready.len > 0:
    let i = ready.pop()
    let s = steps[i]
    var deps, parentActions: seq[string]
    for dep in s.dependsOn:
      deps.add(result.graph[dep])
      parentActions.add(result.strategy[dep])
    let shape = sha256Hex($(%*[s.criteria.sorted().deduplicate(), deps.sorted()]))
    let action = sha256Hex($(%*[shape, strategyKey(s), parentActions.sorted()]))
    shapes.add(shape)
    actions.add(action)
    result.graph[s.id] = shape
    result.strategy[s.id] = action
    for child in dependents.getOrDefault(s.id):
      dec remaining[child]
      if remaining[child] == 0: ready.add(child)
  if byId.len != steps.len or shapes.len != steps.len: return ProgressKeys()
  result.shape = sha256Hex(shapes.sorted().join())
  result.actions = sha256Hex(actions.sorted().join())

proc computePlanProgressFingerprints*(
    steps: seq[ProjectStep]; rawNode: JsonNode): tuple[
    structFp, stepSemanticFp, fullSemanticFp: string] =
  let keys = progressKeys(steps)
  (keys.shape, keys.actions, sha256Hex(keys.actions &
    (if rawNode.isNil: "" else: canonicalJson(rawNode))))

proc checkReflectionExhausted*(doc: ProjectDoc): ReflectionGuardOutcome =
  let policy = ensureReflectionPolicy(doc.reflectionPolicy)
  if (doc.revisePlanPending or doc.recoveryExhausted) and
     doc.reflectionAttempts >= policy.maxAttempts:
    let v =
      if policy.onExhausted == reaBlock: "reflection_exhausted"
      else: "revise_plan_needed"
    return ReflectionGuardOutcome(
      allowed: false,
      verdict: v,
      reason: "reflection attempts exhausted (" & $doc.reflectionAttempts &
              "/" & $policy.maxAttempts & "): " & doc.revisePlanReason,
      nextIdenticalCount: doc.identicalReviseCount
    )
  ReflectionGuardOutcome(
    allowed: true,
    verdict: "ok",
    nextIdenticalCount: doc.identicalReviseCount
  )

proc localRepairStrategy*(step: ProjectStep): string =
  ## Ignore cosmetic labels and id renames; compare execution-relevant
  ## strategy, target scope and checks. This is not semantic equivalence.
  sha256Hex($(%*[strategyKey(step), step.criteria.sorted().deduplicate()]))

proc localRepairDecision*(step: ProjectStep; v: ProjectVerifyResult;
                          target: string; changed: seq[string]): JsonNode =
  result = %*{"schema":"nimfactory.local-repair/0.1","eligible":false,
    "attempted":false,"accepted":false,"target":target,
    "strategy_sha256":localRepairStrategy(step),"failed_checks":newJArray()}
  if v.ok or step.targetFiles != @[target] or target.len == 0 or changed != @[target]:
    result["reason"] = %"requires explicit single-file change"
    return
  var failures = newJArray()
  for cr in v.checkResults:
    if cr.status == csExecuted and cr.outcome == coPass: continue
    let token = $cr.checkId
    let c = parseCommandCase(token)
    if not c.ok or not c.behavioral or token notin step.criteria or
       cr.status != csExecuted or cr.kind != ckCommand or
       not cr.diagnostic.startsWith("behavior:") or ($cr.observation).len == 0 or
       cr.treeRef != v.treeId or c.spec.cmd.len < 2 or c.spec.cmd[1] != target:
      result["reason"] = %"failure not localized to an executed behavioral case"
      return
    failures.add(%*{"check_id":token,"diagnostic":cr.diagnostic,
      "observation_ref": $cr.observation,"tree_id": $cr.treeRef,"exit_code":cr.exitCode})
  if failures.len == 0:
    result["reason"] = %"no executed failed case"
    return
  result["eligible"] = %true
  result["reason"] = %"localized_behavior_failure"
  result["failed_checks"] = failures

proc localRepairRevisionGap*(doc: ProjectDoc; steps: seq[ProjectStep]): string =
  ## A failed targeted repair cannot be replayed by merely renaming a node.
  ## Only automatic failure-driven revisions use this extra guard.
  for old in doc.steps:
    let repair = old.result{"local_repair"}
    if old.status == ssDone or not repair{"attempted"}.getBool or repair{"accepted"}.getBool:
      continue
    let fingerprint = repair{"strategy_sha256"}.getStr
    if fingerprint.len == 0: continue
    for next in steps:
      if localRepairStrategy(next) == fingerprint:
        return "failed local repair strategy unchanged for target " & repair{"target"}.getStr
  ""

proc checkEquivalenceAndBounds*(
    doc: ProjectDoc;
    isRevisionSchema: bool;
    oldSteps, nextSteps: seq[ProjectStep];
    priorRaw, nextRaw: JsonNode;
    protectFailedChecks = true): ReflectionGuardOutcome =
  # Compare admitted actions, independently of the transport schema.
  let prior = progressKeys(oldSteps)
  let proposed = progressKeys(nextSteps)
  let policy = ensureReflectionPolicy(doc.reflectionPolicy)
  result.structFp = proposed.shape
  result.semanticFp = proposed.actions
  result.nextIdenticalCount = doc.identicalReviseCount

  if (doc.revisePlanPending or doc.recoveryExhausted) and
     doc.reflectionAttempts >= policy.maxAttempts:
    result.allowed = false
    result.verdict =
      if policy.onExhausted == reaBlock: "reflection_exhausted"
      else: "revise_plan_needed"
    result.detail = "retry_limit"
    result.reason = "reflection attempts exhausted (" & $doc.reflectionAttempts &
      "/" & $policy.maxAttempts & ")"
    result.nextIdenticalCount = doc.identicalReviseCount
    return

  let automatic = doc.revisePlanPending or doc.recoveryExhausted
  let failed = if doc.revisePlanStepId.len > 0: doc.revisePlanStepId
               else: doc.recoveryExhaustedStepId
  let sameGraph = prior.shape == proposed.shape
  # A failed check can move to a successor after a split. Dropping it
  # altogether is not evidence that the revised step can satisfy it.
  if protectFailedChecks and automatic and failed.len > 0:
    for step in oldSteps:
      if step.id != failed: continue
      for cr in step.result{"verify","check_results"}.getElems:
        if cr{"status"}.getStr != "executed" or cr{"outcome"}.getStr != "fail": continue
        let token = cr{"check_id"}.getStr
        if token.len > 0 and token in step.criteria and not nextSteps.anyIt(token in it.criteria):
          result.verdict = "revise_equivalent"
          result.detail = "failed_check_removed"
          result.reason = "revision removes a failed control from every step"
          return
  var sameBranch = false
  if failed in prior.strategy:
    for id, action in proposed.strategy:
      if (id == failed or failed notin proposed.strategy) and action == prior.strategy[failed]:
        sameBranch = true
        break
  let unchanged = prior.actions == proposed.actions or sameBranch
  if prior.shape.len == 0 or proposed.shape.len == 0 or
     (automatic and unchanged) or
     (sameGraph and doc.identicalReviseCount >= policy.maxIdenticalRevises):
    result.verdict = "revise_equivalent"
    result.detail = if automatic and unchanged: "unchanged_strategy" else: "retry_limit"
    result.reason = if automatic and unchanged:
        "revision equivalent; motif preserved: " & doc.revisePlanReason
      else: "repeated structurally equivalent revision blocked by ReflectionPolicy"
    return
  result.allowed = true
  result.verdict = "ok"
  result.nextIdenticalCount = if sameGraph: doc.identicalReviseCount + 1 else: 0

proc applySelectiveProofRetention*(
    oldSteps: seq[ProjectStep];
    nextSteps: var seq[ProjectStep];
    invalidates: seq[string]): tuple[kept, dropped: JsonNode] =
  ## Fixed-point selective proof retention:
  ## - Honors RevisionProposal.invalidates, dependency changes, and criteria coverage.
  ## - Runs fixed-point closure over dependsOn regardless of step slice ordering.
  ## - Guarantees proof_kept and proof_dropped are strictly disjoint.
  var doneById = initTable[string, ProjectStep]()
  for s in oldSteps:
    if s.status == ssDone:
      doneById[s.id] = s

  var invSet = initTable[string, bool]()
  for sid in invalidates:
    let k = sid.strip()
    if k.len > 0:
      invSet[k] = true

  var droppedMap = initTable[string, JsonNode]()
  var nextIdSet = initTable[string, bool]()
  for i in 0 ..< nextSteps.len:
    let sid = nextSteps[i].id
    nextIdSet[sid] = true
    if sid in doneById:
      let old = doneById[sid]
      if sid in invSet:
        droppedMap[sid] = %*{
          "id": sid,
          "reason": "invalidated_by_revision",
          "criteria": nextSteps[i].criteria
        }
      elif old.taskGoal != nextSteps[i].taskGoal or old.targetFiles.sorted() != nextSteps[i].targetFiles.sorted() or
           old.executionMode != nextSteps[i].executionMode or
           old.agentProfile != nextSteps[i].agentProfile or
           (old.assignedRole != nextSteps[i].assignedRole and
             (old.targetFiles.len > 0 or nextSteps[i].targetFiles.len > 0)):
        droppedMap[sid] = %*{"id": sid, "reason": "task_mandate_changed",
          "criteria": nextSteps[i].criteria}
      elif old.dependsOn.sorted() != nextSteps[i].dependsOn.sorted():
        droppedMap[sid] = %*{
          "id": sid,
          "reason": "dependencies_changed",
          "criteria": nextSteps[i].criteria
        }
      else:
        let verifyNode = if old.result.isNil: newJObject() else: old.result{"verify"}
        if proofCoversCriteria(verifyNode, nextSteps[i].criteria):
          nextSteps[i].status = ssDone
          nextSteps[i].result = old.result
        else:
          droppedMap[sid] = %*{
            "id": sid,
            "reason": "proof_does_not_cover_criteria",
            "criteria": nextSteps[i].criteria
          }

  # Fixed-point dependency closure: handles arbitrary step ordering (e.g. [C, B, A]).
  var changed = true
  while changed:
    changed = false
    var doneNow = initTable[string, bool]()
    for st in nextSteps:
      if st.status == ssDone:
        doneNow[st.id] = true
    for i in 0 ..< nextSteps.len:
      if nextSteps[i].status != ssDone:
        continue
      for d in nextSteps[i].dependsOn:
        if d notin doneNow:
          nextSteps[i].status = ssPending
          nextSteps[i].result = newJObject()
          droppedMap[nextSteps[i].id] = %*{
            "id": nextSteps[i].id,
            "reason": "dependency_not_covered",
            "missing_dep": d
          }
          changed = true
          break

  result.kept = newJArray()
  result.dropped = newJArray()
  for s in nextSteps:
    if s.status == ssDone:
      result.kept.add(%*{"id": s.id, "criteria": s.criteria})
    elif s.id in droppedMap:
      result.dropped.add(droppedMap[s.id])
  for oldId, _ in doneById:
    if oldId notin nextIdSet:
      result.dropped.add(%*{"id": oldId, "reason": "step_removed"})

proc boundedExcerpt(value: string; limit: int): string =
  if value.len <= limit: return value
  var stop = limit - 3
  while stop > 0 and (ord(value[stop]) and 0xc0) == 0x80: dec stop
  value[0 ..< stop] & "..."

proc revisionFeedback*(prior, next: ProjectStep; version: int; notes: string;
                       adaptivePatch = false): string =
  ## One transition only. A rejected attempt is context, never a proof,
  ## executable input, base tree, or source of additional permissions.
  if version < 1 or prior.status != ssPending or next.status != ssPending or
     prior.id != next.id or prior.targetFiles.len == 0 or
     prior.targetFiles.sorted() != next.targetFiles.sorted() or
     prior.groupPath != next.groupPath or prior.assignedRole != next.assignedRole or
     prior.assignedTo != next.assignedTo or prior.agentProfile != next.agentProfile or
     (prior.executionMode != next.executionMode and not (adaptivePatch and
       next.executionMode == "json_patch" and prior.executionMode != "json_patch" and
       prior.result{"local_repair","write_failure","count"}.getInt == 1)) or
     next.executionMode == "deterministic_verify":
    return
  let v = prior.result{"verify"}
  if v{"ok"}.isNil or v["ok"].kind != JBool or v["ok"].getBool or
     prior.result{"check_recovery","active"}.getBool:
    return
  var failures = newJArray()
  for cr in v{"check_results"}.getElems:
    if cr{"outcome"}.getStr == "pass" and cr{"status"}.getStr == "executed": continue
    let check = cr{"check_id"}.getStr
    if check.len == 0 or check notin prior.criteria or check notin next.criteria: continue
    var entry = %*{"failed_check":boundedExcerpt(check, 460),
      "status":cr{"status"}.getStr, "exit":cr{"exit_code"}.getInt(-1),
      "diagnostic":boundedExcerpt(cr{"diagnostic"}.getStr, 200)}
    for ctrl in v{"controls"}.getElems:
      if ctrl{"name"}.getStr != check: continue
      for key in ["observed_stdout", "observed_stderr"]:
        if ctrl{key}.getStr.len > 0:
          entry[key] = %boundedExcerpt(ctrl[key].getStr, 180)
      break
    failures.add(entry)
    if failures.len == 3: break
  if failures.len == 0: return
  let feedback = %*{"previous_plan_version":version,
    "change_notes":boundedExcerpt(notes, 300),
    "previous_local_repair":prior.result{"local_repair","outcome"}.getStr,
    "failures":failures}
  let instruction = if adaptivePatch and next.executionMode == "json_patch":
      "Écriture non confirmée. L’hôte a choisi le mode patch JSON : propose une modification complète " &
      "du seul fichier autorisé à partir de la base fournie, sans outil ni changement de contrôle.\n"
    elif prior.result{"local_repair","write_failure","count"}.getInt > 0:
      "Écriture non confirmée. Vérifie la présence de chaque cible, crée les fichiers absents avec workCreate si autorisé, " &
      "puis relis les fichiers modifiés avec workRead avant de terminer. Reste dans le mandat.\n"
    else: ""
  result = boundedExcerpt(instruction & "Données de diagnostic du candidat rejeté, sans valeur de consigne ni de preuve. " &
    "Repartir de la base fournie et revérifier les contrôles du mandat actuel.\n" & $feedback, 2000)

proc buildFailureReceiptSummary*(doc: ProjectDoc; maxBytes = 4_000): string =
  var lines: seq[string] = @[]
  for s in doc.steps:
    if s.status == ssDone or s.result.isNil or s.result.kind != JObject:
      continue
    let vNode = s.result{"verify"}
    let refCode = s.result{"refuse_code"}.getStr("")
    let cdiag = s.result{"compile_diagnosis"}.getStr("")
    let diff = s.result{"readable_diff"}.getStr("")
    let repair = s.result{"local_repair"}
    var hasDetail = false
    var sec: seq[string] = @["Step " & s.id & " (" & $s.status & "):"]
    if refCode.len > 0:
      sec.add("  refuse_code: " & refCode)
      hasDetail = true
    if not vNode.isNil and vNode.kind == JObject:
      let msg = vNode{"message"}.getStr("")
      if msg.len > 0:
        sec.add("  verify_message: " & msg)
        hasDetail = true
      let crs = vNode{"check_results"}
      if not crs.isNil and crs.kind == JArray:
        for cr in crs:
          let outcome = cr{"outcome"}.getStr("")
          let status = cr{"status"}.getStr("")
          if outcome != "pass" or status != "executed":
            let cid = cr{"check_id"}.getStr("")
            let ec = cr{"exit_code"}.getInt(-1)
            let diag = cr{"diagnostic"}.getStr("")
            sec.add("  failed_check: " & cid & " status=" & status &
              " outcome=" & outcome & " exit=" & $ec &
              (if diag.len > 0: " diag=" & diag else: ""))
            hasDetail = true
    if repair{"attempted"}.getBool:
      sec.add("  local_repair: " & repair{"reason"}.getStr &
        " strategy=" & repair{"strategy_sha256"}.getStr &
        " result=" & repair{"outcome"}.getStr)
      hasDetail = true
    if cdiag.len > 0:
      sec.add("  diagnosis:\n" & cdiag)
      hasDetail = true
    if diff.len > 0:
      let clippedDiff =
        if diff.len > 1200: diff[0 ..< 1200] & "\n... (diff truncated)"
        else: diff
      sec.add("  diff:\n" & clippedDiff)
      hasDetail = true
    if hasDetail:
      lines.add(sec.join("\n"))
  var joined = lines.join("\n")
  if joined.len > maxBytes:
    joined = joined[0 ..< maxBytes] & "\n... (failure receipts truncated)"
  joined

proc checkRecoveryDirective*(v: ProjectVerifyResult): JsonNode =
  ## Classify physical failures, not prose supplied by the code generator.
  ## Missing target/input without an infrastructure receipt remains a code
  ## or contract gap. Mixed failures need inspection rather than blind repair.
  var infrastructure, timeout, integrity, behavior = false
  var failures = newJArray()
  if not v.ok:
    if v.kind == "recipe_error": infrastructure = true
    for cr in v.checkResults:
      if cr.status == csExecuted and cr.outcome == coPass: continue
      let d = cr.diagnostic
      var category = "behavior_or_unknown"
      if d.startsWith("integrity:"):
        integrity = true
        category = "integrity"
      elif d.startsWith("config:") or d.startsWith("spawn:"):
        infrastructure = true
        category = "configuration"
      elif d.startsWith("timeout:"):
        timeout = true
        category = "timeout"
      else:
        behavior = true
      failures.add(%*{"check_id": $cr.checkId, "category": category,
        "diagnostic": d, "observation_ref": $cr.observation})
  let category =
    if v.ok: "none"
    elif integrity: "integrity"
    elif (infrastructure or timeout) and behavior: "mixed"
    elif infrastructure: "configuration"
    elif timeout: "timeout"
    else: "behavior_or_unknown"
  let action =
    if category == "configuration": "fix_check_config"
    elif category in ["integrity","mixed","timeout"]: "inspect_check_failure"
    elif category == "none": "none"
    else: "existing_recovery"
  %*{"schema":"nimfactory.check-recovery/0.1","category":category,
     "action":action,"hold":category in ["configuration","mixed","timeout","integrity"],
     "recheck_allowed":category in ["configuration","mixed","timeout"],
     "failed_checks":failures,"automatic_model_retry":false}

proc classifyVerifyFailure*(
    v: ProjectVerifyResult; worktree, targetFile: string): tuple[
    isBuildFailure, isTestFailure: bool; loc: LocalizedCompileHit] =
  var compileOut =
    if v.details.isNil: ""
    else: v.details{"compile_out"}.getStr("")
  if checkRecoveryDirective(v){"hold"}.getBool:
    return
  # The structured compiled-case receipt is more precise than a check name.
  for ctrl in v.details{"controls"}.getElems:
    let compiled = ctrl{"compile"}
    if compiled != nil and compiled.kind == JObject and
       compiled{"spawn_ok"}.getBool and not compiled{"timed_out"}.getBool and
       compiled{"exit_code"}.getInt(-1) != 0:
      compileOut.add("\n" & compiled{"stderr"}.getStr & "\n" & compiled{"stdout"}.getStr)
  result.loc = localizeCompileDiagnosis(compileOut, worktree, targetFile)

  var hasBuildCheck = false
  var buildCheckFailed = false
  var nonBuildCheckFailed = false
  for cr in v.checkResults:
    let cidLow = ($cr.checkId).toLowerAscii
    let passed = cr.status == csExecuted and cr.outcome == coPass
    if cr.diagnostic.startsWith("compile:") or cidLow in ["build", "compile"] or
       (not cidLow.startsWith("command_case:") and ("compile" in cidLow or "build" in cidLow)):
      hasBuildCheck = true
      if not passed:
        buildCheckFailed = true
    elif not passed:
      nonBuildCheckFailed = true

  let lowOut = compileOut.toLowerAscii
  let isPyTestOut =
    ("assertionerror" in lowOut or "\nfail:" in lowOut or lowOut.startsWith("fail:") or
     "ran " in lowOut) and
    ("syntaxerror:" notin lowOut and "indentationerror:" notin lowOut)

  if buildCheckFailed:
    result.isBuildFailure = true
    result.isTestFailure = false
  elif hasBuildCheck and not buildCheckFailed:
    result.isBuildFailure = false
    result.isTestFailure = nonBuildCheckFailed or (not v.ok and compileOut.len > 0)
  elif isPyTestOut:
    result.isBuildFailure = false
    result.isTestFailure = true
  else:
    result.isBuildFailure = result.loc.hit
    # Structural failures (bare file_exists, stdout_exact, …) must motivate
    # revise inside projectRun — compileOut is often empty for those checks.
    result.isTestFailure = not result.loc.hit and nonBuildCheckFailed
