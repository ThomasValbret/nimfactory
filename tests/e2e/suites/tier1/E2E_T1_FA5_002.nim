import std/[json, options, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA5-002",
  "tier": 1,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "MockLlmServer OpenAI and Ollama endpoints, role routing, and FIFO queue behave faithfully",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let srv = newMockLlmServer().start()
  try:
    let env = srv.envOverrides()
    t.check(env.hasKey("OPENAI_BASE_URL"), "missing OPENAI_BASE_URL")
    t.check(env.hasKey("OPENAI_API_BASE"), "missing OPENAI_API_BASE")
    t.check(env.hasKey("OLLAMA_HOST"), "missing OLLAMA_HOST")
    t.check(env.getOrDefault("OPENAI_API_KEY", "").startsWith("sk-mock-"), "OPENAI_API_KEY must start with sk-mock-")

    let client = StudioSession.attach(srv.baseUrl)
    let hdrs = {"Content-Type": "application/json"}.toTable

    t.check(client.probeRaw("GET", "/v1/models").status == 200, "GET /v1/models != 200")
    t.check(client.probeRaw("GET", "/api/tags").status == 200, "GET /api/tags != 200")
    t.check(client.probeRaw("GET", "/api/version").status == 200, "GET /api/version != 200")

    let rPlan = client.probeRaw(
      "POST", "/v1/chat/completions",
      body = some("{\"model\":\"gpt-4o-mini\",\"messages\":[{\"role\":\"user\",\"content\":\"role: planificateur\"}]}"),
      headers = hdrs,
    )
    t.check(rPlan.status == 200 and rPlan.jsonData.isSome, "POST /v1/chat/completions failed")
    if rPlan.jsonData.isSome:
      t.check(jsonInt(rPlan.jsonData.get().getOrDefault("usage"), "prompt_tokens") == 140, "planificateur prompt_tokens != 140")

    let rFix = client.probeRaw(
      "POST", "/api/chat",
      body = some("{\"model\":\"qwen2.5-coder:7b\",\"messages\":[{\"role\":\"user\",\"content\":\"software_fix\"}]}"),
      headers = hdrs,
    )
    t.check(rFix.status == 200 and rFix.jsonData.isSome, "POST /api/chat failed")
    if rFix.jsonData.isSome:
      t.check(jsonInt(rFix.jsonData.get(), "prompt_eval_count") == 160, "software_fix prompt_eval_count != 160")

    let rGen = client.probeRaw(
      "POST", "/api/generate",
      body = some("{\"model\":\"qwen2.5-coder:7b\",\"prompt\":\"réalisation step\"}"),
      headers = hdrs,
    )
    t.check(rGen.status == 200 and rGen.jsonData.isSome, "POST /api/generate failed")
    if rGen.jsonData.isSome:
      t.check(jsonInt(rGen.jsonData.get(), "prompt_eval_count") == 180, "réalisation prompt_eval_count != 180")

    srv.enqueue(initMockResponse("queued-ok", promptTokens = 11, completionTokens = 7))
    let rResp = client.probeRaw(
      "POST", "/v1/responses",
      body = some("{\"model\":\"gpt-4o-mini\",\"input\":\"hello\"}"),
      headers = hdrs,
    )
    t.check(rResp.status == 200 and rResp.jsonData.isSome, "POST /v1/responses failed")
    if rResp.jsonData.isSome:
      t.check(jsonStr(rResp.jsonData.get(), "output_text") == "queued-ok", "output_text != queued-ok")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
