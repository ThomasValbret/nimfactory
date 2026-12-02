## Propose / evaluate / (explicitly) promote typed-recipe improvements.
## Domain-pure. A race/trace alone never auto-promotes.

import std/[json, strutils, sequtils, times]
import ../contracts/[recipe_improvement, typed_recipe, race_receipt, errors]
import ./typed_recipe_compile

export recipe_improvement

type
  PilotObservation* = object
    ## Concrete pilot problem that motivates a recipe change.
    caseId*: string
    wastedCoderTurns*: int
    missingPrepFact*: string     ## e.g. "test_command"
    observedFactValue*: string   ## e.g. "python -m pytest -q"
    wastedToolNames*: seq[string]
    notes*: string

proc diffRecipes*(base, candidate: TypedRecipe): seq[RecipeDiffOp] =
  result = @[]
  if base.version != candidate.version:
    result.add(RecipeDiffOp(
      path: "/version", op: "replace",
      before: $base.version, after: $candidate.version))
  if base.objective != candidate.objective:
    result.add(RecipeDiffOp(
      path: "/objective", op: "replace",
      before: base.objective, after: candidate.objective))
  ## Node-level: mandate goal / constraints / files_likely / hypothesis diffs.
  for cn in candidate.nodes:
    var matched: TypedRecipeNode
    var found = false
    for bn in base.nodes:
      if bn.id == cn.id:
        matched = bn
        found = true
        break
    if not found:
      result.add(RecipeDiffOp(
        path: "/nodes/" & cn.id, op: "add", before: "", after: cn.title))
      continue
    if matched.mandate.goal != cn.mandate.goal:
      result.add(RecipeDiffOp(
        path: "/nodes/" & cn.id & "/mandate/goal", op: "replace",
        before: matched.mandate.goal, after: cn.mandate.goal))
    if matched.hypothesis != cn.hypothesis:
      result.add(RecipeDiffOp(
        path: "/nodes/" & cn.id & "/hypothesis", op: "replace",
        before: matched.hypothesis, after: cn.hypothesis))
    let beforeC = matched.mandate.constraints.join("|")
    let afterC = cn.mandate.constraints.join("|")
    if beforeC != afterC:
      result.add(RecipeDiffOp(
        path: "/nodes/" & cn.id & "/mandate/constraints", op: "replace",
        before: beforeC, after: afterC))
    let beforeF = matched.mandate.filesLikely.join("|")
    let afterF = cn.mandate.filesLikely.join("|")
    if beforeF != afterF:
      result.add(RecipeDiffOp(
        path: "/nodes/" & cn.id & "/mandate/files_likely", op: "replace",
        before: beforeF, after: afterF))
    if matched.needsSpecialist != cn.needsSpecialist:
      result.add(RecipeDiffOp(
        path: "/nodes/" & cn.id & "/needs_specialist", op: "replace",
        before: $matched.needsSpecialist, after: $cn.needsSpecialist))

proc proposeTestCommandInPrep*(
    base: TypedRecipe;
    pilot: PilotObservation;
    race: RaceReceipt;
    testCommand: string
): RecipeImprovement =
  ## Pilot: coder wastes turns discovering the test command → prep should
  ## record it as a deterministic fact before the coder runs.
  if pilot.wastedCoderTurns < 1 and pilot.missingPrepFact.len == 0:
    raise newFactoryError(fecValidationFailed,
      "pilot observation required to propose improvement", phase = "recipe_improvement")
  var candidate = base
  inc candidate.version
  let cmd = if testCommand.len > 0: testCommand else: pilot.observedFactValue
  var prepTouched = false
  for i in 0 ..< candidate.nodes.len:
    if candidate.nodes[i].kind == tnkPrep:
      let fact = "test_command=" & cmd
      if fact notin candidate.nodes[i].mandate.constraints:
        candidate.nodes[i].mandate.constraints.add(fact)
      if candidate.nodes[i].hypothesis.len == 0:
        candidate.nodes[i].hypothesis = "Prep discovers test command before coder"
      elif "test_command" notin candidate.nodes[i].hypothesis:
        candidate.nodes[i].hypothesis =
          candidate.nodes[i].hypothesis & "; test_command=" & cmd
      ## Evidence port for discovered command (deterministic).
      var hasPort = false
      for p in candidate.nodes[i].evidencePorts:
        if p.name == "test_command":
          hasPort = true
          break
      if not hasPort:
        candidate.nodes[i].evidencePorts.add(RecipePortDecl(
          name: "test_command",
          schema: "text/x.shell-command",
          required: true))
      prepTouched = true
      break
  if not prepTouched:
    raise newFactoryError(fecValidationFailed,
      "base recipe has no prep node to attach test_command", phase = "recipe_improvement")
  ## Coder should consume the prep fact (dependency port).
  for i in 0 ..< candidate.nodes.len:
    if candidate.nodes[i].kind == tnkCoder:
      var hasDep = false
      for p in candidate.nodes[i].dependencyPorts:
        if p.name == "test_command":
          hasDep = true
          break
      if not hasDep:
        candidate.nodes[i].dependencyPorts.add(RecipePortDecl(
          name: "test_command",
          schema: "text/x.shell-command",
          required: true))
      let prefer = "prefer_prep_test_command"
      if prefer notin candidate.nodes[i].mandate.constraints:
        candidate.nodes[i].mandate.constraints.add(prefer)

  result = RecipeImprovement(
    schema: RecipeImprovementSchema,
    proposalId: "improve-" & base.recipeId & "-v" & $candidate.version,
    status: isProposed,
    baseRecipeId: base.recipeId,
    baseVersion: base.version,
    candidateVersion: candidate.version,
    pilotCaseId: pilot.caseId,
    sourceRaceReceiptId: race.receiptId,
    sourceRaceFingerprint: race.fingerprint,
    provenance:
      "pilot " & pilot.caseId & ": coder wasted " & $pilot.wastedCoderTurns &
      " turns discovering " & pilot.missingPrepFact &
      " (observed=" & cmd & "); " & pilot.notes,
    rationale:
      "Move test-command discovery into prep so the coder does not burn turns " &
      "on workCommand exploration of a deterministic fact.",
    recipeDiff: diffRecipes(base, candidate),
    candidateRecipe: candidate,
    autoPromoteForbidden: true,
    promotedAt: ""
  )
  result.fingerprint = recipeImprovementFingerprint(result)
  validateRecipeImprovement(result)

