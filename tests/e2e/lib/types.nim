## Core types, enums, constants, and JSON helpers for NimFactory opaque-box E2E harness.

import std/[algorithm, json, options, tables]

const
  CaseSchema* = "nimfactory.e2e-case/0.1"
  SummarySchema* = "nimfactory.e2e-summary/0.1"

  FeatureAreas* = @[
    "E2E-FA1",
    "E2E-FA2",
    "E2E-FA3",
    "E2E-FA4",
    "E2E-FA5",
    "E2E-FA6",
    "E2E-FA7",
  ]

  AllowedTiers* = @[1, 2, 3, 4]

  AllowedModes* = @[
    "offline",
    "requires_binary",
    "requires_studio",
    "real_api",
  ]

  AllowedRunnerKinds* = @[
    "declarative_cli",
    "studio_e2e",
    "security_audit",
    "nim_case",
  ]

  AllowedAccountingKinds* = @[
    "reported",
    "estimated",
    "unknown",
    "none",
  ]

  ValidCliExitCodes* = @[0, 2, 3, 4, 5, 130]

let
  TierMinCounts* = {
    1: 35,
    2: 35,
    3: 7,
    4: 5,
  }.toTable

  PerFaMinCounts* = {
    1: 5,
    2: 5,
  }.toTable

type
  TestStatus* = enum
    tsPass = "PASS"
    tsFail = "FAIL"
    tsSkipBinaryMissing = "SKIP_BINARY_MISSING"
    tsSkipToolchainMissing = "SKIP_TOOLCHAIN_MISSING"
    tsSkipBrowserMissing = "SKIP_BROWSER_MISSING"
    tsSkipRealApiDisabled = "SKIP_REAL_API_DISABLED"
    tsError = "ERROR"

  TelemetryRecord* = object
    wallClockMs*: int64
    promptTokens*: int64
    completionTokens*: int64
    cachedTokens*: int64
    reasoningTokens*: int64
    totalTokens*: int64
    costMicroUsd*: string
    accountingKind*: string
    notes*: string

  TestCaseSpec* = object
    id*: string
    tier*: int
    featureArea*: string
    coveredFeatures*: seq[string]
    title*: string
    mode*: string
    requiresToolchains*: seq[string]
    runnerKind*: string
    entrypoint*: string
    steps*: seq[JsonNode]
    expected*: JsonNode
    timeoutSec*: int
    sourcePath*: Option[string]
    requiresBrowser*: bool
    description*: string

  TestOutcome* = object
    caseId*: string
    tier*: int
    featureArea*: string
    status*: TestStatus
    exitCode*: Option[int]
    message*: string
    assertionsPassed*: int
    assertionsFailed*: int
    telemetry*: TelemetryRecord
    artifacts*: seq[string]
    details*: JsonNode

  CoverageReport* = object
    totalByTier*: Table[int, int]
    byFeatureAndTier*: Table[string, Table[int, int]]
    thresholds*: JsonNode
    passed*: bool
    violations*: seq[string]

  SuiteSummary* = object
    schema*: string
    runId*: string
    timestampUtc*: string
    repoHead*: string
    mode*: string
    realApiEnabled*: bool
    strictBinaries*: bool
    outcomes*: seq[TestOutcome]
    countsByStatus*: Table[string, int]
    telemetryTotals*: TelemetryRecord
    coverage*: Option[CoverageReport]
    ok*: bool

  CaseContext* = object
    repoRoot*: string
    workdir*: string
    caseSpec*: TestCaseSpec
    cliBinary*: Option[string]
    studioBinary*: Option[string]
    ledgerPath*: Option[string]
    runId*: string
    realApiEnabled*: bool
    realApiEnv*: Table[string, string]
    strictBinaries*: bool
    hasHeadlessBrowser*: bool

proc isDigitsOnly*(s: string): bool =
  if s.len == 0:
    return false
  for ch in s:
    if ch notin {'0'..'9'}:
      return false
  true

