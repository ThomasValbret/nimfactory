import std/[json, options, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA5-004",
  "tier": 2,
  "feature_area": "E2E-FA5",
  "covered_features": ["F-13"],
  "title": "MockLlmServer direct probe of all 7 fault modes and literal role_map fallback",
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
    let client = StudioSession.attach(srv.baseUrl)
    let hdrs = {"Content-Type": "application/json"}.toTable
    let body = some("{\"model\":\"gpt-4o-mini\",\"messages\":[{\"role\":\"user\",\"content\":\"hello\"}]}")

    for (fm, expCode) in [("http_401", 401), ("http_429", 429), ("http_500", 500)]:
      srv.setFaultMode(fm)
      let r = client.probeRaw("POST", "/v1/chat/completions", body = body, headers = hdrs)
      t.check(r.status == expCode, fm & " expected HTTP " & $expCode & ", got " & $r.status)

    srv.setFaultMode("malformed_json")
    let rMal = client.probeRaw("POST", "/v1/chat/completions", body = body, headers = hdrs)
    t.check(rMal.jsonData.isNone, "malformed_json unexpectedly parsed as valid JSON")

    srv.setFaultMode("empty_content")
    let rEmpty = client.probeRaw("POST", "/v1/chat/completions", body = body, headers = hdrs)
    t.check(rEmpty.status == 200 and rEmpty.jsonData.isSome, "empty_content HTTP failed")
    if rEmpty.jsonData.isSome:
      let content = rEmpty.jsonData.get()["choices"][0]["message"]["content"].getStr("x")
      t.check(content == "", "empty_content expected empty string, got: " & content)

    srv.setFaultMode("drop_connection")
    var sawDrop = false
    try:
      discard client.probeRaw("POST", "/v1/chat/completions", body = body, headers = hdrs)
    except IOError:
      sawDrop = true
    t.check(sawDrop, "drop_connection did not raise IOError")

    srv.setFaultMode("slow_timeout")
    srv.setSlowDelay(0.4)
    var sawSlow = false
    try:
      discard client.probeRaw("POST", "/v1/chat/completions", body = body, headers = hdrs, timeoutS = 0.1)
    except CatchableError:
      sawSlow = true
    t.check(sawSlow, "slow_timeout did not raise timeout/IO error within 0.1s")

    srv.setFaultMode("none")
    srv.setRoleMap({"foo[bar": "literal-hit"}.toTable)
    let rLit = client.probeRaw("POST", "/v1/chat/completions", body = some("{\"messages\":[{\"role\":\"user\",\"content\":\"match foo[bar here\"}]}"), headers = hdrs)
    t.check(rLit.jsonData.isSome and rLit.jsonData.get()["choices"][0]["message"]["content"].getStr() == "literal-hit", "literal roleMap hit failed")
    let rMiss = client.probeRaw("POST", "/v1/chat/completions", body = some("{\"messages\":[{\"role\":\"user\",\"content\":\"unrelated\"}]}"), headers = hdrs)
    t.check(rMiss.jsonData.isSome and "default mock response" in rMiss.jsonData.get()["choices"][0]["message"]["content"].getStr(), "literal roleMap miss fallback failed")
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
