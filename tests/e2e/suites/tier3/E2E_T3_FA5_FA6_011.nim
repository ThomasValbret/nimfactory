import std/[json, options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA5-FA6-011",
  "tier": 3,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13", "F-16"],
  "title": "Pairwise FA5xFA6: Offline MockLlmServer fault handling, BudgetGuard micro-USD, and TelemetryRecord aggregation",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 45,
  "description": "Pure offline pairwise check exercising MockLlmServer OpenAI/Ollama protocol + faults paired with BudgetGuard micro-USD settlement/unknown retention and NDJSON telemetry."
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let ledgerPath = ctx.workdir / "pairwise_budget.json"
  let guard = initBudgetGuard(ledgerPath, maxEur = 10.0, usdToEur = 0.95)
  var telRecords: seq[TelemetryRecord] = @[]

  let mockSrv = newMockLlmServer().start()
  try:
    let env = mockSrv.envOverrides()
    t.check(env.getOrDefault("OPENAI_BASE_URL", "").endsWith("/v1"), "missing OPENAI_BASE_URL /v1")
    t.check(env.getOrDefault("OLLAMA_HOST", "").len > 0, "missing OLLAMA_HOST")

    # 1. Pre-send skip -> releaseBeforeSend leaves 0 committed
    let rSkip = guard.reserve("run-pw-1", 500_000'i64, note = "pre_send_skip")
    discard guard.releaseBeforeSend(rSkip, reason = "pre_send_cancel")
    t.check(guard.status()["committed_micro_usd"].getStr() == "0", "released reservation still committed")

    # 2. Successful OpenAI chat/completions call -> settle exact gpt-4o-mini micro-USD
    let rOk = guard.reserve("run-pw-1", 100_000'i64, note = "openai_call")
    let chatResp = httpPostJson(
      mockSrv.baseUrl,
      "/v1/chat/completions",
      %*{
        "model": "gpt-4o-mini",
        "messages": [{"role": "system", "content": "Tu es le planificateur"}],
      },
    )
    t.check(chatResp.ok and chatResp.json.isSome, "OpenAI mock call failed: " & chatResp.err)
    if chatResp.json.isSome:
      let usage = chatResp.json.get()["usage"]
      let pTok = usage["prompt_tokens"].getBiggestInt()
      let cTok = usage["completion_tokens"].getBiggestInt()
      let expectedMicro = estimateGpt4oMiniMicroUsd(pTok, cTok)
      discard guard.settle(rOk, promptTokens = pTok, completionTokens = cTok, actualMicroUsd = some(expectedMicro))
      let evNode = %*{
        "usage": {"prompt_tokens": pTok, "completion_tokens": cTok},
        "cost_microusd": $expectedMicro,
        "accounting_kind": "reported",
      }
      let telOk = extractTelemetryFromNdjson([evNode], wallClockMs = 18)
      telRecords.add(telOk)
      t.check(telOk.costMicroUsd == $expectedMicro, "telemetry micro-USD mismatch")
      t.check(telOk.accountingKind == "reported", "expected reported accountingKind")

    # 3. Ollama call + fault drop_connection -> markUnknown retains full reservation
    let olResp = httpPostJson(
      mockSrv.ollamaHost,
      "/api/chat",
      %*{
        "model": "qwen2.5-coder:7b",
        "messages": [{"role": "user", "content": "réalisation step"}],
      },
    )
    t.check(olResp.ok and olResp.json.isSome, "Ollama mock call failed: " & olResp.err)

    let rDrop = guard.reserve("run-pw-2", 250_000'i64, note = "drop_conn_call")
    mockSrv.setFaultMode("drop_connection")
    let dropResp = httpPostJson(
      mockSrv.baseUrl,
      "/v1/chat/completions",
      %*{
        "model": "gpt-4o-mini",
        "messages": [{"role": "user", "content": "test drop"}],
      },
      timeoutMs = 2000,
    )
    t.check(not dropResp.ok, "drop_connection unexpectedly succeeded")
    discard guard.markUnknown(rDrop, "drop_connection")

    let st = guard.status()
    t.check(st["unknown_micro_usd"].getStr() == "250000", "unknown_micro_usd mismatch: " & $st)
    t.check(parseMicroUsd(st["spent_micro_usd"]) > 0'i64, "spent_micro_usd should be > 0")

    let unkEv = %*{"status": "unknown", "accounting_kind": "unknown", "usage": {"prompt_tokens": 25, "completion_tokens": 0}}
    telRecords.add(extractTelemetryFromNdjson([unkEv], wallClockMs = 12))
    let agg = aggregateTelemetry(telRecords)
    t.check(agg.accountingKind == "unknown", "aggregated accountingKind must preserve unknown dominance")
    t.check(agg.totalTokens > 0, "aggregated totalTokens should be > 0")
  finally:
    mockSrv.destroy()

  trackerToOutcome(ctx, t, telemetry = aggregateTelemetry(telRecords))

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
