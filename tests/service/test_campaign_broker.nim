import std/[json, options, os, tables, tempfiles, times, unittest]
import nimfactory/application/campaign_broker
import nimfactory/budget/budget
import nimfactory/configuration/providers
import nimfactory/contracts/[ports, provider_catalog, canonical]
import nimfactory/mission/provider as missionProvider

type SpyBroker = ref object of BrokerPort
  calls, quotes: int
  throwOnInvoke: bool
  quoteUnknown: bool
  quoteCostText: string
  response: BrokerResponse

method invoke(b: SpyBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  if b.throwOnInvoke: raise newException(IOError, "synthetic uncertain transport")
  b.response

method quoteCost(b: SpyBroker; binding: ModelBinding; input, output: int;
                 cachedTokens = 0): BrokerCostQuote =
  inc b.quotes
  if b.quoteUnknown:
    return BrokerCostQuote(costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
      costNote: "context_price_not_known")
  BrokerCostQuote(costKnown: true,
    costMicroUsd: (if b.quoteCostText.len > 0: b.quoteCostText else: "123"), accountingKind: "estimated",
    costNote: "delegated quote")

proc reportedUsage(input = 0; output = 0): JsonNode =
  %*{"schema": "nimfactory.provider-usage/0.1", "reported": true,
    "counter_presence": ["input_tokens", "output_tokens"],
    "counters": {"input_tokens": input, "output_tokens": output},
    "complete_for_token_quote": true}

proc observedResponse(): BrokerResponse =
  BrokerResponse(ok: true, available: true, status: "ok", rawText: "{}",
    costKnown: true, costMicroUsd: "0", accountingKind: "reported",
    usageReceipt: reportedUsage(),
    executionReceipt: %*{"fixture": "retained execution receipt"},
    normalizationReceipt: %*{"fixture": "retained normalization receipt"})

proc binding(provider = "openai"): ModelBinding =
  ModelBinding(provider: provider, model: "fixture", baseUrl: "http://127.0.0.1:23456/v1")

proc request(selected = binding(); attempt = "one"): BrokerRequest =
  BrokerRequest(binding: selected, attemptId: attempt, budgetScope: "default/one",
    userPrompt: "fixture")

proc catalogue(selected: ModelBinding; expired = false): JsonNode =
  let config = resolveProviderConfig(selected)
  let observed = (getTime() - initDuration(hours = 2)).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let expires = (getTime() + initDuration(hours = (if expired: -1 else: 1))).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  %*{"schema": ProviderCatalogSchema, "generated_at": observed, "models": [
    {"provider": config.provider, "base_url": config.baseUrl, "id": config.model,
     "name": "fixture", "source_url": "https://example.invalid/models",
     "observed_at": observed, "expires_at": expires,
     "pricing": {"status": "known", "currency": "USD", "unit": ProviderPriceUnit,
       "input": "1000000", "output": "2000000", "source_url": "https://example.invalid/pricing",
       "observed_at": observed, "expires_at": expires, "method": "verified_snapshot"}}]}

template hermetic(body: untyped) =
  block:
    var before = initTable[string, tuple[present: bool, value: string]]()
    for key in ["NIMFACTORY_LOCAL_ONLY", "NIMFACTORY_GENERATION_OPTIONS",
        "NIMFACTORY_REASONING_EFFORT", "NIMFACTORY_PROVIDER_CATALOG",
        "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_ALLOW_NETWORK"]:
      before[key] = (existsEnv(key), getEnv(key))
      delEnv(key)
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    let tmp {.inject.} = createTempDir("nf-campaign-broker-", "")
    let ledger {.inject.} = openFileBudgetLedger(tmp / "shared")
    ledger.defineScope("default", "1000", 10)
    ensureBudgetLeaf(ledger, "default/one", "1000", 10)
    let pricePath {.inject.} = tmp / "catalog.json"
    writeFile(pricePath, $catalogue(binding()))
    putEnv("NIMFACTORY_PROVIDER_CATALOG", pricePath)
    try: body
    finally:
      ledger.closeFileBudgetLedger()
      removeDir(tmp)
      for key, old in before:
        if old.present: putEnv(key, old.value)
        else: delEnv(key)

suite "campaign broker admission and invocation receipts":
  test "all registry suppliers are selectable without a second provider list":
    hermetic:
      for provider in providerDefinitions():
        let selected = binding(provider["id"].getStr)
        writeFile(pricePath, $catalogue(selected))
        check campaignBindingAdmissionError(selected).len == 0

  test "quote delegates unchanged and a current reservation is not an unknown":
    hermetic:
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, binding())
      let quote = broker.quoteCost(binding(), 30, 20, 10)
      check quote.costMicroUsd == "123" and quote.costNote == "delegated quote"
      check spy.quotes == 1 and spy.calls == 0
      discard ledger.reserve("default/one", "one", 1, "10")
      check broker.invoke(request()).ok
      check spy.calls == 1 and not broker.halted()
      let retained = broker.receipts()[0]["reservation_quote"]
      check retained["valid"].getBool and retained["cost_microusd"].getStr == "123"
      check retained["input_tokens"].getInt == 30
      check retained["output_tokens"].getInt == 20
      check retained["cached_tokens"].getInt == 10

  test "provider endpoint and model mismatches are refused without delegation":
    hermetic:
      for mismatch in [ModelBinding(provider: "gemini", model: "fixture", baseUrl: binding().baseUrl),
          ModelBinding(provider: "openai", model: "other", baseUrl: binding().baseUrl),
          ModelBinding(provider: "openai", model: "fixture", baseUrl: "http://127.0.0.1:23457/v1")]:
        let spy = SpyBroker(response: observedResponse())
        let broker = newCampaignBroker(spy, ledger, binding())
        discard broker.quoteCost(binding(), 30, 20)
        let rejected = broker.invoke(request(mismatch))
        check rejected.code == "campaign_admission_denied"
        check rejected.code in BrokerPreSendRejectionCodes
        check rejected.costKnown and rejected.costMicroUsd == "0"
        check spy.calls == 0 and not broker.halted()
        check broker.receipts()[0]["sent"].kind == JBool
        check not broker.receipts()[0]["sent"].getBool

  test "strict prices require a fresh exact endpoint observation":
    hermetic:
      for mode in ["missing", "expired", "different_endpoint"]:
        if mode == "missing": removeFile(pricePath)
        else:
          let selected = if mode == "different_endpoint":
              ModelBinding(provider: "openai", model: "fixture", baseUrl: "https://other.invalid/v1")
            else: binding()
          writeFile(pricePath, $catalogue(selected, expired = mode == "expired"))
        let spy = SpyBroker(response: observedResponse())
        let broker = newCampaignBroker(spy, ledger, binding())
        check campaignBindingAdmissionError(binding()).len > 0
        discard broker.quoteCost(binding(), 30, 20)
        check broker.invoke(request()).code == "campaign_admission_denied"
        check spy.calls == 0

  test "invalid presence-aware options are refused before delegation":
    hermetic:
      var selected = binding()
      selected.generation.maxOutputTokens = some(-1)
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, binding())
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request(selected)).code == "campaign_admission_denied"
      check spy.calls == 0

  test "explicit target options cannot be overridden by an invocation":
    hermetic:
      var selected = binding()
      selected.generation.temperature = some(0.8)
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, selected)
      var changed = request(selected)
      changed.options.generation.temperature = some(0.0)
      discard broker.quoteCost(selected, 30, 20)
      check broker.invoke(changed).code == "campaign_admission_denied"
      check spy.calls == 0
      check not broker.halted()

  test "invocations may specify options left unspecified by the target":
    hermetic:
      var selected = binding()
      selected.generation.temperature = some(0.8)
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, selected)
      var extended = request(selected)
      extended.options.generation.topP = some(0.7)
      discard broker.quoteCost(selected, 30, 20)
      check broker.invoke(extended).ok
      check spy.calls == 1 and not broker.halted()
      check broker.receipts()[0]["request"]["options"]["temperature"].getFloat == 0.8
      check broker.receipts()[0]["request"]["options"]["top_p"].getFloat == 0.7

  test "freshness is checked again after the first observed invocation":
    hermetic:
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, binding())
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request()).ok
      writeFile(pricePath, $catalogue(binding(), expired = true))
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request(attempt = "two")).code == "campaign_admission_denied"
      check spy.calls == 1 and not broker.halted()

  test "local-only attestation admits zero price but never invents usage":
    hermetic:
      putEnv("NIMFACTORY_LOCAL_ONLY", "1")
      removeFile(pricePath)
      let selected = binding("ollama")
      check campaignBindingAdmissionError(selected).len == 0
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, selected)
      discard broker.quoteCost(selected, 30, 20)
      check broker.invoke(request(selected)).ok
      check not broker.halted()
      spy.response.usageReceipt = nil
      discard broker.quoteCost(selected, 30, 20)
      discard broker.invoke(request(selected, "two"))
      check broker.halted() and spy.calls == 2
      discard broker.quoteCost(selected, 30, 20)
      check broker.invoke(request(selected, "three")).code == "campaign_admission_denied"
      check spy.calls == 2

  test "explicit zero counters survive without positive aggregate inference":
    hermetic:
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, binding())
      discard broker.quoteCost(binding(), 30, 20)
      discard broker.invoke(request())
      check not broker.halted()
      let rows = broker.receipts()
      check rows[0]["provider_usage"] == reportedUsage()
      check rows[0]["provider_execution"] == spy.response.executionReceipt
      check rows[0]["normalization"] == spy.response.normalizationReceipt
      check rows[0]["attempt_id"].getStr == "one"
      check rows[0]["raw_sha256"].getStr == sha256Hex("{}")
      check rows[0]["target_binding_fingerprint"].getStr.len == 64
      check rows[0]["sent"].kind == JNull
      rows[0]["provider_usage"]["reported"] = %false
      check broker.receipts()[0]["provider_usage"]["reported"].getBool

  test "absent or partial counters halt even when cost is a known zero":
    hermetic:
      for receipt in [newJNull(), %*{"schema": "nimfactory.provider-usage/0.1",
          "reported": true, "counter_presence": ["input_tokens"],
          "counters": {"input_tokens": 0}, "complete_for_token_quote": true}]:
        let spy = SpyBroker(response: observedResponse())
        spy.response.usageReceipt = receipt
        let broker = newCampaignBroker(spy, ledger, binding())
        discard broker.quoteCost(binding(), 30, 20)
        discard broker.invoke(request())
        check broker.halted()
        discard broker.quoteCost(binding(), 30, 20)
        check broker.invoke(request(attempt = "two")).code == "campaign_admission_denied"
        check spy.calls == 1
        check broker.receipts()[0]["provider_usage"] == receipt

  test "an unknown reservation blocks a fresh wrapper on the shared ledger":
    hermetic:
      discard ledger.reserve("default/one", "unknown", 1, "10")
      ledger.markUnknown("rsv-unknown", "lost response")
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, binding())
      check broker.halted()
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request()).code == "campaign_admission_denied"
      check spy.calls == 0

  test "unknown cost and delegate exceptions retain attempt identity and halt":
    hermetic:
      for throws in [false, true]:
        let spy = SpyBroker(response: observedResponse(), throwOnInvoke: throws)
        spy.response.costKnown = false
        spy.response.costMicroUsd = "unknown"
        spy.response.accountingKind = "unknown"
        let broker = newCampaignBroker(spy, ledger, binding())
        discard broker.quoteCost(binding(), 30, 20)
        if throws:
          expect IOError: discard broker.invoke(request())
        else: discard broker.invoke(request())
        check broker.halted() and spy.calls == 1
        let row = broker.receipts()[0]
        check row["attempt_id"].getStr == "one"
        check row["outcome"].getStr == "unknown"
        check not row["cost_known"].getBool and row["cost_microusd"].getStr == "unknown"
        discard broker.quoteCost(binding(), 30, 20)
        check broker.invoke(request(attempt = "two")).code == "campaign_admission_denied"
        check spy.calls == 1

  test "a rejected structured result with complete usage keeps a known charge":
    hermetic:
      let spy = SpyBroker(response: observedResponse())
      spy.response.ok = false
      spy.response.status = "refused"
      spy.response.code = "structured_output_invalid"
      spy.response.costMicroUsd = "17"
      let broker = newCampaignBroker(spy, ledger, binding())
      discard broker.quoteCost(binding(), 30, 20)
      let response = broker.invoke(request())
      check not response.ok and response.costMicroUsd == "17"
      check not broker.halted()
      check broker.receipts()[0]["outcome"].getStr == "response_observed"

  test "unknown outcome remains unknown despite observed usage and charge":
    hermetic:
      let spy = SpyBroker(response: observedResponse())
      spy.response.ok = false
      spy.response.status = "unknown"
      spy.response.code = "provider_outcome_unknown"
      let broker = newCampaignBroker(spy, ledger, binding())
      discard broker.quoteCost(binding(), 30, 20)
      discard broker.invoke(request())
      check broker.halted()
      check broker.receipts()[0]["outcome"].getStr == "unknown"
      check broker.receipts()[0]["cost_known"].getBool
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request(attempt = "two")).code == "campaign_admission_denied"
      check spy.calls == 1

  test "delegate pre-send refusal is not an unknown physical attempt":
    hermetic:
      let spy = SpyBroker(response: BrokerResponse(ok: false,
        code: "generation_option_unsupported", status: "refused",
        costKnown: true, costMicroUsd: "0", accountingKind: "reported"))
      let broker = newCampaignBroker(spy, ledger, binding())
      discard broker.quoteCost(binding(), 30, 20)
      discard broker.invoke(request())
      check not broker.halted() and spy.calls == 1
      check broker.receipts()[0]["outcome"].getStr == "refused_before_send"
      check not broker.receipts()[0]["sent"].getBool

  test "strict admission requires a new known quote for every invocation":
    hermetic:
      let spy = SpyBroker(response: observedResponse())
      let broker = newCampaignBroker(spy, ledger, binding())
      check broker.invoke(request()).code == "campaign_admission_denied"
      check spy.calls == 0
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request(attempt = "two")).ok
      check spy.calls == 1
      check broker.invoke(request(attempt = "three")).code == "campaign_admission_denied"
      check spy.calls == 1
      discard broker.quoteCost(binding(), 30, 20)
      check broker.invoke(request(attempt = "four")).ok
      check spy.calls == 2

  test "fresh source does not admit an unknown envelope quote":
    hermetic:
      let spy = SpyBroker(response: observedResponse(), quoteUnknown: true)
      let broker = newCampaignBroker(spy, ledger, binding())
      check campaignBindingAdmissionError(binding()).len == 0
      check not broker.quoteCost(binding(), 30, 20).costKnown
      check broker.invoke(request()).code == "campaign_admission_denied"
      check spy.calls == 0 and not broker.halted()
      spy.quoteUnknown = false
      check broker.quoteCost(binding(), 30, 20).costKnown
      check broker.invoke(request(attempt = "two")).ok
      check spy.calls == 1

  test "invalid amount mismatched selection and insufficient output quote are refused":
    hermetic:
      for mode in ["amount", "selection", "output"]:
        let spy = SpyBroker(response: observedResponse())
        let broker = newCampaignBroker(spy, ledger, binding())
        var quoted = binding()
        var invoked = request()
        if mode == "amount": spy.quoteCostText = "not-an-amount"
        if mode == "selection": quoted.model = "other"
        if mode == "output": invoked.binding.maxTokens = 21
        discard broker.quoteCost(quoted, 30, 20)
        check broker.invoke(invoked).code == "campaign_admission_denied"
        check spy.calls == 0


  test "card 3 planner output request is quoted at 8192 instead of legacy 4096":
    hermetic:
      var selected = binding("ollama-cloud")
      selected.generation.maxOutputTokens = some(8192)
      writeFile(pricePath, $catalogue(selected))
      let spy = SpyBroker(response: observedResponse())
      let old = newCampaignBroker(spy, ledger, selected)
      discard old.quoteCost(selected, 128000, 4096)
      check old.invoke(request(selected)).code == "campaign_admission_denied"
      check old.receipts()[0]["admission_refusal"].getStr ==
        "campaign_quote_output_envelope_mismatch"
      check spy.calls == 0
      let effective = missionProvider.withEffectiveOutputBudget(selected, "planner")
      check effective.maxTokens == 8192
      let fixed = newCampaignBroker(spy, ledger, selected)
      discard fixed.quoteCost(effective, 128000, effective.maxTokens)
      check fixed.invoke(request(effective)).ok
      check spy.calls == 1
      check fixed.receipts()[0]["reservation_quote"]["output_tokens"].getInt == 8192
      var explicitCeiling = selected
      explicitCeiling.maxTokens = 4096
      check missionProvider.withEffectiveOutputBudget(explicitCeiling, "planner").maxTokens == 4096
      selected.generation.maxOutputTokens = none(int)
      check missionProvider.withEffectiveOutputBudget(selected, "planner").maxTokens == 4096

  test "explicit campaign ceilings admit only positive reductions":
    hermetic:
      var selected = binding("ollama-cloud")
      selected.generation.maxOutputTokens = some(8192)
      selected.generation.timeoutMs = some(120000)
      selected.generation.temperature = some(0.0)
      writeFile(pricePath, $catalogue(selected))
      let spy = SpyBroker(response: observedResponse())
      var req = request(selected)
      req.options.generation.maxOutputTokens = some(4096)
      req.options.generation.timeoutMs = some(119999)
      let exact = newCampaignBroker(spy, ledger, selected)
      discard exact.quoteCost(selected, 128000, 8192)
      check exact.invoke(req).code == "campaign_admission_denied"
      check spy.calls == 0
      let bounded = newCampaignBroker(spy, ledger, selected,
        boundedGenerationLimits = true)
      discard bounded.quoteCost(selected, 128000, 8192)
      check bounded.invoke(req).ok
      check spy.calls == 1
      for mode in ["output", "timeout", "temperature", "quote"]:
        var changed = req
        if mode == "output": changed.options.generation.maxOutputTokens = some(8193)
        if mode == "timeout": changed.options.generation.timeoutMs = some(120001)
        if mode == "temperature": changed.options.generation.temperature = some(0.2)
        discard bounded.quoteCost(selected, 128000, (if mode == "quote": 4095 else: 8192))
        check bounded.invoke(changed).code == "campaign_admission_denied"
      check spy.calls == 1

  test "only an exact quarantined receipt in another series is isolated":
    hermetic:
      ensureBudgetLeaf(ledger, "default/one/job", "100", 3)
      ensureBudgetLeaf(ledger, "default/two/job", "100", 3)
      discard ledger.reserve("default/one/job", "lost", 1, "10")
      ledger.markUnknown("rsv-lost", "unknown")
      let spy = SpyBroker(response: observedResponse())
      let isolated = ledger.snapshot()["reservations"].copy()
      let b = newCampaignBroker(spy, ledger, binding(), strict=false,
        seriesScope="default/two", quarantined=isolated)
      check not b.halted()
      var invocation = request()
      invocation.budgetScope = "default/two2/job"
      check b.invoke(invocation).code == "campaign_admission_denied"
      invocation.budgetScope = "default/two/job"
      check b.invoke(invocation).ok
      check newCampaignBroker(spy, ledger, binding(), strict=false,
        seriesScope="default/one", quarantined=isolated).halted()
      discard ledger.reserve("default/one/job", "second", 1, "10")
      ledger.markUnknown("rsv-second", "another unknown")
      check b.halted()
      check spy.calls == 1

  test "case-scoped quarantine never grants access to a sibling project":
    hermetic:
      ensureBudgetLeaf(ledger, "default/one/a", "100", 3)
      ensureBudgetLeaf(ledger, "default/one/b", "100", 3)
      discard ledger.reserve("default/one/a", "lost", 1, "10")
      ledger.markUnknown("rsv-lost", "unknown")
      let original = ledger.snapshot()["reservations"].copy()
      let spy = SpyBroker(response: observedResponse())
      let b = newCampaignBroker(spy, ledger, binding(), strict=false,
        seriesScope="default/one", quarantined=original, caseScope="default/one/b")
      check not b.halted()
      var invocation = request()
      for wrong in ["default/one", "default/one/a", "default/one/b2"]:
        invocation.budgetScope = wrong
        check b.invoke(invocation).code == "campaign_admission_denied"
      invocation.budgetScope = "default/one/b"
      check b.invoke(invocation).ok
      check spy.calls == 1
      check newCampaignBroker(spy, ledger, binding(), strict=false,
        seriesScope="default/one", quarantined=original, caseScope="default/one/a").halted()
      check not quarantineIntact(newJArray(), original)
      var changed = original.copy()
      changed[0]["state"] = %"settled"
      check not quarantineIntact(changed, original)
      discard ledger.reserve("default/one/a", "foreign", 1, "10")
      check b.halted()
      check spy.calls == 1