proc isSkip*(s: TestStatus): bool =
  s in {
    tsSkipBinaryMissing,
    tsSkipToolchainMissing,
    tsSkipBrowserMissing,
    tsSkipRealApiDisabled,
  }

proc isFailure*(s: TestStatus): bool =
  s in {tsFail, tsError}

proc parseTestStatus*(s: string): TestStatus =
  for val in TestStatus:
    if $val == s:
      return val
  raise newException(ValueError, "Invalid TestStatus: " & s)

proc sortJsonKeys*(node: JsonNode): JsonNode =
  if node.isNil:
    return newJNull()
  case node.kind
  of JObject:
    result = newJObject()
    var keys: seq[string] = @[]
    for k in node.keys:
      keys.add(k)
    keys.sort()
    for k in keys:
      result[k] = sortJsonKeys(node[k])
  of JArray:
    result = newJArray()
    for item in node.elems:
      result.add(sortJsonKeys(item))
  else:
    result = node

proc toSortedJsonString*(node: JsonNode; indent: int = 2): string =
  pretty(sortJsonKeys(node), indent) & "\n"

proc initTelemetryRecord*(
    wallClockMs: int64 = 0;
    promptTokens: int64 = 0;
    completionTokens: int64 = 0;
    cachedTokens: int64 = 0;
    reasoningTokens: int64 = 0;
    totalTokens: int64 = 0;
    costMicroUsd: string = "0";
    accountingKind: string = "none";
    notes: string = "";
): TelemetryRecord =
  if accountingKind notin AllowedAccountingKinds:
    raise newException(ValueError, "Invalid accounting_kind: " & accountingKind)
  if not isDigitsOnly(costMicroUsd):
    raise newException(
      ValueError,
      "cost_micro_usd must be a non-negative integer string, got: " & costMicroUsd,
    )
  if wallClockMs < 0:
    raise newException(ValueError, "wall_clock_ms must be >= 0")
  TelemetryRecord(
    wallClockMs: wallClockMs,
    promptTokens: promptTokens,
    completionTokens: completionTokens,
    cachedTokens: cachedTokens,
    reasoningTokens: reasoningTokens,
    totalTokens: totalTokens,
    costMicroUsd: costMicroUsd,
    accountingKind: accountingKind,
    notes: notes,
  )

proc toJson*(r: TelemetryRecord): JsonNode =
  result = newJObject()
  result["accounting_kind"] = %r.accountingKind
  result["cached_tokens"] = %r.cachedTokens
  result["completion_tokens"] = %r.completionTokens
  result["cost_micro_usd"] = %r.costMicroUsd
  result["notes"] = %r.notes
  result["prompt_tokens"] = %r.promptTokens
  result["reasoning_tokens"] = %r.reasoningTokens
  result["total_tokens"] = %r.totalTokens
  result["wall_clock_ms"] = %r.wallClockMs

proc telemetryFromJson*(node: JsonNode): TelemetryRecord =
  if node.isNil or node.kind != JObject:
    return initTelemetryRecord()
  initTelemetryRecord(
    wallClockMs = node.getOrDefault("wall_clock_ms").getBiggestInt(0),
    promptTokens = node.getOrDefault("prompt_tokens").getBiggestInt(0),
    completionTokens = node.getOrDefault("completion_tokens").getBiggestInt(0),
    cachedTokens = node.getOrDefault("cached_tokens").getBiggestInt(0),
    reasoningTokens = node.getOrDefault("reasoning_tokens").getBiggestInt(0),
    totalTokens = node.getOrDefault("total_tokens").getBiggestInt(0),
    costMicroUsd = node.getOrDefault("cost_micro_usd").getStr("0"),
    accountingKind = node.getOrDefault("accounting_kind").getStr("none"),
    notes = node.getOrDefault("notes").getStr(""),
  )

