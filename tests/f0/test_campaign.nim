import std/[json, options, strutils, unittest]
import nimfactory/contracts/[campaign, checks, provider_catalog, provider_execution]

proc oracleWire(): JsonNode =
  %*{"schema": CheckSpecSchema, "check_id": "independent_oracle",
    "kind": "oracle", "oracle_ref": "/qualified/oracle.py",
    "expect": {"exit_code": 0}, "mandatory": true, "timeout_ms": 5000}

proc sampleWire(): JsonNode =
  %*{"schema": CampaignSchema, "id": "campaign_a",
    "candidate_sha": "93e435f40ea7a7e424879f60871f3346fe103844",
    "catalog_path": "/qualified/provider-catalog.json",
    "budget": {"ceiling_microusd": "1000000", "max_sends": 50},
    "targets": [{"id": "target_a", "provider": "openai", "model": "exact/model:revision"}],
    "scenarios": [{"id": "prequal", "phase": "prequal", "objective": "Build a working program.",
      "oracle": oracleWire()},
      {"id": "mission", "phase": "main", "objective": "Implement a new feature.",
       "oracle": oracleWire()}]}

proc rejects(node: JsonNode): bool =
  try: discard parseCampaignSpec($node)
  except CatchableError: return true

suite "Campaign pure contract":
  test "recovery requires its own gate and freezes the faulty proposal":
    let node = sampleWire()
    let recovery = %*{"kind":"local","target_file":"app.py","initial_content":"print(0)",
      "checks":[{"argv":["python3","app.py"],"exit_code":0,"stdout_exact":"1\n"}]}
    for row in node["scenarios"].elems: row["verify_delivery"] = %true
    node["scenarios"][1]["recovery"] = recovery
    check rejects(node)
    node["scenarios"][0]["recovery"] = recovery.copy()
    let spec = parseCampaignSpec($node)
    check campaignToJson(parseCampaignSpec($campaignToJson(spec))) == campaignToJson(spec)
    node["scenarios"][1]["recovery"]["initial_content"] = %"print(2)"
    check campaignFingerprint(spec) != campaignFingerprint(parseCampaignSpec($node))
    for key in ["target_file","kind","unknown"]:
      let invalid = node.copy()
      invalid["scenarios"][0]["recovery"][key] = %"../unsafe.py"
      check rejects(invalid)
    node["scenarios"][0]["recovery"]["checks"][0].delete("stdout_exact")
    check rejects(node)

  test "strict defaults and complete roundtrip":
    let spec = parseCampaignSpec($sampleWire())
    check spec.mode == "strict"
    check spec.targets[0].baseUrl == "https://api.openai.com/v1"
    check not spec.targets[0].localOnly
    check spec.scenarios[0].coderMode == "tooled"
    check spec.scenarios[0].maxSteps == 6
    check spec.scenarios[0].maxAgentIterations == 8
    check spec.scenarios[0].seedDir == ""
    check spec.scenarios[0].oracle.mandatory
    check spec.targets[0].generation.temperature.isNone
    check spec.ceilingMicroUsd == "1000000" and spec.maxSends == 50
    let wire = campaignToJson(spec)
    check campaignToJson(parseCampaignSpec($wire)) == wire
    check campaignFingerprint(spec).len == 64

  test "all 15 provider presets are selectable with exact models":
    check ProviderIds.len == 15
    for provider in ProviderIds:
      let wire = sampleWire()
      wire["targets"][0]["provider"] = %provider
      if provider == "openai-compatible":
        wire["targets"][0]["base_url"] = %"https://custom.example.invalid/v1"
      let spec = parseCampaignSpec($wire)
      check spec.targets[0].provider == provider
      check spec.targets[0].model == "exact/model:revision"
      check spec.targets[0].baseUrl.len > 0

  test "aliases and API-root spelling produce the same canonical identity":
    let a = sampleWire()
    a["targets"][0]["provider"] = %"x-ai"
    a["targets"][0]["base_url"] = %"https://API.GROK.COM:443/v1/"
    let b = sampleWire()
    b["targets"][0]["provider"] = %"xai"
    let sa = parseCampaignSpec($a)
    let sb = parseCampaignSpec($b)
    check sa.targets[0].provider == "xai"
    check sa.targets[0].baseUrl == "https://api.grok.com/v1"
    check campaignTargetFingerprint(sa.targets[0]) == campaignTargetFingerprint(sb.targets[0])
    check campaignFingerprint(sa) == campaignFingerprint(sb)
    a["targets"][0]["provider"] = %"ollama"
    a["targets"][0]["base_url"] = %"http://127.0.0.1:11434/api/"
    check parseCampaignSpec($a).targets[0].baseUrl == "http://127.0.0.1:11434"

  test "provider model endpoint and generation changes invalidate target identity":
    let original = parseCampaignSpec($sampleWire())
    let fingerprint = campaignTargetFingerprint(original.targets[0])
    for (field, value) in [("provider", "openrouter"), ("model", "exact/other-model"),
        ("base_url", "https://other.example.invalid/v1")]:
      let wire = sampleWire()
      wire["targets"][0][field] = %value
      check campaignTargetFingerprint(parseCampaignSpec($wire).targets[0]) != fingerprint
    let wire = sampleWire()
    wire["targets"][0]["generation"] = %*{"temperature": 0}
    check campaignTargetFingerprint(parseCampaignSpec($wire).targets[0]) != fingerprint

  test "zero false empty effort and explicit schema clear survive the campaign codec":
    let wire = sampleWire()
    wire["targets"][0]["generation"] = %*{"temperature": 0, "top_p": 0,
      "max_retries": 0, "force_json": false, "use_max_completion_tokens": false,
      "reasoning_effort": "", "tool_reasoning_effort": "", "stop": [],
      "response_schema": nil, "final_normalization_profile": "off"}
    let target = parseCampaignSpec($wire).targets[0]
    check target.generation.temperature == some(0.0)
    check target.generation.topP == some(0.0)
    check target.generation.forceJson == some(false)
    check target.generation.reasoningEffort == some("")
    check target.generation.toolReasoningEffort == some("")
    check target.generation.stop.isSome and target.generation.stop.get.len == 0
    check target.generation.responseSchema.kind == JNull
    let expected = wire["targets"][0]["generation"].copy()
    expected["temperature"] = %0.0
    expected["top_p"] = %0.0
    check campaignTargetToJson(target)["generation"] == expected
    wire["targets"][0]["generation"] = expected
    check campaignTargetFingerprint(parseCampaignSpec($wire).targets[0]) ==
      campaignTargetFingerprint(target)

  test "schema and option values are copied independently":
    let wire = sampleWire()
    wire["targets"][0]["generation"] = %*{"response_schema": {"type": "object"},
      "stop": ["END"]}
    let spec = parseCampaignSpec($wire)
    let emitted = campaignToJson(spec)
    emitted["targets"][0]["generation"]["response_schema"]["type"] = %"array"
    emitted["targets"][0]["generation"]["stop"].elems[0] = %"CHANGED"
    check spec.targets[0].generation.responseSchema["type"].getStr == "object"
    check spec.targets[0].generation.stop.get == @["END"]

  test "candidate source and oracle changes invalidate the campaign identity":
    let original = campaignFingerprint(parseCampaignSpec($sampleWire()))
    let source = sampleWire()
    source["candidate_sha"] = %repeat('a', 40)
    check campaignFingerprint(parseCampaignSpec($source)) != original
    let oracle = sampleWire()
    oracle["scenarios"][0]["oracle"]["oracle_ref"] = %"/qualified/another-oracle.py"
    check campaignFingerprint(parseCampaignSpec($oracle)) != original

  test "closed fields at every campaign boundary":
    for location in ["root", "budget", "target", "generation", "scenario", "oracle", "expect"]:
      let wire = sampleWire()
      case location
      of "root": wire["api_key"] = %"forbidden"
      of "budget": wire["budget"]["price_per_token"] = %1
      of "target": wire["targets"][0]["api_key"] = %"forbidden"
      of "generation": wire["targets"][0]["generation"] = %*{"invented": true}
      of "scenario": wire["scenarios"][0]["retry_unknown"] = %true
      of "oracle": wire["scenarios"][0]["oracle"]["allow_unverified"] = %true
      else: wire["scenarios"][0]["oracle"]["expect"]["invented"] = %true
      check rejects(wire)

  test "duplicate JSON keys unsupported schema and top-level arrays are refused":
    for raw in ["{\"id\":\"a\",\"id\":\"b\"}", "[]", "{} {}"]:
      expect CatchableError: discard parseCampaignSpec(raw)
    let wire = sampleWire()
    wire["schema"] = %"nimfactory.campaign/9.0"
    check rejects(wire)

  test "safe bounded ids and exact source SHA are required":
    for value in ["", ".", "..", "../escape", "a/b", "a\\b", " spaced", "a\n", repeat('a', 65)]:
      for location in ["id", "target", "scenario"]:
        let wire = sampleWire()
        if location == "target": wire["targets"][0]["id"] = %value
        elif location == "scenario": wire["scenarios"][0]["id"] = %value
        else: wire["id"] = %value
        check rejects(wire)
    for value in ["main", "93e435f", repeat('g', 40), repeat('a', 39), repeat('a', 41)]:
      let wire = sampleWire()
      wire["candidate_sha"] = %value
      check rejects(wire)

  test "duplicate and empty target or scenario collections are refused":
    for key in ["targets", "scenarios"]:
      let duplicate = sampleWire()
      duplicate[key].add(duplicate[key][0].copy())
      check rejects(duplicate)
      let empty = sampleWire()
      empty[key] = newJArray()
      check rejects(empty)

  test "unknown provider missing model and ambiguous endpoint are refused":
    for (key, value) in [("provider", "future-unknown"), ("model", ""),
        ("model", "model name"), ("model", "model\n"),
        ("base_url", "https://key@example.invalid/v1"),
        ("base_url", "https://example.invalid/v1?key=value"),
        ("base_url", "http://example.invalid/v1")]:
      let wire = sampleWire()
      wire["targets"][0][key] = %value
      check rejects(wire)
    let custom = sampleWire()
    custom["targets"][0]["provider"] = %"openai-compatible"
    check rejects(custom)

  test "strict price input and explicit exploratory mode are distinct":
    let wire = sampleWire()
    wire.delete("catalog_path")
    check rejects(wire)
    wire["mode"] = %"exploratory"
    check parseCampaignSpec($wire).catalogPath == ""
    for mode in ["", "lenient", "STRICT"]:
      wire["mode"] = %mode
      check rejects(wire)

  test "local-only admission requires a local preset endpoint and non-cloud model":
    let wire = sampleWire()
    wire.delete("catalog_path")
    wire["targets"][0]["provider"] = %"ollama"
    wire["targets"][0]["local_only"] = %true
    check parseCampaignSpec($wire).targets[0].localOnly
    for (key, value) in [("provider", "ollama-cloud"),
        ("base_url", "https://remote.example.invalid"),
        ("model", "model:cloud"), ("model", "model-cloud"), ("model", "model-cloud:latest")]:
      let invalid = wire.copy()
      invalid["targets"][0][key] = %value
      check rejects(invalid)
    let remoteIdentity = wire.copy()
    remoteIdentity["targets"][0]["provider"] = %"openai"
    remoteIdentity["targets"][0]["base_url"] = %"http://127.0.0.1:8080/v1"
    check rejects(remoteIdentity)
    wire["targets"][0]["local_only"] = %false
    check rejects(wire)

  test "money is a bounded canonical integer string and sends are positive integers":
    for value in ["-1", "+1", "1.5", "1e3", " 1", "01", "", "9223372036854775808"]:
      let wire = sampleWire()
      wire["budget"]["ceiling_microusd"] = %value
      check rejects(wire)
    for value in [%1, %1.0, newJNull()]:
      let wire = sampleWire()
      wire["budget"]["ceiling_microusd"] = value
      check rejects(wire)
    for value in [%0, %(-1), %1.5, %true]:
      let wire = sampleWire()
      wire["budget"]["max_sends"] = value
      check rejects(wire)
    let zero = sampleWire()
    zero["budget"]["ceiling_microusd"] = %"0"
    check parseCampaignSpec($zero).ceilingMicroUsd == "0"

  test "main requires prequalification and the phase is closed":
    let wire = sampleWire()
    wire["scenarios"].elems.delete(0)
    check rejects(wire)
    wire["scenarios"][0]["phase"] = %"warmup"
    check rejects(wire)
    wire["scenarios"][0]["phase"] = %"prequal"
    check parseCampaignSpec($wire).scenarios.len == 1

  test "scenario execution bounds and modes are explicit":
    for (field, value) in [("max_steps", %0), ("max_steps", %(-1)),
        ("max_agent_iterations", %0), ("max_agent_iterations", %17), ("max_agent_iterations", %1.5),
        ("coder_mode", %"automatic_guess"), ("objective", %"  ")]:
      let wire = sampleWire()
      wire["scenarios"][0][field] = value
      check rejects(wire)
    let wire = sampleWire()
    wire["scenarios"][0]["coder_mode"] = %"json_patch"
    wire["scenarios"][1]["coder_mode"] = %"json_patch"
    check parseCampaignSpec($wire).scenarios[0].coderMode == "json_patch"

  test "main requires prequalification of the same agent mode":
    let wire = sampleWire()
    wire["scenarios"][0]["coder_mode"] = %"json_patch"
    wire["scenarios"][1]["coder_mode"] = %"tooled"
    check rejects(wire)
    let tools = wire["scenarios"][0].copy()
    tools["id"] = %"tools-prequalification"
    tools["coder_mode"] = %"tooled"
    wire["scenarios"].add(tools)
    check parseCampaignSpec($wire).scenarios.len == 3

  test "adaptive mode requires a distinct adaptive gate and sealed identity":
    let wire = sampleWire()
    wire["scenarios"][1]["coder_mode"] = %"adaptive"
    check rejects(wire)
    wire["scenarios"][0]["coder_mode"] = %"adaptive"
    let spec = parseCampaignSpec($wire)
    check spec.scenarios[0].coderMode == "adaptive"
    check spec.scenarios[1].coderMode == "adaptive"
    check campaignToJson(parseCampaignSpec($campaignToJson(spec))) == campaignToJson(spec)
    wire["scenarios"][0]["coder_mode"] = %"tooled"
    wire["scenarios"][1]["coder_mode"] = %"tooled"
    check campaignFingerprint(spec) != campaignFingerprint(parseCampaignSpec($wire))

  test "oracle is mandatory executable bounded and has a concrete expectation":
    for (field, value) in [("mandatory", %false), ("kind", %"structural"),
        ("timeout_ms", %0), ("timeout_ms", %300001), ("timeout_ms", %1.5),
        ("oracle_ref", %""), ("expect", newJObject()),
        ("expect", %*{"stdout_contains": [""]})]:
      let wire = sampleWire()
      wire["scenarios"][0]["oracle"][field] = value
      check rejects(wire)
    let wire = sampleWire()
    wire["scenarios"][0]["oracle"]["kind"] = %"command"
    wire["scenarios"][0]["oracle"].delete("oracle_ref")
    wire["scenarios"][0]["oracle"]["cmd"] = %*["python3", "/qualified/oracle.py"]
    check rejects(wire)
    wire["mode"] = %"exploratory"
    check parseCampaignSpec($wire).scenarios[0].oracle.kind == ckCommand

  test "programmatic construction is revalidated before serialization":
    var spec = parseCampaignSpec($sampleWire())
    spec.targets[0].provider = "not-a-provider"
    expect CatchableError: discard campaignToJson(spec)
    spec = parseCampaignSpec($sampleWire())
    spec.scenarios[0].oracle.mandatory = false
    expect CatchableError: discard campaignFingerprint(spec)

  test "delivery, protected edits and amendment are bound before inference":
    let wire = sampleWire()
    let original = campaignFingerprint(parseCampaignSpec($wire))
    let scenario = wire["scenarios"][1]
    scenario["verify_delivery"] = %false
    check campaignFingerprint(parseCampaignSpec($wire)) == original
    scenario["verify_delivery"] = %1
    check rejects(wire)
    scenario["verify_delivery"] = %true
    check rejects(wire) # Same delivery policy required during prequalification.
    wire["scenarios"][0]["verify_delivery"] = %true
    let delivery = campaignFingerprint(parseCampaignSpec($wire))
    check delivery != original
    scenario["local_edits_dir"] = %"owner"
    scenario["amendment"] = %"Preserve the output and add a documented entry point."
    let spec = parseCampaignSpec($wire)
    check campaignFingerprint(spec) != delivery
    check campaignToJson(parseCampaignSpec($campaignToJson(spec))) == campaignToJson(spec)
    scenario["amendment"] = %" "
    check rejects(wire)
    scenario["amendment"] = %"Refine the objective"
    scenario["verify_delivery"] = %false
    check rejects(wire)
    scenario.delete("amendment")
    check rejects(wire)

  test "bounded generation policy is explicit and fingerprinted":
    let original = parseCampaignSpec($sampleWire())
    let wire = sampleWire()
    wire["targets"][0]["bounded_generation_limits"] = %true
    let bounded = parseCampaignSpec($wire)
    check bounded.targets[0].boundedGenerationLimits
    check campaignTargetToJson(bounded.targets[0])["bounded_generation_limits"].getBool
    check campaignTargetFingerprint(bounded.targets[0]) != campaignTargetFingerprint(original.targets[0])
    let wanted = %*{"max_output_tokens":8192,"timeout_ms":120000,"temperature":0.0}
    let smaller = %*{"max_output_tokens":4096,"timeout_ms":119999,"temperature":0.0}
    check campaignGenerationMismatch(wanted, smaller).len > 0
    check campaignGenerationMismatch(wanted, smaller, true).len == 0
    for key in ["max_output_tokens","timeout_ms"]:
      let bad = smaller.copy()
      bad[key] = %0
      check campaignGenerationMismatch(wanted, bad, true) == key
      bad.delete(key)
      check campaignGenerationMismatch(wanted, bad, true) == key
    let bad = smaller.copy()
    bad["temperature"] = %0.1
    check campaignGenerationMismatch(wanted,bad,true) == "temperature"


  test "plan format recovery is explicit and changes campaign identity":
    let original = parseCampaignSpec($sampleWire())
    let wire = sampleWire()
    wire["targets"][0]["plan_format_repair"] = %false
    check campaignFingerprint(parseCampaignSpec($wire)) == campaignFingerprint(original)
    wire["targets"][0]["plan_format_repair"] = %true
    let repaired = parseCampaignSpec($wire)
    check repaired.targets[0].planFormatRepair
    check campaignTargetFingerprint(repaired.targets[0]) != campaignTargetFingerprint(original.targets[0])
    check campaignFingerprint(repaired) != campaignFingerprint(original)
    check campaignToJson(parseCampaignSpec($campaignToJson(repaired))) == campaignToJson(repaired)
    wire["targets"][0]["plan_format_repair"] = %"yes"
    check rejects(wire)

  test "scenario rounds are an exact sealed permutation of main scenarios":
    let wire = sampleWire()
    let extra = wire["scenarios"][1].copy()
    extra["id"] = %"next"
    wire["scenarios"].add(extra)
    let before = parseCampaignSpec($wire)
    check not campaignToJson(before).hasKey("scenario_rounds")
    wire["scenario_rounds"] = %*["next", "mission"]
    let spec = parseCampaignSpec($wire)
    check campaignToJson(spec)["scenario_rounds"] == wire["scenario_rounds"]
    check campaignFingerprint(before) != campaignFingerprint(spec)
    wire["scenario_rounds"] = %*["mission", "next"]
    check campaignFingerprint(spec) != campaignFingerprint(parseCampaignSpec($wire))
    for bad in [newJNull(), %"mission", newJArray(), %*["next"], %*["prequal","next"],
                %*["next","next"], %*["mission",1], %*["mission","absent"],
                %*["next","mission","next"]]:
      wire["scenario_rounds"] = bad
      check rejects(wire)

