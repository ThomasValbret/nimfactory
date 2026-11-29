import std/[json, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA6-002",
  "tier": 1,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16"],
  "title": "Telemetry NDJSON extraction, Stopwatch timing, aggregation, and sorted JSON summary writing",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let jsonlPath = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier1_2" / "telemetry" / "events_reported.jsonl"
  var events: seq[JsonNode] = @[]
  for line in readFile(jsonlPath).splitLines():
    let s = line.strip()
    if s.len > 0:
      events.add(parseJson(s))

  var sw = initStopwatch()
  sw.start()
  sleep(15)
  let elapsed = sw.stop()
  t.check(elapsed >= 10, "Stopwatch elapsedMs unexpectedly small: " & $elapsed)

  let tel = extractTelemetryFromNdjson(events, wallClockMs = elapsed)
  t.check(tel.promptTokens == 350, "promptTokens != 350, got " & $tel.promptTokens)
  t.check(tel.completionTokens == 115, "completionTokens != 115, got " & $tel.completionTokens)
  t.check(tel.cachedTokens == 20, "cachedTokens != 20, got " & $tel.cachedTokens)
  t.check(tel.reasoningTokens == 5, "reasoningTokens != 5, got " & $tel.reasoningTokens)
  t.check(tel.totalTokens == 465, "totalTokens != 465, got " & $tel.totalTokens)
  t.check(tel.costMicroUsd == "550", "costMicroUsd != 550, got " & tel.costMicroUsd)
  t.check(tel.accountingKind == "estimated", "accountingKind != estimated, got " & tel.accountingKind)

  let agg = aggregateTelemetry([tel, initTelemetryRecord(wallClockMs = 5, promptTokens = 10, completionTokens = 5, totalTokens = 15, costMicroUsd = "50", accountingKind = "reported")])
  t.check(agg.costMicroUsd == "600", "aggregate costMicroUsd != 600")
  t.check(agg.accountingKind == "estimated", "aggregate accountingKind != estimated")

  let summary = initSuiteSummary(
    runId = "tel_test",
    timestampUtc = "2026-11-28T18:00:00Z",
    repoHead = "head",
    mode = "offline",
    realApiEnabled = false,
    strictBinaries = false,
    telemetryTotals = agg,
  )
  let outPath = ctx.workdir / "summary.json"
  discard writeSummaryReport(summary, outPath)
  t.check(fileExists(outPath), "summary report missing")
  if fileExists(outPath):
    let doc = parseJsonStrict(readFile(outPath), outPath)
    t.check(jsonStr(doc, "schema") == SummarySchema, "summary schema mismatch")

  trackerToOutcome(ctx, t, telemetry = tel)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
