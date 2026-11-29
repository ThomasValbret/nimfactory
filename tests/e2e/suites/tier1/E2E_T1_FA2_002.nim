import std/[json, options, os, strutils]
import lib/e2e_lib
import fixtures/tier1_2/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T1-FA2-002",
  "tier": 1,
  "feature_area": "E2E-FA2",
  "covered_features": ["F-07", "F-08"],
  "title": "CLI run, inspect, and events emit monotonic epochs and complete NDJSON lifecycle",
  "mode": "requires_binary",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 60
}
"""

proc runCase(ctx: CaseContext): TestOutcome =
  let cliOpt = resolveCli(ctx)
  if cliOpt.isNone:
    return skipBinaryMissing(ctx)

  var t = initCheckTracker()
  let driver = initCliDriver(ctx.repoRoot, binary = cliOpt)
  let graph = ctx.repoRoot / "recipes" / "m1_diamond.json"
  let input = ctx.repoRoot / "tests" / "fixtures" / "m1" / "input.json"
  let store = ctx.workdir / "run_store.db"

  let runRes = driver.runGraph(graph, store, "r1", inputPath = some(input))
  t.check(runRes.returncode == 0, "runGraph rc=" & $runRes.returncode & " stderr=" & runRes.stderrRaw)
  t.check(runRes.stdoutParseErrors.len == 0, "runGraph stdout NDJSON errors: " & runRes.stdoutParseErrors.join(", "))
  if runRes.lastJson.isSome:
    let j = runRes.lastJson.get()
    t.check(jsonStr(j, "status") == "completed", "expected completed, got: " & jsonStr(j, "status"))
    t.check(jsonInt(j, "activation_commits", -1) == 5, "expected activation_commits=5, got: " & $j.getOrDefault("activation_commits"))
  else:
    t.check(false, "runGraph emitted no JSON")

  let inspRes = driver.inspectRun(store, "r1")
  t.check(inspRes.returncode == 0, "inspectRun rc=" & $inspRes.returncode)
  if inspRes.lastJson.isSome:
    let ij = inspRes.lastJson.get()
    t.check(jsonStr(ij, "command") == "inspect", "inspect command mismatch")
    t.check(jsonInt(ij.getOrDefault("run"), "epoch", 0) >= 1, "inspect run.epoch < 1")
  else:
    t.check(false, "inspectRun emitted no JSON")

  let evRes = driver.events(store, "r1")
  t.check(evRes.returncode == 0, "events rc=" & $evRes.returncode)
  t.check(evRes.stdoutParseErrors.len == 0, "events stdout NDJSON errors")
  t.check(evRes.ndjsonRecords.len >= 6, "expected >= 6 event records, got: " & $evRes.ndjsonRecords.len)
  if evRes.lastJson.isSome:
    t.check(jsonStr(evRes.lastJson.get(), "kind") == "run_completed", "last event kind != run_completed: " & jsonStr(evRes.lastJson.get(), "kind"))
  else:
    t.check(false, "events emitted no JSON")

  trackerToOutcome(ctx, t)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
