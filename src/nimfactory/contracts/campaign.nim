## Pure, closed campaign configuration. No clocks, environment, files or SDK.
## The manifest selects configurations and executable checks; it does not prove
## model qualification, authorize payment, or replace the engine's ledger.
import std/[json, strutils, sets, uri]
import ./[canonical, validate, checks, ids, provider_catalog, provider_execution]
import ./repair_input

const
  CampaignSchema* = "nimfactory.campaign/0.1"
  CampaignMaxTargets* = 64
  CampaignMaxScenarios* = 256
  CampaignMaxSteps* = 1000
  CampaignMaxAgentIterations* = 16
  CampaignMaxOracleTimeoutMs* = 300000
  CampaignMaxSends* = 1000000
  CampaignMaxManifestBytes* = 1048576

type
  CampaignTarget* = object
    id*, provider*, model*, baseUrl*: string
    generation*: ProviderExecutionOptions
    localOnly*: bool
    boundedGenerationLimits*: bool ## Explicit opt-in; max output and timeout are positive ceilings.
    planFormatRepair*: bool ## Explicit opt-in to the existing one-plan recovery policy.

  CampaignScenario* = object
    id*, phase*, objective*, seedDir*, coderMode*: string
    maxSteps*, maxAgentIterations*: int
    oracle*: CheckSpec
    verifyDelivery*: bool
    preDeliveryOracle*: bool ## Explicit opt-in; independent host check before materialization.
    transactionalDeliveryOracle*: bool ## Independent check inside the delivery transaction.
    verifierRepair*: bool ## Explicit host authorization for one deterministic repair.
    localEditsDir*, amendment*: string
    recovery*: RepairInput

  CampaignSeries* = object
    scenarioId*, ceilingMicroUsd*: string
    maxSends*: int

  CampaignSpec* = object
    id*, candidateSha*, catalogPath*, mode*: string
    ceilingMicroUsd*: string
    maxSends*: int
    targets*: seq[CampaignTarget]
    scenarios*: seq[CampaignScenario]
    series*: seq[CampaignSeries] ## Optional, total in scenario declaration order.
    isolateTargets*: bool ## Explicit opt-in; retain the shared series envelope.
    scenarioRounds*: seq[string] ## Optional main IDs, in order, across all targets.

proc invalid(message: string) {.noreturn.} =
  raise newException(ValueError, "campaign: " & message)

proc safeId(value, path: string) =
  if value.len notin 1..64 or value[0] notin {'a'..'z', 'A'..'Z', '0'..'9'}:
    invalid(path & " requires a safe identifier of 1..64 characters")
  for ch in value:
    if ch notin {'a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.'}:
      invalid(path & " contains unsafe identifier characters")

proc boundedText(value, path: string; maxBytes: int; allowEmpty = false;
                 multiline = false) =
  if value.len > maxBytes or (not allowEmpty and value.strip.len == 0):
    invalid(path & " is empty or exceeds its size bound")
  if not multiline and value != value.strip:
    invalid(path & " must not contain surrounding whitespace")
  for ch in value:
    if (ord(ch) < 32 and (not multiline or ch notin {'\t', '\r', '\n'})) or ord(ch) == 127:
      invalid(path & " contains control characters")

proc stringField(node: JsonNode; key, path: string; optional = false): string =
  if optional and not node.hasKey(key): return ""
  requireField(node, key, {JString}, path)
  node[key].getStr

proc canonicalAmount(value: string) =
  if value.len == 0 or value.len > 19 or (value.len > 1 and value[0] == '0'):
    invalid("budget.ceiling_microusd must be a canonical non-negative int64 string")
  for ch in value:
    if ch notin {'0'..'9'}:
      invalid("budget.ceiling_microusd must contain decimal digits only")
  if value.len == 19 and value > "9223372036854775807":
    invalid("budget.ceiling_microusd exceeds the ledger integer range")

