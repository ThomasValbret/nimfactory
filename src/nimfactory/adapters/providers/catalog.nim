## Explicit metadata discovery only: HTTP GET for models and documented prices.
## Never sends an inference, reads credentials from the environment, or saves a cache.
## No redirects are followed; price-page requests never receive API credentials.

import std/[json, strutils, sets, times, uri, httpclient, httpcore,
            htmlparser, xmltree]
import ../../contracts/[provider_catalog, validate]

const
  OllamaPricingSource* = "https://ollama.com/pricing"
  MaxCatalogResponseBytes* = 8 * 1024 * 1024

type
  CatalogHttpResponse* = object
    status*: int
    body*: string
  CatalogHttpGet* = proc(url: string; headers: seq[(string, string)];
                        timeoutMs: int): CatalogHttpResponse {.closure.}

proc malformed(message: string) {.noreturn.} =
  raise newException(ValueError, "provider discovery: " & message)

proc decimalScaled(raw: string; digits: int): int64 =
  ## Exact decimal -> integer. Reject exponents, signs, floats, lost precision.
  if raw.len == 0 or raw.len > 64 or digits < 0 or digits > 12:
    malformed("invalid decimal price")
  let parts = raw.split('.')
  if parts.len > 2 or parts[0].len == 0 or (parts[0].len > 1 and parts[0][0] == '0'):
    malformed("invalid decimal price")
  var fractional = if parts.len == 2: parts[1] else: ""
  if parts.len == 2 and fractional.len == 0: malformed("invalid decimal price")
  for c in parts[0] & fractional:
    if c notin {'0'..'9'}: malformed("invalid decimal price")
  while fractional.len > digits and fractional.endsWith("0"):
    fractional.setLen(fractional.len - 1)
  if fractional.len > digits: malformed("price precision cannot be represented")
  var number = parts[0] & fractional & repeat('0', digits - fractional.len)
  for c in number:
    let d = int64(ord(c) - ord('0'))
    if result > (high(int64) - d) div 10: malformed("price overflow")
    result = result * 10 + d

proc scalarDecimal(value: JsonNode): string =
  if value.isNil: malformed("missing decimal price")
  case value.kind
  of JString: value.getStr
  of JInt:
    if value.getBiggestInt < 0: malformed("negative price")
    $value.getBiggestInt
  else: malformed("price must be an exact decimal string or integer")

proc unknownPrice(reason, source, observed, expires, meth: string): JsonNode =
  %*{"status": "unknown", "reason": reason, "source_url": source,
     "observed_at": observed, "expires_at": expires, "method": meth}

proc knownPrice(input, output: int64; source, observed, expires, meth: string;
                cached = ""): JsonNode =
  result = %*{"status": "known", "currency": "USD", "unit": ProviderPriceUnit,
    "input": $input, "output": $output, "source_url": source,
    "observed_at": observed, "expires_at": expires, "method": meth}
  if cached.len > 0: result["cached_input"] = %cached

proc openRouterPrice(item: JsonNode; source, observed, expires: string): JsonNode =
  result = unknownPrice("price_not_observed", source, observed, expires, "api_json")
  let p = item{"pricing"}
  if p.isNil or p.kind != JObject: return
  try:
    ## USD/token -> microUSD/million tokens is an exact factor of 10^12.
    let input = decimalScaled(scalarDecimal(p{"prompt"}), 12)
    let output = decimalScaled(scalarDecimal(p{"completion"}), 12)
    for key, value in p.pairs:
      if key in ["prompt", "completion", "input_cache_read"]: continue
      if key notin ["request", "image", "audio", "audio_input", "audio_output",
                   "web_search", "internal_reasoning", "input_cache_write"]:
        return unknownPrice("unsupported_pricing_component", source, observed, expires, "api_json")
      if decimalScaled(scalarDecimal(value), 12) != 0:
        return unknownPrice("non_token_or_additional_charge", source, observed, expires, "api_json")
    let cache = if p.hasKey("input_cache_read"):
        $decimalScaled(scalarDecimal(p["input_cache_read"]), 12)
      else: ""
    result = knownPrice(input, output, source, observed, expires, "api_json", cache)
  except CatchableError:
    result = unknownPrice("invalid_or_dynamic_price", source, observed, expires, "api_json")

