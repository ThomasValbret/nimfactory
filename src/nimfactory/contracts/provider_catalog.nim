## Pure provider identities, catalogue validation and integer cost quotations.
## std/* only. No environment, clock, file, HTTP or SDK access.
## A catalogue describes an observation, never a promise that a model is usable.

import std/[json, strutils, sets, uri]

const
  ProviderCatalogSchema* = "nimfactory.provider-catalog/0.1"
  ProviderPriceUnit* = "microusd_per_million_tokens"
  ProviderCatalogMaxModels* = 20_000
  ProviderIds* = ["openai", "anthropic", "gemini", "ollama", "ollama-cloud",
    "lmstudio", "llamacpp", "openrouter", "groq", "mistral", "deepseek",
    "together", "fireworks", "xai", "openai-compatible"]

proc normalizeProvider*(raw: string): string =
  result = raw.strip().toLowerAscii().replace('_', '-')
  case result
  of "google", "google-ai", "google-gemini": result = "gemini"
  of "lm-studio": result = "lmstudio"
  of "llama.cpp", "llama-cpp": result = "llamacpp"
  of "grok", "x-ai", "x.ai": result = "xai"
  of "together-ai", "together.ai": result = "together"
  of "custom-openai", "openai-compat": result = "openai-compatible"
  else: discard

proc definition(id, label, protocol, baseUrl, keyEnv, baseEnv, modelEnv,
                modelsPath, modelsFormat, pagination, pricingMethod, pricingUrl: string;
                defaultLocal = false; authRequired = true;
                jsonMode = "model_dependent"; modelsBaseUrl = "";
                pricingNote = ""; defaultModel = ""): JsonNode =
  let aliases = case id
    of "gemini": %*["GOOGLE_API_KEY"]
    of "ollama-cloud": %*["OLLAMA_CLOUD_API_KEY"]
    else: newJArray()
  %*{"id": id, "label": label, "protocol": protocol, "base_url": baseUrl,
     "key_env": keyEnv, "api_key_env": keyEnv, "key_env_aliases": aliases,
     "base_url_env": baseEnv, "model_env": modelEnv, "default_model": defaultModel,
     "default_model_origin": (if defaultModel.len > 0: "legacy_compatibility" else: "explicit_configuration_required"),
     "default_local": defaultLocal, "models_path": modelsPath,
     "models_base_url": modelsBaseUrl, "models_format": modelsFormat,
     "models_pagination": pagination, "models_auth_required": authRequired,
     "pricing_method": pricingMethod, "pricing_url": pricingUrl,
     "pricing_note": pricingNote, "json_mode": jsonMode,
     "streaming": "model_dependent",
     "models": {"path": modelsPath, "base_url": modelsBaseUrl,
       "format": modelsFormat, "pagination": pagination, "auth_required": authRequired},
     "pricing": {"method": pricingMethod, "url": pricingUrl, "note": pricingNote},
     "capabilities": {"json_mode": jsonMode, "streaming": "model_dependent"}}