proc campaignTargetToJson*(target: CampaignTarget): JsonNode =
  safeId(target.id, "target.id")
  boundedText(target.provider, "target.provider", 64)
  let provider = normalizeProvider(target.provider)
  if not providerSupported(provider): invalid("unsupported target.provider")
  let definition = providerDefinition(provider)
  boundedText(target.model, "target.model", 512)
  for ch in target.model:
    if ord(ch) <= 32: invalid("target.model must be an exact model identifier")
  let rawBase = if target.baseUrl.len > 0: target.baseUrl else: definition["base_url"].getStr
  boundedText(rawBase, "target.base_url", 4096)
  let protocol = definition["protocol"].getStr
  let base = canonicalProviderExecutionEndpoint(rawBase, protocol, provider)
  if target.localOnly:
    let host = parseUri(base).hostname.toLowerAscii
    let model = target.model.toLowerAscii
    let cloud = provider == "ollama-cloud" or host == "ollama.com" or
      (protocol == "ollama" and
        (model.endsWith(":cloud") or model.endsWith("-cloud") or "-cloud:" in model))
    if cloud or not definition{"default_local"}.getBool or
        host notin ["localhost", "127.0.0.1", "::1", "[::1]"]:
      invalid("local_only requires a local preset, loopback endpoint and non-cloud model")
  result = %*{"id": target.id, "provider": provider, "model": target.model,
    "base_url": base, "generation": providerExecutionOptionsToJson(target.generation),
    "local_only": target.localOnly}
  if target.planFormatRepair: result["plan_format_repair"] = %true
  if target.boundedGenerationLimits:
    result["bounded_generation_limits"] = %true
    for key in ["max_output_tokens", "timeout_ms"]:
      let options = result["generation"]
      if options.hasKey(key) and options[key].getInt <= 0:
        invalid("bounded generation limits must be positive")

proc campaignGenerationMismatch*(selected, actual: JsonNode; bounded = false): string =
  ## Exact options by default. Opt-in maxima may shrink, never increase or
  ## disappear. All other explicitly selected fields retain exact semantics.
  if selected.isNil or selected.kind != JObject or actual.isNil or actual.kind != JObject:
    return "generation_options"
  for key, value in selected:
    let observed = actual{key}
    if bounded and key in ["max_output_tokens", "timeout_ms"]:
      if value.kind != JInt or observed.isNil or observed.kind != JInt or
          value.getBiggestInt <= 0 or observed.getBiggestInt <= 0 or
          observed.getBiggestInt > value.getBiggestInt:
        return key
    elif observed != value:
      return key

proc campaignTargetSelection*(target: CampaignTarget): JsonNode =
  let normalized = campaignTargetToJson(target)
  %*{"provider": normalized["provider"], "model": normalized["model"],
    "base_url": normalized["base_url"]}

proc campaignTransportFingerprint*(target: CampaignTarget): string =
  ## No target ID, repetition, generation options or mutable environment.
  ## Different options cannot reopen a stopped transport target.
  sha256Hex(canonicalJson(campaignTargetSelection(target)))

proc campaignBindingFingerprint*(selection, options: JsonNode; bounded = false): string =
  let identity = %*{"selection": selection, "options": options}
  if bounded: identity["bounded_generation_limits"] = %true
  sha256Hex(canonicalJson(identity))

proc parseTarget(node: JsonNode): CampaignTarget =
  requireObject(node, "target")
  rejectUnknownKeys(node, ["id", "provider", "model", "base_url", "generation", "local_only",
    "bounded_generation_limits", "plan_format_repair"], "target")
  result.id = stringField(node, "id", "target")
  result.provider = stringField(node, "provider", "target")
  result.model = stringField(node, "model", "target")
  if node.hasKey("base_url"):
    result.baseUrl = stringField(node, "base_url", "target")
    boundedText(result.baseUrl, "target.base_url", 4096)
  if node.hasKey("generation"):
    result.generation = providerExecutionOptionsFromJson(node["generation"], "target.generation")
  if node.hasKey("local_only"):
    result.localOnly = requireBoolField(node, "local_only", "target")
  if node.hasKey("bounded_generation_limits"):
    result.boundedGenerationLimits = requireBoolField(node, "bounded_generation_limits", "target")
  if node.hasKey("plan_format_repair"):
    result.planFormatRepair = requireBoolField(node, "plan_format_repair", "target")
  let canonical = campaignTargetToJson(result)
  result.provider = canonical["provider"].getStr
  result.baseUrl = canonical["base_url"].getStr

