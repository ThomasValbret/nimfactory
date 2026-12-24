## Shared CLI/Studio catalogue application service. Metadata GETs are separate
## from inference; this service never constructs or invokes a language model.
import std/[json, os, strutils, times, tempfiles, sets]
import nimfactory/contracts/[provider_catalog, validate, ports]
import nimfactory/configuration/providers as providerConfig
import nimfactory/adapters/providers/catalog as catalogueHttp

const ProviderViewSchema* = "nimfactory.provider-view/0.1"

proc nowUtc(): string =
  getTime().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'")

proc effectiveCatalogPath(path: string): string =
  if path.strip.len > 0: absolutePath(path)
  else: providerConfig.providerCatalogPath()

proc loadCatalogue(path: string; allowMissing = false): JsonNode =
  # Creating a first snapshot is different from quoting a configured but
  # missing catalogue. The latter must remain unknown in the broker.
  if allowMissing and not fileExists(path) and not dirExists(path) and
      not symlinkExists(path):
    return %*{"schema": ProviderCatalogSchema, "generated_at": nowUtc(), "models": []}
  let loaded = providerConfig.loadConfiguredProviderCatalog(path)
  if loaded.found and not loaded.ok:
    raise newException(ValueError, "invalid provider catalogue: " & loaded.error)
  if loaded.found: return loaded.catalog
  %*{"schema": ProviderCatalogSchema, "generated_at": nowUtc(), "models": []}

proc mergeCatalogue*(previous, incoming: JsonNode): JsonNode =
  ## An import replaces exact provider/endpoint/model identities only.
  validateProviderCatalog(previous)
  validateProviderCatalog(incoming)
  var replacements = initHashSet[string]()
  for row in incoming["models"]:
    replacements.incl(row["provider"].getStr & "\x00" & row["base_url"].getStr & "\x00" & row["id"].getStr)
  result = %*{"schema": ProviderCatalogSchema,
    "generated_at": incoming["generated_at"], "models": []}
  for row in previous["models"]:
    if row["provider"].getStr & "\x00" & row["base_url"].getStr & "\x00" & row["id"].getStr notin replacements:
      result["models"].add(row)
  for row in incoming["models"]: result["models"].add(row)
  validateProviderCatalog(result)

proc saveCatalogue(path: string; catalogue: JsonNode) =
  validateProviderCatalog(catalogue)
  let folder = path.parentDir
  createDir(folder)
  let (file, temporary) = createTempFile(".provider-catalog-", ".tmp", folder)
  var opened = true
  try:
    file.write($catalogue & "\n")
    file.flushFile()
    file.close()
    opened = false
    setFilePermissions(temporary, {fpUserRead, fpUserWrite})
    moveFile(temporary, path)
  finally:
    if opened: file.close()
    if fileExists(temporary): removeFile(temporary)

proc catalogueView*(catalogue: JsonNode; provider = ""; atUtc = ""): JsonNode =
  validateProviderCatalog(catalogue)
  let selected = normalizeProvider(provider)
  let observed = if atUtc.len > 0: atUtc else: nowUtc()
  var rows = newJArray()
  var priced = 0
  for original in catalogue["models"]:
    if selected.len > 0 and original["provider"].getStr != selected: continue
    let row = parseJson($original)
    let price =
      if catalogue["generated_at"].getStr > observed:
        %*{"status": "unknown", "reason": "catalogue_not_yet_observed"}
      else: priceForEntry(row, observed)
    row["effective_pricing"] = price
    if price{"status"}.getStr == "known": inc priced
    rows.add(row)
  %*{"schema": ProviderViewSchema, "ok": true, "provider": selected,
    "observed_at": observed, "generated_at": catalogue["generated_at"],
    "models": rows, "model_count": rows.len, "priced_model_count": priced,
    "inference_calls": 0}