proc xaiPrice(item: JsonNode; source, observed, expires: string): JsonNode =
  ## Documented unit: USD cents / 100M tokens => microUSD/M = cents * 100.
  result = unknownPrice("price_not_observed", source, observed, expires, "api_json")
  try:
    let input = decimalScaled(scalarDecimal(item{"prompt_text_token_price"}), 2)
    let output = decimalScaled(scalarDecimal(item{"completion_text_token_price"}), 2)
    let cache = if item.hasKey("cached_prompt_text_token_price"):
        $decimalScaled(scalarDecimal(item["cached_prompt_text_token_price"]), 2)
      else: ""
    result = knownPrice(input, output, source, observed, expires, "api_json", cache)
    var variableContext = false
    for key in ["prompt_text_token_price_long_context", "completion_text_token_price_long_context",
                "cached_prompt_text_token_price_long_context"]:
      if item.hasKey(key) and decimalScaled(scalarDecimal(item[key]), 2) > 0:
        variableContext = true
    if variableContext:
      let threshold = item{"long_context_threshold"}
      if threshold.isNil or threshold.kind != JInt or threshold.getBiggestInt <= 0:
        return unknownPrice("context_pricing_threshold_missing", source, observed, expires, "api_json")
      if threshold.getBiggestInt == 1:
        return unknownPrice("context_pricing_standard_range_empty", source, observed, expires, "api_json")
      ## The provider applies long-context prices AT OR ABOVE the threshold.
      result["max_input_tokens"] = %(threshold.getBiggestInt - 1)
  except CatchableError:
    result = unknownPrice("invalid_price", source, observed, expires, "api_json")

proc modelArray(provider: string; payload: JsonNode): JsonNode =
  let fmt = providerDefinition(provider){"models_format"}.getStr
  if payload.isNil: malformed("missing models document")
  case fmt
  of "ollama", "gemini", "fireworks", "xai": result = payload{"models"}
  of "together": result = if payload.kind == JArray: payload else: payload{"data"}
  else: result = payload{"data"}
  if result.isNil or result.kind != JArray: malformed("unexpected models document shape")

proc parseProviderModels*(provider: string; payload: JsonNode;
                          sourceUrl, observedAt, expiresAt: string;
                          baseUrl = ""): JsonNode =
  let p = normalizeProvider(provider)
  let d = providerDefinition(p)
  if d.kind == JNull: malformed("unsupported provider")
  if not validCatalogTimestamp(observedAt) or not validCatalogTimestamp(expiresAt) or expiresAt <= observedAt:
    malformed("invalid observation interval")
  let base = canonicalProviderBaseUrl(if baseUrl.len > 0: baseUrl else: d["base_url"].getStr)
  let rows = modelArray(p, payload)
  if rows.len > ProviderCatalogMaxModels: malformed("model page exceeds limit")
  var seen = initHashSet[string]()
  result = newJArray()
  for item in rows:
    if item.kind != JObject: malformed("invalid model entry")
    var id = case d["models_format"].getStr
      of "ollama": item{"name"}.getStr(item{"model"}.getStr)
      of "gemini", "fireworks": item{"name"}.getStr
      else: item{"id"}.getStr
    if p == "gemini" and id.startsWith("models/"): id = id[7..^1]
    if id.strip().len == 0 or id.len > 1024 or id in seen: malformed("missing or duplicate model identity")
    seen.incl(id)
    var name = item{"displayName"}.getStr(item{"display_name"}.getStr(item{"name"}.getStr(id)))
    if name.strip().len == 0: name = id
    let pricingSource = if d["pricing_url"].getStr.len > 0: d["pricing_url"].getStr else: sourceUrl
    var price = unknownPrice("verified_price_snapshot_required", pricingSource,
      observedAt, expiresAt, d["pricing_method"].getStr)
    if p == "openrouter": price = openRouterPrice(item, sourceUrl, observedAt, expiresAt)
    elif p == "xai": price = xaiPrice(item, sourceUrl, observedAt, expiresAt)
    elif p == "ollama-cloud":
      price = unknownPrice("official_price_page_not_observed", OllamaPricingSource,
        observedAt, expiresAt, "official_html")
    elif d["default_local"].getBool:
      price = unknownPrice("local_cost_not_configured", pricingSource, observedAt, expiresAt, "local_cost_unknown")
    var row = %*{"provider": p, "id": id, "name": name, "base_url": base,
      "source_url": sourceUrl, "observed_at": observedAt, "expires_at": expiresAt,
      "pricing": price}
    for pair in [("context_length", "context_window"), ("context_window", "context_window"),
                 ("inputTokenLimit", "input_token_limit"), ("outputTokenLimit", "output_token_limit")]:
      if item.hasKey(pair[0]) and item[pair[0]].kind == JInt and item[pair[0]].getBiggestInt >= 0:
        row[pair[1]] = %item[pair[0]].getBiggestInt
    if item{"capabilities"} != nil and item["capabilities"].kind == JArray:
      var capabilities = newJArray()
      for capability in item["capabilities"]:
        if capability.kind == JString and capability.getStr.len > 0: capabilities.add(capability)
      row["capabilities"] = capabilities
    result.add(row)

