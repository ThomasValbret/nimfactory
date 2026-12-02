## Attach / clarify typed recipes onto a ProjectDoc (domain-pure).

import std/[json, os, strutils]
import ../contracts/typed_recipe
import ./[types, typed_recipe_compile]

proc attachQualifiedRecipe*(
    doc: var ProjectDoc;
    recipe: TypedRecipe;
    available: openArray[AvailableCapability] = defaultAvailableCapabilities();
    priors: openArray[PriorNodeResult] = @[]
): QualifiedExecution =
  result = qualifyTypedRecipe(
    recipe, available, planVersion = doc.currentPlanVersion, priors = priors)
  doc.typedRecipe = typedRecipeToJson(recipe)
  doc.qualifiedExecution = qualifiedExecutionToJson(result)
  ## Mirror framing onto blocked_reason when qualification is blocked.
  if result.status == qsBlockedFraming:
    doc.blockedReason = "framing: " & result.framingQuestions.join(" | ")
    if doc.nextAction.len == 0 or doc.nextAction == "step":
      doc.nextAction = "revise"
  elif result.status == qsReady and result.retainedHypothesis.len > 0:
    if doc.blockedReason.startsWith("framing:"):
      doc.blockedReason = ""

proc attachTypedRecipeFile*(
    doc: var ProjectDoc;
    path: string;
    available: openArray[AvailableCapability] = defaultAvailableCapabilities()
): QualifiedExecution =
  let recipe = loadTypedRecipeFile(path)
  attachQualifiedRecipe(doc, recipe, available)

proc clarifyAndReattach*(
    doc: var ProjectDoc;
    answers: openArray[ClarifyAnswer];
    notes = "";
    available: openArray[AvailableCapability] = defaultAvailableCapabilities()
): QualifiedExecution =
  if doc.typedRecipe.isNil or doc.typedRecipe.kind != JObject:
    raise newException(ValueError, "no typed_recipe on project doc")
  let before =
    if doc.qualifiedExecution.isNil: QualifiedExecution()
    else: qualifiedExecutionFromJson(doc.qualifiedExecution)
  var recipe = typedRecipeFromJson(doc.typedRecipe)
  recipe = clarifyTypedRecipe(recipe, answers, notes)
  result = preserveValidResults(before, recipe, available, doc.currentPlanVersion)
  ## Bump plan version alongside recipe version on clarification.
  inc doc.currentPlanVersion
  result.planVersion = doc.currentPlanVersion
  doc.typedRecipe = typedRecipeToJson(recipe)
  doc.qualifiedExecution = qualifiedExecutionToJson(result)
  if result.status == qsReady:
    doc.blockedReason = ""
  elif result.status == qsBlockedFraming:
    doc.blockedReason = "framing: " & result.framingQuestions.join(" | ")

proc applySpecialistObservation*(
    doc: var ProjectDoc;
    nodeId: string;
    specResult: JsonNode
) =
  ## Merge specialist RO observation into qualified_execution for Studio.
  if doc.qualifiedExecution.isNil or doc.qualifiedExecution.kind != JObject:
    return
  if doc.qualifiedExecution{"observations"}.kind != JArray:
    doc.qualifiedExecution["observations"] = newJArray()
  var found = false
  let obsNode = doc.qualifiedExecution["observations"]
  for i in 0 ..< obsNode.len:
    let o = obsNode.elems[i]
    if o{"node_id"}.getStr == nodeId:
      o["tool_calls"] = specResult{"tool_calls"}
      o["evidence"] = specResult{"evidence"}
      o["cost_microusd"] = specResult{"cost_microusd"}
      o["stop_reason"] = specResult{"stop_reason"}
      o["status"] = %specResult{"status"}.getStr("ok")
      if specResult{"diff"} != nil:
        o["diff"] = specResult{"diff"}
      elif o{"diff"} == nil:
        o["diff"] = %""
      found = true
      break
  if not found:
    doc.qualifiedExecution["observations"].add(%*{
      "node_id": nodeId,
      "kind": "coder",
      "status": specResult{"status"}.getStr("ok"),
      "mandate_goal": "",
      "tool_calls": specResult{"tool_calls"},
      "diff": "",
      "evidence": specResult{"evidence"},
      "cost_microusd": specResult{"cost_microusd"},
      "stop_reason": specResult{"stop_reason"},
      "input_fingerprint": "",
      "result_valid": specResult{"ok"}.getBool(false)
    })
