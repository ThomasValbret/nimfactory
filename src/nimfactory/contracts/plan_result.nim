## Strict outer JSON for profiled plan/revision responses. Reuse the existing
## RevisionProposal codec and domain DAG validator; this is not a second plan.
import std/[json, strutils, os, tables]
import ./[validate, errors, command_cases, canonical, planning]

proc parseProfiledPlanObject*(raw: string): JsonNode =
  ## A single JSON object, optionally wrapped in a single JSON code fence.
  ## No silent first-object selection, duplicate keys, or discarded prose.
  var body = raw.strip()
  if body.startsWith("```"):
    let newline = body.find('\n')
    if newline < 0 or body[0 ..< newline].strip().toLowerAscii notin ["```", "```json"] or
        not body.endsWith("```"):
      raise newFactoryError(fecInvalidJson, "invalid plan result fence", phase = "planning")
    body = body[newline + 1 ..< body.len - 3].strip()
  result = parseJsonStrict(body)
  requireObject(result, "plan result")

proc collectCheckArray(arrays: var seq[JsonNode]; owner: JsonNode; field: string) =
  if not owner.isNil and owner.kind == JObject:
    let a = owner{field}
    if not a.isNil and a.kind == JArray: arrays.add(a)

const
  CompactPlanWireSchema* = "nimfactory.plan-wire/0.1"
  CompactPlanningEnv* = "NIMFACTORY_COMPACT_PLANNING"
  PlanCheckRefPrefix* = "@check:"
  HostCommandTimeoutMs* = 5000

proc compactPlanningEnabled*(): bool = getEnv(CompactPlanningEnv) == "1"

proc wireError(msg: string; caseCode = ""; caseField = "") {.noreturn.} =
  var refs: seq[string]
  if caseCode.len > 0:
    refs = @["command_case", caseCode]
    if caseField.len > 0: refs.add(caseField)
  raise newFactoryError(fecValidationFailed, "plan wire: " & msg, phase = "planning",
    refs = refs)

proc checkArrays(node: JsonNode): seq[JsonNode] =
  collectCheckArray(result, node, "final_criteria")
  collectCheckArray(result, node{"objective_contract"}, "checks")
  collectCheckArray(result, node{"mandate_sketch", "objective_contract"}, "checks")
  for step in node{"steps"}.getElems:
    for field in ["criteria", "postconditions"]: collectCheckArray(result, step, field)
  for change in ["added", "modified"]:
    for step in node{"plan_delta", change}.getElems:
      for field in ["criteria", "postconditions"]: collectCheckArray(result, step, field)

proc validCheckAlias(id: string): bool =
  if id.len notin 1..32: return false
  for ch in id:
    if ch notin {'a'..'z','A'..'Z','0'..'9','_','-'}: return false
  true

proc normalizeCheckObject(item: JsonNode; known: seq[string]): string =
  let body = item.copy()
  # Only mechanical fields are supplied. An explicit wrong value is never
  # replaced, and argv/exit/expected behavior remain the model's obligations.
  if not body.hasKey("schema"): body["schema"] = %CommandCaseSchema
  if not body.hasKey("timeout_ms"): body["timeout_ms"] = %HostCommandTimeoutMs
  result = CommandCasePrefix & canonicalJson(body)
  let parsed = parseCommandCase(result)
  if not parsed.ok:
    wireError("invalid command_case object: " & parsed.reason, parsed.reasonCode, parsed.reasonField)
  for old in known:
    if isCommandCase(old):
      let previous = parseCommandCase(old)
      if previous.ok and canonicalJson(previous.payload) == canonicalJson(parsed.payload):
        return old

proc inferredWireToolchain(contract: JsonNode): string =
  var languages: seq[string]
  for token in contract{"checks"}.getElems:
    let parsed = parseCommandCase(token.getStr)
    if not parsed.ok: continue
    let language = case parsed.payload["argv"][0].getStr
      of "python", "python3": "python"
      of "node": "javascript"
      of "nim": "nim"
      of "go": "go"
      else: ""
    if language.len > 0 and language notin languages: languages.add(language)
  for file in contract{"expected_files"}.getElems:
    let language = case splitFile(file.getStr).ext.toLowerAscii
      of ".py": "python"
      of ".js", ".mjs", ".cjs", ".ts": "javascript"
      of ".nim": "nim"
      of ".go": "go"
      else: ""
    if language.len > 0 and language notin languages: languages.add(language)
  if languages.len == 1: languages[0]
  elif languages.len > 1: "mixed"
  else: "generic"

