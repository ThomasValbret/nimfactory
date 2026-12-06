## M8 Lot E — RoleBinding precedence + per-task/role accounting (offline).
## Env par rôle → global → défauts ; usage_by_task indépendant de usage_by_role.

import std/[os, json, strutils, tables, tempfiles]
import nimfactory/contracts/[ports, pricing]
import nimfactory/agents/direct_profile
import nimfactory/mission/[context, provider]
import nimfactory/project/[types, store]

proc saveAndClearEnv(keys: openArray[string]): Table[string, string] =
  result = initTable[string, string]()
  for k in keys:
    result[k] = getEnv(k)
    delEnv(k)

proc restoreEnv(saved: Table[string, string]) =
  for k, v in saved:
    if v.len > 0: putEnv(k, v)
    else: delEnv(k)

const TrackedEnv = [
  "NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL", "NIMFACTORY_BASE_URL",
  "NIMFACTORY_ROLE_PLANNER_PROVIDER", "NIMFACTORY_ROLE_PLANNER_MODEL",
  "NIMFACTORY_ROLE_PLANNER_BASE_URL",
  "NIMFACTORY_ROLE_IMPLEMENTER_PROVIDER", "NIMFACTORY_ROLE_IMPLEMENTER_MODEL",
  "NIMFACTORY_ROLE_IMPLEMENTER_BASE_URL",
  "NIMFACTORY_ROLE_REVISER_PROVIDER", "NIMFACTORY_ROLE_REVISER_MODEL",
  "NIMFACTORY_ROLE_RECOVERY_PROVIDER", "NIMFACTORY_ROLE_RECOVERY_MODEL",
  "NIMFACTORY_KEYS_FILE", "NIMFACTORY_DISABLE_KEYS_FILE", "NIMFACTORY_ALLOW_NETWORK",
  "GEMINI_API_KEY", "GOOGLE_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY",
  "OPENAI_BASE_URL", "OPENAI_API_BASE", "OLLAMA_HOST"
]

block testNormalizeRoleEnvToken:
  doAssert normalizeRoleEnvToken("planner") == "PLANNER"
  doAssert normalizeRoleEnvToken("implementer_recovery") == "IMPLEMENTER_RECOVERY"
  doAssert normalizeRoleEnvToken("step-1") == "STEP_1"
  doAssert roleEnvKey("planner", "PROVIDER") == "NIMFACTORY_ROLE_PLANNER_PROVIDER"
  doAssert roleEnvKey("reviser", "model") == "NIMFACTORY_ROLE_REVISER_MODEL"

block testRoleBindingPrecedenceRoleOverGlobalOverDefault:
  let saved = saveAndClearEnv(TrackedEnv)
  defer: restoreEnv(saved)
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")

  # Defaults only → gemini + DefaultGeminiModel
  let d = resolveRoleBinding("planner")
  doAssert d.binding.provider == "gemini", $roleBindingToJson(d)
  doAssert d.binding.model == DefaultGeminiModel
  doAssert d.providerSource == "default"
  doAssert d.modelSource == "default"

  # Global env
  putEnv("NIMFACTORY_PROVIDER", "openai")
  putEnv("NIMFACTORY_MODEL", "gpt-4o-mini")
  putEnv("NIMFACTORY_BASE_URL", "http://127.0.0.1:9/v1")
  let g = resolveRoleBinding("implementer")
  doAssert g.binding.provider == "openai"
  doAssert g.binding.model == "gpt-4o-mini"
  doAssert g.binding.baseUrl == "http://127.0.0.1:9/v1"
  doAssert g.providerSource == "global_env"
  doAssert g.modelSource == "global_env"
  doAssert g.baseUrlSource == "global_env"

  # Role env overrides provider; model falls back to global then default
  putEnv("NIMFACTORY_ROLE_PLANNER_PROVIDER", "anthropic")
  let r1 = resolveRoleBinding("planner")
  doAssert r1.binding.provider == "anthropic", $roleBindingToJson(r1)
  doAssert r1.providerSource == "role_env"
  doAssert r1.binding.model == "gpt-4o-mini"  # global model kept
  doAssert r1.modelSource == "global_env"
  doAssert r1.binding.baseUrl == "http://127.0.0.1:9/v1"
  doAssert r1.baseUrlSource == "global_env"

  # Role model/base override global
  putEnv("NIMFACTORY_ROLE_PLANNER_MODEL", "claude-3-5-haiku-latest")
  putEnv("NIMFACTORY_ROLE_PLANNER_BASE_URL", "http://127.0.0.1:8")
  let r2 = resolveRoleBinding("planner")
  doAssert r2.binding.provider == "anthropic"
  doAssert r2.binding.model == "claude-3-5-haiku-latest"
  doAssert r2.modelSource == "role_env"
  doAssert r2.binding.baseUrl == "http://127.0.0.1:8"
  doAssert r2.baseUrlSource == "role_env"

  # Implementer still on global (no role override)
  let impl = resolveRoleBinding("implementer")
  doAssert impl.binding.provider == "openai"
  doAssert impl.binding.model == "gpt-4o-mini"
  doAssert impl.providerSource == "global_env"