if programResult == 0:
  echo "NF_CAMPAIGN_CONTRACT_OK presets=15"

  test "series budgets seal one exact allocation per scenario under the root":
    let raw = sampleWire()
    let old = parseCampaignSpec($raw)
    raw["budget"]["series"] = %*[
      {"scenario_id":"prequal","ceiling_microusd":"200000","max_sends":10},
      {"scenario_id":"mission","ceiling_microusd":"800000","max_sends":40}]
    let grouped = parseCampaignSpec($raw)
    check campaignFingerprint(grouped) != campaignFingerprint(old)
    check campaignToJson(grouped)["budget"] == raw["budget"]
    for (field, value) in [("scenario_id", %"prequal"), ("scenario_id", %"alien"),
                         ("max_sends", %41), ("max_sends", %0), ("extra", %0),
                         ("ceiling_microusd", %"0800000"), ("ceiling_microusd", %"800001"),
                         ("ceiling_microusd", %"9223372036854775807")].items:
      let bad = raw.copy()
      bad["budget"]["series"][1][field] = value
      check rejects(bad)
    for series in [newJArray(), %*[raw["budget"]["series"][0]],
                   %*[raw["budget"]["series"][1],raw["budget"]["series"][0]]]:
      let bad = raw.copy()
      bad["budget"]["series"] = series
      check rejects(bad)

  test "target isolation is explicit, strict, and sealed with existing series budgets":
    let raw = sampleWire()
    let old = parseCampaignSpec($raw)
    raw["budget"]["isolate_targets"] = %true
    check rejects(raw)
    raw["budget"]["series"] = %*[
      {"scenario_id":"prequal","ceiling_microusd":"200000","max_sends":10},
      {"scenario_id":"mission","ceiling_microusd":"800000","max_sends":40}]
    let enabled = parseCampaignSpec($raw)
    check enabled.isolateTargets
    check campaignToJson(enabled)["budget"] == raw["budget"]
    check campaignFingerprint(enabled) != campaignFingerprint(old)
    raw["budget"]["isolate_targets"] = %false
    let disabled = parseCampaignSpec($raw)
    check not disabled.isolateTargets
    check not campaignToJson(disabled)["budget"].hasKey("isolate_targets")
    check campaignFingerprint(disabled) != campaignFingerprint(enabled)
    for malformed in [newJNull(), %"yes", %1]:
      raw["budget"]["isolate_targets"] = malformed
      check rejects(raw)
    raw["budget"]["isolate_targets"] = %true
    raw["mode"] = %"exploratory"
    check rejects(raw)

  test "transport identity groups repetitions and aliases but not different models or endpoints":
    let raw = sampleWire()
    raw["targets"][0]["provider"] = %"x-ai"
    raw["targets"][0]["base_url"] = %"https://API.GROK.COM:443/v1/"
    let a = parseCampaignSpec($raw).targets[0]
    raw["targets"][0]["id"] = %"repeat"
    raw["targets"][0]["provider"] = %"xai"
    raw["targets"][0]["base_url"] = %"https://api.grok.com/v1"
    raw["targets"][0]["generation"] = %*{"temperature":0.1}
    let repeated = parseCampaignSpec($raw).targets[0]
    check campaignTransportFingerprint(a) == campaignTransportFingerprint(repeated)
    check campaignTargetFingerprint(a) != campaignTargetFingerprint(repeated)
    raw["targets"][0]["model"] = %"other"
    check campaignTransportFingerprint(a) != campaignTransportFingerprint(parseCampaignSpec($raw).targets[0])
    raw["targets"][0]["model"] = %a.model
    raw["targets"][0]["base_url"] = %"https://other.invalid/v1"
    check campaignTransportFingerprint(a) != campaignTransportFingerprint(parseCampaignSpec($raw).targets[0])

  test "verifier repair is host opt-in and requires its own compatible gate":
    let raw = sampleWire()
    for row in raw["scenarios"].elems: row["verify_delivery"] = %true
    let old = parseCampaignSpec($raw)
    raw["scenarios"][1]["verifier_repair"] = %true
    check rejects(raw)
    raw["scenarios"][0]["verifier_repair"] = %true
    let active = parseCampaignSpec($raw)
    check active.scenarios[0].verifierRepair and active.scenarios[1].verifierRepair
    check campaignFingerprint(active) != campaignFingerprint(old)
    check campaignToJson(parseCampaignSpec($campaignToJson(active))) == campaignToJson(active)
    for field in [newJNull(), %"yes", %1]:
      let bad = raw.copy()
      bad["scenarios"][0]["verifier_repair"] = field
      check rejects(bad)
    for field in ["amendment", "local_edits_dir"]:
      let bad = raw.copy()
      bad["scenarios"][0][field] = %"not permitted"
      check rejects(bad)
    let exploratory = raw.copy()
    exploratory["mode"] = %"exploratory"
    check rejects(exploratory)
    let disabled = raw.copy()
    for row in disabled["scenarios"].elems: row["verifier_repair"] = %false
    check campaignFingerprint(parseCampaignSpec($disabled)) == campaignFingerprint(old)

  test "pre-delivery oracle is sealed and requires compatible strict delivery gates":
    let raw = sampleWire()
    raw["scenarios"][0]["pre_delivery_oracle"] = %true
    check rejects(raw)
    for row in raw["scenarios"].elems: row["verify_delivery"] = %true
    raw["scenarios"][0].delete("pre_delivery_oracle")
    let old = parseCampaignSpec($raw)
    raw["scenarios"][1]["pre_delivery_oracle"] = %true
    check rejects(raw)
    raw["scenarios"][0]["pre_delivery_oracle"] = %true
    let active = parseCampaignSpec($raw)
    check active.scenarios[0].preDeliveryOracle and active.scenarios[1].preDeliveryOracle
    check campaignFingerprint(active) != campaignFingerprint(old)
    check campaignToJson(parseCampaignSpec($campaignToJson(active))) == campaignToJson(active)
    for malformed in [newJNull(), %"yes", %1]:
      let bad = raw.copy()
      bad["scenarios"][0]["pre_delivery_oracle"] = malformed
      check rejects(bad)
    let exploratory = raw.copy()
    exploratory["mode"] = %"exploratory"
    check rejects(exploratory)
    let disabled = raw.copy()
    for row in disabled["scenarios"].elems: row["pre_delivery_oracle"] = %false
    check campaignFingerprint(parseCampaignSpec($disabled)) == campaignFingerprint(old)

  test "transactional destination oracle is an explicit strict policy with a compatible gate":
    let raw = sampleWire()
    for row in raw["scenarios"].elems: row["verify_delivery"] = %true
    raw["scenarios"][0]["transactional_delivery_oracle"] = %true
    check rejects(raw)
    raw["scenarios"][0].delete("transactional_delivery_oracle")
    for row in raw["scenarios"].elems: row["pre_delivery_oracle"] = %true
    let old = parseCampaignSpec($raw)
    raw["scenarios"][1]["transactional_delivery_oracle"] = %true
    check rejects(raw)
    raw["scenarios"][0]["transactional_delivery_oracle"] = %true
    let active = parseCampaignSpec($raw)
    check active.scenarios[0].transactionalDeliveryOracle
    check active.scenarios[1].transactionalDeliveryOracle
    check campaignFingerprint(active) != campaignFingerprint(old)
    check campaignToJson(parseCampaignSpec($campaignToJson(active))) == campaignToJson(active)
    for malformed in [newJNull(), %"yes", %1]:
      let bad = raw.copy()
      bad["scenarios"][0]["transactional_delivery_oracle"] = malformed
      check rejects(bad)
    let exploratory = raw.copy()
    exploratory["mode"] = %"exploratory"
    check rejects(exploratory)
    let disabled = raw.copy()
    for row in disabled["scenarios"].elems: row["transactional_delivery_oracle"] = %false
    check campaignFingerprint(parseCampaignSpec($disabled)) == campaignFingerprint(old)
