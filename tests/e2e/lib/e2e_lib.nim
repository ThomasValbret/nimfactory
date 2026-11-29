## NimFactory opaque-box E2E test harness library (100% pure Nim stdlib).

import std/[json, os, parseopt, strutils, tables]
import ./budget_guard
import ./cli_driver
import ./discovery
import ./mock_llm
import ./security_checks
import ./studio_driver
import ./telemetry
import ./types

export budget_guard
export cli_driver
export discovery
export mock_llm
export security_checks
export studio_driver
export telemetry
export types

proc checkAnyRealApiKey*(ctx: CaseContext): tuple[ok: bool, reason: string] =
  if not ctx.realApiEnabled:
    return (false, "real_api_enabled is false")
  let geminiKey = ctx.realApiEnv.getOrDefault("GEMINI_API_KEY", "").strip()
  let openaiKey = ctx.realApiEnv.getOrDefault("OPENAI_API_KEY", "").strip()
  if geminiKey.len == 0 and openaiKey.len == 0:
    return (false, "GEMINI_API_KEY and OPENAI_API_KEY missing from ctx.realApiEnv")
  (true, "ready")

proc e2eCaseMain*(caseSpecJson: string; runFn: proc(ctx: CaseContext): TestOutcome) =
  var describeOnly = false
  var ctxPath = ""
  var outPath = ""

  var p = initOptParser(commandLineParams())
  while true:
    p.next()
    case p.kind
    of cmdEnd:
      break
    of cmdLongOption, cmdShortOption:
      case p.key
      of "describe":
        describeOnly = true
      of "ctx":
        ctxPath = p.val
      of "out":
        outPath = p.val
      else:
        stderr.writeLine("Unknown option for nim_case: --" & p.key)
        quit(2)
    of cmdArgument:
      stderr.writeLine("Unexpected positional argument for nim_case: " & p.key)
      quit(2)

  if describeOnly:
    stdout.write(caseSpecJson)
    if not caseSpecJson.endsWith("\n"):
      stdout.write("\n")
    quit(0)

  if ctxPath.len == 0 or outPath.len == 0:
    stderr.writeLine("Usage: <nim_case_bin> (--describe | --ctx:<path> --out:<path>)")
    quit(2)

  let ctxNode = parseJson(readFile(ctxPath))
  let ctx = caseContextFromJson(ctxNode)
  for secretEnvKey in ["GEMINI_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "NIMFACTORY_API_KEY"]:
    if ctx.realApiEnv.hasKey(secretEnvKey):
      registerSecret(ctx.realApiEnv[secretEnvKey])

  var sw = initStopwatch()
  sw.start()
  var outcome: TestOutcome
  try:
    outcome = runFn(ctx)
    if outcome.telemetry.wallClockMs == 0:
      outcome.telemetry.wallClockMs = sw.stop()
    outcome.message = redactSecrets(outcome.message)
    outcome.telemetry.notes = redactSecrets(outcome.telemetry.notes)
  except CatchableError as exc:
    outcome = initTestOutcome(
      caseId = ctx.caseSpec.id,
      tier = ctx.caseSpec.tier,
      featureArea = ctx.caseSpec.featureArea,
      status = tsError,
      message = redactSecrets("Unhandled exception in nim_case: " & exc.msg),
      assertionsFailed = 1,
      telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
    )

  writeFile(outPath, toSortedJsonString(outcome.toJson()))
