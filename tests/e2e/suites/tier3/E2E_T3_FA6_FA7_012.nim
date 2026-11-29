import std/[os, osproc, streams, strutils, tables]
import lib/e2e_lib
import fixtures/tier3_4/helpers

const CaseSpecJson* = """
{
  "schema": "nimfactory.e2e-case/0.1",
  "id": "E2E-T3-FA6-FA7-012",
  "tier": 3,
  "feature_area": "E2E-FA6",
  "covered_features": ["F-02", "F-16"],
  "title": "Pairwise FA6xFA7: Offline Telemetry, BudgetGuard ledger redaction, and .keys/OSS security checks",
  "mode": "offline",
  "requires_toolchains": [],
  "runner_kind": "nim_case",
  "timeout_sec": 45,
  "description": "Pure offline pairwise check verifying synthetic .keys isolation, loadOpenaiKeySafely + redactSecrets parity across BudgetGuard/SuiteSummary, and live repo .keys/OSS compliance."
}
"""

proc runGitSilent(repo: string; args: openArray[string]): int =
  let p = startProcess("git", args = @["-C", repo] & @args, options = {poUsePath, poStdErrToStdOut})
  discard p.outputStream.readAll()
  result = p.waitForExit()
  p.close()

proc runCase(ctx: CaseContext): TestOutcome =
  var t = initCheckTracker()
  let canary = "sk-e2e-canary-pairwise-secret-987654"

  # 1. Synthetic repo .keys isolation + loadOpenaiKeySafely + redaction
  let synRepo = ensureWorkSubdir(ctx, "syn_repo")
  t.check(runGitSilent(synRepo, ["init"]) == 0, "git init failed in workdir")
  discard runGitSilent(synRepo, ["config", "user.email", "e2e@example.local"])
  discard runGitSilent(synRepo, ["config", "user.name", "E2E"])
  writeFile(synRepo / ".gitignore", ".keys\n")
  writeFile(synRepo / ".keys", "export OPENAI_API_KEY=\"" & canary & "\" # synthetic\n")
  writeFile(synRepo / "nimfactory.nimble", "version = \"0.1.0\"\nlicense = \"Apache-2.0\"\n")
  discard runGitSilent(synRepo, ["add", ".gitignore", "nimfactory.nimble"])
  discard runGitSilent(synRepo, ["commit", "-m", "init"])

  let synKeys = checkKeysSecurity(synRepo)
  t.check(synKeys.ok, "synthetic .keys check failed: " & synKeys.findings.join(", "))
  let synOss = checkOssLicense(synRepo)
  t.check(synOss.ok, "synthetic OSS check failed: " & synOss.findings.join(", "))

  var envTab = initTable[string, string]()
  let (loadedOk, loadSrc) = loadOpenaiKeySafely(synRepo, envTab)
  t.check(loadedOk, "loadOpenaiKeySafely failed on synthetic .keys")
  t.check(canary notin loadSrc, "secret leaked in loadOpenaiKeySafely source string")
  t.check(envTab.getOrDefault("OPENAI_API_KEY", "") == canary, "loaded key mismatch")

  # 2. BudgetGuard + SuiteSummary + redactSecrets never expose canary
  let ledgerPath = ctx.workdir / "redacted_ledger.json"
  let guard = initBudgetGuard(ledgerPath, maxEur = 10.0, usdToEur = 0.95)
  let r1 = guard.reserve("run-sec-1", 200_000'i64, note = "sec_audit")
  discard guard.settle(r1, promptTokens = 300, completionTokens = 100)
  let ledgerRaw = readFile(ledgerPath)
  t.check(canary notin ledgerRaw, "secret leaked in budget ledger")

  let rec = initTelemetryRecord(
    wallClockMs = 25,
    promptTokens = 300,
    completionTokens = 100,
    totalTokens = 400,
    costMicroUsd = $estimateGpt4oMiniMicroUsd(300, 100),
    accountingKind = "reported",
    notes = redactSecrets("Authorization: Bearer " & canary & " OPENAI_API_KEY=" & canary),
  )
  t.check(canary notin rec.notes, "canary leaked into TelemetryRecord.notes")
  t.check("[REDACTED]" in rec.notes, "missing [REDACTED] marker in notes")

  let summaryPath = ctx.workdir / "summary_redacted.json"
  let summary = initSuiteSummary(
    runId = "run-sec-1",
    timestampUtc = "2026-11-28T00:00:00Z",
    repoHead = "head",
    mode = "offline",
    realApiEnabled = false,
    strictBinaries = false,
    telemetryTotals = rec,
  )
  discard writeSummaryReport(summary, summaryPath)
  t.check(canary notin readFile(summaryPath), "canary leaked in written SuiteSummary JSON")

  # 3. Live repository .keys & OSS compliance
  let liveKeys = checkKeysSecurity(ctx.repoRoot)
  t.check(liveKeys.ok, "live repo SEC-KEYS-01 failed: " & liveKeys.findings.join(", "))
  let liveOss = checkOssLicense(ctx.repoRoot)
  t.check(liveOss.ok, "live repo SEC-OSS-03 failed: " & liveOss.findings.join(", "))

  trackerToOutcome(ctx, t, telemetry = rec)

when isMainModule:
  e2eCaseMain(CaseSpecJson, runCase)
