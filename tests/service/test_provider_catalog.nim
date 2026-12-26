import std/[json, strutils, unittest]
import nimfactory/contracts/provider_catalog
import nimfactory/adapters/providers/catalog

const Observed = "2026-12-23T12:00:00Z"
const Expires = "2026-12-24T12:00:00Z"
let htmlFixture = readFile("tests/fixtures/provider_catalog/ollama_pricing.html")

proc header(headers: seq[(string, string)]; name: string): string =
  for item in headers:
    if item[0].toLowerAscii == name.toLowerAscii: return item[1]

suite "Provider catalogue discovery without inference":
  test "OpenRouter exact decimal prices and unsupported charges":
    let rows = parseProviderModels("openrouter", %*{"data":[
      {"id":"vendor/known", "name":"Known", "pricing":{"prompt":"0.0000005", "completion":"0.0000015", "input_cache_read":"0.0000001", "request":"0"}},
      {"id":"vendor/dynamic", "pricing":{"prompt":"-1", "completion":"-1"}},
      {"id":"vendor/request-fee", "pricing":{"prompt":"0", "completion":"0", "request":"0.01"}}
    ]}, "https://openrouter.ai/api/v1/models", Observed, Expires)
    check rows[0]["pricing"]["input"].getStr == "500000"
    check rows[0]["pricing"]["output"].getStr == "1500000"
    check rows[1]["pricing"]["status"].getStr == "unknown"
    check rows[2]["pricing"]["status"].getStr == "unknown"
    expect ValueError:
      discard parseProviderModels("openai", %*{"models":[]},
        "https://api.openai.com/v1/models", Observed, Expires)

  test "Ollama HTML uses exact labels, regular tariffs, explicit units and missing values":
    let prices = parseOllamaPrices(htmlFixture, Observed, Expires)
    check prices["audit-model:large"]["input"].getStr == "1250000"
    check prices["audit-model:large"]["cached_input"].getStr == "500000"
    check prices["audit-model:large"]["output"].getStr == "2500000"
    check not prices.hasKey("audit-model")
    check not prices.hasKey("audit-model:large (Off-Peak)")
    check prices["audit-unknown-output"]["status"].getStr == "unknown"
    check not prices["audit-no-cache"].hasKey("cached_input")
    for changed in [htmlFixture.replace("per million tokens", "per token"),
                    htmlFixture.replace("<th>Output</th>", "<th>Other</th>"),
                    htmlFixture.replace("$1.25", "$1e2")]:
      expect ValueError: discard parseOllamaPrices(changed, Observed, Expires)

  test "a missing Ollama rate on another row cannot erase an exact tariff":
    # A standalone en dash is also used for unavailable cells in the pricing table.
    for dash in ["\u2013", "&ndash;", "&#8211;"]:
      let html = htmlFixture.replace("<td>-</td>", "<td>" & dash & "</td>")
      let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)];
                                      timeoutMs: int): CatalogHttpResponse =
        if url.endsWith("/api/tags"):
          return CatalogHttpResponse(status: 200, body: $(%*{"models": [
            {"name": "audit-model:large"}, {"name": "audit-unknown-output"},
            {"name": "audit-no-cache"}]}))
        CatalogHttpResponse(status: 200, body: html)
      let catalog = discoverProviderModels("ollama-cloud", observedAt=Observed,
        expiresAt=Expires, fetch=fetch)
      let info = catalog["discovery"][0]
      check info{"source_document_status"}.getStr == "parsed"
      check info["price_count"].getInt == 2
      check info["pricing_status"].getStr == "partial"
      let target = catalog["models"][0]["pricing"]
      check target{"input"}.getStr == "1250000"
      check target{"cached_input"}.getStr == "500000"
      check target{"output"}.getStr == "2500000"
      check catalog["models"][1]["pricing"]{"reason"}.getStr == "required_rate_missing"
      check not catalog["models"][2]["pricing"].hasKey("cached_input")
      check not quoteCatalogCost(catalog, "ollama-cloud", "audit-unknown-output",
        100, 25, Observed)["known"].getBool
    for bad in ["", "\u20130.12", "$\u20130.12", "N/A", "0.12", "minus"]:
      expect ValueError:
        discard parseOllamaPrices(htmlFixture.replace("<td>-</td>", "<td>" & bad & "</td>"),
          Observed, Expires)

  test "Ollama Cloud refresh consults official price page without forwarding authorization":
    var urls: seq[string] = @[]
    var modelAuthorization = ""
    var pricingAuthorization = ""
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      urls.add(url)
      if url == "https://ollama.com/api/tags":
        modelAuthorization = header(headers, "authorization")
        return CatalogHttpResponse(status:200, body: $(%*{"models":[{"name":"audit-model:large"},{"name":"audit-unknown-output"}]}))
      if url == "https://ollama.com/pricing":
        pricingAuthorization = header(headers, "authorization")
        return CatalogHttpResponse(status:200, body:htmlFixture)
      raise newException(IOError, "unexpected endpoint")
    let c = discoverProviderModels("ollama-cloud", apiKey="test-discovery-secret",
      observedAt=Observed, expiresAt=Expires, fetch=fetch)
    validateProviderCatalog(c)
    check urls == @["https://ollama.com/api/tags", "https://ollama.com/pricing"]
    check modelAuthorization == "Bearer test-discovery-secret"
    check pricingAuthorization == ""
    check c["models"][0]["pricing"]["status"].getStr == "known"
    check c["models"][1]["pricing"]["status"].getStr == "unknown"
    check c["discovery"][0]["status"].getStr == "partial"
    check "test-discovery-secret" notin $c

  test "Gemini pagination preserves key header and never puts credentials in URLs":
    var requests: seq[string] = @[]
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      requests.add(url)
      check header(headers, "x-goog-api-key") == "test-gemini-secret"
      check "test-gemini-secret" notin url
      if "pageToken=" notin url:
        return CatalogHttpResponse(status:200, body: $(%*{"models":[{"name":"models/first", "inputTokenLimit":8192}], "nextPageToken":"page two"}))
      check "pageToken=page%20two" in url or "pageToken=page+two" in url
      CatalogHttpResponse(status:200, body: $(%*{"models":[{"name":"models/second"}]}))
    let c = discoverProviderModels("gemini", apiKey="test-gemini-secret", observedAt=Observed,
      expiresAt=Expires, includePrices=false, fetch=fetch)
    check requests.len == 2
    check c["models"].len == 2
    check c["models"][0]["id"].getStr == "first"
    check c["models"][1]["id"].getStr == "second"

  test "OpenAI and Anthropic use documented cursor pagination":
    for provider in ["openai", "anthropic"]:
      var requests: seq[string] = @[]
      let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
        requests.add(url)
        if provider == "anthropic":
          check header(headers, "anthropic-version") == "2023-06-01"
          check header(headers, "x-api-key") == "test-key"
        if requests.len == 1:
          return CatalogHttpResponse(status:200, body: $(%*{"data":[{"id":"one"}], "has_more":true,"last_id":"one"}))
        let param = if provider == "anthropic": "after_id=one" else: "after=one"
        check param in url
        CatalogHttpResponse(status:200, body: $(%*{"data":[{"id":"two"}], "has_more":false}))
      let c = discoverProviderModels(provider, apiKey="test-key", observedAt=Observed,
        expiresAt=Expires, includePrices=false, fetch=fetch)
      check requests.len == 2
      check c["models"].len == 2

  test "redirects, transport failures and absent credentials do not expose secrets":
    var calls = 0
    let redirect: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      inc calls
      CatalogHttpResponse(status:302, body:"test-secret-body https://external.invalid")
    let c = discoverProviderModels("openai", apiKey="test-secret-body", observedAt=Observed,
      expiresAt=Expires, fetch=redirect)
    check calls == 1
    check c["models"].len == 0
    check "test-secret-body" notin $c
    let noAuth = discoverProviderModels("openai", observedAt=Observed, expiresAt=Expires, fetch=redirect)
    check calls == 1
    check noAuth["discovery"][0]["models_status"].getStr == "authentication_required"

  test "format drift preserves models but never keeps old Ollama tariffs":
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      if url.endsWith("/api/tags"):
        return CatalogHttpResponse(status:200, body: $(%*{"models":[{"name":"audit-model:large"}]}))
      CatalogHttpResponse(status:200, body:"<html>New pricing layout</html>")
    let c = discoverProviderModels("ollama-cloud", observedAt=Observed, expiresAt=Expires, fetch=fetch)
    check c["models"].len == 1
    check c["models"][0]["pricing"]["status"].getStr == "unknown"
    check c["discovery"][0]["models_status"].getStr == "complete"
    check c["discovery"][0]["status"].getStr == "partial"

  test "xAI documented cents per 100M convert exactly and long-context pricing is bounded":
    let rows = parseProviderModels("xai", %*{"models":[{"id":"grok-fixture",
      "prompt_text_token_price":5000,"completion_text_token_price":15000,
      "cached_prompt_text_token_price":1000,"prompt_text_token_price_long_context":10000,
      "long_context_threshold":128000}]}, "https://api.grok.com/v1/language-models", Observed, Expires)
    check rows[0]["pricing"]["input"].getStr == "500000"
    check rows[0]["pricing"]["output"].getStr == "1500000"
    check rows[0]["pricing"]["cached_input"].getStr == "100000"
    check rows[0]["pricing"]["max_input_tokens"].getInt == 127999
    let catalogue = %*{"schema":ProviderCatalogSchema,"generated_at":Observed,"models":rows}
    check quoteCatalogCost(catalogue, "xai", "grok-fixture", 127999, 1, Observed)["known"].getBool
    check not quoteCatalogCost(catalogue, "xai", "grok-fixture", 128000, 1, Observed)["known"].getBool
    let tinyThreshold = parseProviderModels("xai", %*{"models":[{"id":"grok-fixture",
      "prompt_text_token_price":5000,"completion_text_token_price":15000,
      "prompt_text_token_price_long_context":10000,"long_context_threshold":1}]},
      "https://api.grok.com/v1/language-models", Observed, Expires)
    check tinyThreshold[0]["pricing"]["status"].getStr == "unknown"

  test "pagination limits and malformed cursors are not advertised complete":
    var calls = 0
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      inc calls
      CatalogHttpResponse(status:200, body: $(%*{"models":[{"name":"models/one"}], "nextPageToken":"more"}))
    let limited = discoverProviderModels("gemini", apiKey="test-key", observedAt=Observed,
      expiresAt=Expires, maxPages=1, includePrices=false, fetch=fetch)
    check calls == 1
    check limited["discovery"][0]["truncated"].getBool
    check limited["discovery"][0]["models_status"].getStr != "complete"
    let bad: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      CatalogHttpResponse(status:200, body: $(%*{"models":[{"name":"models/one"}], "nextPageToken":12}))
    let malformed = discoverProviderModels("gemini", apiKey="test-key", observedAt=Observed,
      expiresAt=Expires, includePrices=false, fetch=bad)
    check malformed["discovery"][0]["models_status"].getStr == "invalid_response"

  test "unconfigured compatible endpoint and plaintext external endpoint send nothing":
    var calls = 0
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      inc calls
      CatalogHttpResponse(status:200, body:"{}")
    for base in ["", "http://external.example/v1", "https://user:password@example.com/v1"]:
      let c = discoverProviderModels("openai-compatible", baseUrl=base, apiKey="secret",
        observedAt=Observed, expiresAt=Expires, fetch=fetch)
      check c["discovery"][0]["models_status"].getStr == "endpoint_not_configured"
    check calls == 0

  test "a credential echoed with JSON escapes cannot enter the catalogue":
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)]; timeoutMs: int): CatalogHttpResponse =
      CatalogHttpResponse(status:200, body:"""{"data":[{"id":"\u0073ensitive-token"}]}""")
    let c = discoverProviderModels("openai", apiKey="sensitive-token", observedAt=Observed,
      expiresAt=Expires, includePrices=false, fetch=fetch)
    check c["models"].len == 0
    check "sensitive-token" notin $c
