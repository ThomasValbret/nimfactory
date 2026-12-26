## The examples in the actual planner prompt are checked by the real codec.
## No automatic rewriting of unknown fields, checks or expected results.
import std/[json, unittest, strutils]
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
    check second.ok
    try:
      discard normalizePlanWire(second.node)
      check false
    except FactoryError as e:
      check e.refs == @["command_case","unknown_field","type"]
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


  test "typed Python check constructors compile through the ordinary codec":
    let cli = %*{"schema":PythonCliCheckSchema,"entry":"convert.py","args":["2"],
      "exit_code":0,"stdout_json":{"converted":4}}
    let tests = %*{"schema":PythonUnittestCheckSchema,"files":["tests/test_tool.py"],"exit_code":0}
    let deps = %*{"schema":PythonDependencyCheckSchema,"path":"convert.py",
      "scope":"no_third_party","quote":"no external dependencies"}
    let wire = %*{"check_catalog":{"cli":cli,"test":tests,"deps":deps},
      "final_criteria":["@check:cli","@check:test","@check:deps"]}
    let normalized = normalizePlanWire(wire, brief="no external dependencies")
    let c = parseCommandCase(normalized["final_criteria"][0].getStr)
    check c.ok
    check c.payload["argv"] == %*["python3","convert.py","2"]
    check c.payload["stdout_json"] == cli["stdout_json"]
    let t = parseCommandCase(normalized["final_criteria"][1].getStr)
    check t.ok
    check t.payload["argv"] == %*["python3","-m","unittest","tests/test_tool.py"]
    check normalized["final_criteria"][2].getStr == "python_project_imports:convert.py"
    for mutation in ["mixed","flag","wrong_type","quote","scope"]:
      var bad = wire.copy()
      case mutation
      of "mixed": bad["check_catalog"]["cli"]["argv"] = %*["python3","other.py"]
      of "flag": bad["check_catalog"]["cli"]["entry"] = %"-c"
      of "wrong_type": bad["check_catalog"]["cli"]["args"] = %*[2]
      of "quote": bad["check_catalog"]["deps"]["quote"] = %"fabricated requirement"
      of "scope": bad["check_catalog"]["deps"]["scope"] = %"anything"
      else: discard
      expect CatchableError:
        discard normalizePlanWire(bad, brief="no external dependencies")

  test "strict-only imports cannot be introduced as an ungrounded compact literal":
    let raw = %*{"schema":CompactPlanWireSchema,"summary":"mission",
      "check_catalog":{"i":"python_stdlib_imports:app.py"},
      "objective_contract":{"checks":["@check:i"],"expected_files":["app.py"],"excluded_paths":[]},
      "steps":[{"id":"s","title":"app","depends_on":[],"target_files":["app.py"],
        "postconditions":["@check:i"]}]}
    expect FactoryError:
      discard normalizePlanWire(raw, brief="No external dependencies")
    check normalizePlanWire(raw, @["python_stdlib_imports:app.py"], "existing brief")["final_criteria"] ==
      %*["python_stdlib_imports:app.py"]
    let explicit = raw.copy()
    explicit["check_catalog"]["i"] = %*{"schema":PythonDependencyCheckSchema,
      "path":"app.py","scope":"stdlib_only","quote":"No local imports"}
    check normalizePlanWire(explicit, brief="No local imports")["final_criteria"] ==
      %*["python_stdlib_imports:app.py"]