proc providerDefinitions*(): JsonNode =
  ## Fresh JSON values: callers cannot mutate a process-global registry.
  result = newJArray()
  result.add definition("openai", "OpenAI", "openai", "https://api.openai.com/v1",
    "OPENAI_API_KEY", "OPENAI_BASE_URL", "OPENAI_MODEL", "/models", "openai", "after",
    "official_page_snapshot", "https://openai.com/api/pricing/", defaultModel = "gpt-4o-mini")
  result.add definition("anthropic", "Anthropic", "anthropic", "https://api.anthropic.com/v1",
    "ANTHROPIC_API_KEY", "ANTHROPIC_BASE_URL", "ANTHROPIC_MODEL", "/models", "anthropic", "after_id",
    "official_page_snapshot", "https://platform.claude.com/docs/en/about-claude/pricing", defaultModel = "claude-3-5-haiku-latest")
  result.add definition("gemini", "Google Gemini", "gemini", "https://generativelanguage.googleapis.com/v1beta",
    "GEMINI_API_KEY", "GEMINI_BASE_URL", "GEMINI_MODEL", "/models", "gemini", "pageToken",
    "official_page_snapshot", "https://ai.google.dev/gemini-api/docs/pricing", defaultModel = "gemini-3.8-flash")
  result.add definition("ollama", "Ollama local", "ollama", "http://localhost:11434",
    "OLLAMA_API_KEY", "OLLAMA_HOST", "OLLAMA_MODEL", "/api/tags", "ollama", "none",
    "local_cost_unknown", "https://ollama.com/pricing", true, false,
    pricingNote = "Local execution is not a monetary zero claim; cloud forwarding may exist.", defaultModel = "llama3.2")
  result.add definition("ollama-cloud", "Ollama Cloud", "ollama", "https://ollama.com",
    "OLLAMA_API_KEY", "OLLAMA_CLOUD_BASE_URL", "OLLAMA_CLOUD_MODEL", "/api/tags", "ollama", "none",
    "official_html", "https://ollama.com/pricing", authRequired = false,
    jsonMode = "unsupported", pricingNote = "Regular pay-as-you-go prices; Off-Peak discounts are not assumed.")
  result.add definition("lmstudio", "LM Studio", "openai", "http://localhost:1234/v1",
    "LMSTUDIO_API_KEY", "LMSTUDIO_HOST", "LMSTUDIO_MODEL", "/models", "openai", "none",
    "local_cost_unknown", "https://lmstudio.ai/", true, false, defaultModel = "local-model")
  result.add definition("llamacpp", "llama.cpp", "openai", "http://localhost:8080/v1",
    "LLAMACPP_API_KEY", "LLAMACPP_HOST", "LLAMACPP_MODEL", "/models", "openai", "none",
    "local_cost_unknown", "https://github.com/ggml-org/llama.cpp", true, false, defaultModel = "local-model")
  result.add definition("openrouter", "OpenRouter", "openai", "https://openrouter.ai/api/v1",
    "OPENROUTER_API_KEY", "OPENROUTER_BASE_URL", "OPENROUTER_MODEL", "/models", "openrouter", "offset",
    "api_json", "https://openrouter.ai/api/v1/models", authRequired = false)
  result.add definition("groq", "Groq", "openai", "https://api.groq.com/openai/v1",
    "GROQ_API_KEY", "GROQ_BASE_URL", "GROQ_MODEL", "/models", "openai", "none",
    "official_page_snapshot", "https://groq.com/pricing")
  result.add definition("mistral", "Mistral AI", "openai", "https://api.mistral.ai/v1",
    "MISTRAL_API_KEY", "MISTRAL_BASE_URL", "MISTRAL_MODEL", "/models", "openai", "none",
    "official_page_snapshot", "https://mistral.ai/pricing",
    pricingNote = "Admin usage pricing requires a separate AdminApiKey and metric/tier mapping; it is not queried with an inference key.")
  result.add definition("deepseek", "DeepSeek", "openai", "https://api.deepseek.com",
    "DEEPSEEK_API_KEY", "DEEPSEEK_BASE_URL", "DEEPSEEK_MODEL", "/models", "openai", "none",
    "official_page_snapshot", "https://api-docs.deepseek.com/quick_start/pricing")
  result.add definition("together", "Together AI", "openai", "https://api.together.ai/v1",
    "TOGETHER_API_KEY", "TOGETHER_BASE_URL", "TOGETHER_MODEL", "/models", "together", "none",
    "official_page_snapshot", "https://docs.together.ai/docs/serverless/models",
    pricingNote = "Endpoint/region and billing unit must match the verified snapshot.")
  result.add definition("fireworks", "Fireworks AI", "openai", "https://api.fireworks.ai/inference/v1",
    "FIREWORKS_API_KEY", "FIREWORKS_BASE_URL", "FIREWORKS_MODEL", "/accounts/fireworks/models", "fireworks", "pageToken",
    "official_page_snapshot", "https://fireworks.ai/pricing",
    modelsBaseUrl = "https://api.fireworks.ai/v1",
    pricingNote = "Public account catalogue. SKU pricing, when present, needs the exact service tier/region before a monetary quote.")
  result.add definition("xai", "xAI", "openai", "https://api.grok.com/v1",
    "XAI_API_KEY", "XAI_BASE_URL", "XAI_MODEL", "/language-models", "xai", "none",
    "api_json", "https://api.grok.com/v1/language-models")
  result.add definition("openai-compatible", "Configured OpenAI-compatible endpoint", "openai", "",
    "OPENAI_COMPATIBLE_API_KEY", "OPENAI_COMPATIBLE_BASE_URL", "OPENAI_COMPATIBLE_MODEL",
    "/models", "openai", "none", "verified_snapshot", "", authRequired = false)