proc compileCompactHeader(node: JsonNode; brief: string) =
  if brief.strip.len == 0: wireError("compact full plan requires a host brief")
  rejectUnknownKeys(node, ["schema", "summary", "hypothesis", "optional_question",
    "optional_questions", "final_criteria", "objective_contract", "steps",
    "mandate_sketch", "change_notes", "invalidates", "check_catalog"], "compact plan")
  let contract = node{"objective_contract"}
  requireObject(contract, "compact objective_contract")
  rejectUnknownKeys(contract, ["schema", "goal", "checks", "expected_files",
    "excluded_paths", "toolchain"], "compact objective_contract")
  for key in ["checks", "expected_files", "excluded_paths"]:
    requireField(contract, key, {JArray}, "compact objective_contract")
  if not contract.hasKey("schema"): contract["schema"] = %ObjectiveContractSchema
  if contract.hasKey("goal") and contract{"goal"}.getStr != brief.strip:
    wireError("objective goal belongs to the host")
  contract["goal"] = %brief.strip
  requireField(node, "steps", {JArray}, "compact plan")
  for step in node["steps"]:
    requireObject(step, "compact step")
    rejectUnknownKeys(step, ["id", "title", "task_goal", "depends_on", "group_path",
      "target_files", "assigned_role", "execution_mode", "agent_profile",
      "criteria", "postconditions"], "compact step")
    requireField(step, "id", {JString}, "compact step")
    requireField(step, "depends_on", {JArray}, "compact step")
    requireField(step, "postconditions", {JArray}, "compact step")
    if step["postconditions"].len == 0: wireError("compact step needs explicit controls")
  if node.hasKey("mandate_sketch"):
    requireObject(node["mandate_sketch"], "compact mandate")
    rejectUnknownKeys(node["mandate_sketch"], ["goal", "constraints", "exclusions",
      "files_likely"], "compact mandate")
  else:
    node["mandate_sketch"] = newJObject()
  let mandate = node["mandate_sketch"]
  if mandate.hasKey("goal") and mandate{"goal"}.getStr != brief.strip:
    wireError("mandate goal belongs to the host")
  mandate["goal"] = %brief.strip
  if not mandate.hasKey("constraints"): mandate["constraints"] = newJArray()
  if not mandate.hasKey("exclusions"): mandate["exclusions"] = contract["excluded_paths"].copy()
  if not mandate.hasKey("files_likely"):
    var files = newJArray()
    for path in contract["expected_files"]: files.add(path.copy())
    for step in node["steps"]:
      for path in step{"target_files"}.getElems:
        if path notin files.elems: files.add(path.copy())
    mandate["files_likely"] = files
  for key in ["constraints", "exclusions", "files_likely"]:
    requireField(mandate, key, {JArray}, "compact mandate")
    for item in mandate[key]:
      if item.kind != JString or item.getStr.strip.len == 0:
        wireError("invalid compact mandate " & key)

proc normalizePlanWire*(wire: JsonNode; prior: seq[string] = @[];
                        brief = ""): JsonNode =
  ## Compile a transport-only catalogue into existing executable tokens.
  ## The published plan, proof ids and revision codec keep their canonical form.
  if wire.isNil or wire.kind != JObject: return wire
  result = wire.copy()
  let compact = result{"schema"}.getStr == CompactPlanWireSchema
  if compact:
    if result.hasKey("plan_delta"): wireError("compact full plan cannot include plan_delta")
    if not result.hasKey("check_catalog"): wireError("compact plan requires check_catalog")
    compileCompactHeader(result, brief)
  let arrays = checkArrays(result)
  var known = prior
  for a in arrays:
    for item in a:
      if item.kind == JString and isCommandCase(item.getStr): known.add(item.getStr)
  var catalogue = initTable[string, string]()
  var used: seq[string]
  if result.hasKey("check_catalog"):
    let source = result["check_catalog"]
    if source.kind != JObject or source.len notin 1..128:
      wireError("check_catalog must contain 1..128 definitions")
    # Prefer prior persisted identities, then explicit legacy tokens.
    for id, item in source.pairs:
      if not validCheckAlias(id): wireError("invalid check alias: " & id)
      if item.kind == JString and isCommandCase(item.getStr): known.add(item.getStr)
    for id, item in source.pairs:
      var token = ""
      case item.kind
      of JObject: token = normalizeCheckObject(item, known)
      of JString:
        token = item.getStr
        if token.len == 0 or token != token.strip or token.startsWith(PlanCheckRefPrefix):
          wireError("invalid or nested check definition: " & id)
        if isCommandCase(token):
          let parsed = parseCommandCase(token)
          if not parsed.ok:
            wireError("invalid command_case: " & parsed.reason, parsed.reasonCode, parsed.reasonField)
      else: wireError("invalid check definition: " & id)
      for existing in catalogue.values:
        if existing == token: wireError("duplicate check definition: " & id)
      catalogue[id] = token
      known.add(token)
  for a in arrays:
    if a.len > 256: wireError("too many controls in one array")
    for i in 0 ..< a.len:
      let item = a[i]
      if item.kind == JObject:
        a.elems[i] = %normalizeCheckObject(item, known)
      elif item.kind == JString and item.getStr.startsWith(PlanCheckRefPrefix):
        let id = item.getStr[PlanCheckRefPrefix.len .. ^1]
        if id notin catalogue: wireError("unknown check reference: " & id)
        if id notin used: used.add(id)
        a.elems[i] = %catalogue[id]
  if result.hasKey("check_catalog"):
    for id in catalogue.keys:
      if id notin used: wireError("unused check definition: " & id)
    result.delete("check_catalog")
  if compact:
    let contract = result["objective_contract"]
    if not contract.hasKey("toolchain"):
      contract["toolchain"] = %inferredWireToolchain(contract)
    if not result.hasKey("final_criteria"):
      result["final_criteria"] = contract["checks"].copy()
    else:
      requireField(result, "final_criteria", {JArray}, "compact plan")
      if result["final_criteria"] != contract["checks"]:
        wireError("final_criteria must equal objective checks")
    result.delete("schema")

