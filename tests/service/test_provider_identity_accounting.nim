## Provider support acceptance: identity, keys, offline admission and honest costs.
## All credentials are synthetic; this suite never opens a provider connection.
import std/[os, strutils, tables, tempfiles, unittest, json]
import nimfactory/contracts/[ports, pricing, provider_catalog]
import nimfactory/mission/[context, provider]
from nimfactory/configuration/providers import resolveProviderConfig

type CountingBroker = ref object of BrokerPort
  calls: int

method invoke(b: CountingBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  BrokerResponse(ok: true, available: true, rawText: "synthetic",
    providerKind: req.binding.provider, model: req.binding.model,
    costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown")

const EnvKeys = [
  "NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL",
  "NIMFACTORY_KEYS_FILE", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_ALLOW_NETWORK",
  "NIMFACTORY_LOCAL_ONLY", "NIMFACTORY_PROVIDER_CATALOG",
  "GEMINI_API_KEY", "GOOGLE_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY",
  "OLLAMA_API_KEY", "OLLAMA_CLOUD_API_KEY", "OPENROUTER_API_KEY", "GROQ_API_KEY", "MISTRAL_API_KEY",
  "DEEPSEEK_API_KEY", "TOGETHER_API_KEY", "FIREWORKS_API_KEY", "XAI_API_KEY",
  "OPENAI_COMPATIBLE_API_KEY", "LMSTUDIO_API_KEY", "LLAMACPP_API_KEY",
  "OPENAI_BASE_URL", "OPENAI_API_BASE", "OLLAMA_HOST", "LMSTUDIO_HOST", "LLAMACPP_HOST"
]

template cleanEnvironment(body: untyped) =
  block:
    var before = initTable[string, tuple[present: bool, value: string]]()
    var envNames = @EnvKeys
    for definition in providerDefinitions():
      envNames.add(definition["base_url_env"].getStr)
      envNames.add(definition["model_env"].getStr)
    for key in envNames:
      if before.hasKey(key): continue
      before[key] = (existsEnv(key), getEnv(key))
      delEnv(key)
    putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
    putEnv("NIMFACTORY_ALLOW_NETWORK", "0")
    try:
      body
    finally:
      for key, old in before:
        if old.present: putEnv(key, old.value)
        else: delEnv(key)

suite "provider identity and accounting contract":
  test "each named provider keeps its own explicit credential":
    let names = ["OLLAMA_API_KEY", "OPENROUTER_API_KEY", "GROQ_API_KEY",
      "MISTRAL_API_KEY", "DEEPSEEK_API_KEY", "TOGETHER_API_KEY", "FIREWORKS_API_KEY",
      "XAI_API_KEY", "OPENAI_COMPATIBLE_API_KEY", "LMSTUDIO_API_KEY", "LLAMACPP_API_KEY"]
    var content = ""
    for i, name in names: content.add(name & "=synthetic-secret-" & $i & "\n")
    let parsed = parseKeysContent(content)
    for i, name in names:
      check parsed.getOrDefault(name) == "synthetic-secret-" & $i
      check "synthetic-secret-" & $i notin redactSecrets(name & "=synthetic-secret-" & $i)

  test "a model name cannot borrow another provider price or a prefix price":
    for p in ["openrouter", "groq", "mistral", "deepseek", "together", "fireworks", "xai", "anthropic", ""]:
      let quote = estimateCostMicroUsd(p, "gpt-4o-mini", 1000, 1000)
      check not quote.known
      check quote.accountingKind == "unknown"
    for pair in [("openai", "gpt-4o-mini-private"),
                 ("gemini", "gemini-2.5-flash-imaginary"),
                 ("anthropic", "claude-3-5-haiku-private")]:
      check not estimateCostMicroUsd(pair[0], pair[1], 1000, 1000).known
    check estimateCostMicroUsd("openai", "gpt-4o-mini", 1000, 1000).microUsd == 750

  test "provider or loopback alone never proves zero cost":
    for p in ["ollama", "ollama-cloud", "lmstudio", "llamacpp"]:
      let quote = estimateCostMicroUsd(p, "llama3.2", 1000, 1000)
      check not quote.known
      check quote.accountingKind == "unknown"

  test "local attestation is explicit and invalid usage cannot price as zero":
    check estimateCostMicroUsd("ollama", "local-model", 1000, 1000, localOnly = true).known
    check estimateCostMicroUsd("ollama", "local-model", 1000, 1000, localOnly = true).microUsd == 0
    check not estimateCostMicroUsd("ollama", "test:cloud", 1000, 1000, localOnly = true).known
    check not estimateCostMicroUsd("ollama-cloud", "test", 1000, 1000, localOnly = true).known
    check not estimateCostMicroUsd("ollama", "local-model", -1, 1000, localOnly = true).known
    check not estimateCostMicroUsd("openai", "gpt-4o-mini", 100, 100, cachedTokens = 101).known
    check not estimateCostMicroUsd("openai", "gpt-4o-mini", high(int), high(int)).known

  test "new credential files resolve in memory without changing the environment":
    cleanEnvironment:
      let root = createTempDir("nf-provider-keys-", "")
      defer: removeDir(root)
      let keys = root / "keys"
      writeFile(keys, "OLLAMA_API_KEY=synthetic-cloud-key\nGROQ_API_KEY=synthetic-groq-key\n")
      putEnv("NIMFACTORY_KEYS_FILE", keys)
      delEnv("NIMFACTORY_DISABLE_KEYS_FILE")
      delEnv("NIMFACTORY_ALLOW_NETWORK")
      check resolveApiKeyInMemory("ollama-cloud") == "synthetic-cloud-key"
      check resolveApiKeyInMemory("groq") == "synthetic-groq-key"
      check getEnv("OLLAMA_API_KEY") == ""
      check getEnv("GROQ_API_KEY") == ""
      putEnv("OLLAMA_CLOUD_API_KEY", "synthetic-cloud-alias")
      check resolveApiKeyInMemory("ollama-cloud") == "synthetic-cloud-alias"
      putEnv("GROQ_API_KEY", "synthetic-env-key")
      check resolveApiKeyInMemory("groq") == "synthetic-env-key"

  test "provider discovery chooses an available named credential without relabelling it":
    cleanEnvironment:
      putEnv("GROQ_API_KEY", "synthetic-groq-key")
      let binding = resolvePlannedBinding()
      check binding.provider == "groq"
      check binding.baseUrl == "https://api.groq.com/openai/v1"
      putEnv("NIMFACTORY_PROVIDER", "ollama_cloud")
      let cloud = resolvePlannedBinding()
      check cloud.provider == "ollama-cloud"
      check cloud.baseUrl == "https://ollama.com"

  test "quoted API root matches SDK suffixes without changing generic endpoints":
    cleanEnvironment:
      for p in ["anthropic", "lmstudio", "llamacpp"]:
        let resolved = resolveProviderConfig(ModelBinding(provider: p,
          model: "synthetic", baseUrl: "http://127.0.0.1:12345"))
        check resolved.baseUrl == "http://127.0.0.1:12345/v1"
      for p in ["deepseek", "openai-compatible"]:
        let resolved = resolveProviderConfig(ModelBinding(provider: p,
          model: "synthetic", baseUrl: "http://127.0.0.1:12345"))
        check resolved.baseUrl == "http://127.0.0.1:12345"
      let cloud = resolveProviderConfig(ModelBinding(provider: "ollama-cloud",
        model: "synthetic", baseUrl: "https://ollama.com/api"))
      check cloud.baseUrl == "https://ollama.com"

  test "offline policy also guards local-family providers configured on remote hosts":
    cleanEnvironment:
      let witness = CountingBroker()
      for p in ["ollama", "lmstudio", "llamacpp"]:
        let response = callPlannedApi(MissionContext(userPrompt: "offline admission only"),
          broker = witness, bindingOverride = ModelBinding(provider: p,
            model: "synthetic-model", baseUrl: "https://remote.example.invalid"))
        check not response.ok
        check response.code == "provider_unavailable"
        check "network disabled" in response.message
        check not response.costKnown
        check response.costMicroUsd == "unknown"
      check witness.calls == 0

  test "an unavailable local broker is not a reported free provider execution":
    cleanEnvironment:
      let previous = getDefaultBroker()
      registerDefaultBroker(nil)
      defer: registerDefaultBroker(previous)
      let response = callLocalMicroPatch(MissionContext(userPrompt: "no call"))
      check response.code == "broker_not_configured"
      check not response.costKnown
      check response.costMicroUsd == "unknown"
      check response.accountingKind == "unknown"