proc initTestCaseSpec*(
    id: string;
    tier: int;
    featureArea: string;
    coveredFeatures: seq[string];
    title: string;
    mode: string;
    requiresToolchains: seq[string] = @[];
    runnerKind: string = "declarative_cli";
    entrypoint: string = "";
    steps: seq[JsonNode] = @[];
    expected: JsonNode = newJObject();
    timeoutSec: int = 60;
    sourcePath: Option[string] = none(string);
    requiresBrowser: bool = false;
    description: string = "";
): TestCaseSpec =
  TestCaseSpec(
    id: id,
    tier: tier,
    featureArea: featureArea,
    coveredFeatures: coveredFeatures,
    title: title,
    mode: mode,
    requiresToolchains: requiresToolchains,
    runnerKind: runnerKind,
    entrypoint: entrypoint,
    steps: steps,
    expected: if expected.isNil: newJObject() else: expected,
    timeoutSec: timeoutSec,
    sourcePath: sourcePath,
    requiresBrowser: requiresBrowser,
    description: description,
  )

proc toJson*(c: TestCaseSpec): JsonNode =
  result = newJObject()
  result["covered_features"] = %c.coveredFeatures
  result["description"] = %c.description
  result["entrypoint"] = %c.entrypoint
  result["expected"] = if c.expected.isNil: newJObject() else: c.expected
  result["feature_area"] = %c.featureArea
  result["id"] = %c.id
  result["mode"] = %c.mode
  result["requires_browser"] = %c.requiresBrowser
  result["requires_toolchains"] = %c.requiresToolchains
  result["runner_kind"] = %c.runnerKind
  result["source_path"] = if c.sourcePath.isSome: %c.sourcePath.get() else: newJNull()
  var stepsArr = newJArray()
  for s in c.steps:
    stepsArr.add(s)
  result["steps"] = stepsArr
  result["tier"] = %c.tier
  result["timeout_sec"] = %c.timeoutSec
  result["title"] = %c.title

proc caseSpecFromJson*(node: JsonNode): TestCaseSpec =
  var cov: seq[string] = @[]
  if node.hasKey("covered_features") and node["covered_features"].kind == JArray:
    for item in node["covered_features"].elems:
      cov.add(item.getStr(""))
  var toolchains: seq[string] = @[]
  if node.hasKey("requires_toolchains") and node["requires_toolchains"].kind == JArray:
    for item in node["requires_toolchains"].elems:
      toolchains.add(item.getStr(""))
  var steps: seq[JsonNode] = @[]
  if node.hasKey("steps") and node["steps"].kind == JArray:
    for item in node["steps"].elems:
      steps.add(item)
  var srcPath = none(string)
  if node.hasKey("source_path") and node["source_path"].kind == JString:
    srcPath = some(node["source_path"].getStr())
  TestCaseSpec(
    id: node.getOrDefault("id").getStr(""),
    tier: node.getOrDefault("tier").getInt(1),
    featureArea: node.getOrDefault("feature_area").getStr(""),
    coveredFeatures: cov,
    title: node.getOrDefault("title").getStr(""),
    mode: node.getOrDefault("mode").getStr(""),
    requiresToolchains: toolchains,
    runnerKind: node.getOrDefault("runner_kind").getStr(""),
    entrypoint: node.getOrDefault("entrypoint").getStr(""),
    steps: steps,
    expected: if node.hasKey("expected") and node["expected"].kind == JObject: node["expected"] else: newJObject(),
    timeoutSec: node.getOrDefault("timeout_sec").getInt(60),
    sourcePath: srcPath,
    requiresBrowser: node.getOrDefault("requires_browser").getBool(false),
    description: node.getOrDefault("description").getStr(""),
  )