proc providerDefinition*(id: string): JsonNode =
  let canonical = normalizeProvider(id)
  for item in providerDefinitions():
    if item["id"].getStr == canonical: return item
  newJNull()

proc providerSupported*(id: string): bool =
  normalizeProvider(id) in ProviderIds

proc invalid(message: string) {.noreturn.} =
  raise newException(ValueError, "provider catalogue: " & message)

proc canonicalProviderBaseUrl*(raw: string): string =
  ## Endpoint identity: no credentials, query, fragment, or ambiguous HTTP host.
  let u = parseUri(raw.strip())
  let scheme = u.scheme.toLowerAscii()
  let host = u.hostname.toLowerAscii()
  if scheme notin ["http", "https"] or host.len == 0 or
     u.username.len > 0 or u.password.len > 0 or u.query.len > 0 or u.anchor.len > 0:
    invalid("invalid base_url")
  if scheme == "http" and host notin ["localhost", "127.0.0.1", "::1", "[::1]"]:
    invalid("non-loopback base_url requires HTTPS")
  if '\\' in raw or '\r' in raw or '\n' in raw or '\0' in raw:
    invalid("invalid URL characters")
  for ch in raw.strip():
    if ord(ch) <= 32 or ord(ch) == 127: invalid("invalid URL characters")
  var port = ""
  if u.port.len > 0:
    for c in u.port:
      if c notin {'0'..'9'}: invalid("invalid URL port")
    let n = try: parseInt(u.port) except ValueError: 0
    if n < 1 or n > 65535: invalid("invalid URL port")
    if not ((scheme == "https" and n == 443) or (scheme == "http" and n == 80)):
      port = ":" & $n
  var path = u.path
  while path.endsWith("/"): path.setLen(path.len - 1)
  let authorityHost = if ':' in host and not host.startsWith("["): "[" & host & "]" else: host
  result = scheme & "://" & authorityHost & port & path

