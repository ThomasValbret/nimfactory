## Shared CLI/Studio catalogue lifecycle. No HTTP, no key, no inference.
import std/[json, os, times, tempfiles, unittest, strutils]
import nimfactory/application/provider_catalog
import nimfactory/contracts/provider_catalog as catalogContract
import nimfactory/adapters/providers/catalog

proc sample(provider, model: string): JsonNode =
  let observed = getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let expires = (getTime() + initDuration(hours = 1)).utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")
  let models = parseProviderModels(provider, %*{"data": [{"id": model}]},
    "https://api.openai.com/v1/models", observed, expires,
    baseUrl = "https://api.openai.com/v1")
  %*{"schema": ProviderCatalogSchema, "generated_at": observed, "models": models}

suite "provider catalogue application":
  test "metadata list works offline and never exposes keys":
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    putEnv("OLLAMA_API_KEY", "synthetic-secret-never-returned")
    let response = providerCommand("list")
    check response["inference_calls"].getInt == 0
    check response["providers"].len >= 7
    check "synthetic-secret-never-returned" notin $response
    delEnv("OLLAMA_API_KEY")

  test "exact replacement keeps unrelated model records":
    let first = sample("openai", "model-a")
    let second = sample("openai", "model-b")
    let merged = mergeCatalogue(first, second)
    check merged["models"].len == 2
    let replaced = mergeCatalogue(merged, second)
    check replaced["models"].len == 2

  test "import is atomic, malformed input preserves the prior snapshot":
    let folder = createTempDir("nf-provider-command-", "")
    defer: removeDir(folder)
    let input = folder / "input.json"
    let saved = folder / "catalog.json"
    writeFile(input, $sample("openai", "future-model"))
    let imported = providerCommand("import", catalogPath = saved, inputPath = input)
    check imported["saved"].getBool
    let before = readFile(saved)
    writeFile(input, "{\"schema\":\"one\",\"schema\":\"two\"}")
    expect CatchableError:
      discard providerCommand("import", catalogPath = saved, inputPath = input)
    check readFile(saved) == before
    let studio = readProviderView(saved)
    let cli = providerCommand("inspect", catalogPath = saved)
    check studio["catalogue"]["models"] == cli["models"]
    check cli["priced_model_count"].getInt == 0

  test "same model at different endpoints remains independently priced":
    let first = sample("openai-compatible", "same-model")
    let second = sample("openai-compatible", "same-model")
    for pair in [(first, "https://one.example/v1", "1"),
                 (second, "https://two.example/v1", "3")]:
      let (snapshot, base, rate) = pair
      let model = snapshot["models"][0]
      model["base_url"] = %base
      model["source_url"] = %(base & "/models")
      model["pricing"] = %*{"status": "known", "currency": "USD",
        "unit": "microusd_per_million_tokens", "input": rate, "output": rate,
        "source_url": base & "/pricing", "observed_at": model["observed_at"],
        "expires_at": model["expires_at"], "method": "verified_snapshot"}
    let merged = mergeCatalogue(first, second)
    check merged["models"].len == 2
    let view = catalogueView(merged)
    check view["priced_model_count"].getInt == 2
    check view["models"][0]["effective_pricing"]["input"].getStr == "1"
    check view["models"][1]["effective_pricing"]["input"].getStr == "3"

  test "unsupported commands and providers fail before metadata GET":
    expect ValueError: discard providerCommand("delete")
    expect ValueError: discard providerCommand("models", provider = "not-a-provider")

  test "first refresh creates a snapshot at the effective inference endpoint":
    let folder = createTempDir("nf-provider-first-", "")
    defer: removeDir(folder)
    let saved = folder / "catalog.json"
    check not fileExists(saved)
    var gets = 0
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)];
                                    timeoutMs: int): CatalogHttpResponse =
      inc gets
      check url == "http://127.0.0.1:12345/api/tags"
      CatalogHttpResponse(status: 200, body: "{\"models\":[{\"name\":\"local-model\"}]}")
    let response = providerCommand("refresh", provider = "ollama",
      baseUrl = "http://127.0.0.1:12345/api", catalogPath = saved, fetch = fetch)
    check response["ok"].getBool
    check response["saved"].getBool
    check gets == 1
    let snapshot = parseJson(readFile(saved))
    check snapshot["models"][0]["base_url"].getStr == "http://127.0.0.1:12345"

  test "Studio distinguishes an invalid configured catalogue from an empty list":
    let folder = createTempDir("nf-provider-invalid-", "")
    defer: removeDir(folder)
    let saved = folder / "catalog.json"
    writeFile(saved, "invalid JSON")
    let view = readProviderView(saved)
    check not view["catalogue"]["ok"].getBool
    check view["catalogue"]["message"].getStr.len > 0

  test "offline refresh preserves existing cache and reports failure":
    let folder = createTempDir("nf-provider-offline-", "")
    defer: removeDir(folder)
    let saved = folder / "catalog.json"
    writeFile(saved, $sample("openai", "preserved"))
    let before = readFile(saved)
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    let response = providerCommand("refresh", provider = "openai",
      catalogPath = saved)
    check not response["ok"].getBool
    check not response["saved"].getBool
    check response["code"].getStr == "network_disabled"
    check readFile(saved) == before

  test "HTTP discovery failure never replaces a previously valid snapshot":
    let folder = createTempDir("nf-provider-http-fail-", "")
    defer: removeDir(folder)
    let saved = folder / "catalog.json"
    let snapshot = sample("openai", "preserved")
    snapshot["models"][0]["base_url"] = %"http://127.0.0.1:12345/v1"
    writeFile(saved, $snapshot)
    let before = readFile(saved)
    putEnv("OPENAI_API_KEY", "synthetic-metadata-only")
    defer: delEnv("OPENAI_API_KEY")
    var gets = 0
    let fetch: CatalogHttpGet = proc(url: string; headers: seq[(string,string)];
                                    timeoutMs: int): CatalogHttpResponse =
      inc gets
      CatalogHttpResponse(status: 401, body: "not authorized")
    let response = providerCommand("refresh", provider = "openai",
      baseUrl = "http://127.0.0.1:12345/v1", catalogPath = saved, fetch = fetch)
    check gets == 1
    check not response["ok"].getBool
    check not response["saved"].getBool
    check response["discovery"][0]["models_status"].getStr == "http_error"
    check readFile(saved) == before
