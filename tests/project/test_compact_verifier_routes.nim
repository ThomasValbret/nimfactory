## Compact verifier defaults are transport completion, not domain admission.
import std/[json, unittest]
import nimfactory/contracts/[plan_result, command_cases, errors]
import nimfactory/project/[pipeline, types]

const Brief = "Create hello.py that prints bonjour and verify its exact output."

proc compactPlan(): JsonNode =
  %*{"schema":CompactPlanWireSchema, "summary":Brief,
    "check_catalog":{
      "file":"file_exists:hello.py",
      "run":{"argv":["python3","hello.py"],"exit_code":0,"stdout_exact":"bonjour\n"}},
    "objective_contract":{"checks":["@check:file","@check:run"],
      "expected_files":["hello.py"],"excluded_paths":[]},
    "steps":[
      {"id":"write","title":"Write hello.py","depends_on":[],
       "assigned_role":"coder","target_files":["hello.py"],"postconditions":["@check:file"]},
      {"id":"verify","title":"Verify the output","depends_on":["write"],
       "assigned_role":"verifier","postconditions":["@check:run"]}]}

proc compilePlan(wire: JsonNode): JsonNode = normalizePlanWire(wire, brief=Brief)

suite "compact verifier route completion":
  test "an exact verifier role completes only an absent mode":
    let raw = compactPlan()
    let before = raw.copy()
    let plan = compilePlan(raw)
    check raw == before
    check plan["steps"][1]["execution_mode"].getStr == "deterministic_verify"
    check not plan["steps"][0].hasKey("execution_mode")
    check validatePlanNode(plan).ok
    check normalizePlanWire(plan, brief=Brief) == plan
    let explicit = raw.copy()
    explicit["steps"][1]["execution_mode"] = %"deterministic_verify"
    check compilePlan(explicit) == plan
    let parsed = parseCommandCase(plan["steps"][1]["postconditions"][0].getStr)
    check parsed.ok
    check parsed.spec.cmd == @["python3", "hello.py"]
    check parsed.payload["exit_code"].getInt == 0
    check parsed.payload["stdout_exact"].getStr == "bonjour\n"
    check plan["objective_contract"]["checks"][1] == plan["steps"][1]["postconditions"][0]

  test "an explicit deterministic mode completes only an absent role":
    let raw = compactPlan()
    raw["steps"][1].delete("assigned_role")
    raw["steps"][1]["execution_mode"] = %"deterministic_verify"
    let before = raw.copy()
    let plan = compilePlan(raw)
    check raw == before
    check plan == compilePlan(compactPlan())
    check validatePlanNode(plan).ok
    let step = stepFromJson(plan["steps"][1])
    for policy in ["", "tooled", "json_patch", "adaptive"]:
      check not stepUsesNativeCoder(step, %*{"execution_mode":"tooled"}, policy)

  test "explicit modes including null and empty are preserved and refused":
    for value in [%"", %"json_patch", %"tooled", %"unknown", %42, newJNull()]:
      let raw = compactPlan()
      raw["steps"][1]["execution_mode"] = value
      let plan = compilePlan(raw)
      check plan["steps"][1]["execution_mode"] == value
      check not validatePlanNode(plan).ok

  test "explicit roles are never replaced by the compiler":
    for value in [%"", %"coder", %"Verifier", %42, newJNull()]:
      let raw = compactPlan()
      raw["steps"][1]["execution_mode"] = %"deterministic_verify"
      raw["steps"][1]["assigned_role"] = value
      let plan = compilePlan(raw)
      check plan["steps"][1]["assigned_role"] == value
      check not validatePlanNode(plan).ok

  test "completing a route never removes a write scope or agent profile":
    for value in [%*{}, newJNull(), %*{"max_iterations":3}]:
      let raw = compactPlan()
      raw["steps"][1]["agent_profile"] = value
      let plan = compilePlan(raw)
      check plan["steps"][1]["agent_profile"] == value
      check not validatePlanNode(plan).ok
    let raw = compactPlan()
    raw["steps"][1]["target_files"] = %*["hello.py"]
    let plan = compilePlan(raw)
    check plan["steps"][1]["target_files"] == raw["steps"][1]["target_files"]
    check not validatePlanNode(plan).ok
    raw["steps"][1]["assigned_to"] = %"writer-instance"
    expect FactoryError:
      discard compilePlan(raw)

  test "all controls and graph obligations remain mandatory":
    let badCommand = compactPlan()
    badCommand["check_catalog"]["run"]["argv"] = %*["python3","-c","pass"]
    expect FactoryError:
      discard compilePlan(badCommand)
    let empty = compactPlan()
    empty["steps"][1]["postconditions"] = newJArray()
    expect FactoryError:
      discard compilePlan(empty)
    let unknown = compactPlan()
    unknown["check_catalog"]["run"] = %"unrecognized_check"
    check not validatePlanNode(compilePlan(unknown)).ok
    let cycle = compactPlan()
    cycle["steps"][0]["depends_on"] = %*["verify"]
    check not validatePlanNode(compilePlan(cycle)).ok
    let conflict = compactPlan()
    conflict["steps"][1]["criteria"] = %*["@check:file"]
    check not validatePlanNode(compilePlan(conflict)).ok

  test "prose alone does not classify an unspecified or writing step":
    let raw = compactPlan()
    raw["steps"][1].delete("assigned_role")
    let plan = compilePlan(raw)
    check not plan["steps"][1].hasKey("assigned_role")
    check not plan["steps"][1].hasKey("execution_mode")
    check plan["steps"][0]["assigned_role"].getStr == "coder"
    check plan["steps"][0]["target_files"] == raw["steps"][0]["target_files"]

  test "legacy plans and revision deltas do not acquire implicit defaults":
    let legacy = compilePlan(compactPlan())
    legacy["steps"][1].delete("execution_mode")
    check normalizePlanWire(legacy, brief=Brief) == legacy
    check not validatePlanNode(legacy).ok
    let delta = %*{"plan_delta":{"modified":[{"id":"verify",
      "assigned_role":"verifier","postconditions":["file_exists:hello.py"]}]}}
    check normalizePlanWire(delta, brief=Brief) == delta

echo "NF_COMPACT_VERIFIER_ROUTES_OK inference_spend=0"
