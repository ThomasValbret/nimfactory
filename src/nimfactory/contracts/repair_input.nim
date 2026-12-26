## A sealed owner-supplied proposal and its acceptance checks, never a successful
## model invocation. The host compiles the plan and verifies the proposal.
import std/[json, strutils, algorithm]
import ./[plan_result, command_cases, host_constraints, validate, canonical]

type RepairInput* = object
  definition: JsonNode

proc supplied*(task: RepairInput): bool = not task.definition.isNil
proc repairInputToJson*(task: RepairInput): JsonNode = task.definition.copy()
proc challenge*(task: RepairInput): string = task.definition{"kind"}.getStr
proc targetFile*(task: RepairInput): string = task.definition{"target_file"}.getStr
proc initialContent*(task: RepairInput): string = task.definition{"initial_content"}.getStr

proc initialFiles*(task: RepairInput): JsonNode =
  if task.definition.hasKey("initial_files"): return task.definition["initial_files"].copy()
  result = newJObject()
  result[task.targetFile] = %task.initialContent

proc targetFiles*(task: RepairInput): seq[string] =
  let files = task.initialFiles
  for path in files.keys: result.add(path)
  result.sort()

proc repairPlan*(task: RepairInput; objective: string): JsonNode =
  let paths = task.targetFiles
  var catalogue = newJObject()
  var refs = newJArray()
  for i, path in paths:
    let id = if paths.len == 1: "file" else: "file" & $i
    catalogue[id] = %("file_exists:" & path)
    refs.add(%("@check:" & id))
  for i, check in task.definition["checks"].getElems:
    let id = "c" & $i
    catalogue[id] = check.copy()
    refs.add(%("@check:" & id))
  %*{"schema":CompactPlanWireSchema, "summary":objective, "check_catalog":catalogue,
     "objective_contract":{"checks":refs,"expected_files":paths,"excluded_paths":[]},
     "steps":[{"id":"repair","title":"Corriger " & paths.join(", "),"task_goal":objective,
       "target_files":paths,"depends_on":[],"postconditions":refs}]}

proc parseRepairInput*(node: JsonNode): RepairInput =
  requireObject(node,"recovery")
  requireField(node,"kind",{JString},"recovery")
  requireField(node,"checks",{JArray},"recovery")
  let kind = node["kind"].getStr
  if kind notin ["local","revision","structural_local","multi_local"] or
      node["checks"].len notin 1..16:
    raise newException(ValueError,"invalid recovery scope")
  if kind == "multi_local":
    rejectUnknownKeys(node,["initial_files","kind","checks"],"recovery")
    requireField(node,"initial_files",{JObject},"recovery")
    if node["initial_files"].len notin 2..3:
      raise newException(ValueError,"multi recovery requires 2..3 supplied files")
  else:
    rejectUnknownKeys(node,["target_file","initial_content","kind","checks"],"recovery")
    for field in ["target_file","initial_content"]:
      requireField(node,field,{JString},"recovery")
  result.definition = node.copy()
  let paths = result.targetFiles
  var totalBytes = 0
  for path, body in result.initialFiles:
    if path.len notin 1..160 or path[0] in {'.','-'} or
       path.contains({'/','\\',':','\0'}) or path != path.strip or
       body.kind != JString or body.getStr.len notin 1..16000 or body.getStr.contains('\0'):
      raise newException(ValueError,"invalid recovery scope")
    if kind == "multi_local" and not parseHostConstraint("python_project_imports:" & path).ok:
      raise newException(ValueError,"multi recovery requires Python sources")
    totalBytes += body.getStr.len
  if totalBytes > 24000: raise newException(ValueError,"recovery source limit")
  for check in node["checks"]:
    if check.kind == JObject: continue
    let rule = parseHostConstraint(check.getStr)
    if check.kind != JString or not rule.ok or rule.path notin paths:
      raise newException(ValueError,"recovery requires typed checks for the declared files")
  var plan: JsonNode
  try:
    plan = normalizePlanWire(result.repairPlan("repair"), brief="repair")
  except CatchableError:
    raise newException(ValueError,"invalid recovery control")
  var behavior, structural, definition = false
  var directPaths: seq[string]
  for token in plan["objective_contract"]["checks"]:
    if isHostConstraint(token.getStr):
      structural = true
      if parseHostConstraint(token.getStr).kind == "python_defines": definition = true
    if not isCommandCase(token.getStr): continue
    let command = parseCommandCase(token.getStr)
    if not command.ok or command.spec.cmd.len < 2 or command.spec.cmd[1] notin paths:
      raise newException(ValueError,"recovery check must invoke its target directly")
    if command.behavioral:
      behavior = true
      if command.spec.cmd[1] notin directPaths: directPaths.add(command.spec.cmd[1])
  if not behavior or (kind == "revision" and not structural) or
      (kind == "structural_local" and not definition) or
      (kind == "multi_local" and directPaths.sorted() != paths):
    raise newException(ValueError,"recovery requires behavioral cases for its scope and the requested structural rule")