proc validCatalogTimestamp*(value: string): bool =
  ## UTC seconds only; explicit caller time keeps this contract deterministic.
  if value.len != 20 or value[4] != '-' or value[7] != '-' or value[10] != 'T' or
     value[13] != ':' or value[16] != ':' or value[19] != 'Z': return false
  for i, c in value:
    if i notin [4, 7, 10, 13, 16, 19] and c notin {'0'..'9'}: return false
  let y = parseInt(value[0..3])
  let m = parseInt(value[5..6])
  let d = parseInt(value[8..9])
  if y < 1970 or m < 1 or m > 12: return false
  let days = [31, (if y mod 4 == 0 and (y mod 100 != 0 or y mod 400 == 0): 29 else: 28),
              31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  d >= 1 and d <= days[m-1] and parseInt(value[11..12]) <= 23 and
    parseInt(value[14..15]) <= 59 and parseInt(value[17..18]) <= 59

proc requireObject(node: JsonNode; where: string) =
  if node.isNil or node.kind != JObject: invalid(where & " must be an object")

proc rejectUnknown(node: JsonNode; allowed: openArray[string]; where: string) =
  requireObject(node, where)
  for key in node.keys:
    if key notin allowed: invalid("unknown field in " & where)

proc requireString(node: JsonNode; field: string; allowEmpty = false): string =
  let value = node{field}
  if value.isNil or value.kind != JString: invalid("string required: " & field)
  result = value.getStr
  if (not allowEmpty and result.strip().len == 0) or result.len > 4096:
    invalid("invalid string: " & field)
  for ch in result:
    if ord(ch) < 32 or ord(ch) == 127: invalid("control character in " & field)

proc requireTimestamp(node: JsonNode; field: string): string =
  result = requireString(node, field)
  if not validCatalogTimestamp(result): invalid("invalid UTC timestamp: " & field)

proc validateSourceUrl(raw: string) =
  let u = parseUri(raw)
  if u.scheme notin ["https", "http"] or u.hostname.len == 0 or
     u.username.len > 0 or u.password.len > 0 or u.anchor.len > 0 or
     '\\' in raw or '\r' in raw or '\n' in raw:
    invalid("invalid source_url")
  for ch in raw:
    if ord(ch) <= 32 or ord(ch) == 127: invalid("invalid source_url")
  if u.scheme == "http" and u.hostname notin ["localhost", "127.0.0.1", "::1", "[::1]"]:
    invalid("non-loopback source_url requires HTTPS")
  for pair in u.query.split('&'):
    let name = pair.split('=')[0].toLowerAscii()
    if name in ["key", "api_key", "apikey", "access_token", "token", "authorization"]:
      invalid("credentials are forbidden in source_url")

proc unsignedAmount(value: JsonNode): int64 =
  if value.isNil or value.kind != JString: invalid("amount must be an integer string")
  let s = value.getStr
  if s.len == 0 or (s.len > 1 and s[0] == '0'): invalid("noncanonical amount")
  for c in s:
    if c notin {'0'..'9'}: invalid("invalid nonnegative amount")
  try: result = parseBiggestInt(s)
  except ValueError: invalid("amount overflow")
  if result < 0: invalid("negative amount")

proc validatePrice(price: JsonNode) =
  rejectUnknown(price, ["status", "currency", "unit", "input", "output", "cached_input",
    "source_url", "observed_at", "expires_at", "method", "reason", "max_input_tokens",
    "verification_ref"], "pricing")
  let status = requireString(price, "status")
  if status notin ["known", "unknown"]: invalid("invalid pricing status")
  if price.hasKey("reason"): discard requireString(price, "reason", true)
  if status == "unknown":
    discard requireString(price, "reason")
    for key in ["input", "output", "cached_input"]:
      if price.hasKey(key): invalid("unknown price cannot contain usable rates")
    for key in ["observed_at", "expires_at"]:
      if price.hasKey(key): discard requireTimestamp(price, key)
    if price.hasKey("source_url"): validateSourceUrl(requireString(price, "source_url"))
    if price.hasKey("currency") and requireString(price, "currency") != "USD": invalid("unsupported currency")
    if price.hasKey("unit") and requireString(price, "unit") != ProviderPriceUnit: invalid("unsupported price unit")
    if price.hasKey("method"): discard requireString(price, "method")
    if price.hasKey("verification_ref"): discard requireString(price, "verification_ref")
    return
  if requireString(price, "currency") != "USD" or
     requireString(price, "unit") != ProviderPriceUnit: invalid("unsupported monetary unit")
  discard unsignedAmount(price{"input"})
  discard unsignedAmount(price{"output"})
  if price.hasKey("cached_input"): discard unsignedAmount(price["cached_input"])
  validateSourceUrl(requireString(price, "source_url"))
  let observed = requireTimestamp(price, "observed_at")
  if requireTimestamp(price, "expires_at") <= observed: invalid("nonpositive price validity")
  if requireString(price, "method") notin ["api_json", "official_html", "verified_snapshot"]:
    invalid("unverified price method")
  if price.hasKey("verification_ref"): discard requireString(price, "verification_ref")
  if price.hasKey("max_input_tokens") and
      (price["max_input_tokens"].kind != JInt or price["max_input_tokens"].getBiggestInt <= 0):
    invalid("invalid context price ceiling")

proc validateProviderCatalog*(catalog: JsonNode) =
  rejectUnknown(catalog, ["schema", "generated_at", "models", "discovery"], "catalogue")
  if requireString(catalog, "schema") != ProviderCatalogSchema: invalid("unsupported schema")
  discard requireTimestamp(catalog, "generated_at")
  let models = catalog{"models"}
  if models.isNil or models.kind != JArray or models.len > ProviderCatalogMaxModels:
    invalid("invalid models array")
  var seen = initHashSet[string]()
  for model in models:
    rejectUnknown(model, ["provider", "id", "name", "base_url", "source_url", "observed_at",
      "expires_at", "pricing", "context_window", "input_token_limit", "output_token_limit", "capabilities"], "model")
    let provider = requireString(model, "provider")
    if normalizeProvider(provider) != provider or provider notin ProviderIds:
      invalid("unknown or noncanonical provider")
    let id = requireString(model, "id")
    discard requireString(model, "name")
    let base = canonicalProviderBaseUrl(requireString(model, "base_url"))
    if base != model["base_url"].getStr: invalid("noncanonical base_url")
    let identity = provider & "\x1f" & base & "\x1f" & id
    if identity in seen: invalid("duplicate model identity")
    seen.incl(identity)
    validateSourceUrl(requireString(model, "source_url"))
    let observed = requireTimestamp(model, "observed_at")
    if requireTimestamp(model, "expires_at") <= observed: invalid("nonpositive model validity")
    for field in ["context_window", "input_token_limit", "output_token_limit"]:
      if model.hasKey(field) and (model[field].kind != JInt or model[field].getBiggestInt < 0):
        invalid("invalid token limit")
    if model.hasKey("capabilities"):
      if model["capabilities"].kind != JArray: invalid("invalid capabilities")
      for capability in model["capabilities"]:
        if capability.kind != JString or capability.getStr.len == 0:
          invalid("invalid capability")
    validatePrice(model{"pricing"})
  if catalog.hasKey("discovery"):
    let rows = catalog["discovery"]
    if rows.kind != JArray: invalid("invalid discovery metadata")
    for row in rows:
      rejectUnknown(row, ["provider", "status", "models_status", "pricing_status", "pricing_method",
        "model_source_url", "pricing_source_url", "pages", "truncated", "error_codes",
        "model_count", "price_count", "source_document_status"], "discovery")
      for key in ["provider", "status", "models_status", "pricing_status", "pricing_method"]:
        discard requireString(row, key)
      if row["provider"].getStr notin ProviderIds: invalid("unknown discovery provider")
      if row["status"].getStr notin ["complete", "partial", "failed"]: invalid("invalid discovery status")
      if row.hasKey("source_document_status"): discard requireString(row, "source_document_status")
      for key in ["model_source_url", "pricing_source_url"]:
        if row.hasKey(key) and row[key].getStr.len > 0: validateSourceUrl(requireString(row, key))
      for key in ["pages", "model_count", "price_count"]:
        if row.hasKey(key) and (row[key].kind != JInt or row[key].getBiggestInt < 0):
          invalid("invalid discovery count")
      if row.hasKey("truncated") and row["truncated"].kind != JBool: invalid("invalid truncated flag")
      if row.hasKey("error_codes"):
        if row["error_codes"].kind != JArray: invalid("invalid errors")
        for error in row["error_codes"]:
          if error.kind != JString: invalid("invalid error code")

proc unknownPrice(reason: string): JsonNode =
  %*{"status": "unknown", "reason": reason}

proc priceForEntry*(entry: JsonNode; atUtc: string): JsonNode =
  ## Projection for an entry in an ALREADY VALIDATED catalogue. Validate once,
  ## then call this in a linear traversal instead of revalidating N times.
  if not validCatalogTimestamp(atUtc): return unknownPrice("invalid_quote_time")
  if entry.isNil or entry.kind != JObject: return unknownPrice("invalid_entry")
  if entry{"observed_at"}.getStr > atUtc: return unknownPrice("model_not_yet_observed")
  if entry{"expires_at"}.getStr <= atUtc: return unknownPrice("model_observation_expired")
  let price = entry{"pricing"}
  if price.isNil or price.kind != JObject: return unknownPrice("price_not_observed")
  if price{"status"}.getStr != "known": return price.copy()
  if price{"observed_at"}.getStr > atUtc: return unknownPrice("price_not_yet_observed")
  if price{"expires_at"}.getStr <= atUtc: return unknownPrice("price_expired")
  price.copy()

proc priceForModel*(catalog: JsonNode; provider, model, atUtc: string;
                    baseUrl = ""): JsonNode =
  ## An exact provider/model/endpoint observation is necessary; no prefix match.
  try: validateProviderCatalog(catalog)
  except CatchableError: return unknownPrice("invalid_catalogue")
  if not validCatalogTimestamp(atUtc): return unknownPrice("invalid_quote_time")
  if catalog["generated_at"].getStr > atUtc: return unknownPrice("catalogue_not_yet_observed")
  let p = normalizeProvider(provider)
  var endpoint = ""
  if baseUrl.len > 0:
    try: endpoint = canonicalProviderBaseUrl(baseUrl)
    except CatchableError: return unknownPrice("invalid_endpoint")
  var found: JsonNode = nil
  var identityPresent = false
  for entry in catalog["models"]:
    if entry["provider"].getStr != p or entry["id"].getStr != model: continue
    identityPresent = true
    if endpoint.len > 0 and entry["base_url"].getStr != endpoint: continue
    if not found.isNil: return unknownPrice("ambiguous_endpoint")
    found = entry
  if found.isNil:
    return unknownPrice(if identityPresent: "endpoint_mismatch" else: "model_not_observed")
  priceForEntry(found, atUtc)

proc unknownQuote(reason: string): JsonNode =
  %*{"known": false, "cost_microusd": "unknown", "accounting_kind": "unknown", "reason": reason}

proc quoteCatalogCost*(catalog: JsonNode; provider, model: string;
                       inputTokens, outputTokens: int64; atUtc: string;
                       cachedInputTokens: int64 = 0; baseUrl = ""): JsonNode =
  ## inputTokens includes cachedInputTokens. No floating-point money.
  if inputTokens < 0 or outputTokens < 0 or cachedInputTokens < 0 or cachedInputTokens > inputTokens:
    return unknownQuote("invalid_usage")
  let price = priceForModel(catalog, provider, model, atUtc, baseUrl)
  if price["status"].getStr != "known": return unknownQuote(price["reason"].getStr)
  if price.hasKey("max_input_tokens") and inputTokens > price["max_input_tokens"].getBiggestInt:
    return unknownQuote("context_price_not_known")
  if cachedInputTokens > 0 and not price.hasKey("cached_input"):
    return unknownQuote("cached_input_price_not_known")
  let inRate = unsignedAmount(price["input"])
  let outRate = unsignedAmount(price["output"])
  let cacheRate = if price.hasKey("cached_input"): unsignedAmount(price["cached_input"]) else: 0'i64
  var total = 0'i64
  for item in [(inputTokens - cachedInputTokens, inRate), (outputTokens, outRate), (cachedInputTokens, cacheRate)]:
    let (tokens, rate) = item
    if rate > 0 and tokens > high(int64) div rate: return unknownQuote("cost_overflow")
    let part = tokens * rate
    if part > high(int64) - total: return unknownQuote("cost_overflow")
    total += part
  let cost = total div 1_000_000 + (if total mod 1_000_000 > 0: 1'i64 else: 0'i64)
  %*{"known": true, "cost_microusd": $cost, "accounting_kind": "estimated",
     "reason": "catalogue_price_estimate", "source_url": price["source_url"],
     "observed_at": price["observed_at"], "expires_at": price["expires_at"]}