proc initTestOutcome*(
    caseId: string;
    tier: int;
    featureArea: string;
    status: TestStatus;
    exitCode: Option[int] = none(int);
    message: string = "";
    assertionsPassed: int = 0;
    assertionsFailed: int = 0;
    telemetry: TelemetryRecord = initTelemetryRecord();
    artifacts: seq[string] = @[];
    details: JsonNode = newJObject();
): TestOutcome =
  TestOutcome(
    caseId: caseId,
    tier: tier,
    featureArea: featureArea,
    status: status,
    exitCode: exitCode,
    message: message,
    assertionsPassed: assertionsPassed,
    assertionsFailed: assertionsFailed,
    telemetry: telemetry,
    artifacts: artifacts,
    details: if details.isNil: newJObject() else: details,
  )

proc toJson*(o: TestOutcome): JsonNode =
  result = newJObject()
  result["artifacts"] = %o.artifacts
  result["assertions_failed"] = %o.assertionsFailed
  result["assertions_passed"] = %o.assertionsPassed
  result["case_id"] = %o.caseId
  result["details"] = if o.details.isNil: newJObject() else: o.details
  result["exit_code"] = if o.exitCode.isSome: %o.exitCode.get() else: newJNull()
  result["feature_area"] = %o.featureArea
  result["message"] = %o.message
  result["status"] = %($o.status)
  result["telemetry"] = o.telemetry.toJson()
  result["tier"] = %o.tier

proc outcomeFromJson*(node: JsonNode): TestOutcome =
  if node.isNil or node.kind != JObject:
    raise newException(ValueError, "TestOutcome JSON must be an object")
  var exitCode = none(int)
  if node.hasKey("exit_code") and node["exit_code"].kind == JInt:
    exitCode = some(node["exit_code"].getInt())
  var artifacts: seq[string] = @[]
  if node.hasKey("artifacts") and node["artifacts"].kind == JArray:
    for item in node["artifacts"].elems:
      artifacts.add(item.getStr(""))
  let details =
    if node.hasKey("details") and node["details"].kind == JObject:
      node["details"]
    else:
      newJObject()
  let tel =
    if node.hasKey("telemetry"):
      telemetryFromJson(node["telemetry"])
    else:
      initTelemetryRecord()
  initTestOutcome(
    caseId = node.getOrDefault("case_id").getStr(""),
    tier = node.getOrDefault("tier").getInt(1),
    featureArea = node.getOrDefault("feature_area").getStr(""),
    status = parseTestStatus(node.getOrDefault("status").getStr("ERROR")),
    exitCode = exitCode,
    message = node.getOrDefault("message").getStr(""),
    assertionsPassed = node.getOrDefault("assertions_passed").getInt(0),
    assertionsFailed = node.getOrDefault("assertions_failed").getInt(0),
    telemetry = tel,
    artifacts = artifacts,
    details = details,
  )

proc toJson*(c: CoverageReport): JsonNode =
  result = newJObject()
  var byFa = newJObject()
  for fa, tiers in c.byFeatureAndTier:
    var tierObj = newJObject()
    for t, count in tiers:
      tierObj[$t] = %count
    byFa[fa] = tierObj
  result["by_feature_and_tier"] = byFa
  result["passed"] = %c.passed
  result["thresholds"] = if c.thresholds.isNil: newJObject() else: c.thresholds
  var totObj = newJObject()
  for t, count in c.totalByTier:
    totObj[$t] = %count
  result["total_by_tier"] = totObj
  result["violations"] = %c.violations

proc initSuiteSummary*(
    runId: string;
    timestampUtc: string;
    repoHead: string;
    mode: string;
    realApiEnabled: bool;
    strictBinaries: bool;
    outcomes: seq[TestOutcome] = @[];
    countsByStatus: Table[string, int] = initTable[string, int]();
    telemetryTotals: TelemetryRecord = initTelemetryRecord();
    coverage: Option[CoverageReport] = none(CoverageReport);
    ok: bool = true;
    schema: string = SummarySchema;
): SuiteSummary =
  SuiteSummary(
    schema: schema,
    runId: runId,
    timestampUtc: timestampUtc,
    repoHead: repoHead,
    mode: mode,
    realApiEnabled: realApiEnabled,
    strictBinaries: strictBinaries,
    outcomes: outcomes,
    countsByStatus: countsByStatus,
    telemetryTotals: telemetryTotals,
    coverage: coverage,
    ok: ok,
  )

