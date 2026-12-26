## An owner-supplied proposal and its acceptance checks, never a successful
## model invocation. The host compiles the plan and verifies the proposal.
import std/[json, strutils]
import ./[plan_result, command_cases, host_constraints, validate, canonical]

type RepairInput* = object
  definition: JsonNode

proc supplied*(task: RepairInput): bool = not task.definition.isNil
proc repairInputToJson*(task: RepairInput): JsonNode = task.definition.copy()
proc challenge*(task: RepairInput): string = task.definition{"kind"}.getStr
proc targetFile*(task: RepairInput): string = task.definition["target_file"].getStr
proc initialContent*(task: RepairInput): string = task.definition["initial_content"].getStr

proc repairPlan*(task: RepairInput; objective: string): JsonNode =
  let path = task.targetFile
  var catalogue = %*{"file":"file_exists:" & path}
  var refs = %*["@check:file"]
  for i, check in task.definition["checks"].getElems:
    let id = "c" & $i
    catalogue[id] = check.copy()
    refs.add(%("@check:" & id))
  %*{"schema":CompactPlanWireSchema, "summary":objective, "check_catalog":catalogue,
     "objective_contract":{"checks":refs,"expected_files":[path],"excluded_paths":[]},
     "steps":[{"id":"repair","title":"Corriger " & path,"task_goal":objective,
       "target_files":[path],"depends_on":[],"postconditions":refs}]}

proc parseRepairInput*(node: JsonNode): RepairInput =
  requireObject(node,"recovery")
  rejectUnknownKeys(node,["target_file","initial_content","kind","checks"],"recovery")
  for field in ["target_file","initial_content","kind"]:
    requireField(node,field,{JString},"recovery")
  requireField(node,"checks",{JArray},"recovery")
  result.definition = node.copy()
  let path = result.targetFile
  if path.len notin 1..160 or path[0] in {'.','-'} or
     path.contains({'/','\\',':','\0'}) or path != path.strip or
     result.initialContent.len notin 1..16000 or result.initialContent.contains('\0') or
     result.challenge notin ["local","revision"] or node["checks"].len notin 1..16:
    raise newException(ValueError,"invalid recovery scope")
  for check in node["checks"]:
    if check.kind == JObject: continue
    let rule = parseHostConstraint(check.getStr)
    if check.kind != JString or not rule.ok or rule.path != path:
      raise newException(ValueError,"recovery requires typed checks for the declared file")
  var plan: JsonNode
  try:
    plan = normalizePlanWire(result.repairPlan("repair"), brief="repair")
  except CatchableError:
    raise newException(ValueError,"invalid recovery control")
  var behavior, structural = false
  for token in plan["objective_contract"]["checks"]:
    if isHostConstraint(token.getStr): structural = true
    if not isCommandCase(token.getStr): continue
    let command = parseCommandCase(token.getStr)
    if not command.ok or command.spec.cmd.len < 2 or command.spec.cmd[1] != path:
      raise newException(ValueError,"recovery check must invoke its target directly")
    if command.behavioral: behavior = true
  if not behavior or (result.challenge == "revision" and not structural):
    raise newException(ValueError,"recovery requires a behavioral case and revision requires a structural rule")
