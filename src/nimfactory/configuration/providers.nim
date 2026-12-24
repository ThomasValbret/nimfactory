## Shared provider configuration. No SDK, HTTP client, model send or price fetch.
## Credentials stay in memory; the broker remains the sole inference boundary.
import std/[os, strutils, tables, json, uri, options]
import ../contracts/[context, pricing, provider_catalog, provider_execution, validate]

type ProviderConfig* = object
  provider*, protocol*, model*, baseUrl*, apiKey*, route*, jsonMode*: string
  localOnly*, requiresApiKey*: bool
  errorCode*, error*: string
  generation*: ProviderExecutionOptions

proc configuredGenerationOptions*(roleKey = ""): ProviderExecutionOptions =
  ## Closed, presence-aware host configuration; no model discovery or inference.
  let raw = getEnv("NIMFACTORY_GENERATION_OPTIONS").strip()
  if raw.len > 0:
    result = providerExecutionOptionsFromJsonStrict(raw)
  # Retain the published scalar alias, but an explicit JSON value takes priority.
  let legacyEffort = getEnv("NIMFACTORY_REASONING_EFFORT").strip().toLowerAscii()
  if legacyEffort.len > 0 and result.reasoningEffort.isNone:
    result.reasoningEffort = some(legacyEffort)
  if roleKey.len > 0:
    let roleRaw = getEnv(roleKey).strip()
    if roleRaw.len > 0:
      result = mergeProviderExecutionOptions(result,
        providerExecutionOptionsFromJsonStrict(roleRaw))

proc keysFileAllowed*(): bool =
  getEnv("NIMFACTORY_ALLOW_NETWORK") != "0" and
    getEnv("NIMFACTORY_DISABLE_KEYS_FILE") != "1"

proc loadKeysFileInMemory*(): Table[string, string] =
  result = initTable[string, string]()
  if not keysFileAllowed(): return
  let overridePath = getEnv("NIMFACTORY_KEYS_FILE").strip()
  let candidates = if overridePath.len > 0: @[overridePath]
    else: @[getCurrentDir() / ".keys", getCurrentDir() / ".keys" / "api_provider_key"]
  for path in candidates:
    try:
      if fileExists(path):
        for key, value in parseKeysContent(readFile(path)):
          if not result.hasKey(key): result[key] = value
        if result.len > 0: break
    except CatchableError:
      discard

proc keyNames(provider: string): seq[string] =
  let definition = providerDefinition(normalizeProvider(provider))
  if definition.isNil or definition.kind == JNull: return
  let primary = definition{"key_env"}.getStr
  if primary.len > 0: result.add(primary)
  for alias in definition{"key_env_aliases"}.getElems:
    if alias.kind == JString and alias.getStr.len > 0 and alias.getStr notin result:
      result.add(alias.getStr)

proc resolveApiKeyInMemory*(provider: string): string =
  let names = keyNames(provider)
  for key in names:
    let value = getEnv(key).strip()
    if value.len > 0: return value
  if keysFileAllowed():
    let parsed = loadKeysFileInMemory()
    for key in names:
      let value = parsed.getOrDefault(key).strip()
      if value.len > 0: return value
  ""

proc defaultModelForProvider*(provider: string): string =
  let definition = providerDefinition(normalizeProvider(provider))
  let key = definition{"model_env"}.getStr
  if key.len > 0:
    let configured = getEnv(key).strip()
    if configured.len > 0: return configured
  definition{"default_model"}.getStr

proc defaultBaseUrlForProvider*(provider: string): string =
  let id = normalizeProvider(provider)
  let definition = providerDefinition(id)
  let key = definition{"base_url_env"}.getStr
  if key.len > 0:
    let configured = getEnv(key).strip()
    if configured.len > 0: return configured
  # Retain the published OpenAI alias without using its key for other suppliers.
  if id == "openai":
    let legacy = getEnv("OPENAI_API_BASE").strip()
    if legacy.len > 0: return legacy
  definition{"base_url"}.getStr

