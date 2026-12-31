## Campaign admission and observations around the existing product broker.
## This wrapper neither reserves money nor computes tariffs. The injected
## ledger and delegated broker retain those authorities. Serial owner only.
import std/[json, strutils, times]
import nimfactory/contracts/[ports, canonical, provider_catalog, campaign]
import nimfactory/configuration/providers
import nimfactory/budget/budget

type CampaignBroker* = ref object of BrokerPort
  delegate: BrokerPort
  ledger: FileBudgetLedger
  selected: ModelBinding
  targetFingerprint: string
  strict: bool
  boundedGenerationLimits: bool
  stopped: bool
  stopReason: string
  observations: JsonNode
  pendingQuote: JsonNode
  seriesScope: string
  caseScope: string
  quarantined: JsonNode

proc nodeCopy(node: JsonNode): JsonNode =
  if node.isNil: newJNull() else: node.copy()

proc selection(config: ProviderConfig): JsonNode =
  %*{"provider": config.provider, "base_url": config.baseUrl, "model": config.model}

proc bindingError(binding: ModelBinding; config: ProviderConfig): string =
  if binding.provider.strip.len == 0 or binding.model.strip.len == 0:
    return "explicit_provider_and_model_required"
  if config.errorCode.len > 0: return config.errorCode
  if config.baseUrl.len == 0: return "explicit_endpoint_required"

proc priceAdmissionError(config: ProviderConfig): string =
  if config.localOnly: return ""
  let loaded = loadConfiguredProviderCatalog()
  if not loaded.found: return "fresh_catalogue_required"
  if not loaded.ok: return "invalid_provider_catalogue"
  let atUtc = getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let price = priceForModel(loaded.catalog, config.provider, config.model, atUtc,
    baseUrl = config.baseUrl)
  if price{"status"}.getStr != "known":
    return "price_unknown:" & price{"reason"}.getStr

proc campaignBindingAdmissionError*(binding: ModelBinding; strict = true): string =
  ## Read-only preparation: canonical configuration and existing price source.
  ## No credentials are returned and no model or metadata HTTP call is made.
  let config = resolveProviderConfig(binding)
  result = bindingError(binding, config)
  if result.len == 0 and strict: result = priceAdmissionError(config)

proc scopeContains(scope, leaf: string): bool =
  scope.len > 0 and (leaf == scope or leaf.startsWith(scope & "/"))

proc outsideQuarantine*(row: JsonNode; seriesScope: string; quarantined: JsonNode): bool =
  ## The boundary is a series (legacy) or a private project (opt-in).
  ## No ancestor, active-project, reserved, new or modified row is exempted.
  let leaf = row{"scope_path"}.getStr
  if seriesScope.len == 0 or leaf.len == 0 or row{"state"}.getStr != "unknown" or
      scopeContains(seriesScope, leaf) or scopeContains(leaf, seriesScope): return true
  for prior in quarantined.getElems:
    if prior == row: return false
  true

proc quarantineIntact*(reservations, quarantined: JsonNode): bool =
  ## A disappeared, settled or altered quarantined reservation is not proof of
  ## reconciliation. Only the exact original unknown may be ignored.
  for prior in quarantined.getElems:
    if prior{"state"}.getStr != "unknown": return false
    var matches = 0
    for row in reservations.getElems:
      if prior == row: inc matches
    if matches != 1: return false
  true

proc ledgerUnknown(b: CampaignBroker): bool =
  if b.ledger.isNil: return true
  let reservations = b.ledger.snapshot(){"reservations"}
  if not quarantineIntact(reservations, b.quarantined): return true
  let boundary = if b.caseScope.len > 0: b.caseScope else: b.seriesScope
  for row in reservations.getElems:
    if row{"state"}.getStr == "unknown" and
        outsideQuarantine(row, boundary, b.quarantined): return true
    # The current request is reserved before broker admission; a foreign
    # unresolved reservation is not part of this private project.
    if b.caseScope.len > 0 and row{"state"}.getStr == "reserved" and
        not scopeContains(b.caseScope, row{"scope_path"}.getStr): return true

proc halted*(b: CampaignBroker): bool =
  b.isNil or b.stopped or ledgerUnknown(b)

proc haltReason*(b: CampaignBroker): string =
  if b.isNil: return "campaign_broker_missing"
  if b.stopReason.len > 0: return b.stopReason
  if ledgerUnknown(b): return "ledger_unknown_reservation"

proc receipts*(b: CampaignBroker): JsonNode =
  if b.isNil: newJArray() else: b.observations.copy()