proc normalizedText(node: XmlNode): string =
  node.innerText.splitWhitespace().join(" ")

proc ollamaRateCell(node: XmlNode): string =
  # Missing cells use either a hyphen or an en dash (also HTML-encoded).
  # Only a whole-cell marker is missing. Never rewrite a signed amount.
  let value = normalizedText(node)
  if value == "\u2013": "-" else: value

proc parseOllamaPrices*(html, observedAt, expiresAt: string): JsonNode =
  ## The official /pricing table observed on 2026-12-23. No name/tag inference.
  ## Any header/unit/row/amount drift refuses the page rather than inventing rates.
  if html.len > MaxCatalogResponseBytes: malformed("pricing page exceeds limit")
  if not validCatalogTimestamp(observedAt) or not validCatalogTimestamp(expiresAt) or expiresAt <= observedAt:
    malformed("invalid observation interval")
  let document = parseHtml(html)
  var section: XmlNode = nil
  for candidate in document.findAll("section"):
    if candidate.attr("id") == "model-pricing":
      if not section.isNil: malformed("ambiguous model pricing sections")
      section = candidate
  if section.isNil: malformed("official model pricing section changed")
  var unitObserved = false
  for paragraph in section.findAll("p"):
    if "prices are per million tokens" in normalizedText(paragraph).toLowerAscii(): unitObserved = true
  if not unitObserved:
    malformed("pricing unit not established")
  var selected: XmlNode = nil
  for table in section.findAll("table"):
    let headings = table.findAll("th")
    if headings.len != 4: continue
    var matches = true
    for i, wanted in ["Model", "Input", "Cached input", "Output"]:
      if normalizedText(headings[i]) != wanted: matches = false
    if matches:
      if not selected.isNil: malformed("ambiguous pricing tables")
      selected = table
  if selected.isNil: malformed("official pricing table header changed")
  result = newJObject()
  for row in selected.findAll("tr"):
    let cells = row.findAll("td")
    if cells.len == 0: continue
    if cells.len != 4: malformed("pricing row shape changed")
    let id = normalizedText(cells[0])
    if id.len == 0: malformed("empty pricing model label")
    if id.endsWith(" (Off-Peak)"): continue
    if result.hasKey(id): malformed("ambiguous model pricing")
    let input = ollamaRateCell(cells[1])
    let cached = ollamaRateCell(cells[2])
    let output = ollamaRateCell(cells[3])
    for value in [input, cached, output]:
      if value != "-" and (not value.startsWith("$") or value.len < 2):
        malformed("pricing currency or amount changed")
      if value != "-": discard decimalScaled(value[1..^1], 6)
    if input == "-" or output == "-":
      result[id] = unknownPrice("required_rate_missing", OllamaPricingSource,
        observedAt, expiresAt, "official_html")
    else:
      result[id] = knownPrice(decimalScaled(input[1..^1], 6), decimalScaled(output[1..^1], 6),
        OllamaPricingSource, observedAt, expiresAt, "official_html",
        (if cached == "-": "" else: $decimalScaled(cached[1..^1], 6)))
  if result.len == 0: malformed("empty pricing table")

