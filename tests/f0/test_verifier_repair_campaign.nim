import std/[json, strutils, unittest]
import nimfactory/contracts/[campaign, checks, ids]

proc manifest(): JsonNode =
  %*{"schema":CampaignSchema, "id":"repair-policy", "candidate_sha":repeat('a',40),
    "mode":"strict", "catalog_path":"catalog.json",
    "budget":{"ceiling_microusd":"1000000","max_sends":20},
    "targets":[{"id":"model","provider":"ollama-cloud","model":"fixture"}],
    "scenarios":[{"id":"gate","phase":"prequal","coder_mode":"json_patch",
      "objective":"Create a greeting CLI.","max_steps":6,"max_agent_iterations":6,
      "oracle":{"schema":CheckSpecSchema,"check_id":"oracle","kind":"oracle",
        "oracle_ref":"oracle.py","mandatory":true,"timeout_ms":1000,
        "expect":{"exit_code":0,"stdout_contains":["PASS"]}}}]}

suite "sealed verifier repair campaign policy":
  test "absence and explicit false preserve historic identity but true changes it":
    let raw = manifest()
    let original = parseCampaignSpec($raw)
    check not original.scenarios[0].verifierRepair
    check not campaignToJson(original)["scenarios"][0].hasKey("verifier_repair")
    raw["scenarios"][0]["verifier_repair"] = %false
    check campaignFingerprint(parseCampaignSpec($raw)) == campaignFingerprint(original)
    raw["scenarios"][0]["verifier_repair"] = %true
    let enabled = parseCampaignSpec($raw)
    check enabled.scenarios[0].verifierRepair
    check campaignFingerprint(enabled) != campaignFingerprint(original)
    check campaignToJson(parseCampaignSpec($campaignToJson(enabled))) == campaignToJson(enabled)

  test "untyped opt-in is rejected before campaign preparation":
    for value in [newJNull(), %1, %0, %"true", newJObject(), newJArray()]:
      let raw = manifest()
      raw["scenarios"][0]["verifier_repair"] = value
      var rejected = false
      try: discard parseCampaignSpec($raw)
      except CatchableError: rejected = true
      check rejected

  test "main requires its own repair policy gate in either direction":
    for enabled in [true,false]:
      let raw = manifest()
      let main = raw["scenarios"][0].copy()
      main["id"] = %"main"
      main["phase"] = %"main"
      main["verifier_repair"] = %enabled
      raw["scenarios"][0]["verifier_repair"] = %not enabled
      raw["scenarios"].add(main)
      var rejected = false
      try: discard parseCampaignSpec($raw)
      except CatchableError: rejected = true
      check rejected
      raw["scenarios"][0]["verifier_repair"] = %enabled
      check parseCampaignSpec($raw).scenarios.len == 2