proc newCampaignBroker*(delegate: BrokerPort; ledger: FileBudgetLedger;
                        binding: ModelBinding; strict = true;
                        boundedGenerationLimits = false; seriesScope = "";
                        quarantined: JsonNode = nil; caseScope = ""): CampaignBroker =
  if caseScope.len > 0 and (seriesScope.len == 0 or
      not caseScope.startsWith(seriesScope & "/")):
    raise newException(ValueError, "campaign case scope must be inside its series")
  if delegate.isNil or ledger.isNil:
    raise newException(ValueError, "campaign requires the product broker and shared ledger")
  let config = resolveProviderConfig(binding)
  let error = bindingError(binding, config)
  if error.len > 0: raise newException(ValueError, "campaign binding: " & error)
  let normalized = ModelBinding(provider: config.provider, model: config.model,
    baseUrl: config.baseUrl, generation: config.generation)
  CampaignBroker(delegate: delegate, ledger: ledger, selected: normalized,
    targetFingerprint: campaignBindingFingerprint(selection(config),
      providerExecutionOptionsToJson(config.generation), boundedGenerationLimits),
    strict: strict, boundedGenerationLimits: boundedGenerationLimits,
    observations: newJArray(), pendingQuote: newJNull(),
    seriesScope: seriesScope, caseScope: caseScope, quarantined: nodeCopy(quarantined))

proc admissionError*(b: CampaignBroker; req: BrokerRequest): string =
  if b.isNil: return "campaign_broker_missing"
  if b.halted(): return b.haltReason()
  if req.attemptId.strip.len == 0: return "attempt_id_required"
  if b.caseScope.len > 0:
    if not scopeContains(b.caseScope, req.budgetScope): return "campaign_scope_mismatch"
  elif b.seriesScope.len > 0 and not req.budgetScope.startsWith(b.seriesScope & "/"):
    return "campaign_scope_mismatch"
  let config = resolveProviderConfig(req.binding)
  result = bindingError(req.binding, config)
  if result.len > 0: return
  if config.provider != b.selected.provider or config.model != b.selected.model or
      config.baseUrl != b.selected.baseUrl:
    return "campaign_selection_mismatch"
  var requested: JsonNode
  try:
    requested = providerExecutionOptionsToJson(
      mergeProviderExecutionOptions(config.generation, req.options.generation))
    let mismatch = campaignGenerationMismatch(
      providerExecutionOptionsToJson(b.selected.generation), requested,
      b.boundedGenerationLimits)
    if mismatch.len > 0:
      return "campaign_generation_mismatch:" & mismatch
  except CatchableError:
    return "generation_options_invalid"
  if b.strict:
    result = priceAdmissionError(config)
    if result.len > 0: return
    if b.pendingQuote.isNil or b.pendingQuote.kind != JObject:
      return "campaign_quote_required"
    if not b.pendingQuote{"valid"}.getBool:
      return "campaign_quote_unknown_or_invalid"
    if b.pendingQuote["selection"] != selection(config):
      return "campaign_quote_selection_mismatch"
    let outputLimit = if requested.hasKey("max_output_tokens"):
        requested["max_output_tokens"].getInt
      else: req.binding.maxTokens
    if outputLimit > b.pendingQuote["output_tokens"].getInt:
      return "campaign_quote_output_envelope_mismatch"

proc knownCharge(known: bool; amount, accounting: string): bool =
  if not known or accounting notin ["reported", "estimated"]: return false
  try:
    validateNonNegativeAmount("cost_microusd", amount)
    return true
  except CatchableError:
    return false

method quoteCost*(b: CampaignBroker; binding: ModelBinding; promptTokens, completionTokens: int;
                  cachedTokens = 0): BrokerCostQuote =
  # Never reuse an earlier quote after a failed quote operation. The delegate
  # remains the sole tariff authority; this only retains its admission evidence.
  b.pendingQuote = newJNull()
  result = b.delegate.quoteCost(binding, promptTokens, completionTokens, cachedTokens)
  let config = resolveProviderConfig(binding)
  b.pendingQuote = %*{"selection": selection(config),
    "input_tokens": promptTokens, "output_tokens": completionTokens,
    "cached_tokens": cachedTokens, "cost_known": result.costKnown,
    "cost_microusd": result.costMicroUsd, "accounting_kind": result.accountingKind,
    "cost_note": result.costNote, "quoted_at": getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'"),
    "valid": config.errorCode.len == 0 and promptTokens >= 0 and completionTokens >= 0 and
      cachedTokens >= 0 and cachedTokens <= promptTokens and
      knownCharge(result.costKnown, result.costMicroUsd, result.accountingKind)}