proc validateOracle(oracle: CheckSpec) =
  validateCheckSpec(oracle)
  safeId($oracle.checkId, "oracle.check_id")
  if not oracle.mandatory or oracle.kind notin {ckCommand, ckOracle}:
    invalid("oracle must be a mandatory executable command or external oracle")
  if oracle.timeoutMs notin 1'i64..int64(CampaignMaxOracleTimeoutMs):
    invalid("oracle.timeout_ms outside 1..300000")
  if oracle.structuralRule.len > 0:
    invalid("an executable oracle cannot declare an ignored structural_rule")
  if oracle.cmd.len > 128: invalid("oracle.cmd has too many arguments")
  for arg in oracle.cmd:
    boundedText(arg, "oracle.cmd argument", 8192, allowEmpty = true, multiline = true)
  if oracle.kind == ckCommand and ($oracle.oracleRef).len > 0:
    invalid("a command oracle cannot also declare oracle_ref")
  if oracle.kind == ckOracle:
    boundedText($oracle.oracleRef, "oracle.oracle_ref", 4096)
    if oracle.cmd.len > 0: invalid("an external oracle cannot also declare cmd")
  for values in [oracle.expect.stdoutContains, oracle.expect.stdoutAbsent,
      oracle.expect.stderrContains, oracle.expect.stderrAbsent,
      oracle.expect.expectedArtifacts]:
    if values.len > 128: invalid("oracle expectation contains too many assertions")
    for value in values:
      if value.len == 0: invalid("oracle expectation cannot contain an empty assertion")
      boundedText(value, "oracle expectation", 65536, allowEmpty = true, multiline = true)
  boundedText(oracle.expect.customRule, "oracle custom_rule", 4096, allowEmpty = true)

proc scenarioToJson(scenario: CampaignScenario): JsonNode =
  safeId(scenario.id, "scenario.id")
  if scenario.phase notin ["prequal", "main"]: invalid("unknown scenario.phase")
  boundedText(scenario.objective, "scenario.objective", 65536, multiline = true)
  boundedText(scenario.seedDir, "scenario.seed_dir", 4096, allowEmpty = true)
  if scenario.coderMode notin ["tooled", "json_patch", "adaptive"]: invalid("unknown scenario.coder_mode")
  if scenario.maxSteps notin 1..CampaignMaxSteps: invalid("scenario.max_steps outside 1..1000")
  if scenario.maxAgentIterations notin 1..CampaignMaxAgentIterations:
    invalid("scenario.max_agent_iterations outside 1..16")
  validateOracle(scenario.oracle)
  boundedText(scenario.localEditsDir, "scenario.local_edits_dir", 4096, allowEmpty = true)
  if scenario.amendment.len > 0:
    boundedText(scenario.amendment, "scenario.amendment", 65536, multiline = true)
  if not scenario.verifyDelivery and (scenario.localEditsDir.len > 0 or scenario.amendment.len > 0):
    invalid("local_edits_dir and amendment require verify_delivery")
  if scenario.verifyDelivery and scenario.oracle.kind != ckOracle:
    invalid("delivery requires an independent external oracle")
  if scenario.amendment.len > 0 and scenario.maxSteps < 2:
    invalid("amendment requires at least two workflow steps")
  result = %*{"id": scenario.id, "phase": scenario.phase, "objective": scenario.objective,
    "seed_dir": scenario.seedDir, "coder_mode": scenario.coderMode,
    "max_steps": scenario.maxSteps, "max_agent_iterations": scenario.maxAgentIterations,
    "oracle": checkSpecToJson(scenario.oracle)}
  # Preserve identities of campaigns created before the delivery extension.
  if scenario.verifyDelivery: result["verify_delivery"] = %true
  if scenario.preDeliveryOracle:
    if not scenario.verifyDelivery or scenario.oracle.kind != ckOracle:
      invalid("pre_delivery_oracle requires independent verified delivery")
    result["pre_delivery_oracle"] = %true
  if scenario.transactionalDeliveryOracle:
    if not scenario.preDeliveryOracle:
      invalid("transactional_delivery_oracle requires pre_delivery_oracle")
    result["transactional_delivery_oracle"] = %true
  if scenario.verifierRepair:
    if not scenario.verifyDelivery or scenario.recovery.supplied or
        scenario.amendment.len > 0 or scenario.localEditsDir.len > 0:
      invalid("verifier_repair requires ordinary independent delivery without supplied failure, edits or amendment")
    result["verifier_repair"] = %true
  if scenario.localEditsDir.len > 0: result["local_edits_dir"] = %scenario.localEditsDir
  if scenario.amendment.len > 0: result["amendment"] = %scenario.amendment
  if scenario.recovery.supplied:
    if not scenario.verifyDelivery or scenario.amendment.len > 0 or scenario.localEditsDir.len > 0:
      invalid("recovery requires independent delivery without edits or amendments")
    result["recovery"] = scenario.recovery.repairInputToJson()