proc inferDefaultProvider*(): string =
  let explicit = getEnv("NIMFACTORY_PROVIDER").strip()
  if explicit.len > 0: return normalizeProvider(explicit)
  # Preserve explicit OpenAI-compatible test hosts ahead of the historical cascade.
  if (getEnv("OPENAI_BASE_URL").strip().len > 0 or
      getEnv("OPENAI_API_BASE").strip().len > 0) and getEnv("OPENAI_API_KEY").strip().len > 0:
    return "openai"
  const priority = ["gemini", "openai", "anthropic", "ollama-cloud", "openrouter",
    "groq", "mistral", "deepseek", "together", "fireworks", "xai", "openai-compatible"]
  # Environment credentials outrank file credentials across providers.
  for id in priority:
    for key in keyNames(id):
      if getEnv(key).strip().len > 0: return id
  if keysFileAllowed():
    let parsed = loadKeysFileInMemory()
    for id in priority:
      for key in keyNames(id):
        if parsed.getOrDefault(key).strip().len > 0: return id
  "gemini"

proc resolvePlannedBinding*(): ModelBinding =
  let id = inferDefaultProvider()
  let model = getEnv("NIMFACTORY_MODEL").strip()
  let base = getEnv("NIMFACTORY_BASE_URL").strip()
  ModelBinding(provider: id,
    model: (if model.len > 0: model else: defaultModelForProvider(id)),
    baseUrl: (if base.len > 0: base else: defaultBaseUrlForProvider(id)),
    generation: configuredGenerationOptions())

proc isLoopbackUrl*(rawUrl: string): bool =
  try:
    let parsed = parseUri(rawUrl.strip())
    parsed.scheme.toLowerAscii in ["http", "https"] and
      parsed.hostname.toLowerAscii in ["127.0.0.1", "localhost", "::1", "[::1]"] and
      parsed.username.len == 0 and parsed.password.len == 0
  except CatchableError:
    false

proc networkAllowedForEndpoint*(baseUrl: string): bool =
  getEnv("NIMFACTORY_ALLOW_NETWORK") != "0" or isLoopbackUrl(baseUrl)

proc ollamaCloudModel*(model: string): bool =
  let name = model.strip().toLowerAscii()
  name.endsWith(":cloud") or name.endsWith("-cloud") or "-cloud:" in name

proc canonicalEndpoint*(baseUrl: string; protocol = ""; provider = ""): string =
  canonicalProviderExecutionEndpoint(baseUrl, protocol, provider)

