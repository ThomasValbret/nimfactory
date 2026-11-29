import std/[json, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA6-001",
  "tier": 2,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-16"],
  "title": "Telemetry extractor handles unknown cost strings, negative floats, NaN/Inf, and overflow as unknown with cost 0",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let path = ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier1_2" / "telemetry" / "events_unknown_edge.jsonl"
  var events: seq[JsonNode] = @[]
  for line in readFile(path).splitLines():
    let s = line.strip()
    if s.len > 0:
      events.add(parseJson(s))

  events.add(%*{"estimated_usd": NaN})
  events.add(%*{"estimated_usd": Inf})
  events.add(%*{"estimated_usd": -Inf})
  events.add(%*{"estimated_usd": 1e306})

  let tel = extractTelemetryFromNdjson(events)
  t.check(tel.accountingKind == "unknown", "expected accountingKind=unknown, got: " & tel.accountingKind)
  t.check(tel.costMicroUsd == "0", "expected costMicroUsd=0, got: " & tel.costMicroUsd)

  trackerToOutcome(ctx, t, telemetry = tel)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