proc probeCatalogueCase(body: JsonNode): CommandCase =
  let probe = body.copy()
  if not probe.hasKey("schema"): probe["schema"] = %CommandCaseSchema
  if not probe.hasKey("timeout_ms"): probe["timeout_ms"] = %HostCommandTimeoutMs
  parseCommandCase(CommandCasePrefix & canonicalJson(probe))

proc catalogueCaseRepairTargets*(wire: JsonNode): JsonNode =
  ## Select only object-valued catalogue entries rejected for unknown fields.
  ## The known-only probe is NEVER a candidate: no check is admitted by
  ## deleting an unknown field. It only decides if localized repair applies.
  result = newJObject()
  if wire.isNil or wire.kind != JObject or wire.hasKey("plan_delta"): return
  let catalogue = wire{"check_catalog"}
  if catalogue.isNil or catalogue.kind != JObject or catalogue.len notin 1..128: return
  for id, item in catalogue:
    if not validCheckAlias(id): return newJObject()
    case item.kind
    of JObject:
      let parsed = probeCatalogueCase(item)
      if parsed.ok: continue
      if parsed.reasonCode != "unknown_field": return newJObject()
      var known = newJObject()
      for key, value in item:
        if key in CommandCaseFields: known[key] = value.copy()
      let probe = probeCatalogueCase(known)
      # A missing mandatory field can be supplied explicitly; an existing
      # admitted field may not be changed by this narrow recovery.
      if not probe.ok and probe.reasonCode != "missing_field": return newJObject()
      result[id] = item.copy()
    of JString:
      if isCommandCase(item.getStr) and not parseCommandCase(item.getStr).ok:
        return newJObject()
    else: return newJObject()

proc applyCatalogueCaseRepair*(wire, response: JsonNode):
    tuple[ok: bool; node: JsonNode; reason: string] =
  ## Exact replacement aliases only; no topology, mandate, existing known
  ## field or unrelated control changes. Subsequent normalizePlanWire and
  ## objective admission/brief review are still mandatory.
  let targets = catalogueCaseRepairTargets(wire)
  if targets.len == 0: return (false, nil, "no_targets")
  if response.isNil or response.kind != JObject or response.len != 1 or
      response{"replacements"}.isNil or response["replacements"].kind != JObject:
    return (false, nil, "patch_shape")
  let replacements = response["replacements"]
  if replacements.len != targets.len: return (false, nil, "patch_aliases")
  for id, original in targets:
    let replacement = replacements{id}
    if replacement.isNil: return (false, nil, "patch_aliases")
    if replacement.kind != JObject: return (false, nil, "patch_shape")
    for key, value in original:
      if key in CommandCaseFields and replacement{key} != value:
        return (false, nil, "patch_changed_known_field")
  result.node = wire.copy()
  for id, replacement in replacements:
    result.node["check_catalog"][id] = replacement.copy()
  result.ok = true

proc compactPlanForPrompt*(node: JsonNode): JsonNode =
  ## View only: no mutation of the persisted plan or its proof identities.
  if node.isNil or node.kind != JObject: return node
  result = node.copy()
  if result.hasKey("host_brief_review"): result.delete("host_brief_review")
  var catalogue = newJObject()
  var aliases = initTable[string, string]()
  for a in checkArrays(result):
    for i in 0..<a.len:
      let item = a[i]
      if item.kind != JString: continue
      let token = item.getStr
      if token notin aliases:
        let id = "c" & $(aliases.len + 1)
        aliases[token] = id
        let parsed = parseCommandCase(token)
        catalogue[id] = if parsed.ok: parsed.payload else: item.copy()
      a.elems[i] = %(PlanCheckRefPrefix & aliases[token])
  if catalogue.len > 0: result["check_catalog"] = catalogue
