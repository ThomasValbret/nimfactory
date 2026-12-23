import std/[json, unittest]
import nimfactory/contracts/provider_catalog

const Observed = "2026-12-23T12:00:00Z"
const Expires = "2026-12-24T12:00:00Z"

proc sampleCatalog(provider = "openrouter"; model = "vendor/model"): JsonNode =
  %*{"schema": ProviderCatalogSchema, "generated_at": Observed,
    "models": [{"provider": provider, "id": model, "name": "Test model",
      "base_url": "https://openrouter.ai/api/v1",
      "source_url": "https://openrouter.ai/api/v1/models", "observed_at": Observed,
      "expires_at": Expires,
      "pricing": {"status": "known", "currency": "USD",
        "unit": "microusd_per_million_tokens", "input": "500000",
        "output": "1500000", "cached_input": "100000",
        "source_url": "https://openrouter.ai/api/v1/models",
        "observed_at": Observed, "expires_at": Expires, "method": "api_json"}}]}

suite "Provider catalogue pure contract":
  test "presets separate identity, protocol and discovery without fixed prices":
    let presets = providerDefinitions()
    check presets.kind == JArray
    for id in ["openai", "anthropic", "gemini", "ollama", "ollama-cloud",
               "lmstudio", "llamacpp", "openrouter", "groq", "mistral",
               "deepseek", "together", "fireworks", "xai", "openai-compatible"]:
      let d = providerDefinition(id)
      check d.kind == JObject
      check d["id"].getStr == id
      check d["pricing_method"].getStr.len > 0
      check not d.hasKey("prices")
    check normalizeProvider(" Ollama_Cloud ") == "ollama-cloud"
    check normalizeProvider("openai_compatible") == "openai-compatible"
    check providerDefinition("missing").kind == JNull
    let cloud = providerDefinition("ollama-cloud")
    check cloud["protocol"].getStr == "ollama"
    check cloud["base_url"].getStr == "https://ollama.com"
    check cloud["models_path"].getStr == "/api/tags"
    check cloud["key_env"].getStr == "OLLAMA_API_KEY"
    check cloud["json_mode"].getStr == "unsupported"
    check providerDefinition("openai-compatible")["base_url"].getStr == ""

  test "catalogue quotes exact identities with integer ceiling and cached input":
    let c = sampleCatalog()
    validateProviderCatalog(c)
    let q = quoteCatalogCost(c, "openrouter", "vendor/model", 1000, 100, Observed)
    check q["known"].getBool
    check q["cost_microusd"].getStr == "650"
    check q["accounting_kind"].getStr == "estimated"
    let cached = quoteCatalogCost(c, "openrouter", "vendor/model", 1000, 100,
      Observed, cachedInputTokens = 500)
    check cached["cost_microusd"].getStr == "450"
    check quoteCatalogCost(c, "openrouter", "vendor/model", 1, 0,
      Observed)["cost_microusd"].getStr == "1"
    check not quoteCatalogCost(c, "openai", "vendor/model", 1000, 100, Observed)["known"].getBool
    check not quoteCatalogCost(c, "openrouter", "vendor/model-extra", 1000, 100, Observed)["known"].getBool
    check not quoteCatalogCost(c, "openrouter", "Vendor/model", 1000, 100, Observed)["known"].getBool
    check not quoteCatalogCost(c, "openrouter", "vendor/model", 1000, 100, Observed,
      baseUrl = "https://another.example/v1")["known"].getBool

  test "expired, future, missing, unknown or incomplete rates never become zero":
    var c = sampleCatalog()
    check priceForModel(c, "openrouter", "vendor/model", Expires)["status"].getStr == "unknown"
    check not quoteCatalogCost(c, "openrouter", "vendor/model", 1, 1,
      "2026-12-22T12:00:00Z")["known"].getBool
    c["models"][0]["pricing"].delete("cached_input")
    check not quoteCatalogCost(c, "openrouter", "vendor/model", 10, 0,
      Observed, cachedInputTokens = 1)["known"].getBool
    c["models"][0]["pricing"] = %*{"status":"unknown", "reason":"snapshot_required"}
    let q = quoteCatalogCost(c, "openrouter", "vendor/model", 1, 1, Observed)
    check not q["known"].getBool
    check q["cost_microusd"].getStr == "unknown"

  test "invalid usage and arithmetic overflow fail closed":
    let c = sampleCatalog()
    for q in [quoteCatalogCost(c, "openrouter", "vendor/model", -1, 0, Observed),
              quoteCatalogCost(c, "openrouter", "vendor/model", 1, 0, Observed, 2),
              quoteCatalogCost(c, "openrouter", "vendor/model", high(int64), 1, Observed)]:
      check not q["known"].getBool
      check q["cost_microusd"].getStr == "unknown"

  test "closed catalogue rejects ambiguous monetary data":
    for invalid in ["negative", "float", "bad_unit", "bad_date", "duplicate", "extra", "secret_url"]:
      let c = sampleCatalog()
      case invalid
      of "negative": c["models"][0]["pricing"]["input"] = %"-1"
      of "float": c["models"][0]["pricing"]["input"] = %0.5
      of "bad_unit": c["models"][0]["pricing"]["unit"] = %"USD/token"
      of "bad_date": c["models"][0]["pricing"]["expires_at"] = %"2026-02-30T00:00:00Z"
      of "duplicate": c["models"].add(c["models"][0].copy())
      of "extra": c["models"][0]["pricing"]["surprise_fee"] = %"5"
      of "secret_url": c["models"][0]["source_url"] = %"https://user:secret@example.com/models"
      else: discard
      expect ValueError: validateProviderCatalog(c)

  test "model context ceiling is explicit and cannot silently use short-context prices":
    let c = sampleCatalog()
    c["models"][0]["pricing"]["max_input_tokens"] = %1000
    check quoteCatalogCost(c, "openrouter", "vendor/model", 1000, 1, Observed)["known"].getBool
    check not quoteCatalogCost(c, "openrouter", "vendor/model", 1001, 1, Observed)["known"].getBool

  test "endpoint canonicalization and linear entry projection stay explicit":
    check canonicalProviderBaseUrl("https://API.EXAMPLE:443/v1/") == "https://api.example/v1"
    check canonicalProviderBaseUrl("http://[::1]:8080/v1/") == "http://[::1]:8080/v1"
    let c = sampleCatalog()
    validateProviderCatalog(c)
    check priceForEntry(c["models"][0], Observed)["status"].getStr == "known"
    check priceForEntry(c["models"][0], Expires)["status"].getStr == "unknown"
