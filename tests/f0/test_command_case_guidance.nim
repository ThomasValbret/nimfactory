## The examples in the actual planner prompt are checked by the real codec.
## No automatic rewriting of unknown fields, checks or expected results.
import std/[json, unittest, strutils, sequtils]
import nimfactory/contracts/[command_cases, plan_result, errors, canonical]

proc tokenFor(body: JsonNode): string =
  let n = body.copy()
  n["schema"] = %CommandCaseSchema
  n["timeout_ms"] = %5000
  CommandCasePrefix & canonicalJson(n)

suite "command-case prompt contract and diagnostics":
  test "all embedded examples are accepted without changing expected values":
    for example in [PlannerCaseJsonExample, PlannerCaseErrorExample,
                    PlannerCaseContainsExample, PlannerCaseUnittestExample]:
      check example in CommandCasePlannerGuide
      let raw = parseJson(example)
      let parsed = parseCommandCase(tokenFor(raw))
      check parsed.ok
      for key, value in raw: check parsed.payload[key] == value
    let j = parseCommandCase(tokenFor(parseJson(PlannerCaseJsonExample)))
    check j.hasIndependentInputs
    check j.payload["stdin_text"].getStr == "{\"value\":2}\n"
    check j.payload["stdout_json"].kind == JObject
    check commandCaseOutputFailures(j, "{\"converted\":4}\n", "").len == 0
    check commandCaseOutputFailures(j, "{\"converted\":2}\n", "").len > 0
    let err = parseCommandCase(tokenFor(parseJson(PlannerCaseErrorExample)))
    check err.spec.expect.exitCode == 2
    check err.behavioral
    check commandCaseOutputFailures(err, "unexpected", "").len > 0

  test "wrong wire shapes, executables and extra fields remain rejected":
    for (field, value, code) in [
        ("stdout_contains", %"hello", "contains_type"),
        ("stdin_text", %*{"value":2}, "stdin_text"),
        ("exit_code", %"nonzero", "exit_code"),
        ("argv", %*["python3","-c","print(1)"], "python_entry"),
        ("argv", %*["python3","convert.py",2], "argv_literal"),
        ("argv", %*["pytest","tests"], "executable"),
        ("stdout_exact", %"4", "output_conflict"),
        ("stdin", %"unrecognized", "unknown_field")]:
      let body = parseJson(PlannerCaseJsonExample)
      body[field] = value
      let rejected = parseCommandCase(tokenFor(body))
      check not rejected.ok
      check rejected.reasonCode == code
      let wire = %*{"check_catalog":{"c1":body},"final_criteria":["@check:c1"]}
      try:
        discard normalizePlanWire(wire)
        check false
      except FactoryError as e:
        check e.refs == (if code == "unknown_field": @["command_case",code,"stdin"]
                         else: @["command_case",code])

  test "legacy command token in catalogue retains diagnostic and rejects":
    let body = parseJson(PlannerCaseJsonExample)
    body["stdout_contains"] = %"wrong type"
    let wire = %*{"check_catalog":{"c1":tokenFor(body)},"final_criteria":["@check:c1"]}
    try:
      discard normalizePlanWire(wire)
      check false
    except FactoryError as e:
      check e.refs == @["command_case","contains_type"]


  test "unknown field labels are fixed, arbitrary text never leaves diagnostics":
    for name in ["kind", "expected_stdout", "private-arbitrary-key"]:
      let body = parseJson(PlannerCaseJsonExample)
      body[name] = %"private value"
      let parsed = parseCommandCase(tokenFor(body))
      check not parsed.ok
      check parsed.reasonCode == "unknown_field"
      check parsed.reasonField == (if name == "private-arbitrary-key": "other" else: name)
      let wire = %*{"check_catalog":{"c1":body},"final_criteria":["@check:c1"]}
      try:
        discard normalizePlanWire(wire)
        check false
      except FactoryError as e:
        check e.refs == @["command_case","unknown_field",parsed.reasonField]

  test "localized repair preserves every known field and unrelated plan member":
    let originalCase = parseJson(PlannerCaseJsonExample)
    let invalid = originalCase.copy()
    invalid["kind"] = %"command_case"
    let invalid2 = parseJson(PlannerCaseErrorExample)
    invalid2["name"] = %"invalid input"
    let original = %*{"summary":"original","check_catalog":{
        "c1":"file_exists:convert.py","c2":invalid,"c3":invalid2},
      "steps":[{"id":"s1","postconditions":["@check:c1","@check:c2","@check:c3"]}],
      "final_criteria":["@check:c1","@check:c2","@check:c3"]}
    let before = original.copy()
    let targets = catalogueCaseRepairTargets(original)
    check targets.len == 2
    check targets.hasKey("c2") and targets.hasKey("c3")
    let replacement2 = parseJson(PlannerCaseErrorExample)
    let response = %*{"replacements":{"c2":originalCase,"c3":replacement2}}
    let repaired = applyCatalogueCaseRepair(original,response)
    check repaired.ok
    check original == before
    check repaired.node["steps"] == before["steps"]
    check repaired.node["final_criteria"] == before["final_criteria"]
    check repaired.node["summary"] == before["summary"]
    check repaired.node["check_catalog"]["c1"] == before["check_catalog"]["c1"]
    let normalized = normalizePlanWire(repaired.node)
    check normalized["final_criteria"].len == 3
    check parseCommandCase(normalized["final_criteria"][1].getStr).payload["stdout_json"] ==
      originalCase["stdout_json"]
    let changed = response.copy()
    changed["replacements"]["c2"]["stdout_json"] = %*{"converted":2}
    check applyCatalogueCaseRepair(original,changed).reason == "patch_changed_known_field"
    changed["replacements"]["c2"].delete("stdout_json")
    check applyCatalogueCaseRepair(original,changed).reason == "patch_changed_known_field"
    let missing = response.copy()
    missing["replacements"].delete("c3")
    check applyCatalogueCaseRepair(original,missing).reason == "patch_aliases"
    let extra = response.copy()
    extra["replacements"]["c1"] = %*{"argv":["python3","other.py"],"exit_code":0}
    check applyCatalogueCaseRepair(original,extra).reason == "patch_aliases"
    let full = response.copy()
    full["steps"] = newJArray()
    check applyCatalogueCaseRepair(original,full).reason == "patch_shape"
    let repeated = response.copy()
    repeated["replacements"]["c2"]["type"] = %"command_case"
    let second = applyCatalogueCaseRepair(original,repeated)
    check not second.ok
    check second.node.isNil
    check second.reason == "patch_invalid_case"
    check second.caseCode == "unknown_field"
    check second.caseField == "type"
    let otherInvalid = original.copy()
    otherInvalid["check_catalog"]["c4"] = %*{"argv":["python3","convert.py"],"exit_code":"bad"}
    check catalogueCaseRepairTargets(otherInvalid).len == 0

  test "localized repair may explicitly supply missing fields but never infer them":
    let original = %*{"check_catalog":{"test":{"argv":["python3","app.py"],
        "expected_exit_code":2,"stdout_exact":""}},
        "final_criteria":["@check:test"]}
    check catalogueCaseRepairTargets(original).len == 1
    let reply = %*{"replacements":{"test":{"argv":["python3","app.py"],
        "exit_code":2,"stdout_exact":""}}}
    let merged = applyCatalogueCaseRepair(original,reply)
    check merged.ok
    let checked = parseCommandCase(normalizePlanWire(merged.node)["final_criteria"][0].getStr)
    check checked.ok and checked.spec.expect.exitCode == 2

  test "catalogue diagnostics scan all entries without admitting or changing them":
    let a = parseJson(PlannerCaseJsonExample)
    a["kind"] = %"command_case"
    a["private-field"] = %"private value"
    a["argv"] = %*["python3","-c","print(1)"]
    let b = parseJson(PlannerCaseErrorExample)
    b["exit_code"] = %"not-an-integer"
    let original = %*{"check_catalog":{"a":a,"b":b,
      "good":parseJson(PlannerCaseContainsExample)}}
    let before = original.copy()
    let found = catalogueCaseDiagnostics(original)
    check found.len == 2
    check found["a"]["code"].getStr == "unknown_field"
    check found["a"]["known_fields_code"].getStr == "python_entry"
    check "kind" in found["a"]["unknown_fields"].getElems.mapIt(it.getStr)
    check "other" in found["a"]["unknown_fields"].getElems.mapIt(it.getStr)
    check found["b"]["code"].getStr == "exit_code"
    check "private-field" notin $found and "private value" notin $found
    check original == before

  test "missing exit code cannot conceal an invalid Python entry from repair selection":
    let original = %*{"check_catalog":{"bad":{"argv":["python3","-c","print(1)"],
      "expected_exit_code":2,"stdout_exact":""}},"final_criteria":["@check:bad"]}
    let diagnostic = catalogueCaseDiagnostics(original)
    check diagnostic["bad"]["known_fields_code"].getStr == "missing_field"
    check diagnostic["bad"]["entry_probe_code"].getStr == "python_entry"
    check catalogueCaseRepairTargets(original).len == 0

  test "individually valid replacement may not duplicate a control":
    let original = %*{"check_catalog":{"one":{"argv":["python3","app.py"],
        "expected_exit_code":2,"stdout_exact":""},
        "two":{"argv":["python3","app.py"],"exit_code":2,"stdout_exact":""}},
        "final_criteria":["@check:one","@check:two"]}
    let reply = %*{"replacements":{"one":{"argv":["python3","app.py"],
        "exit_code":2,"stdout_exact":""}}}
    let repaired = applyCatalogueCaseRepair(original,reply)
    check not repaired.ok and repaired.node.isNil
    check repaired.reason == "patch_catalogue_invalid"

  test "mixed catalogue requires explicit lossless static and command replacements":
    let original = %*{"check_catalog":{
      "exists":{"file_exists":"src/tool.py"},
      "imports":{"python_project_imports":"src/tool.py"},
      "definition":{"python_defines":"src/tool.py::convert"},
      "test":{"command_case":parseJson(PlannerCaseUnittestExample)},
      "behavior":parseJson(PlannerCaseJsonExample)},
      "final_criteria":["@check:exists","@check:imports","@check:definition",
                        "@check:test","@check:behavior"]}
    let before = original.copy()
    expect FactoryError: discard normalizePlanWire(original)
    let reply = %*{"replacements":{"exists":"file_exists:src/tool.py",
      "imports":"python_project_imports:src/tool.py",
      "definition":"python_defines:src/tool.py::convert",
      "test":parseJson(PlannerCaseUnittestExample)}}
    let fixed = applyCatalogueCaseRepair(original, reply)
    check fixed.ok
    if fixed.ok:
      let compiled = normalizePlanWire(fixed.node)
      check compiled["final_criteria"][0] == %"file_exists:src/tool.py"
      check compiled["final_criteria"][2] == %"python_defines:src/tool.py::convert"
      check fixed.node["check_catalog"]["behavior"] == before["check_catalog"]["behavior"]
    for (key, value) in [("exists", %"file_exists:other.py"),
                         ("imports", %"python_stdlib_imports:src/tool.py"),
                         ("definition", parseJson(PlannerCaseErrorExample)),
                         ("test", parseJson(PlannerCaseContainsExample)),
                         ("test", %"file_exists:src/tool.py")]:
      let changed = reply.copy()
      changed["replacements"][key] = value
      check not applyCatalogueCaseRepair(original, changed).ok
    check original == before

  test "command fields, unknown objects and unsafe paths cannot become static checks":
    for obj in [%*{"file_exists":"../escape"}, %*{"file_exists":"build/out"},
                %*{"python_defines":"src/tool.py::bad()"}, %*{"secret":"a.py"},
                %*{"file_exists":"a.py","argv":["python3","a.py"]},
                %*{"file_exists":"a.py","unknown":true}]:
      let wire = %*{"check_catalog":{"q":obj},"final_criteria":["@check:q"]}
      for token in ["file_exists:../escape","file_exists:build/out","python_defines:src/tool.py::bad()",
                    "file_exists:a.py","secret:a.py","@check:other"]:
        let reply = %*{"replacements":{"q":token}}
        check not applyCatalogueCaseRepair(wire, reply).ok

  test "compact catalogue relinking preserves the exact controls and their order":
    let cmd = parseJson(PlannerCaseJsonExample)
    let wire = %*{"schema":CompactPlanWireSchema,
      "check_catalog":{"@check:exists":"file_exists:app.py","run":cmd},
      "objective_contract":{"checks":["@check:exists",cmd],
        "expected_files":["app.py"],"excluded_paths":["owner.md"]},
      "steps":[{"id":"s","depends_on":[],"postconditions":["@check:exists",cmd]}]}
    let original = wire.copy()
    expect FactoryError: discard normalizePlanWire(wire, brief="Build a program.")
    let repaired = relinkCompactCatalogue(wire, "Build a program.")
    check repaired.ok and repaired.aliases == 1 and repaired.literals == 2
    let expected = wire.copy()
    expected["check_catalog"] = %*{"exists":"file_exists:app.py","run":cmd}
    expected["objective_contract"]["checks"].elems[1] = %"@check:run"
    expected["steps"][0]["postconditions"].elems[1] = %"@check:run"
    check repaired.node == normalizePlanWire(expected, brief="Build a program.")
    check wire == original
    for bad in ["colliding", "orphan", "unknown", "nested", "duplicate", "changed",
                "wrong_type", "missing", "injected", "loose", "legacy", "invalid_id"]:
      let problem = wire.copy()
      case bad
      of "colliding": problem["check_catalog"]["exists"] = %"file_exists:other.py"
      of "orphan": problem["check_catalog"]["more"] = %"file_exists:other.py"
      of "unknown": problem["objective_contract"]["checks"].elems[0] = %"@check:absent"
      of "nested": problem["check_catalog"]["run"] = %"@check:exists"
      of "duplicate": problem["check_catalog"]["copy"] = cmd.copy()
      of "changed": problem["check_catalog"]["run"]["exit_code"] = %9
      of "wrong_type": problem["check_catalog"]["run"]["exit_code"] = %true
      of "missing": problem.delete("check_catalog")
      of "injected": problem["check_catalog"]["run"]["unsupported"] = %"value"
      of "loose": problem["objective_contract"]["checks"].elems[0] = %"exists"
      of "legacy": problem.delete("schema")
      of "invalid_id": problem["check_catalog"]["@check:bad id"] = %"file_exists:b"
      else: discard
      check not relinkCompactCatalogue(problem, "Build a program.").ok

  test "test runner repair cannot change the mandate, expectations or unrelated checks":
    let good = parseJson(PlannerCaseUnittestExample)
    let repair = %*{"replacements":{"t":good}}
    for badArgv in [@["python3","-m","unittest"], @["unittest","tests/test_tool.py"]]:
      let bad = good.copy()
      bad["argv"] = %badArgv
      let plan = %*{"check_catalog":{"t":bad,"f":"file_exists:tests/test_tool.py"},
        "steps":[{"id":"s1","target_files":["tests/test_tool.py"],"postconditions":["@check:t","@check:f"]}],
        "final_criteria":["@check:t","@check:f"]}
      let orig = plan.copy()
      check catalogueCaseRepairTargets(plan).len == 1
      let accepted = applyCatalogueCaseRepair(plan, repair)
      check accepted.ok
      if accepted.ok:
        check accepted.node["steps"] == plan["steps"]
        check accepted.node["check_catalog"]["t"] == good
      for replacement in [%*{"argv":["python3","-m","unittest","tests/test_tool.py"],"exit_code":1},
                          %*{"argv":["python3","-m","unittest","other.py"],"exit_code":0},
                          %*{"argv":["python3","tests/test_tool.py"],"exit_code":0},
                          %*{"argv":["python3","-m","unittest","tests/test_tool.py"],"exit_code":0,"stdin_text":"x"}]:
        check not applyCatalogueCaseRepair(plan,%*{"replacements":{"t":replacement}}).ok
      check plan == orig
    let invalid = %*{"check_catalog":{"t":{"argv":["sh","a.py"],"exit_code":0}}}
    check catalogueCaseRepairTargets(invalid).len == 0