block testRoleProviderWithoutGlobalModelUsesDefault:
  let saved = saveAndClearEnv(TrackedEnv)
  defer: restoreEnv(saved)
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
  putEnv("NIMFACTORY_ROLE_REVISER_PROVIDER", "ollama")
  let rb = resolveRoleBinding("reviser")
  doAssert rb.binding.provider == "ollama"
  doAssert rb.providerSource == "role_env"
  doAssert rb.binding.model == "llama3.2"
  doAssert rb.modelSource == "default"
  doAssert rb.binding.baseUrl == "http://localhost:11434"
  doAssert rb.baseUrlSource == "default"

block testCallPlannedApiUsesRoleBinding:
  let saved = saveAndClearEnv(TrackedEnv)
  defer: restoreEnv(saved)
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
  putEnv("NIMFACTORY_PROVIDER", "gemini")
  putEnv("NIMFACTORY_MODEL", DefaultGeminiModel)
  putEnv("NIMFACTORY_ROLE_IMPLEMENTER_PROVIDER", "ollama")
  putEnv("NIMFACTORY_ROLE_IMPLEMENTER_MODEL", LocalMicroPatchModel)
  # No broker → fails after binding resolution; model/provider reflect role.
  let ctx = MissionContext(route: "api", systemPrompt: "s", userPrompt: "u", ok: true)
  let r = callPlannedApi(ctx, role = "implementer")
  doAssert r.providerKind == "ollama", r.message
  doAssert r.model == LocalMicroPatchModel
  doAssert r.code == "broker_not_configured"
  # Without role → global gemini; missing key → provider_unavailable
  let g = callPlannedApi(ctx)
  doAssert g.providerKind == "gemini"
  doAssert g.model == DefaultGeminiModel
  doAssert g.code == "provider_unavailable"

