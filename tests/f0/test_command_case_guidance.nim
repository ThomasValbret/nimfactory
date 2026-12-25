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
        check e.refs == @["command_case",code]

  test "legacy command token in catalogue retains diagnostic and rejects":
    let body = parseJson(PlannerCaseJsonExample)
    body["stdout_contains"] = %"wrong type"
    let wire = %*{"check_catalog":{"c1":tokenFor(body)},"final_criteria":["@check:c1"]}
    try:
      discard normalizePlanWire(wire)
      check false
    except FactoryError as e:
      check e.refs == @["command_case","contains_type"]