proc parseScenario(node: JsonNode): CampaignScenario =
  requireObject(node, "scenario")
  rejectUnknownKeys(node, ["id", "phase", "objective", "seed_dir", "coder_mode",
    "max_steps", "max_agent_iterations", "oracle", "verify_delivery",
    "local_edits_dir", "amendment", "recovery", "verifier_repair", "pre_delivery_oracle", "transactional_delivery_oracle"], "scenario")
  if node.hasKey("transactional_delivery_oracle"):
    result.transactionalDeliveryOracle = requireBoolField(node, "transactional_delivery_oracle", "scenario")
  if node.hasKey("pre_delivery_oracle"):
    result.preDeliveryOracle = requireBoolField(node, "pre_delivery_oracle", "scenario")
  if node.hasKey("verifier_repair"):
    result.verifierRepair = requireBoolField(node, "verifier_repair", "scenario")
  if node.hasKey("recovery"):
    result.recovery = parseRepairInput(node["recovery"])
  if node.hasKey("verify_delivery"):
    result.verifyDelivery = requireBoolField(node, "verify_delivery", "scenario")
  result.localEditsDir = stringField(node, "local_edits_dir", "scenario", optional = true)
  result.amendment = stringField(node, "amendment", "scenario", optional = true)
  result.id = stringField(node, "id", "scenario")
  result.phase = stringField(node, "phase", "scenario")
  result.objective = stringField(node, "objective", "scenario")
  result.seedDir = stringField(node, "seed_dir", "scenario", optional = true)
  result.coderMode = if node.hasKey("coder_mode"): stringField(node, "coder_mode", "scenario") else: "tooled"
  result.maxSteps = if node.hasKey("max_steps"):
    int(requireIntField(node, "max_steps", "scenario", 1, CampaignMaxSteps)) else: 6
  result.maxAgentIterations = if node.hasKey("max_agent_iterations"):
    int(requireIntField(node, "max_agent_iterations", "scenario", 1, CampaignMaxAgentIterations)) else: 8
  requireField(node, "oracle", {JObject}, "scenario")
  result.oracle = checkSpecFromJson(node["oracle"])
  discard scenarioToJson(result)