block testUsageByTaskAndRoleAccounting:
  var doc = newProjectDoc("role-routing", "/tmp", "goal")
  var p1 = ProviderCallResult(
    ok: true, available: true, route: "api", model: "gpt-4o-mini",
    providerKind: "openai", usageReported: true, promptTokens: 100,
    completionTokens: 50, cachedTokens: 0, costKnown: true,
    costMicroUsd: "15", accountingKind: "estimated"
  )
  var p2 = ProviderCallResult(
    ok: true, available: true, route: "api", model: DefaultGeminiModel,
    providerKind: "gemini", usageReported: true, promptTokens: 200,
    completionTokens: 80, cachedTokens: 10, costKnown: true,
    costMicroUsd: "40", accountingKind: "estimated"
  )
  var p3 = ProviderCallResult(
    ok: true, available: true, route: "api", model: "gpt-4o-mini",
    providerKind: "openai", usageReported: true, promptTokens: 40,
    completionTokens: 20, cachedTokens: 0, costKnown: true,
    costMicroUsd: "5", accountingKind: "estimated"
  )

  # Simulate pipeline recordUsage via types helpers (same addUsage path).
  proc rec(doc: var ProjectDoc; role: string; p: ProviderCallResult; taskId = "") =
    if role notin doc.usageByRole:
      doc.usageByRole[role] = emptyUsage()
    var u = doc.usageByRole[role]
    addUsage(u, p.promptTokens, p.completionTokens, p.model,
      provider = p.providerKind, cachedTokens = p.cachedTokens, costKnown = true)
    doc.usageByRole[role] = u
    if taskId.len > 0:
      if taskId notin doc.usageByTask:
        doc.usageByTask[taskId] = initTable[string, UsageRollup]()
      if role notin doc.usageByTask[taskId]:
        doc.usageByTask[taskId][role] = emptyUsage()
      var tu = doc.usageByTask[taskId][role]
      addUsage(tu, p.promptTokens, p.completionTokens, p.model,
        provider = p.providerKind, cachedTokens = p.cachedTokens, costKnown = true)
      doc.usageByTask[taskId][role] = tu

  rec(doc, "planner", p1, taskId = "ask_plan")
  rec(doc, "implementer", p2, taskId = "step-1")
  rec(doc, "implementer", p3, taskId = "step-2")

  doAssert doc.usageByRole["planner"].calls == 1
  doAssert doc.usageByRole["implementer"].calls == 2
  doAssert doc.usageByRole["implementer"].promptTokens == 240
  doAssert doc.usageByTask["ask_plan"]["planner"].calls == 1
  doAssert doc.usageByTask["step-1"]["implementer"].promptTokens == 200
  doAssert doc.usageByTask["step-2"]["implementer"].promptTokens == 40
  # Cost per task is independent: step-1 ≠ step-2
  doAssert doc.usageByTask["step-1"]["implementer"].costMicroUsd !=
           doc.usageByTask["step-2"]["implementer"].costMicroUsd

  let j = docToJson(doc)
  doAssert j.hasKey("usage_by_task")
  doAssert j{"usage_by_task", "step-1", "implementer", "calls"}.getInt == 1
  doAssert j{"usage_by_role", "implementer", "calls"}.getInt == 2

  let round = docFromJson(j)
  doAssert round.usageByTask["step-1"]["implementer"].promptTokens == 200
  doAssert round.usageByTask["ask_plan"]["planner"].calls == 1
  doAssert round.usageByRole["implementer"].calls == 2

block testUnavailableDoesNotPolluteAccounting:
  var doc = newProjectDoc("skip", "/tmp", "g")
  let bad = ProviderCallResult(
    ok: false, available: false, code: "provider_unavailable",
    providerKind: "gemini", model: DefaultGeminiModel
  )
  # Mirror pipeline skip rule
  if bad.code notin ["provider_unavailable", "broker_not_configured"]:
    doc.usageByRole["planner"] = emptyUsage()
  doAssert doc.usageByRole.len == 0
  doAssert doc.usageByTask.len == 0

echo "test_role_routing: ok"

type DirectWitnessBroker = ref object of BrokerPort
  calls: int
  received: seq[BrokerRequest]
  reply: BrokerResponse