proc providerCommand*(action: string; provider = ""; baseUrl = "";
                      catalogPath = ""; inputPath = "";
                      fetch: catalogueHttp.CatalogHttpGet = nil): JsonNode =
  let selected = normalizeProvider(provider)
  let path = effectiveCatalogPath(catalogPath)
  case action
  of "list":
    let binding = providerConfig.resolvePlannedBinding()
    let active = providerConfig.resolveProviderConfig(binding)
    return %*{"schema": ProviderViewSchema, "ok": true,
      "providers": providerDefinitions(), "catalog_path": path,
      "active_provider": binding.provider, "active_model": binding.model,
      "active_base_url": (if active.errorCode.len == 0: active.baseUrl else: ""),
      "active_protocol": active.protocol,
      "inference_calls": 0}
  of "inspect":
    result = catalogueView(loadCatalogue(path), selected)
  of "import":
    if inputPath.len == 0:
      raise newException(ValueError, "providers import requires --input")
    if getFileSize(inputPath) > 16_000_000:
      raise newException(ValueError, "provider catalogue is too large")
    let imported = parseJsonStrict(readFile(inputPath))
    validateProviderCatalog(imported)
    let merged = mergeCatalogue(loadCatalogue(path, allowMissing = true), imported)
    saveCatalogue(path, merged)
    result = catalogueView(merged, selected)
    result["saved"] = %true
  of "models", "prices", "refresh":
    if selected.len == 0 or providerDefinition(selected).kind == JNull:
      raise newException(ValueError, "select a known --provider (providers list)")
    # Discovery does not require a default inference model to exist.
    let configuredEndpoint = if baseUrl.len > 0: baseUrl
      else: providerConfig.defaultBaseUrlForProvider(selected)
    let endpoint = providerConfig.canonicalEndpoint(configuredEndpoint,
      providerDefinition(selected){"protocol"}.getStr, selected)
    if not providerConfig.networkAllowedForEndpoint(endpoint):
      return %*{"schema": ProviderViewSchema, "ok": false, "saved": false,
        "provider": selected, "action": action, "catalog_path": path,
        "status": "failed", "code": "network_disabled",
        "models": [], "model_count": 0, "priced_model_count": 0,
        "inference_calls": 0}
    let key = providerConfig.resolveApiKeyInMemory(selected)
    let discovered = catalogueHttp.discoverProviderModels(selected,
      baseUrl = endpoint, apiKey = key, includePrices = action != "models", fetch = fetch)
    validateProviderCatalog(discovered)
    let details = discovered{"discovery"}
    let complete = not details.isNil and details.kind == JArray and details.len == 1 and
      details[0]{"models_status"}.getStr == "complete" and
      not details[0]{"truncated"}.getBool
    if action == "refresh" and complete:
      let previous = loadCatalogue(path, allowMissing = true)
      var retained = %*{"schema": ProviderCatalogSchema,
        "generated_at": previous["generated_at"], "models": []}
      let refreshedBase = canonicalProviderBaseUrl(endpoint)
      for row in previous["models"]:
        if row["provider"].getStr != selected or row["base_url"].getStr != refreshedBase:
          retained["models"].add(row)
      saveCatalogue(path, mergeCatalogue(retained, discovered))
    result = catalogueView(discovered, selected)
    result["ok"] = %complete
    result["saved"] = %(action == "refresh" and complete)
    result["discovery"] = details
    result["status"] = %(if details.isNil or details.len == 0: "failed"
                           else: details[0]{"status"}.getStr("failed"))
  else:
    raise newException(ValueError,
      "providers requires list|models|prices|refresh|import|inspect")
  result["action"] = %action
  result["catalog_path"] = %path

proc readProviderView*(catalogPath = ""): JsonNode =
  ## Studio reads the same configured snapshot, without network on its UI loop.
  result = providerCommand("list", catalogPath = catalogPath)
  try:
    let view = providerCommand("inspect", catalogPath = catalogPath)
    result["catalogue"] = view
  except CatchableError:
    result["catalogue"] = %*{"ok": false, "models": [],
      "message": "Le catalogue configuré est illisible ou invalide."}