proc evaluateImprovement*(
    proposal: var RecipeImprovement;
    caseId: string;
    oraclePass: bool;
    independentlyVerified: bool;
    notes = ""
): RecipeImprovement =
  ## Evaluate candidate on a distinct case. Does not promote.
  if caseId.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "evaluation case_id required", phase = "recipe_improvement")
  if caseId == proposal.pilotCaseId:
    raise newFactoryError(fecValidationFailed,
      "evaluation case must be distinct from pilot case", phase = "recipe_improvement")
  ## A race/trace alone is not permission — keep autoPromoteForbidden.
  proposal.autoPromoteForbidden = true
  proposal.evaluation = EvaluationRecord(
    caseId: caseId,
    distinctFromPilot: true,
    oraclePass: oraclePass,
    independentlyVerified: independentlyVerified,
    notes: notes,
    measuredAt: now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  )
  if oraclePass and independentlyVerified:
    proposal.status = isEvaluated
  else:
    proposal.status = isRejected
  proposal.fingerprint = recipeImprovementFingerprint(proposal)
  validateRecipeImprovement(proposal)
  result = proposal

proc promoteImprovement*(
    proposal: var RecipeImprovement;
    explicitAuthorization: string
): RecipeImprovement =
  ## Explicit promotion only. Trace/receipt alone is refused.
  if explicitAuthorization.strip().len == 0:
    raise newFactoryError(fecValidationFailed,
      "explicit authorization required for promotion; a trace is not permission",
      phase = "recipe_improvement")
  if proposal.status != isEvaluated:
    raise newFactoryError(fecValidationFailed,
      "only evaluated candidates may be promoted (got " & $proposal.status & ")",
      phase = "recipe_improvement")
  if not proposal.evaluation.distinctFromPilot or
     not proposal.evaluation.independentlyVerified or
     not proposal.evaluation.oraclePass:
    raise newFactoryError(fecValidationFailed,
      "promotion requires distinct independently-verified oracle pass",
      phase = "recipe_improvement")
  proposal.autoPromoteForbidden = true
  proposal.status = isPromoted
  proposal.promotedAt = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  proposal.rationale = proposal.rationale & " | promoted_by=" & explicitAuthorization.strip()
  proposal.fingerprint = recipeImprovementFingerprint(proposal)
  validateRecipeImprovement(proposal)
  result = proposal

proc refuseAutoPromoteFromTrace*(proposal: RecipeImprovement): bool =
  ## Invariant helper for tests / Studio: a receipt fingerprint alone never promotes.
  proposal.autoPromoteForbidden and proposal.status != isPromoted

proc replayImprovementFixture*(proposal: RecipeImprovement): JsonNode =
  ## Replay candidate+fixture without side effects or promotion.
  validateRecipeImprovement(proposal)
  result = recipeImprovementToJson(proposal)
  result["replayed"] = %true
  result["auto_promoted"] = %false
  result["tool_side_effects"] = %false