proc resolveProviderConfig*(binding: ModelBinding): ProviderConfig =
  result.provider = if binding.provider.strip().len > 0: normalizeProvider(binding.provider)
    else: inferDefaultProvider()
  let definition = providerDefinition(result.provider)
  result.route = "api"
  if definition.isNil or definition.kind != JObject:
    result.errorCode = "unsupported_provider"
    result.error = "unsupported provider: " & result.provider
    return
  result.protocol = definition{"protocol"}.getStr
  try:
    result.generation = mergeProviderExecutionOptions(configuredGenerationOptions(), binding.generation)
    discard providerExecutionOptionsToJson(result.generation)
  except CatchableError:
    result.errorCode = "generation_options_invalid"
    result.error = "invalid host generation options (closed presence-aware contract required)"
    return
  result.jsonMode = definition{"capabilities", "json_mode"}.getStr("unknown")
  result.model = if binding.model.strip().len > 0: binding.model.strip()
    elif getEnv("NIMFACTORY_MODEL").strip().len > 0: getEnv("NIMFACTORY_MODEL").strip()
    else: defaultModelForProvider(result.provider)
  for ch in result.model:
    if ord(ch) <= 32 or ord(ch) == 127:
      result.errorCode = "provider_configuration"
      result.error = "model identifier must not contain whitespace or control characters"
      return
  let base = if binding.baseUrl.strip().len > 0: binding.baseUrl.strip()
    elif getEnv("NIMFACTORY_BASE_URL").strip().len > 0: getEnv("NIMFACTORY_BASE_URL").strip()
    else: defaultBaseUrlForProvider(result.provider)
  result.apiKey = resolveApiKeyInMemory(result.provider)
  # A custom compatible server decides its own authentication policy. An empty
  # explicit key must not borrow the OpenAI key or block unauthenticated servers.
  result.requiresApiKey = not definition{"default_local"}.getBool and
    result.provider != "openai-compatible"
  try:
    result.baseUrl = canonicalEndpoint(base, result.protocol, result.provider)
    let address = parseUri(result.baseUrl)
    if address.scheme.toLowerAscii notin ["http", "https"] or address.hostname.len == 0 or
        address.username.len > 0 or address.password.len > 0 or
        address.query.len > 0 or address.anchor.len > 0:
      result.errorCode = "provider_configuration"
      result.error = "provider base URL must be an HTTP(S) endpoint without credentials, query or fragment"
      return
    let cloud = result.provider == "ollama-cloud" or
      address.hostname.toLowerAscii == "ollama.com" or
      (result.protocol == "ollama" and ollamaCloudModel(result.model))
    if cloud:
      result.jsonMode = "unsupported"
      # Loopback relays may authenticate to Cloud in the daemon, not this client.
      result.requiresApiKey = not isLoopbackUrl(result.baseUrl)
    elif definition{"default_local"}.getBool and isLoopbackUrl(result.baseUrl):
      result.route = "local"
    let localFlag = getEnv("NIMFACTORY_LOCAL_ONLY").strip().toLowerAscii()
    if localFlag notin ["", "0", "false", "1", "true"]:
      result.errorCode = "provider_configuration"
      result.error = "NIMFACTORY_LOCAL_ONLY must be 0/1 or false/true"
      return
    if localFlag in ["1", "true"]:
      if cloud or not definition{"default_local"}.getBool or not isLoopbackUrl(result.baseUrl):
        result.errorCode = "local_only_conflict"
        result.error = "local-only configuration requires a loopback local provider and a non-cloud model"
        return
      result.localOnly = true
  except CatchableError:
    result.errorCode = "provider_configuration"
    result.error = "invalid provider base URL"

proc providerCatalogPath*(cwd = ""): string =
  let configured = getEnv("NIMFACTORY_PROVIDER_CATALOG").strip()
  if configured.len > 0: return absolutePath(configured)
  let root = if cwd.len > 0: cwd else: getCurrentDir()
  absolutePath(root / ".nimfactory" / "provider-catalog.json")

proc loadConfiguredProviderCatalog*(path = ""):
    tuple[found, ok: bool; catalog: JsonNode; error: string] =
  let resolved = if path.len > 0: path else: providerCatalogPath()
  result.catalog = newJNull()
  if not fileExists(resolved):
    if path.len > 0 or getEnv("NIMFACTORY_PROVIDER_CATALOG").strip().len > 0 or dirExists(resolved):
      result.found = true
      result.error = "configured provider catalogue is not a readable file"
    else:
      result.ok = true
    return
  result.found = true
  try:
    if getFileSize(resolved) > 16 * 1024 * 1024:
      result.error = "provider catalogue exceeds 16 MiB"
      return
    let parsed = parseJsonStrict(readFile(resolved))
    if parsed.kind != JObject or parsed{"schema"}.getStr != "nimfactory.provider-catalog/0.1" or
        parsed{"models"}.isNil or parsed{"models"}.kind != JArray:
      result.error = "invalid provider catalogue schema or models"
      return
    validateProviderCatalog(parsed)
    result.catalog = parsed
    result.ok = true
  except CatchableError:
    result.error = "provider catalogue could not be read or parsed"