proc toJson*(s: SuiteSummary): JsonNode =
  result = newJObject()
  var countsObj = newJObject()
  for k, v in s.countsByStatus:
    countsObj[k] = %v
  result["counts_by_status"] = countsObj
  result["coverage"] = if s.coverage.isSome: s.coverage.get().toJson() else: newJNull()
  result["mode"] = %s.mode
  result["ok"] = %s.ok
  var outArr = newJArray()
  for o in s.outcomes:
    outArr.add(o.toJson())
  result["outcomes"] = outArr
  result["real_api_enabled"] = %s.realApiEnabled
  result["repo_head"] = %s.repoHead
  result["run_id"] = %s.runId
  result["schema"] = %s.schema
  result["strict_binaries"] = %s.strictBinaries
  result["telemetry_totals"] = s.telemetryTotals.toJson()
  result["timestamp_utc"] = %s.timestampUtc

proc toJson*(ctx: CaseContext): JsonNode =
  result = newJObject()
  result["cli_binary"] = if ctx.cliBinary.isSome: %ctx.cliBinary.get() else: newJNull()
  result["case_spec"] = ctx.caseSpec.toJson()
  result["has_headless_browser"] = %ctx.hasHeadlessBrowser
  result["ledger_path"] = if ctx.ledgerPath.isSome: %ctx.ledgerPath.get() else: newJNull()
  result["real_api_enabled"] = %ctx.realApiEnabled
  var envObj = newJObject()
  for k, v in ctx.realApiEnv:
    envObj[k] = %v
  result["real_api_env"] = envObj
  result["repo_root"] = %ctx.repoRoot
  result["run_id"] = %ctx.runId
  result["strict_binaries"] = %ctx.strictBinaries
  result["studio_binary"] = if ctx.studioBinary.isSome: %ctx.studioBinary.get() else: newJNull()
  result["workdir"] = %ctx.workdir

proc caseContextFromJson*(node: JsonNode): CaseContext =
  if node.isNil or node.kind != JObject:
    raise newException(ValueError, "CaseContext JSON must be an object")
  var cliBin = none(string)
  if node.hasKey("cli_binary") and node["cli_binary"].kind == JString:
    cliBin = some(node["cli_binary"].getStr())
  var studioBin = none(string)
  if node.hasKey("studio_binary") and node["studio_binary"].kind == JString:
    studioBin = some(node["studio_binary"].getStr())
  var ledger = none(string)
  if node.hasKey("ledger_path") and node["ledger_path"].kind == JString:
    ledger = some(node["ledger_path"].getStr())
  var envTab = initTable[string, string]()
  if node.hasKey("real_api_env") and node["real_api_env"].kind == JObject:
    for k, v in node["real_api_env"].pairs:
      if v.kind == JString:
        envTab[k] = v.getStr()
  CaseContext(
    repoRoot: node.getOrDefault("repo_root").getStr(""),
    workdir: node.getOrDefault("workdir").getStr(""),
    caseSpec: caseSpecFromJson(node.getOrDefault("case_spec")),
    cliBinary: cliBin,
    studioBinary: studioBin,
    ledgerPath: ledger,
    runId: node.getOrDefault("run_id").getStr(""),
    realApiEnabled: node.getOrDefault("real_api_enabled").getBool(false),
    realApiEnv: envTab,
    strictBinaries: node.getOrDefault("strict_binaries").getBool(false),
    hasHeadlessBrowser: node.getOrDefault("has_headless_browser").getBool(false),
  )
