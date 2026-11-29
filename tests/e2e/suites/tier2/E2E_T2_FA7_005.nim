import std/[options, os, strutils, tables]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T2-FA7-005",
  "tier": 2,
  "feature_area": "E2E-FA7",
  "covered_features": ["F-02"],
  "title": "runCli redacts sk-* tokens, Bearer tokens, OPENAI_API_KEY=, and custom env secrets across stdout/stderr/parseErrors",
  "mode": "offline",
  "requires_toolchains": ["nim"],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

const StubSource = """
stdout.writeLine("{\"bad_json\": \"sk-real-secret-token-999999\"")
stdout.writeLine("env_leak=sk-custom-env-secret-987654")
stderr.writeLine("Authorization: Bearer leaked-bearer-tok OPENAI_API_KEY=sk-env-leak-1234567890")
quit(2)
"""

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let stubSrc = ctx.workdir / "echo_secret_stub.nim"
  let stubBin = ctx.workdir / "echo_secret_stub"
  let stubNc = ctx.workdir / "nc_echo_secret"
  writeFile(stubSrc, StubSource)
  let nimExe = findExe("nim")
  let comp = runCli(
    ["c", "--hints:off", "--warnings:off", "--nimcache:" & stubNc, "-o:" & stubBin, stubSrc],
    cwd = some(ctx.workdir),
    binary = some(nimExe),
  )
  t.check(comp.returncode == 0, "compile echo_secret_stub failed: " & comp.stderrRaw)

  if comp.returncode == 0:
    let res = runCli(
      ["x"],
      cwd = some(ctx.workdir),
      env = {"OPENAI_API_KEY": "sk-custom-env-secret-987654"}.toTable,
      binary = some(stubBin),
    )
    t.check(res.returncode == 2, "expected rc=2, got " & $res.returncode)
    t.check(res.stdoutParseErrors.len > 0, "expected stdoutParseErrors > 0")
    let combined = res.stdoutRaw & "\n" & res.stderrRaw & "\n" & res.stdoutParseErrors.join("\n")
    for rawSecret in [
      "sk-real-secret-token-999999",
      "leaked-bearer-tok",
      "sk-env-leak-1234567890",
      "sk-custom-env-secret-987654",
    ]:
      t.check(rawSecret notin combined, "raw secret leaked: " & rawSecret)

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
