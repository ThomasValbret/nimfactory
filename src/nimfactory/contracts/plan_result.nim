## Strict outer JSON for profiled plan/revision responses. Reuse the existing
## RevisionProposal codec and domain DAG validator; this is not a second plan.
import std/[json, strutils, os, tables]
import ./[validate, errors, command_cases, canonical, planning, host_constraints]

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
    # The compact transport may omit one half of this unambiguous pair.
    # Presence matters: explicit empty/null/conflicting fields are not defaults.
    # Never infer a verifier from prose or checks, remove write capabilities,
    # or change a declared route. Domain admission still checks the entire node.
    if not step.hasKey("execution_mode") and step{"assigned_role"}.getStr == "verifier":
      step["execution_mode"] = %"deterministic_verify"
    elif not step.hasKey("assigned_role") and step{"execution_mode"}.getStr == "deterministic_verify":
      step["assigned_role"] = %"verifier"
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

proc knownCaseFields(body: JsonNode): JsonNode =
  result = newJObject()
  for key, value in body:
    if key in CommandCaseFields: result[key] = value.copy()

proc diagnosticEntryProbe(body: JsonNode): CommandCase =
  ## A missing exit_code must not hide an invalid argv. This temporary
  ## probe is for diagnosis only; it is never returned as a replacement
  ## or used as an admitted check.
  if body.hasKey("argv") and not body.hasKey("exit_code"):
    let probe = body.copy()
    probe["exit_code"] = %0
    return probeCatalogueCase(probe)
  probeCatalogueCase(body)

proc catalogueCaseDiagnostics*(wire: JsonNode): JsonNode =
  ## Bounded, read-only scan of every object-valued catalogue entry.
  ## Aliases are private prompt data; field labels and codes are from
  ## the host codec. No unknown value or diagnostic probe becomes a check.
  result = newJObject()
  if wire.isNil or wire.kind != JObject: return
  let catalogue = wire{"check_catalog"}
  if catalogue.isNil or catalogue.kind != JObject or catalogue.len notin 1..128: return
  for id, item in catalogue:
    if not validCheckAlias(id) or item.kind != JObject: continue
    let parsed = probeCatalogueCase(item)
    if parsed.ok: continue
    let known = knownCaseFields(item)
    let knownProbe = probeCatalogueCase(known)
    let entryProbe = diagnosticEntryProbe(known)
    var unknown = newJArray()
    for key in item.keys:
      if key notin CommandCaseFields:
        let label = if key in UnknownCaseFieldLabels: key else: "other"
        if %label notin unknown.elems: unknown.add(%label)
    result[id] = %*{"code":parsed.reasonCode,
      "unknown_fields":unknown,"known_fields_code":knownProbe.reasonCode,
      "entry_probe_code":entryProbe.reasonCode}

proc relinkCompactCatalogue*(wire: JsonNode; brief: string):
    tuple[ok: bool; node: JsonNode; aliases, literals: int] =
  ## A narrowly scoped transport repair for the initial compact planner only.
  ## Every literal must be structurally identical to its definition. No fuzzy
  ## names, inferred paths, modified fields, dropped definitions or new checks.
  if wire.isNil or wire{"schema"}.getStr != CompactPlanWireSchema or wire.hasKey("plan_delta"): return
  let source = wire{"check_catalog"}
  if source.isNil or source.kind != JObject or source.len notin 1..128: return
  var catalogue = newJObject()
  var aliases, literals = 0
  for key, definition in source:
    var id = key
    if key.startsWith(PlanCheckRefPrefix):
      id = key[PlanCheckRefPrefix.len .. ^1]
      inc aliases
    if not validCheckAlias(id) or catalogue.hasKey(id) or
        definition.kind notin {JObject, JString}: return
    catalogue[id] = definition.copy()
  let candidate = wire.copy()
  candidate["check_catalog"] = catalogue
  for controls in checkArrays(candidate):
    if controls.len > 256: return
    for i, control in controls.getElems:
      if control.kind == JString and control.getStr.startsWith(PlanCheckRefPrefix): continue
      # An unprefixed identifier may be an executable token. Never guess.
      if control.kind == JString and catalogue.hasKey(control.getStr): return
      for id, definition in catalogue:
        if definition == control:
          controls.elems[i] = %(PlanCheckRefPrefix & id)
          inc literals
          break
  if aliases + literals == 0: return
  try:
    # The canonical compiler still rejects foreign fields, unused or duplicate
    # entries, unresolved references, invalid commands and changed host goals.
    let normalized = normalizePlanWire(candidate, brief=brief)
    result = (true, normalized, aliases, literals)
  except CatchableError: discard