proc defaultHttpGet(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
  ## Explicit GET only. A 3xx is returned to the caller, never followed.
  let client = newHttpClient(timeout = timeoutMs, maxRedirects = 0,
    maxBodySize = MaxCatalogResponseBytes, userAgent = "nimFactory-provider-catalog/0.1")
  defer: client.close()
  client.headers = newHttpHeaders(headers)
  let response = client.request(url, httpMethod = HttpGet)
  result.status = int(response.code)
  result.body = response.body
  if result.body.len > MaxCatalogResponseBytes: malformed("response exceeds limit")

proc utcNow(): string = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc expiresAfterDay(observed: string): string =
  (parse(observed, "yyyy-MM-dd'T'HH:mm:ss'Z'", utc()) + initDuration(hours = 24)).format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc authHeaders(provider, apiKey: string): seq[(string,string)] =
  result = @[("Accept", "application/json")]
  if provider == "anthropic": result.add(("anthropic-version", "2023-06-01"))
  if apiKey.len == 0: return
  case provider
  of "anthropic": result.add(("x-api-key", apiKey))
  of "gemini": result.add(("x-goog-api-key", apiKey))
  else: result.add(("Authorization", "Bearer " & apiKey))

proc getDocument(get: CatalogHttpGet; url: string; headers: seq[(string,string)];
                 timeoutMs: int; secret: string): tuple[ok: bool; body, error: string] =
  try:
    let response = if get.isNil: defaultHttpGet(url, headers, timeoutMs) else: get(url, headers, timeoutMs)
    if response.status >= 300 and response.status < 400:
      return (false, "", "redirect_refused")
    if response.status != 200: return (false, "", "http_" & $response.status)
    if response.body.len > MaxCatalogResponseBytes: return (false, "", "response_too_large")
    if secret.len > 0 and secret in response.body: return (false, "", "credential_echo_refused")
    (true, response.body, "")
  except CatchableError:
    ## Do not surface transport exceptions or response bodies: they may echo a key.
    (false, "", "transport_error")

proc pageUrl(base, pagination, cursor: string; offset: int): string =
  let prefix = base & (if '?' in base: "&" else: "?")
  case pagination
  of "after": prefix & "limit=1000" & (if cursor.len > 0: "&after=" & encodeUrl(cursor) else: "")
  of "after_id": prefix & "limit=1000" & (if cursor.len > 0: "&after_id=" & encodeUrl(cursor) else: "")
  of "pageToken": prefix & "pageSize=200" & (if cursor.len > 0: "&pageToken=" & encodeUrl(cursor) else: "")
  of "offset": prefix & "limit=1000&offset=" & $offset
  else: base

proc containsCredential(node: JsonNode; secret: string): bool =
  ## Inspect decoded JSON too: a provider can echo a key using Unicode escapes.
  if node.isNil or secret.len == 0: return false
  case node.kind
  of JString:
    result = secret in node.getStr
  of JObject:
    for key, value in node:
      if secret in key or containsCredential(value, secret): return true
  of JArray:
    for value in node:
      if containsCredential(value, secret): return true
  else: discard

proc discoverProviderModels*(provider: string; baseUrl = ""; apiKey = "";
                             observedAt = ""; expiresAt = ""; timeoutMs = 10_000;
                             maxPages = 20; maxModels = ProviderCatalogMaxModels;
                             includePrices = true; fetch: CatalogHttpGet = nil): JsonNode =
  let p = normalizeProvider(provider)
  let d = providerDefinition(p)
  if d.kind == JNull: malformed("unsupported provider")
  let observed = if observedAt.len > 0: observedAt else: utcNow()
  if not validCatalogTimestamp(observed): malformed("invalid observation timestamp")
  let expires = if expiresAt.len > 0: expiresAt else: expiresAfterDay(observed)
  if not validCatalogTimestamp(expires) or expires <= observed: malformed("invalid expiry timestamp")
  if timeoutMs < 1 or timeoutMs > 120_000 or maxPages < 1 or maxPages > 100 or
     maxModels < 1 or maxModels > ProviderCatalogMaxModels: malformed("invalid discovery limits")
  result = %*{"schema": ProviderCatalogSchema, "generated_at": observed, "models": [], "discovery": []}
  var meta = %*{"provider": p, "status": "failed", "models_status": "not_started",
    "pricing_status": "unknown", "pricing_method": d["pricing_method"],
    "pricing_source_url": d["pricing_url"], "model_source_url": "",
    "pages": 0, "truncated": false, "error_codes": [], "model_count": 0, "price_count": 0}
  result["discovery"].add(meta)
  var base: string
  try:
    base = canonicalProviderBaseUrl(if baseUrl.len > 0: baseUrl else: d["base_url"].getStr)
  except CatchableError:
    meta["models_status"] = %"endpoint_not_configured"
    meta["error_codes"].add(%"invalid_base_url")
    return
  for ch in apiKey:
    if ord(ch) < 32 or ord(ch) == 127:
      meta["models_status"] = %"invalid_authentication"
      meta["error_codes"].add(%"invalid_api_key")
      return
  if apiKey.len == 0 and d["models_auth_required"].getBool:
    meta["models_status"] = %"authentication_required"
    meta["error_codes"].add(%"api_key_required")
    return
  let modelsBase = if d["models_base_url"].getStr.len > 0 and base == d["base_url"].getStr:
      d["models_base_url"].getStr
    else: base
  let source = modelsBase & d["models_path"].getStr
  meta["model_source_url"] = %source
  let pagination = d["models_pagination"].getStr
  let headers = authHeaders(p, apiKey)
  var cursor = ""
  var offset = 0
  var seenCursors = initHashSet[string]()
  var seenModels = initHashSet[string]()
  var complete = false
  for page in 0..<maxPages:
    let fetched = getDocument(fetch, pageUrl(source, pagination, cursor, offset), headers, timeoutMs, apiKey)
    if not fetched.ok:
      meta["models_status"] = %(if fetched.error.startsWith("http_"): "http_error" else: fetched.error)
      meta["error_codes"].add(%fetched.error)
      break
    var body: JsonNode
    var rows: JsonNode
    try:
      body = parseJsonStrict(fetched.body)
      if containsCredential(body, apiKey):
        meta["models_status"] = %"credential_echo_refused"
        meta["error_codes"].add(%"credential_echo_refused")
        break
      rows = parseProviderModels(p, body, source, observed, expires, base)
    except CatchableError:
      meta["models_status"] = %"invalid_response"
      meta["error_codes"].add(%"invalid_models_document")
      break
    meta["pages"] = %(page + 1)
    var duplicate = false
    for entry in rows:
      let id = entry["id"].getStr
      if id in seenModels:
        duplicate = true
        continue
      if result["models"].len >= maxModels:
        meta["truncated"] = %true
        break
      seenModels.incl(id)
      result["models"].add(entry)
    if duplicate:
      meta["models_status"] = %"inconsistent_pagination"
      meta["error_codes"].add(%"duplicate_model_identity")
      break
    if meta["truncated"].getBool:
      meta["models_status"] = %"limit_reached"
      meta["error_codes"].add(%"model_limit_reached")
      break
    var more = false
    var nextCursor = ""
    case pagination
    of "after", "after_id":
      if body.hasKey("has_more") and body["has_more"].kind != JBool:
        meta["models_status"] = %"invalid_response"
        meta["error_codes"].add(%"invalid_pagination")
        break
      more = body{"has_more"}.getBool
      if more: nextCursor = body{"last_id"}.getStr
    of "pageToken":
      if body.hasKey("nextPageToken") and body["nextPageToken"].kind != JString:
        meta["models_status"] = %"invalid_response"
        meta["error_codes"].add(%"invalid_pagination")
        break
      nextCursor = body{"nextPageToken"}.getStr
      more = nextCursor.len > 0
    of "offset":
      if body.hasKey("has_more") and body["has_more"].kind != JBool:
        meta["models_status"] = %"invalid_response"
        meta["error_codes"].add(%"invalid_pagination")
        break
      more = rows.len >= 1000 or body{"has_more"}.getBool
      if more: nextCursor = $(offset + rows.len)
    else: discard
    if not more:
      complete = true
      meta["models_status"] = %"complete"
      break
    if nextCursor.len == 0 or nextCursor in seenCursors or rows.len == 0:
      meta["models_status"] = %"inconsistent_pagination"
      meta["error_codes"].add(%"pagination_did_not_advance")
      break
    seenCursors.incl(nextCursor)
    cursor = nextCursor
    offset += rows.len
    if page + 1 == maxPages:
      meta["truncated"] = %true
      meta["models_status"] = %"limit_reached"
      meta["error_codes"].add(%"page_limit_reached")
  meta["model_count"] = %result["models"].len
  if includePrices and complete and p == "ollama-cloud":
    if base != canonicalProviderBaseUrl(d["base_url"].getStr):
      meta["error_codes"].add(%"official_price_endpoint_mismatch")
    else:
      ## A fresh request with PUBLIC headers, never model-request authorization.
      let fetched = getDocument(fetch, OllamaPricingSource, @[("Accept", "text/html")], timeoutMs, apiKey)
      if fetched.ok:
        try:
          let prices = parseOllamaPrices(fetched.body, observed, expires)
          for entry in result["models"]:
            let id = entry["id"].getStr
            if prices.hasKey(id): entry["pricing"] = prices[id]
            else: entry["pricing"] = unknownPrice("exact_model_tariff_not_found", OllamaPricingSource,
              observed, expires, "official_html")
          meta["source_document_status"] = %"parsed"
        except CatchableError:
          meta["source_document_status"] = %"format_changed"
          meta["error_codes"].add(%"invalid_official_price_page")
      else:
        meta["source_document_status"] = %fetched.error
        meta["error_codes"].add(%("pricing_" & fetched.error))
  var knownCount = 0
  for entry in result["models"]:
    if entry["pricing"]["status"].getStr == "known": inc knownCount
  meta["price_count"] = %knownCount
  meta["pricing_status"] = %(if knownCount == result["models"].len and knownCount > 0: "complete"
                            elif knownCount > 0: "partial" else: "unknown")
  meta["status"] = %(if complete and meta["pricing_status"].getStr == "complete": "complete"
                     elif result["models"].len > 0 or complete: "partial" else: "failed")
  validateProviderCatalog(result)