proc campaignToJson*(spec: CampaignSpec): JsonNode =
  safeId(spec.id, "id")
  if spec.candidateSha.len != 40: invalid("candidate_sha must be an exact 40-character SHA")
  for ch in spec.candidateSha:
    if ch notin {'0'..'9', 'a'..'f'}: invalid("candidate_sha must be lowercase hexadecimal")
  if spec.mode notin ["strict", "exploratory"]: invalid("mode must be strict or exploratory")
  boundedText(spec.catalogPath, "catalog_path", 4096, allowEmpty = true)
  canonicalAmount(spec.ceilingMicroUsd)
  if spec.maxSends notin 1..CampaignMaxSends: invalid("budget.max_sends outside 1..1000000")
  if spec.targets.len notin 1..CampaignMaxTargets: invalid("targets must contain 1..64 entries")
  if spec.scenarios.len notin 1..CampaignMaxScenarios: invalid("scenarios must contain 1..256 entries")
  var targets = newJArray()
  var targetIds = initHashSet[string]()
  var needsCatalog = false
  for target in spec.targets:
    if target.id in targetIds: invalid("duplicate target.id")
    targetIds.incl(target.id)
    targets.add(campaignTargetToJson(target))
    if not target.localOnly: needsCatalog = true
  if spec.mode == "strict" and needsCatalog and spec.catalogPath.len == 0:
    invalid("strict non-local targets require catalog_path")
  var scenarios = newJArray()
  var scenarioIds = initHashSet[string]()
  var hasPrequal = false
  var qualifiedModes = initHashSet[(string, bool, bool, bool, bool, bool)]()
  for scenario in spec.scenarios:
    if scenario.id in scenarioIds: invalid("duplicate scenario.id")
    scenarioIds.incl(scenario.id)
    scenarios.add(scenarioToJson(scenario))
    if scenario.preDeliveryOracle and spec.mode != "strict":
      invalid("pre_delivery_oracle requires strict campaign mode")
    if scenario.verifierRepair and spec.mode != "strict":
      invalid("verifier_repair requires strict campaign mode")
    if spec.mode == "strict" and scenario.oracle.kind != ckOracle:
      invalid("strict scenarios require an external oracle")
    if scenario.phase == "prequal":
      hasPrequal = true
      qualifiedModes.incl((scenario.coderMode, scenario.verifyDelivery, scenario.recovery.supplied, scenario.verifierRepair, scenario.preDeliveryOracle, scenario.transactionalDeliveryOracle))
  if not hasPrequal: invalid("campaign requires at least one prequal scenario before main")
  for scenario in spec.scenarios:
    if scenario.phase == "main" and
        (scenario.coderMode, scenario.verifyDelivery, scenario.recovery.supplied, scenario.verifierRepair, scenario.preDeliveryOracle, scenario.transactionalDeliveryOracle) notin qualifiedModes:
      invalid("main requires a prequal with the same track, coder_mode, delivery, verifier repair and oracle policies")
  result = %*{"schema": CampaignSchema, "id": spec.id, "candidate_sha": spec.candidateSha,
    "mode": spec.mode, "catalog_path": spec.catalogPath,
    "budget": {"ceiling_microusd": spec.ceilingMicroUsd, "max_sends": spec.maxSends},
    "targets": targets, "scenarios": scenarios}

  if spec.isolateTargets:
    if spec.series.len == 0 or spec.mode != "strict":
      invalid("budget.isolate_targets requires strict mode and series budgets")
    result["budget"]["isolate_targets"] = %true
  if spec.series.len > 0:
    if spec.series.len != spec.scenarios.len:
      invalid("budget.series requires one allocation per scenario")
    var money = parseBiggestInt(spec.ceilingMicroUsd)
    var sends = spec.maxSends
    let allocations = newJArray()
    for i, series in spec.series:
      if series.scenarioId != spec.scenarios[i].id:
        invalid("budget.series must follow scenario declaration order")
      canonicalAmount(series.ceilingMicroUsd)
      let amount = parseBiggestInt(series.ceilingMicroUsd)
      # Subtract from the remainder so hostile int64 sums cannot wrap.
      if amount > money or series.maxSends notin 1..sends:
        invalid("budget.series exceeds the campaign envelope")
      money -= amount
      sends -= series.maxSends
      allocations.add(%*{"scenario_id":series.scenarioId,
        "ceiling_microusd":series.ceilingMicroUsd, "max_sends":series.maxSends})
    result["budget"]["series"] = allocations

  if spec.scenarioRounds.len > 0:
    var pending = initHashSet[string]()
    for scenario in spec.scenarios:
      if scenario.phase == "main": pending.incl(scenario.id)
    for id in spec.scenarioRounds:
      if id notin pending: invalid("scenario_rounds must identify each main scenario exactly once")
      pending.excl(id)
    if pending.len != 0: invalid("scenario_rounds is missing a main scenario")
    result["scenario_rounds"] = %spec.scenarioRounds