proc boundReplacement(item: JsonNode): tuple[bound: bool, value: JsonNode] =
  ## A wrapped static test is not a request for a new executable command.
  ## Bind the only possible spelling for the repair response. An invalid or
  ## ambiguous wrapper has no such spelling and blocks local substitution.
  if item.isNil or item.kind != JObject: return
  for key, value in item:
    let prefix = key & ":"
    if key notin ["file_exists", "command_case"] and prefix notin HostConstraintPrefixes:
      continue
    result.bound = true
    if item.len != 1: return
    if key == "command_case":
      if value.kind == JObject and probeCatalogueCase(value).ok:
        result.value = value.copy()
      return
    if value.kind != JString: return
    let suffix = value.getStr
    let token = prefix & suffix
    if key == "file_exists":
      if suffix.len > 512 or not safeRelativeCasePath(suffix): return
      for ch in suffix:
        if ord(ch) < 32 or ord(ch) == 127: return
    elif not parseHostConstraint(token).ok: return
    result.value = %token
    return

proc boundCatalogueReplacements*(targets: JsonNode): JsonNode =
  ## Private prompt hints only. Recompute from the original on admission.
  result = newJObject()
  for id, item in targets:
    let fixed = boundReplacement(item)
    if fixed.bound and not fixed.value.isNil: result[id] = fixed.value

proc unittestFiles(wire: JsonNode): seq[string] =
  ## The writer must already have an explicit, relative test target.
  for step in wire{"steps"}.getElems:
    for target in step{"target_files"}.getElems:
      let path = target.getStr
      let name = path.extractFilename
      if safeRelativeCasePath(path) and name.endsWith(".py") and
          (name.startsWith("test_") or name.endsWith("_test.py") or name == "tests.py") and
          path notin result:
        result.add(path)

proc unittestRepair(wire, item: JsonNode; code: string): JsonNode =
  ## Preserve the test runner and each named file. No pytest -> unittest
  ## conversions, no shell, no stripping flags or silently selecting a subset.
  let argv = item{"argv"}.getElems
  if argv.len < 2: return
  var start: int
  var python = "python3"
  if code == "executable" and argv[0].getStr == "unittest":
    start = 1
  elif code == "unittest_target" and argv.len >= 3 and
       argv[0].getStr in ["python","python3"] and argv[1].getStr == "-m" and
       argv[2].getStr == "unittest":
    start = 3
    python = argv[0].getStr
  else: return
  let files = unittestFiles(wire)
  if files.len == 0: return
  var names: seq[string]
  for i in start..<argv.len:
    let token = argv[i].getStr
    var matched = ""
    for path in files:
      if token == path or token == "./" & path or token == path[0..^4].replace('/', '.'):
        if matched.len > 0: return
        matched = path
    if matched.len == 0 or matched in names: return
    names.add(matched)
  if names.len == 0: names = files
  let corrected = item.copy()
  corrected["argv"] = %(@[python, "-m", "unittest"] & names)
  if probeCatalogueCase(corrected).ok: return corrected