proc knownCost(response: BrokerResponse): bool =
  knownCharge(response.costKnown, response.costMicroUsd, response.accountingKind)

proc requestObservation(b: CampaignBroker; req: BrokerRequest): JsonNode =
  let config = resolveProviderConfig(req.binding)
  var options = newJNull()
  try:
    options = providerExecutionOptionsToJson(
      mergeProviderExecutionOptions(config.generation, req.options.generation))
  except CatchableError: discard
  %*{"schema": "nimfactory.campaign-invocation/0.1",
    "attempt_id": req.attemptId, "budget_scope": req.budgetScope,
    "target_binding_fingerprint": b.targetFingerprint,
    "request": {"selection": selection(config), "options": options,
      "legacy": {"max_tokens": req.binding.maxTokens,
        "temperature": req.options.temperature, "timeout_ms": req.options.timeoutMs,
        "max_retries": req.options.maxRetries, "force_json": req.options.forceJson}}}

proc record(b: CampaignBroker; req: BrokerRequest; response: BrokerResponse;
            delegated, beforeSend: bool; outcome: string;
            reservationQuote: JsonNode; exception = false; admissionRefusal = "") =
  var row = b.requestObservation(req)
  row["reservation_quote"] = nodeCopy(reservationQuote)
  row["delegate_invoked"] = %delegated
  row["broker_invocations"] = %(if delegated: 1 else: 0)
  # Physical sends belong to SDK exchange capture. A broker invocation alone
  # cannot manufacture a transport receipt, including after an exception.
  row["sent"] = if beforeSend: %false else: newJNull()
  row["outcome"] = %outcome
  row["provider_execution"] = nodeCopy(response.executionReceipt)
  row["provider_usage"] = nodeCopy(response.usageReceipt)
  row["normalization"] = nodeCopy(response.normalizationReceipt)
  row["status"] = %response.status
  row["code"] = %response.code
  if admissionRefusal.len > 0: row["admission_refusal"] = %admissionRefusal
  if b.boundedGenerationLimits:
    row["generation_limit_policy"] = %"positive_host_ceilings"
  let costKnown = knownCost(response)
  row["cost_known"] = %costKnown
  row["cost_microusd"] = %(if costKnown: response.costMicroUsd else: "unknown")
  row["accounting_kind"] = %(if costKnown: response.accountingKind else: "unknown")
  row["cost_note"] = %response.costNote
  row["raw_sha256"] = if exception: newJNull() else: %sha256Hex(response.rawText)
  row["halted"] = %b.halted()
  row["halt_reason"] = %b.haltReason()
  b.observations.add(row)

method invoke*(b: CampaignBroker; req: BrokerRequest): BrokerResponse =
  let refusal = b.admissionError(req)
  let reservationQuote = nodeCopy(b.pendingQuote)
  b.pendingQuote = newJNull()
  if refusal.len > 0:
    result = BrokerResponse(ok: false, available: true, status: "refused",
      code: "campaign_admission_denied", message: refusal,
      costKnown: true, costMicroUsd: "0", accountingKind: "reported",
      costNote: "campaign admission refused before broker delegation")
    b.record(req, result, false, true, "refused_before_send", reservationQuote,
      admissionRefusal = refusal)
    return
  try:
    result = b.delegate.invoke(req)
  except CatchableError:
    b.stopped = true
    b.stopReason = "delegate_exception_outcome_unknown"
    let unknown = BrokerResponse(ok: false, status: "unknown",
      code: "campaign_delegate_exception", costKnown: false,
      costMicroUsd: "unknown", accountingKind: "unknown")
    b.record(req, unknown, true, false, "unknown", reservationQuote, exception = true)
    raise
  let beforeSend = not result.ok and result.code in BrokerPreSendRejectionCodes
  var outcome = "refused_before_send"
  if not beforeSend:
    let uncertain = result.status.toLowerAscii in ["unknown", "indeterminate", "outcome_unknown"] or
      result.code in ["effect_outcome_unknown", "provider_outcome_unknown", "transport_outcome_unknown"]
    if uncertain or not knownCost(result) or not completeUsageReceipt(result.usageReceipt):
      b.stopped = true
      b.stopReason = if uncertain: "provider_outcome_unknown"
        elif not knownCost(result): "provider_cost_unknown"
        else: "provider_usage_incomplete"
      outcome = "unknown"
    else: outcome = "response_observed"
  b.record(req, result, true, beforeSend, outcome, reservationQuote)