proc parseCampaignSpec*(raw: string): CampaignSpec =
  if raw.len > CampaignMaxManifestBytes: invalid("manifest exceeds 1048576 bytes")
  let node = parseJsonStrict(raw)
  requireObject(node, "campaign")
  rejectUnknownKeys(node, ["schema", "id", "candidate_sha", "mode", "catalog_path",
    "budget", "targets", "scenarios", "scenario_rounds"], "campaign")
  if stringField(node, "schema", "campaign") != CampaignSchema: invalid("unsupported schema")
  result.id = stringField(node, "id", "campaign")
  result.candidateSha = stringField(node, "candidate_sha", "campaign")
  result.mode = if node.hasKey("mode"): stringField(node, "mode", "campaign") else: "strict"
  result.catalogPath = stringField(node, "catalog_path", "campaign", optional = true)
  requireField(node, "budget", {JObject}, "campaign")
  let budget = node["budget"]
  rejectUnknownKeys(budget, ["ceiling_microusd", "max_sends", "series", "isolate_targets"], "budget")
  if budget.hasKey("isolate_targets"):
    result.isolateTargets = requireBoolField(budget, "isolate_targets", "budget")
  if budget.hasKey("series"):
    requireField(budget, "series", {JArray}, "budget")
    if budget["series"].len notin 1..CampaignMaxScenarios:
      invalid("budget.series must contain 1..256 allocations")
    for item in budget["series"]:
      requireObject(item, "series")
      rejectUnknownKeys(item, ["scenario_id", "ceiling_microusd", "max_sends"], "series")
      result.series.add(CampaignSeries(
        scenarioId: stringField(item, "scenario_id", "series"),
        ceilingMicroUsd: stringField(item, "ceiling_microusd", "series"),
        maxSends: int(requireIntField(item, "max_sends", "series", 1, CampaignMaxSends))))
  result.ceilingMicroUsd = stringField(budget, "ceiling_microusd", "budget")
  result.maxSends = int(requireIntField(budget, "max_sends", "budget", 1, CampaignMaxSends))
  requireField(node, "targets", {JArray}, "campaign")
  requireField(node, "scenarios", {JArray}, "campaign")
  if node["targets"].len notin 1..CampaignMaxTargets: invalid("targets must contain 1..64 entries")
  if node["scenarios"].len notin 1..CampaignMaxScenarios: invalid("scenarios must contain 1..256 entries")
  for target in node["targets"]: result.targets.add(parseTarget(target))
  for scenario in node["scenarios"]: result.scenarios.add(parseScenario(scenario))
  if node.hasKey("scenario_rounds"):
    requireField(node, "scenario_rounds", {JArray}, "campaign")
    if node["scenario_rounds"].len notin 1..CampaignMaxScenarios:
      invalid("scenario_rounds must contain 1..256 main scenario IDs")
    for item in node["scenario_rounds"]:
      if item.kind != JString: invalid("scenario_rounds requires string IDs")
      result.scenarioRounds.add(item.getStr)
  discard campaignToJson(result)

proc campaignFingerprint*(spec: CampaignSpec): string =
  sha256Hex(canonicalJson(campaignToJson(spec)))

proc campaignTargetFingerprint*(target: CampaignTarget): string =
  sha256Hex(canonicalJson(campaignTargetToJson(target)))