proc boundTestReplacements*(wire, targets: JsonNode): JsonNode =
  result = boundCatalogueReplacements(targets)
  for id, item in targets:
    let expected = unittestRepair(wire, item, probeCatalogueCase(item).reasonCode)
    if not expected.isNil: result[id] = expected

proc catalogueCaseRepairTargets*(wire: JsonNode): JsonNode =
  ## Select only object entries with unknown fields or a bound unittest repair.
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
      if parsed.reasonCode in ["unittest_target", "executable"]:
        if unittestRepair(wire, item, parsed.reasonCode).isNil: return newJObject()
        result[id] = item.copy()
        continue
      if parsed.reasonCode != "unknown_field": return newJObject()
      let fixed = boundReplacement(item)
      if fixed.bound and fixed.value.isNil: return newJObject()
      let known = knownCaseFields(item)
      let probe = probeCatalogueCase(known)
      # A missing mandatory field can be supplied explicitly; an existing
      # admitted field may not be changed by this narrow recovery.
      if not probe.ok and probe.reasonCode != "missing_field": return newJObject()
      let entryProbe = diagnosticEntryProbe(known)
      if not entryProbe.ok and entryProbe.reasonCode != "missing_field": return newJObject()
      result[id] = item.copy()
    of JString:
      if isCommandCase(item.getStr) and not parseCommandCase(item.getStr).ok:
        return newJObject()
    else: return newJObject()

proc applyCatalogueCaseRepair*(wire, response: JsonNode; brief = ""):
    tuple[ok: bool; node: JsonNode; reason, caseCode, caseField: string] =
  ## Exact replacement aliases only; no topology, mandate, existing known
  ## field (except the bound unittest argv) or unrelated control changes. normalizePlanWire and
  ## objective admission/brief review are still mandatory.
  let targets = catalogueCaseRepairTargets(wire)
  if targets.len == 0: return (false, nil, "no_targets", "", "")
  if response.isNil or response.kind != JObject or response.len != 1 or
      response{"replacements"}.isNil or response["replacements"].kind != JObject:
    return (false, nil, "patch_shape", "", "")
  let replacements = response["replacements"]
  if replacements.len != targets.len: return (false, nil, "patch_aliases", "", "")
  for id, original in targets:
    let replacement = replacements{id}
    if replacement.isNil: return (false, nil, "patch_aliases", "", "")
    let expected = unittestRepair(wire, original, probeCatalogueCase(original).reasonCode)
    if not expected.isNil:
      if replacement != expected: return (false, nil, "patch_changed_known_field", "", "")
      continue
    let fixed = boundReplacement(original)
    if fixed.bound:
      if fixed.value.isNil or fixed.value != replacement:
        return (false, nil, "patch_changed_known_field", "", "")
      continue
    if replacement.kind != JObject: return (false, nil, "patch_shape", "", "")
    for key, value in original:
      if key in CommandCaseFields and replacement{key} != value:
        return (false, nil, "patch_changed_known_field", "", "")
    let parsed = probeCatalogueCase(replacement)
    if not parsed.ok:
      return (false, nil, "patch_invalid_case", parsed.reasonCode, parsed.reasonField)
  let rebuilt = wire.copy()
  for id, replacement in replacements:
    rebuilt["check_catalog"][id] = replacement.copy()
  # A locally valid patch may still collide with another check, refer to
  # an invalid alias or violate the wire contract. Re-run the same compiler
  # before releasing the recomposition. Domain and brief review still follow.
  try:
    discard normalizePlanWire(rebuilt, brief = brief)
  except FactoryError as e:
    let code = if e.refs.len >= 2 and e.refs[0] == "command_case": e.refs[1] else: ""
    let field = if e.refs.len >= 3 and code == "unknown_field": e.refs[2] else: ""
    return (false, nil, "patch_catalogue_invalid", code, field)
  except CatchableError:
    return (false, nil, "patch_catalogue_invalid", "", "")
  (true, rebuilt, "", "", "")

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