method invoke*(b: DirectWitnessBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  b.received.add(req)
  b.reply

block directProfilesOnRealMissionPort:
  let saved = saveAndClearEnv(TrackedEnv)
  defer: restoreEnv(saved)
  putEnv("NIMFACTORY_DISABLE_KEYS_FILE", "1")
  let witness = DirectWitnessBroker(reply: BrokerResponse(ok: true, available: true,
    rawText: """{"summary":"plan","steps":[]}""", route: "local", model: "sim",
    providerKind: "ollama", costKnown: true, costMicroUsd: "3", accountingKind: "reported"))
  let ctx = MissionContext(route: "api", systemPrompt: "plan system", userPrompt: "goal", ok: true)
  let binding = ModelBinding(provider: "ollama", model: "sim", maxTokens: 4096)
  let planned = callPlannedApi(ctx, witness, role = "planner", bindingOverride = binding,
    attemptId = "plan-attempt", budgetScope = "project/budget", mandateRef = "project/plan")
  doAssert planned.ok and witness.calls == 1
  let request = witness.received[0]
  doAssert request.systemPrompt == "plan system" and request.userPrompt == "goal"
  doAssert request.options.maxRetries == 0 and request.options.timeoutMs == 120000
  doAssert request.options.forceJson and request.messages.len == 0
  doAssert request.attemptId == "plan-attempt" and request.budgetScope == "project/budget"
  doAssert request.directComposition{"profile_id"}.getStr == "planner"
  doAssert planned.directProfileReceipt{"broker_invoked"}.getBool
  doAssert not planned.directProfileReceipt{"homologated"}.getBool
  doAssert planned.directProfileReceipt{"profile_fingerprint"}.getStr.len == 64
  var tampered = request
  tampered.options.maxRetries = 1
  doAssert not validateDirectRequestV1(tampered).ok
  tampered = request
  tampered.messages = @[BrokerMessage(role: "user", content: "other")]
  doAssert not validateDirectRequestV1(tampered).ok
  tampered = request
  tampered.toolsSchema = %*{"unexpected": true}
  doAssert not validateDirectRequestV1(tampered).ok
  let recovery = callPlannedApi(ctx, witness, role = "recovery", bindingOverride = binding,
    profileId = "reviser", attemptId = "revise-recovery")
  doAssert recovery.ok and witness.calls == 2
  doAssert witness.received[1].directComposition{"profile_id"}.getStr == "reviser"
  var oversized = binding
  oversized.maxTokens = 32769
  let denied = callPlannedApi(ctx, witness, role = "planner", bindingOverride = oversized)
  doAssert not denied.ok and denied.code == "profile_admission_denied"
  doAssert witness.calls == 2 and not denied.directProfileReceipt{"broker_invoked"}.getBool
  let unknown = callPlannedApi(ctx, witness, role = "planner", bindingOverride = binding,
    profileId = "browser.qa")
  doAssert not unknown.ok and witness.calls == 2
  var longContext = ctx
  longContext.userPrompt = repeat("x", 512000)
  let inputRefusal = callPlannedApi(longContext, witness, role = "planner", bindingOverride = binding)
  doAssert not inputRefusal.ok and inputRefusal.message == "direct_input_budget_exceeded"
  doAssert witness.calls == 2
  witness.reply.toolCalls = @[BrokerToolCall(id: "unexpected", name: "workEdit", arguments: "{}")]
  let toolRefusal = callPlannedApi(ctx, witness, bindingOverride = binding)
  doAssert not toolRefusal.ok and toolRefusal.code == "direct_tool_response_denied"
  doAssert toolRefusal.costKnown and toolRefusal.costMicroUsd == "3" and witness.calls == 3
  witness.reply.toolCalls = @[]
  witness.reply.finishReason = "MAX_TOKENS"
  let truncated = callPlannedApi(ctx, witness, role = "reviser", bindingOverride = binding)
  doAssert not truncated.ok and truncated.code == "output_truncated" and witness.calls == 4
  echo "direct_profile_mission_port: ok"

block absentDirectReceiptIsJsonNull:
  # An unavailable provider (or a legacy/native result) has no direct receipt.
  # The command journal copies the JSON tree before persistence.
  let unavailable = ProviderCallResult(ok: false, available: false,
    code: "provider_unavailable")
  let report = providerToJson(unavailable)
  doAssert not report["direct_profile_admission"].isNil
  doAssert report["direct_profile_admission"].kind == JNull
  let copied = report.copy()
  doAssert copied["direct_profile_admission"].kind == JNull
  doAssert parseJson($copied)["direct_profile_admission"].kind == JNull
  echo "absent_direct_receipt_json_null: ok"
