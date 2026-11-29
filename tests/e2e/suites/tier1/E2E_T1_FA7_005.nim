import std/[options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA7-005",
  "tier": 1,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-02"],
  "title": "Synthetic .keys loader, env precedence, redactSecrets, and MockLlmServer header redaction",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 30
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()

  let synRepo = ensureWorkSubdir(ctx, "syn_repo")
  writeFile(synRepo / ".keys", "# comment line\nexport\tOPENAI_API_KEY=\"sk-syn-test-key-1234567890\" # trailing\n")
  var env1 = initTable[string, string]()
  let (ok1, src1) = loadOpenaiKeySafely(synRepo, env1)
  t.check(ok1, "loadOpenaiKeySafely failed on synthetic .keys: " & src1)
  t.check(env1.getOrDefault("OPENAI_API_KEY") == "sk-syn-test-key-1234567890", "parsed key mismatch")
  t.check(src1.startsWith("file:"), "expected file: source, got " & src1)

  # Env precedence over file
  var env2 = {"OPENAI_API_KEY": "sk-env-precedence-99999999"}.toTable
  let (ok2, src2) = loadOpenaiKeySafely(synRepo, env2)
  t.check(ok2 and src2 == "env:OPENAI_API_KEY", "env precedence failed: " & src2)
  t.check(env2["OPENAI_API_KEY"] == "sk-env-precedence-99999999", "env key overwritten")

  let redacted = redactSecrets("Authorization: Bearer tok_secret_abc sk-syn-test-key-1234567890 OPENAI_API_KEY=rawval123")
  t.check("sk-syn-test-key-1234567890" notin redacted, "sk token leaked in redactSecrets")
  t.check("tok_secret_abc" notin redacted, "Bearer token leaked in redactSecrets")
  t.check("rawval123" notin redacted, "OPENAI_API_KEY value leaked in redactSecrets")
  t.check("[REDACTED]" in redacted, "missing [REDACTED] marker")

  let srv = newMockLlmServer().start()
  try:
    let client = StudioSession.attach(srv.baseUrl)
    let hdrs = {
      "Content-Type": "application/json",
      "Authorization": "Bearer sk-mock-header-secret-111111",
      "X-Api-Key": "secret-x-api-key",
      "Api-Key": "secret-api-key",
    }.toTable
    let r = client.probeRaw("POST", "/v1/chat/completions", body = some("{\"messages\":[{\"role\":\"user\",\"content\":\"hi\"}]}"), headers = hdrs)
    t.check(r.status == 200, "MockLlmServer probe failed")
    let reqs = srv.requests()
    t.check(reqs.len == 1, "expected 1 recorded request")
    if reqs.len == 1:
      for k, v in reqs[0].headers.pairs:
        if k.toLowerAscii() in ["authorization", "x-api-key", "api-key"]:
          t.check(v == "[REDACTED]", "header " & k & " not redacted: " & v)
  finally:
    srv.destroy()

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
