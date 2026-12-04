## Opaque-box E2E test runner for NimFactory (100% pure Nim stdlib).

import std/[json, math, options, os, osproc, parseopt, posix, sets, streams, strutils, sysrand, tables, times]
import ./lib/e2e_lib

type
  CaseConfigError = object of ValueError

  RunnerArgs = object
    tiers: seq[string]
    features: seq[string]
    mode: string
    ids: seq[string]
    realApi: bool
    strictBinaries: bool
    verifyCoverage: bool
    emitJson: bool
    jsonOut: string
    selfTest: bool
    repoRoot: string
    suitesDir: string
    ledgerPath: string
    showHelp: bool

proc thisE2eDir(): string =
  currentSourcePath().parentDir()

proc defaultRepoRoot(): string =
  parentDir(parentDir(thisE2eDir()))

proc createEphemeralTempDir(prefix: string): string =
  let base = getTempDir()
  let rnd = urandom(6)
  var hexPart = newStringOfCap(12)
  for b in rnd:
    hexPart.add(toHex(b, 2).toLowerAscii())
  result = base / (prefix & $getCurrentProcessId() & "_" & hexPart)
  createDir(result)

proc gitHead(repoRoot: string): string =
  try:
    let p = startProcess("git", args = ["-C", repoRoot, "rev-parse", "--short", "HEAD"], options = {poUsePath})
    let outStr = p.outputStream.readAll()
    let rc = p.waitForExit()
    p.close()
    if rc == 0:
      return outStr.strip()
  except CatchableError:
    discard
  "unknown"

proc parseTierFilters(rawValues: seq[string]): Option[HashSet[int]] =
  if rawValues.len == 0:
    return none(HashSet[int])
  var tiers = initHashSet[int]()
  for item in rawValues:
    for token in item.split(','):
      let tok = token.strip().toLowerAscii()
      if tok.len == 0 or tok == "all":
        return none(HashSet[int])
      if not isDigitsOnly(tok):
        raise newException(ValueError, "Invalid --tier value: '" & token & "' (expected 1,2,3,4,all)")
      let t = parseInt(tok)
      if t notin AllowedTiers:
        raise newException(ValueError, "Invalid --tier value: '" & token & "' (expected 1,2,3,4,all)")
      tiers.incl(t)
  if tiers.len == 0: none(HashSet[int]) else: some(tiers)

proc parseFeatureFilters(rawValues: seq[string]): Option[HashSet[string]] =
  if rawValues.len == 0:
    return none(HashSet[string])
  var features = initHashSet[string]()
  for item in rawValues:
    for token in item.split(','):
      let tok = token.strip()
      if tok.len == 0:
        continue
      if tok.toLowerAscii() == "all":
        return none(HashSet[string])
      if tok notin FeatureAreas:
        raise newException(ValueError, "Invalid --feature value: '" & token & "' (expected E2E-FA1..E2E-FA7 or all)")
      features.incl(tok)
  if features.len == 0: none(HashSet[string]) else: some(features)

proc parseIdFilters(rawValues: seq[string]): Option[HashSet[string]] =
  if rawValues.len == 0:
    return none(HashSet[string])
  var ids = initHashSet[string]()
  for item in rawValues:
    for token in item.split(','):
      let tok = token.strip()
      if tok.len > 0:
        ids.incl(tok)
  if ids.len == 0: none(HashSet[string]) else: some(ids)

proc resolveJsonPath(obj: JsonNode; dottedPath: string): tuple[found: bool, val: JsonNode] =
  var cur = obj
  for part in dottedPath.split('.'):
    if not cur.isNil and cur.kind == JObject and cur.hasKey(part):
      cur = cur[part]
    elif not cur.isNil and cur.kind == JArray and isDigitsOnly(part):
      let idx = parseInt(part)
      if idx >= 0 and idx < cur.len:
        cur = cur[idx]
      else:
        return (false, nil)
    else:
      return (false, nil)
  (true, cur)

proc substitutePlaceholders(text: string; mapping: Table[string, string]): string =
  result = text
  for k, v in mapping.pairs:
    result = result.replace("{" & k & "}", v)

proc jsonNodeStrRepr(n: JsonNode): string =
  if n.isNil: return "null"
  case n.kind
  of JString: return n.getStr()
  of JInt: return $n.getBiggestInt()
  of JFloat: return $n.getFloat()
  of JBool: return $n.getBool()
  of JNull: return "null"
  else: return $n

proc jsonEquals(a, b: JsonNode): bool =
  if a.isNil or b.isNil:
    return a.isNil and b.isNil
  if a.kind == JInt and b.kind == JFloat:
    return float64(a.getBiggestInt()) == b.getFloat()
  if a.kind == JFloat and b.kind == JInt:
    return a.getFloat() == float64(b.getBiggestInt())
  a == b

proc evaluateJsonAssertions(
    targetObj: JsonNode;
    assertions: JsonNode;
    prefix: string = "";
): tuple[passed: int, failed: int, failures: seq[string]] =
  var passed = 0
  var failed = 0
  var failures: seq[string] = @[]
  if assertions.isNil or assertions.kind != JArray:
    return (0, 0, @[])
  for assertion in assertions.elems:
    if assertion.kind != JObject:
      inc failed
      failures.add(prefix & "Invalid json_assertion entry: " & $assertion)
      continue
    let pathStr = assertion.getOrDefault("path").getStr("")
    let (found, val) = resolveJsonPath(targetObj, pathStr)
    if not found:
      inc failed
      failures.add(prefix & "JSON path missing: " & pathStr)
      continue
    if assertion.hasKey("equals"):
      if jsonEquals(val, assertion["equals"]):
        inc passed
      else:
        inc failed
        failures.add(prefix & "JSON " & pathStr & "=" & $val & " != " & $assertion["equals"])
    elif assertion.hasKey("contains"):
      let needle = jsonNodeStrRepr(assertion["contains"])
      if needle in jsonNodeStrRepr(val):
        inc passed
      else:
        inc failed
        failures.add(prefix & "JSON " & pathStr & " does not contain '" & needle & "'")
    elif assertion.hasKey("exists") and assertion["exists"].kind == JBool and assertion["exists"].getBool():
      inc passed
  (passed, failed, failures)

proc cfgInt(node: JsonNode; fieldName: string): int =
  if node.isNil or node.kind in {JBool, JFloat, JNull, JObject, JArray}:
    raise newException(CaseConfigError, fieldName & " must be an integer, got " & (if node.isNil: "nil" else: $node.kind))
  case node.kind
  of JInt:
    let big = node.getBiggestInt()
    if big < int64(low(int)) or big > int64(high(int)):
      raise newException(CaseConfigError, fieldName & " integer out of range")
    return int(big)
  of JString:
    let s = node.getStr().strip()
    if s.len == 0:
      raise newException(CaseConfigError, "Invalid integer for " & fieldName & ": empty string")
    try:
      return parseInt(s)
    except ValueError:
      raise newException(CaseConfigError, "Invalid integer for " & fieldName & ": " & s)
  else:
    raise newException(CaseConfigError, fieldName & " must be an integer")

proc cfgFloat(node: JsonNode; fieldName: string): float64 =
  if node.isNil or node.kind in {JBool, JNull, JObject, JArray}:
    raise newException(CaseConfigError, fieldName & " must be a finite positive number, got " & (if node.isNil: "nil" else: $node.kind))
  var v: float64
  case node.kind
  of JInt:
    v = float64(node.getBiggestInt())
  of JFloat:
    v = node.getFloat()
  of JString:
    let s = node.getStr().strip()
    if s.len == 0:
      raise newException(CaseConfigError, "Invalid number for " & fieldName & ": empty string")
    try:
      v = parseFloat(s)
    except ValueError:
      raise newException(CaseConfigError, "Invalid number for " & fieldName & ": " & s)
  else:
    raise newException(CaseConfigError, fieldName & " must be a finite positive number")
  let cls = classify(v)
  if cls in {fcNan, fcInf, fcNegInf} or v <= 0.0:
    raise newException(CaseConfigError, fieldName & " must be finite and > 0, got " & $v)
  v

proc validateCliExpectationsConfig(exp: JsonNode; prefix: string) =
  if exp.isNil or exp.kind != JObject:
    return
  if exp.hasKey("exit_code"):
    discard cfgInt(exp["exit_code"], prefix & "exit_code")
  if exp.hasKey("exit_codes"):
    let ecs = exp["exit_codes"]
    if ecs.kind != JArray:
      raise newException(CaseConfigError, prefix & "exit_codes must be a list")
    for idx, item in ecs.elems:
      discard cfgInt(item, prefix & "exit_codes[" & $idx & "]")

proc evaluateCliExpectations(
    res: CliResult;
    exp: JsonNode;
    placeholders: Table[string, string];
    prefix: string = "";
): tuple[passed: int, failed: int, failures: seq[string]] =
  var passed = 0
  var failed = 0
  var failures: seq[string] = @[]
  if exp.isNil or exp.kind != JObject:
    return (0, 0, @[])

  if exp.hasKey("exit_code"):
    let expRc = cfgInt(exp["exit_code"], prefix & "exit_code")
    if res.returncode == expRc:
      inc passed
    else:
      inc failed
      failures.add(prefix & "exit_code " & $res.returncode & " != expected " & $expRc)

  if exp.hasKey("exit_codes"):
    var allowed: seq[int] = @[]
    for idx, x in exp["exit_codes"].elems:
      allowed.add(cfgInt(x, prefix & "exit_codes[" & $idx & "]"))
    if res.returncode in allowed:
      inc passed
    else:
      inc failed
      failures.add(prefix & "exit_code " & $res.returncode & " not in " & $allowed)

  if exp.hasKey("stdout_ndjson") and exp["stdout_ndjson"].kind == JBool and exp["stdout_ndjson"].getBool():
    if res.stdoutParseErrors.len == 0 and res.ndjsonRecords.len > 0:
      inc passed
    else:
      inc failed
      failures.add(
        prefix & "stdout_ndjson check failed: records=" & $res.ndjsonRecords.len &
          ", errors=" & $res.stdoutParseErrors
      )

  let lastJsonObj = if res.lastJson.isSome: res.lastJson.get() else: newJObject()
  let (pJson, fJson, jFails) = evaluateJsonAssertions(lastJsonObj, exp.getOrDefault("json_assertions"), prefix = prefix)
  passed += pJson
  failed += fJson
  failures.add(jFails)

  if exp.hasKey("stderr_absent") and exp["stderr_absent"].kind == JArray:
    for item in exp["stderr_absent"].elems:
      let forbidden = jsonNodeStrRepr(item)
      if forbidden in res.stderrRaw:
        inc failed
        failures.add(prefix & "Forbidden token '" & forbidden & "' found in stderr")
      else:
        inc passed

  if exp.hasKey("files_exist") and exp["files_exist"].kind == JArray:
    for item in exp["files_exist"].elems:
      var targetFile = substitutePlaceholders(jsonNodeStrRepr(item), placeholders)
      if "{accepted_tree_ref}" in targetFile:
        let refPath = lastJsonObj{"accepted_tree_ref"}.getStr
        let workRoot = placeholders.getOrDefault("workdir", "")
        if refPath.len == 0 or workRoot.len == 0 or not refPath.isAbsolute or
           not normalizedPath(refPath).startsWith(normalizedPath(absolutePath(workRoot)) & $DirSep):
          inc failed
          failures.add(prefix & "Missing or out-of-workdir accepted_tree_ref")
          continue
        targetFile = targetFile.replace("{accepted_tree_ref}", refPath)
      if fileExists(targetFile) or dirExists(targetFile):
        inc passed
      else:
        inc failed
        failures.add(prefix & "Expected file missing: " & targetFile)

  (passed, failed, failures)

proc checkSpaInfo(
    spaInfo: JsonNode;
    expRoot: int;
    expCss: int = 200;
    expJs: int = 200;
    prefix: string = "";
): Option[string] =
  var problems: seq[string] = @[]
  let rStat = spaInfo.getOrDefault("root_status").getInt(-1)
  let cStat = spaInfo.getOrDefault("css_status").getInt(-1)
  let jStat = spaInfo.getOrDefault("js_status").getInt(-1)
  if rStat != expRoot:
    problems.add("root_status=" & $rStat & " != " & $expRoot)
  if cStat != expCss:
    problems.add("/studio.css status=" & $cStat & " != " & $expCss)
  if jStat != expJs:
    problems.add("/studio.js status=" & $jStat & " != " & $expJs)
  let missing = spaInfo.getOrDefault("missing_ids")
  if not missing.isNil and missing.kind == JArray and missing.len > 0:
    problems.add("missing_ids=" & $missing)
  if problems.len == 0:
    return none(string)
  some(prefix & "SPA shell/assets check failed (" & problems.join(", ") & "): " & $spaInfo)

proc runDeclarativeCliCase(
    caseSpec: TestCaseSpec;
    repoRoot: string;
    strictBinaries: bool;
    realApiEnv: Table[string, string];
): tuple[outcome: TestOutcome, hitStrictMissing: bool] =
  for s in caseSpec.steps:
    if s.hasKey("use_mock_llm") and s["use_mock_llm"].kind == JBool and s["use_mock_llm"].getBool() and
       caseSpec.mode == "real_api":
      return (
        initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsError,
          message = "real_api case cannot set step.use_mock_llm=True",
          assertionsFailed = 1,
        ),
        false,
      )

  # Pre-validate numeric/type config before running any step (E2E-M1 Caveat 1 & 2 fixes)
  try:
    discard cfgFloat(%caseSpec.timeoutSec, "timeout_sec")
    validateCliExpectationsConfig(caseSpec.expected, "expected.")
    for stepIdx, step in caseSpec.steps:
      if step.kind != JObject:
        raise newException(CaseConfigError, "step " & $(stepIdx + 1) & " must be an object")
      if step.hasKey("timeout_sec"):
        discard cfgFloat(step["timeout_sec"], "step " & $(stepIdx + 1) & ".timeout_sec")
      if step.hasKey("expected"):
        if step["expected"].kind != JObject:
          raise newException(CaseConfigError, "step " & $(stepIdx + 1) & ".expected must be an object")
        validateCliExpectationsConfig(step["expected"], "step " & $(stepIdx + 1) & ".expected.")
  except CaseConfigError as exc:
    return (
      initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsError,
        message = "Invalid declarative_cli case configuration: " & exc.msg,
        assertionsFailed = 1,
      ),
      false,
    )

  let cliBinOpt = resolveCliBinary(repoRoot, strict = false)
  if cliBinOpt.isNone:
    if strictBinaries:
      var d = newJObject()
      d["binary_missing"] = %true
      return (
        initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsFail,
          exitCode = some(3),
          message = "nimfactory CLI binary missing under --strict-binaries",
          assertionsFailed = 1,
          details = d,
        ),
        true,
      )
    var d = newJObject()
    d["binary_missing"] = %true
    return (
      initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsSkipBinaryMissing,
        message = "nimfactory CLI binary not found (build/nimfactory_cli or build/nimfactory)",
        details = d,
      ),
      false,
    )

  let driver = initCliDriver(repoRoot, binary = cliBinOpt)
  let caseDir = if caseSpec.sourcePath.isSome: parentDir(caseSpec.sourcePath.get()) else: repoRoot
  var passed = 0
  var failed = 0
  var failures: seq[string] = @[]
  var hasLastResult = false
  var lastResult: CliResult
  var allRecords: seq[JsonNode] = @[]
  var sw = initStopwatch()
  sw.start()

  let workdir = createEphemeralTempDir("nf_e2e_" & caseSpec.id & "_")
  try:
    var placeholders = initTable[string, string]()
    placeholders["repo_root"] = repoRoot
    placeholders["workdir"] = workdir
    placeholders["case_dir"] = caseDir
    let totalSteps = caseSpec.steps.len

    for stepIdx, step in caseSpec.steps:
      let kind = step.getOrDefault("kind").getStr("cli")
      if kind != "cli":
        inc failed
        failures.add("Unsupported declarative_cli step kind: " & kind)
        continue

      var rawArgs: seq[string] = @[]
      if step.hasKey("args") and step["args"].kind == JArray:
        for a in step["args"].elems:
          rawArgs.add(jsonNodeStrRepr(a))

      var stepEnv = initTable[string, string]()
      if caseSpec.mode == "real_api":
        stepEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = ""
        for k, v in realApiEnv.pairs:
          stepEnv[k] = v
      else:
        stepEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"
      if step.hasKey("env") and step["env"].kind == JObject:
        for ek, ev in step["env"].pairs:
          stepEnv[ek] = jsonNodeStrRepr(ev)

      let useMock = step.hasKey("use_mock_llm") and step["use_mock_llm"].kind == JBool and step["use_mock_llm"].getBool()
      if useMock and caseSpec.mode == "real_api":
        inc failed
        failures.add("step " & $(stepIdx + 1) & ": real_api case cannot set use_mock_llm=True")
        continue

      let timeoutS =
        if step.hasKey("timeout_sec"): cfgFloat(step["timeout_sec"], "step.timeout_sec")
        else: float64(caseSpec.timeoutSec)
      let cwdRaw =
        if step.hasKey("cwd") and step["cwd"].kind == JString: step["cwd"].getStr()
        else: ""

      var res: CliResult
      if useMock:
        let mockSrv = newMockLlmServer().start()
        try:
          if step.hasKey("mock_llm_inject_dir") and step["mock_llm_inject_dir"].kind == JString:
            let injPath = substitutePlaceholders(step["mock_llm_inject_dir"].getStr(), placeholders)
            mockSrv.configureInjectDir(injPath)
          placeholders["mock_openai_base_url"] = mockSrv.openaiBaseUrl
          placeholders["mock_ollama_host"] = mockSrv.ollamaHost
          for mk, mv in mockSrv.envOverrides().pairs:
            stepEnv[mk] = mv
          var args: seq[string] = @[]
          for a in rawArgs:
            args.add(substitutePlaceholders(a, placeholders))
          var subEnv = initTable[string, string]()
          for k, v in stepEnv.pairs:
            subEnv[k] = substitutePlaceholders(v, placeholders)
          let cwdPath = if cwdRaw.len > 0: substitutePlaceholders(cwdRaw, placeholders) else: workdir
          res = driver.run(args, cwd = some(cwdPath), env = subEnv, timeoutS = timeoutS)
        finally:
          mockSrv.destroy()
      else:
        var args: seq[string] = @[]
        for a in rawArgs:
          args.add(substitutePlaceholders(a, placeholders))
        var subEnv = initTable[string, string]()
        for k, v in stepEnv.pairs:
          subEnv[k] = substitutePlaceholders(v, placeholders)
        let cwdPath = if cwdRaw.len > 0: substitutePlaceholders(cwdRaw, placeholders) else: workdir
        res = driver.run(args, cwd = some(cwdPath), env = subEnv, timeoutS = timeoutS)

      lastResult = res
      hasLastResult = true
      for rec in res.ndjsonRecords:
        allRecords.add(rec)
      if res.crashed:
        inc failed
        failures.add(
          "step " & $(stepIdx + 1) & ": CLI crashed with rc=" & $res.returncode &
            " (signal=" & (if res.signalNum.isSome: $res.signalNum.get() else: "none") & ")"
        )

      let stepLabel = "step " & $(stepIdx + 1) & ": "
      let isIntermediate = stepIdx < (totalSteps - 1)
      let allowNonzero =
        step.hasKey("allow_nonzero") and step["allow_nonzero"].kind == JBool and step["allow_nonzero"].getBool()
      let stepExp = step.getOrDefault("expected")

      if not stepExp.isNil and stepExp.kind == JObject:
        let (sp, sf, sfails) = evaluateCliExpectations(res, stepExp, placeholders, prefix = stepLabel)
        passed += sp
        failed += sf
        failures.add(sfails)
        if isIntermediate and not allowNonzero and not stepExp.hasKey("exit_code") and not stepExp.hasKey("exit_codes"):
          if res.returncode == 0:
            inc passed
          else:
            inc failed
            failures.add(stepLabel & "exit_code " & $res.returncode & " != 0")
        let expNdjson =
          stepExp.hasKey("stdout_ndjson") and stepExp["stdout_ndjson"].kind == JBool and stepExp["stdout_ndjson"].getBool()
        if isIntermediate and not expNdjson and res.stdoutParseErrors.len > 0:
          inc failed
          failures.add(stepLabel & "stdout NDJSON parse errors: " & $res.stdoutParseErrors)
      elif isIntermediate:
        if not allowNonzero:
          if res.returncode == 0:
            inc passed
          else:
            inc failed
            failures.add(stepLabel & "exit_code " & $res.returncode & " != 0")
        if res.stdoutParseErrors.len > 0:
          inc failed
          failures.add(stepLabel & "stdout NDJSON parse errors: " & $res.stdoutParseErrors)

    if not hasLastResult:
      inc failed
      failures.add("No CLI step executed")
    else:
      let (cp, cf, cfails) = evaluateCliExpectations(lastResult, caseSpec.expected, placeholders)
      passed += cp
      failed += cf
      failures.add(cfails)
  except CaseConfigError as exc:
    return (
      initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsError,
        message = "Invalid declarative_cli case configuration: " & exc.msg,
        assertionsFailed = 1,
        telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
      ),
      false,
    )
  finally:
    try:
      removeDir(workdir)
    except OSError:
      discard

  let wallMs = sw.stop()
  let telemetry = extractTelemetryFromNdjson(allRecords, wallClockMs = wallMs)
  if caseSpec.expected.hasKey("telemetry_present") and
     caseSpec.expected["telemetry_present"].kind == JBool and
     caseSpec.expected["telemetry_present"].getBool():
    if telemetry.totalTokens > 0 or parseMicroUsd(telemetry.costMicroUsd) > 0:
      inc passed
    else:
      inc failed
      failures.add("Expected token/cost telemetry was absent")

  let status = if failed == 0: tsPass else: tsFail
  var det = newJObject()
  det["stderr_excerpt"] =
    if hasLastResult:
      let s = lastResult.stderrRaw
      %(if s.len > 400: s[0 ..< 400] else: s)
    else:
      %""
  (
    initTestOutcome(
      caseId = caseSpec.id,
      tier = caseSpec.tier,
      featureArea = caseSpec.featureArea,
      status = status,
      exitCode = if hasLastResult: some(lastResult.returncode) else: none(int),
      message = if status == tsPass: "OK" else: failures.join("; "),
      assertionsPassed = passed,
      assertionsFailed = failed,
      telemetry = telemetry,
      details = det,
    ),
    false,
  )

proc runStudioE2ECase(
    caseSpec: TestCaseSpec;
    repoRoot: string;
    strictBinaries: bool;
): tuple[outcome: TestOutcome, hitStrictMissing: bool] =
  let studioBinOpt = resolveStudioBinary(repoRoot, strict = false)
  if studioBinOpt.isNone:
    if strictBinaries:
      var d = newJObject()
      d["binary_missing"] = %true
      return (
        initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsFail,
          exitCode = some(3),
          message = "nimfactory-studio binary missing under --strict-binaries",
          assertionsFailed = 1,
          details = d,
        ),
        true,
      )
    var d = newJObject()
    d["binary_missing"] = %true
    return (
      initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsSkipBinaryMissing,
        message = "nimfactory-studio binary not found (build/nimfactory-studio)",
        details = d,
      ),
      false,
    )

  let expReqBrowser =
    caseSpec.expected.hasKey("require_browser") and
    caseSpec.expected["require_browser"].kind == JBool and
    caseSpec.expected["require_browser"].getBool()
  if (caseSpec.requiresBrowser or expReqBrowser) and not hasHeadlessBrowser():
    return (
      initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsSkipBrowserMissing,
        message = "Case requires headless browser (playwright/chromium/firefox), which is absent",
      ),
      false,
    )

  var sw = initStopwatch()
  sw.start()
  var passed = 0
  var failed = 0
  var failures: seq[string] = @[]

  let workdir = createEphemeralTempDir("nf_studio_" & caseSpec.id & "_")
  try:
    let storePath = workdir / "studio.db"
    var lastJsonObj: JsonNode = nil
    try:
      let projectId =
        if caseSpec.expected.hasKey("project_id") and caseSpec.expected["project_id"].kind == JString:
          caseSpec.expected["project_id"].getStr()
        else:
          "e2e_" & caseSpec.id.toLowerAscii()
      let expectedHttpStatus =
        if caseSpec.expected.hasKey("http_status"): cfgInt(caseSpec.expected["http_status"], "expected.http_status")
        else: 200
      let expectedSchema =
        if caseSpec.expected.hasKey("snapshot_schema") and caseSpec.expected["snapshot_schema"].kind == JString:
          caseSpec.expected["snapshot_schema"].getStr()
        else:
          StudioSchema
      let expectedBadHostStatus =
        if caseSpec.expected.hasKey("bad_host_status"): cfgInt(caseSpec.expected["bad_host_status"], "expected.bad_host_status")
        else: 403
      let startupTimeoutS = cfgFloat(%caseSpec.timeoutSec, "timeout_sec")
      var extraEnv = initTable[string, string]()
      extraEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"
      if caseSpec.expected.hasKey("env") and caseSpec.expected["env"].kind == JObject:
        for k, v in caseSpec.expected["env"].pairs:
          extraEnv[k] = jsonNodeStrRepr(v)

      # Pre-validate numeric fields in all steps so malformed config returns ERROR
      for stepIdx, step in caseSpec.steps:
        if step.kind != JObject:
          raise newException(CaseConfigError, "step " & $(stepIdx + 1) & " must be an object")
        if step.hasKey("expected_status"):
          discard cfgInt(step["expected_status"], "step " & $(stepIdx + 1) & ".expected_status")
        if step.hasKey("expected_css_status"):
          discard cfgInt(step["expected_css_status"], "step " & $(stepIdx + 1) & ".expected_css_status")
        if step.hasKey("expected_js_status"):
          discard cfgInt(step["expected_js_status"], "step " & $(stepIdx + 1) & ".expected_js_status")
        if step.hasKey("expected_statuses"):
          let rawSt = step["expected_statuses"]
          if rawSt.kind != JArray:
            raise newException(CaseConfigError, "step " & $(stepIdx + 1) & ".expected_statuses must be a list")
          for idxSt, stVal in rawSt.elems:
            discard cfgInt(stVal, "step " & $(stepIdx + 1) & ".expected_statuses[" & $idxSt & "]")
        if step.hasKey("timeout_sec"):
          discard cfgFloat(step["timeout_sec"], "step " & $(stepIdx + 1) & ".timeout_sec")

      let sess = initStudioSession(binary = studioBinOpt, repoRoot = some(repoRoot))
      let objectiveStr =
        if caseSpec.expected.hasKey("objective") and caseSpec.expected["objective"].kind == JString:
          caseSpec.expected["objective"].getStr()
        else:
          "E2E studio verification"
      discard sess.start(
        store = storePath,
        projectId = projectId,
        cwd = some(workdir),
        objective = objectiveStr,
        extraEnv = extraEnv,
        startupTimeoutS = startupTimeoutS,
      )
      try:
        if caseSpec.steps.len == 0:
          let spaInfo = sess.verifySpaShellAndAssets()
          let spaErr = checkSpaInfo(spaInfo, expRoot = expectedHttpStatus, expCss = 200, expJs = 200)
          if spaErr.isNone:
            inc passed
          else:
            inc failed
            failures.add(spaErr.get())

          let snap = sess.getSnapshot()
          lastJsonObj = snap.raw
          if snap.schema == expectedSchema:
            inc passed
          else:
            inc failed
            failures.add("Invalid snapshot schema: " & snap.schema & " != " & expectedSchema)

          var badHdrs = initTable[string, string]()
          badHdrs["Host"] = "evil.example:8085"
          let badHost = sess.probeRaw("GET", "/api/snapshot", headers = badHdrs)
          if badHost.status == expectedBadHostStatus:
            inc passed
          else:
            inc failed
            failures.add("Foreign Host expected " & $expectedBadHostStatus & ", got " & $badHost.status)
        else:
          for stepIdx, step in caseSpec.steps:
            let stepLabel = "step " & $(stepIdx + 1) & ": "
            let kind = step.getOrDefault("kind").getStr("")
            case kind
            of "spa_shell":
              let spaInfo = sess.verifySpaShellAndAssets()
              let expStatus =
                if step.hasKey("expected_status"): cfgInt(step["expected_status"], "expected_status")
                else: expectedHttpStatus
              let expCss =
                if step.hasKey("expected_css_status"): cfgInt(step["expected_css_status"], "expected_css_status")
                else: 200
              let expJs =
                if step.hasKey("expected_js_status"): cfgInt(step["expected_js_status"], "expected_js_status")
                else: 200
              let spaErr = checkSpaInfo(spaInfo, expRoot = expStatus, expCss = expCss, expJs = expJs, prefix = stepLabel)
              if spaErr.isNone:
                inc passed
              else:
                inc failed
                failures.add(spaErr.get())
            of "get_snapshot":
              let snap = sess.getSnapshot()
              lastJsonObj = snap.raw
              let expSchema =
                if step.hasKey("expected_schema") and step["expected_schema"].kind == JString:
                  step["expected_schema"].getStr()
                else:
                  expectedSchema
              if snap.schema == expSchema:
                inc passed
              else:
                inc failed
                failures.add(stepLabel & "Invalid snapshot schema: " & snap.schema & " != " & expSchema)
              let (sp, sf, sfails) = evaluateJsonAssertions(snap.raw, step.getOrDefault("json_assertions"), prefix = stepLabel)
              passed += sp
              failed += sf
              failures.add(sfails)
            of "command":
              let cmdName = step.getOrDefault("command").getStr("")
              let cmdId = step.getOrDefault("command_id").getStr("cmd_" & $(stepIdx + 1))
              let projOpt = if step.hasKey("project_id") and step["project_id"].kind == JString: some(step["project_id"].getStr()) else: none(string)
              let expVerOpt = if step.hasKey("expected_plan_version") and step["expected_plan_version"].kind == JInt: some(step["expected_plan_version"].getInt()) else: none(int)
              let objOpt = if step.hasKey("objective") and step["objective"].kind == JString: some(step["objective"].getStr()) else: none(string)
              let refOpt = if step.hasKey("refinement") and step["refinement"].kind == JString: some(step["refinement"].getStr()) else: none(string)
              let pauseAfter = step.hasKey("pause_after_step") and step["pause_after_step"].kind == JBool and step["pause_after_step"].getBool()
              let maxStepsOpt = if step.hasKey("max_steps") and step["max_steps"].kind == JInt: some(step["max_steps"].getInt()) else: none(int)
              let hostOpt = if step.hasKey("host_header") and step["host_header"].kind == JString: some(step["host_header"].getStr()) else: none(string)
              let originOpt = if step.hasKey("origin_header") and step["origin_header"].kind == JString: some(step["origin_header"].getStr()) else: none(string)

              let res = sess.postCommand(
                cmdName,
                cmdId,
                projectId = projOpt,
                expectedPlanVersion = expVerOpt,
                objective = objOpt,
                refinement = refOpt,
                pauseAfterStep = pauseAfter,
                maxSteps = maxStepsOpt,
                hostHeader = hostOpt,
                originHeader = originOpt,
              )
              lastJsonObj = if res.jsonData.isSome: res.jsonData.get() else: nil
              var allowedStatuses: seq[int] = @[]
              if step.hasKey("expected_statuses"):
                for x in step["expected_statuses"].elems:
                  allowedStatuses.add(cfgInt(x, "expected_statuses"))
              elif step.hasKey("expected_status"):
                allowedStatuses.add(cfgInt(step["expected_status"], "expected_status"))
              else:
                allowedStatuses.add(202)
              if res.status in allowedStatuses:
                inc passed
              else:
                inc failed
                failures.add(stepLabel & "command '" & cmdName & "' HTTP " & $res.status & " not in " & $allowedStatuses)
              if step.hasKey("wait_done") and step["wait_done"].kind == JBool and step["wait_done"].getBool():
                let waitTimeout =
                  if step.hasKey("timeout_sec"): cfgFloat(step["timeout_sec"], "timeout_sec")
                  else: float64(caseSpec.timeoutSec)
                let doneData = sess.waitCommandDone(cmdId, timeoutS = waitTimeout)
                lastJsonObj = doneData
                if step.hasKey("expected_command_status"):
                  let expCmdSt = step["expected_command_status"].getStr("")
                  if doneData.getOrDefault("status").getStr("") == expCmdSt:
                    inc passed
                  else:
                    inc failed
                    failures.add(
                      stepLabel & "command status '" & doneData.getOrDefault("status").getStr("") &
                        "' != '" & expCmdSt & "'"
                    )
              let (sp, sf, sfails) = evaluateJsonAssertions(
                if lastJsonObj.isNil: newJObject() else: lastJsonObj,
                step.getOrDefault("json_assertions"),
                prefix = stepLabel,
              )
              passed += sp
              failed += sf
              failures.add(sfails)
            of "get_source":
              let res = sess.getSource(step.getOrDefault("step_id").getStr(""), step.getOrDefault("tree_hash").getStr(""))
              lastJsonObj = if res.jsonData.isSome: res.jsonData.get() else: nil
              let expStatus =
                if step.hasKey("expected_status"): cfgInt(step["expected_status"], "expected_status")
                else: expectedHttpStatus
              if res.status == expStatus:
                inc passed
              else:
                inc failed
                failures.add(stepLabel & "get_source HTTP " & $res.status & " != " & $expStatus)
              let (sp, sf, sfails) = evaluateJsonAssertions(
                if lastJsonObj.isNil: newJObject() else: lastJsonObj,
                step.getOrDefault("json_assertions"),
                prefix = stepLabel,
              )
              passed += sp
              failed += sf
              failures.add(sfails)
            of "probe_raw":
              let bodyOpt =
                if step.hasKey("body") and step["body"].kind != JNull: some(jsonNodeStrRepr(step["body"]))
                else: none(string)
              var hdrs = initTable[string, string]()
              if step.hasKey("headers") and step["headers"].kind == JObject:
                for k, v in step["headers"].pairs:
                  hdrs[k] = jsonNodeStrRepr(v)
              let waitTimeout =
                if step.hasKey("timeout_sec"): cfgFloat(step["timeout_sec"], "timeout_sec")
                else: float64(caseSpec.timeoutSec)
              let res = sess.probeRaw(
                step.getOrDefault("method").getStr("GET"),
                step.getOrDefault("path").getStr("/api/snapshot"),
                body = bodyOpt,
                headers = hdrs,
                timeoutS = waitTimeout,
              )
              lastJsonObj = if res.jsonData.isSome: res.jsonData.get() else: nil
              let expStatus =
                if step.hasKey("expected_status"): cfgInt(step["expected_status"], "expected_status")
                else: expectedHttpStatus
              if res.status == expStatus:
                inc passed
              else:
                inc failed
                failures.add(stepLabel & "probe_raw HTTP " & $res.status & " != " & $expStatus)
              if step.hasKey("body_contains"):
                let token = jsonNodeStrRepr(step["body_contains"])
                if token in res.bodyText:
                  inc passed
                else:
                  inc failed
                  failures.add(stepLabel & "probe_raw body missing '" & token & "'")
              let (sp, sf, sfails) = evaluateJsonAssertions(
                if lastJsonObj.isNil: newJObject() else: lastJsonObj,
                step.getOrDefault("json_assertions"),
                prefix = stepLabel,
              )
              passed += sp
              failed += sf
              failures.add(sfails)
            else:
              inc failed
              failures.add(stepLabel & "Unsupported studio_e2e step kind: " & kind)

        if caseSpec.expected.hasKey("json_assertions"):
          let (sp, sf, sfails) = evaluateJsonAssertions(
            if lastJsonObj.isNil: newJObject() else: lastJsonObj,
            caseSpec.expected["json_assertions"],
          )
          passed += sp
          failed += sf
          failures.add(sfails)
      finally:
        discard sess.stop()
    except CaseConfigError as exc:
      return (
        initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsError,
          message = "Invalid studio_e2e case configuration: " & exc.msg,
          assertionsFailed = 1,
          telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
        ),
        false,
      )
    except StudioCrashError as exc:
      inc failed
      failures.add(exc.msg)
    except CatchableError as exc:
      inc failed
      failures.add("Studio error: " & exc.msg)
  finally:
    try:
      removeDir(workdir)
    except OSError:
      discard

  let wallMs = sw.stop()
  let status = if failed == 0: tsPass else: tsFail
  (
    initTestOutcome(
      caseId = caseSpec.id,
      tier = caseSpec.tier,
      featureArea = caseSpec.featureArea,
      status = status,
      message = if status == tsPass: "OK" else: failures.join("; "),
      assertionsPassed = passed,
      assertionsFailed = failed,
      telemetry = initTelemetryRecord(wallClockMs = wallMs),
    ),
    false,
  )

proc runSecurityAuditCase(caseSpec: TestCaseSpec; repoRoot: string): TestOutcome =
  var sw = initStopwatch()
  sw.start()
  var requested: seq[string] = @["all"]
  if caseSpec.expected.hasKey("checks") and caseSpec.expected["checks"].kind == JArray:
    requested = @[]
    for item in caseSpec.expected["checks"].elems:
      requested.add(item.getStr(""))
  let scanRefs =
    if caseSpec.expected.hasKey("scan_source_refs") and caseSpec.expected["scan_source_refs"].kind == JBool:
      caseSpec.expected["scan_source_refs"].getBool()
    else:
      true

  var results: seq[SecurityCheckResult] = @[]
  if "all" in requested:
    results = runAllSecurityChecks(repoRoot, scanSourceRefs = scanRefs)
  else:
    for name in requested:
      case name
      of "keys":
        results.add(checkKeysSecurity(repoRoot))
      of "sdk_readonly":
        results.add(checkSdkReadonly(repoRoot))
      of "oss_license":
        results.add(checkOssLicense(repoRoot))
      of "no_inject_in_production":
        results.add(checkNoInjectInProduction(repoRoot, scanSourceRefs = scanRefs))
      else:
        return initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsError,
          message = "Unknown security check name: " & name,
          telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
        )

  var passed = 0
  var failedMsgs: seq[string] = @[]
  var checksArr = newJArray()
  for r in results:
    checksArr.add(r.toJson())
    if r.ok:
      inc passed
    else:
      failedMsgs.add(r.checkId & ": " & r.findings.join(", "))

  let wallMs = sw.stop()
  let status = if failedMsgs.len == 0: tsPass else: tsFail
  let msg = if failedMsgs.len == 0: "OK" else: failedMsgs.join("; ")
  var det = newJObject()
  det["checks"] = checksArr
  initTestOutcome(
    caseId = caseSpec.id,
    tier = caseSpec.tier,
    featureArea = caseSpec.featureArea,
    status = status,
    message = msg,
    assertionsPassed = passed,
    assertionsFailed = failedMsgs.len,
    telemetry = initTelemetryRecord(wallClockMs = wallMs),
    details = det,
  )

proc runNimCase(
    caseSpec: TestCaseSpec;
    repoRoot: string;
    ledgerPath: string;
    runId: string;
    realApiEnabled: bool;
    realApiEnv: Table[string, string];
    strictBinaries: bool;
): TestOutcome =
  if caseSpec.sourcePath.isNone:
    return initTestOutcome(
      caseId = caseSpec.id,
      tier = caseSpec.tier,
      featureArea = caseSpec.featureArea,
      status = tsError,
      message = "nim_case missing source_path",
      assertionsFailed = 1,
    )

  var sw = initStopwatch()
  sw.start()
  let tmpDir = createEphemeralTempDir("nf_nimcase_")
  try:
    let workdir = tmpDir / "workdir"
    let nimcacheDir = tmpDir / "nimcache"
    let caseBin = tmpDir / "case_runner"
    let ctxPath = tmpDir / "ctx.json"
    let outPath = tmpDir / "outcome.json"
    createDir(workdir)

    let e2eLibRoot =
      if dirExists(repoRoot / "tests" / "e2e" / "lib"): repoRoot / "tests" / "e2e"
      else: thisE2eDir()

    let nimExe = findExe("nim")
    if nimExe.len == 0:
      return initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsSkipToolchainMissing,
        message = "nim compiler not found on PATH",
        telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
      )

    # Compile with workingDir = tmpDir so <repo_root>/config.nims is NOT loaded (enforces opaque-box boundary).
    let compRes = runCli(
      args = [
        "c",
        "--hints:off",
        "--warnings:off",
        "--threads:on",
        "--path:" & e2eLibRoot,
        "--nimcache:" & nimcacheDir,
        "-o:" & caseBin,
        caseSpec.sourcePath.get(),
      ],
      cwd = some(tmpDir),
      timeoutS = max(30.0, float64(caseSpec.timeoutSec)),
      binary = some(nimExe),
    )
    if compRes.returncode != 0:
      let errMsg =
        if compRes.stderrRaw.strip().len > 0: compRes.stderrRaw.strip()
        else: compRes.stdoutRaw.strip()
      return initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsError,
        message = redactSecrets("Failed compiling nim_case " & caseSpec.sourcePath.get() & ": " & errMsg),
        assertionsFailed = 1,
        telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
      )

    let isRealCase = (caseSpec.mode == "real_api") and realApiEnabled
    let caseLedgerPath =
      if isRealCase: ledgerPath
      else: workdir / ".e2e_budget_ledger.json"
    let sharedLedgerExisted = (not isRealCase) and fileExists(ledgerPath)
    let sharedLedgerBefore =
      if sharedLedgerExisted: readFile(ledgerPath)
      else: ""

    let ctx = CaseContext(
      repoRoot: repoRoot,
      workdir: workdir,
      caseSpec: caseSpec,
      cliBinary: resolveCliBinary(repoRoot, strict = false),
      studioBinary: resolveStudioBinary(repoRoot, strict = false),
      ledgerPath: some(caseLedgerPath),
      runId: runId,
      realApiEnabled: realApiEnabled,
      realApiEnv: realApiEnv,
      strictBinaries: strictBinaries,
      hasHeadlessBrowser: hasHeadlessBrowser(),
    )
    writeFile(ctxPath, toSortedJsonString(ctx.toJson()))
    if realApiEnv.len > 0:
      discard posix.chmod(ctxPath.cstring, 0o600)

    let runRes = runCli(
      args = ["--ctx:" & ctxPath, "--out:" & outPath],
      cwd = some(workdir),
      timeoutS = float64(caseSpec.timeoutSec),
      binary = some(caseBin),
    )
    if runRes.timedOut:
      return initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsError,
        message = "nim_case timed out after " & $caseSpec.timeoutSec & "s",
        assertionsFailed = 1,
        telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
      )
    if runRes.crashed or runRes.returncode != 0 or not fileExists(outPath):
      return initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsError,
        exitCode = some(runRes.returncode),
        message = redactSecrets(
          "nim_case exited abnormally (rc=" & $runRes.returncode & "): " & runRes.stderrRaw.strip()
        ),
        assertionsFailed = 1,
        telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
      )

    var outcome = outcomeFromJson(parseJson(readFile(outPath)))
    if outcome.telemetry.wallClockMs == 0:
      outcome.telemetry.wallClockMs = sw.stop()
    outcome.message = redactSecrets(outcome.message)
    if not isRealCase:
      let sharedLedgerNow = fileExists(ledgerPath)
      if (not sharedLedgerExisted and sharedLedgerNow) or
         (sharedLedgerExisted and (not sharedLedgerNow or readFile(ledgerPath) != sharedLedgerBefore)):
        outcome.status = tsFail
        inc outcome.assertionsFailed
        let msg = "offline test unexpectedly mutated shared real-API budget ledger"
        outcome.message = if outcome.message.len > 0: outcome.message & "; " & msg else: msg
    return outcome
  except CatchableError as exc:
    return initTestOutcome(
      caseId = caseSpec.id,
      tier = caseSpec.tier,
      featureArea = caseSpec.featureArea,
      status = tsError,
      message = redactSecrets("Unhandled exception in nim_case: " & exc.msg),
      assertionsFailed = 1,
      telemetry = initTelemetryRecord(wallClockMs = sw.stop()),
    )
  finally:
    try:
      removeDir(tmpDir)
    except OSError:
      discard

proc formatHumanSummary(summary: SuiteSummary): string =
  var lines = @[
    "NimFactory E2E Summary (run_id=" & summary.runId & ", mode=" & summary.mode & ", ok=" & $summary.ok & ")",
    "  repo_head=" & summary.repoHead & "  real_api_enabled=" & $summary.realApiEnabled &
      "  strict_binaries=" & $summary.strictBinaries,
    "  counts_by_status=" & $summary.countsByStatus,
    "  telemetry: wall_clock_ms=" & $summary.telemetryTotals.wallClockMs &
      ", total_tokens=" & $summary.telemetryTotals.totalTokens &
      ", cost_micro_usd=" & summary.telemetryTotals.costMicroUsd &
      " (" & summary.telemetryTotals.accountingKind & ")",
  ]
  if summary.coverage.isSome:
    let cov = summary.coverage.get()
    lines.add("  coverage: passed=" & $cov.passed & ", total_by_tier=" & $cov.totalByTier)
    for v in cov.violations:
      lines.add("    - COVERAGE VIOLATION: " & v)
  for outItem in summary.outcomes:
    lines.add(
      "  [" & $outItem.status & "] " & outItem.caseId & " (" & outItem.featureArea & ", T" &
        $outItem.tier & "): " & outItem.message
    )
  lines.join("\n")

proc printUsage(errSink: ptr string) =
  let msg = """Usage: run_e2e [options]
Options:
  --tier 1|2|3|4|all      Filter tiers (repeatable or comma-separated)
  --feature FA|all        Filter feature areas E2E-FA1..E2E-FA7 (repeatable or comma-separated)
  --mode offline|real_api|all   Execution mode (default: offline)
  --id CASE_ID            Filter specific test case ID(s) (repeatable)
  --real-api              Enable real API execution (requires NIMFACTORY_E2E_REAL_API=1)
  --strict-binaries       Fail with exit 3 instead of SKIP_BINARY_MISSING when Nim binaries absent
  --verify-coverage       Enforce Tier 1-4 minimum case counts and per-FA coverage thresholds
  --json                  Emit SuiteSummary JSON to stdout
  --json-out PATH         Write SuiteSummary JSON to file path
  --self-test             Run E2E harness unit self-tests
  --repo-root PATH        Override repository root directory
  --suites-dir PATH       Override E2E suites directory
  --ledger-path PATH      Override real-API spend ledger JSON path
  -h, --help              Show this help message
"""
  if errSink != nil:
    errSink[] &= msg
  else:
    stdout.write(msg)

proc parseCliArgs(argv: seq[string]; errSink: ptr string): tuple[ok: bool, exitCode: int, args: RunnerArgs] =
  var res = RunnerArgs(mode: "offline")
  let longNoVal = @["real-api", "strict-binaries", "verify-coverage", "json", "self-test", "help"]
  var p = initOptParser(argv, shortNoVal = {'h'}, longNoVal = longNoVal)

  template emitErr(m: string) =
    if errSink != nil:
      errSink[] &= m & "\n"
    else:
      stderr.writeLine(m)

  while true:
    p.next()
    case p.kind
    of cmdEnd:
      break
    of cmdShortOption:
      if p.key == "h":
        res.showHelp = true
      else:
        emitErr("Argument error: unknown option -" & p.key)
        return (false, 2, res)
    of cmdLongOption:
      case p.key
      of "help":
        res.showHelp = true
      of "real-api":
        res.realApi = true
      of "strict-binaries":
        res.strictBinaries = true
      of "verify-coverage":
        res.verifyCoverage = true
      of "json":
        res.emitJson = true
      of "self-test":
        res.selfTest = true
      of "tier":
        if p.val.len == 0:
          emitErr("Argument error: --tier requires a value")
          return (false, 2, res)
        res.tiers.add(p.val)
      of "feature":
        if p.val.len == 0:
          emitErr("Argument error: --feature requires a value")
          return (false, 2, res)
        res.features.add(p.val)
      of "mode":
        if p.val notin ["offline", "real_api", "all"]:
          emitErr("Argument error: invalid --mode '" & p.val & "' (expected offline|real_api|all)")
          return (false, 2, res)
        res.mode = p.val
      of "id":
        if p.val.len == 0:
          emitErr("Argument error: --id requires a value")
          return (false, 2, res)
        res.ids.add(p.val)
      of "json-out":
        if p.val.len == 0:
          emitErr("Argument error: --json-out requires a value")
          return (false, 2, res)
        res.jsonOut = p.val
      of "repo-root":
        if p.val.len == 0:
          emitErr("Argument error: --repo-root requires a value")
          return (false, 2, res)
        res.repoRoot = p.val
      of "suites-dir":
        if p.val.len == 0:
          emitErr("Argument error: --suites-dir requires a value")
          return (false, 2, res)
        res.suitesDir = p.val
      of "ledger-path":
        if p.val.len == 0:
          emitErr("Argument error: --ledger-path requires a value")
          return (false, 2, res)
        res.ledgerPath = p.val
      else:
        emitErr("Argument error: unknown option --" & p.key)
        return (false, 2, res)
    of cmdArgument:
      emitErr("Argument error: unexpected positional argument: " & p.key)
      return (false, 2, res)

  (true, 0, res)

proc randomRunId(): string =
  let rnd = urandom(5)
  var hexPart = newStringOfCap(10)
  for b in rnd:
    hexPart.add(toHex(b, 2).toLowerAscii())
  "e2e_" & hexPart

proc runE2eMain*(
    argv: seq[string];
    outSink: ptr string = nil;
    errSink: ptr string = nil;
): int =
  template writeOut(s: string) =
    if outSink != nil:
      outSink[] &= s & "\n"
    else:
      echo s

  template writeErr(s: string) =
    if errSink != nil:
      errSink[] &= s & "\n"
    else:
      stderr.writeLine(s)

  let parsed = parseCliArgs(argv, errSink)
  if not parsed.ok:
    return parsed.exitCode
  let args = parsed.args
  if args.showHelp:
    printUsage(errSink)
    return 0

  let repoRoot =
    if args.repoRoot.len > 0: absolutePath(args.repoRoot)
    else: defaultRepoRoot()
  let suitesDir =
    if args.suitesDir.len > 0: absolutePath(args.suitesDir)
    else: repoRoot / "tests" / "e2e" / "suites"
  let ledgerPath =
    if args.ledgerPath.len > 0: absolutePath(args.ledgerPath)
    else: repoRoot / "tests" / "e2e" / ".e2e_budget_ledger.json"

  if args.selfTest:
    let harnessSrc =
      if fileExists(thisE2eDir() / "self_tests" / "test_harness.nim"):
        thisE2eDir() / "self_tests" / "test_harness.nim"
      else:
        repoRoot / "tests" / "e2e" / "self_tests" / "test_harness.nim"
    if not fileExists(harnessSrc):
      writeErr("Self-test file not found: " & harnessSrc)
      return 1
    let nimExe = findExe("nim")
    if nimExe.len == 0:
      writeErr("nim compiler not found on PATH")
      return 1

    let tmpDir = createEphemeralTempDir("nf_e2e_selftest_")
    try:
      let nc = tmpDir / "nimcache"
      let binOut = tmpDir / "test_harness"
      let compRes = runCli(
        args = ["c", "--threads:on", "--hints:off", "--warnings:off", "--nimcache:" & nc, "-o:" & binOut, harnessSrc],
        cwd = some(repoRoot),
        timeoutS = 120.0,
        binary = some(nimExe),
      )
      if compRes.returncode != 0:
        writeErr("Self-test compilation failed:\n" & compRes.stderrRaw & "\n" & compRes.stdoutRaw)
        return 1
      let testRes = runCli(
        args = [],
        cwd = some(repoRoot),
        timeoutS = 180.0,
        binary = some(binOut),
      )
      let ok = testRes.returncode == 0
      if args.emitJson:
        writeErr(testRes.stdoutRaw)
        if testRes.stderrRaw.strip().len > 0:
          writeErr(testRes.stderrRaw)
        let payload = %*{
          "ok": ok,
          "schema": "nimfactory.e2e-selftest/0.1",
          "returncode": testRes.returncode,
        }
        writeOut(toSortedJsonString(payload).strip(leading = false, trailing = true, chars = {'\n'}))
      else:
        if testRes.stdoutRaw.len > 0:
          writeOut(testRes.stdoutRaw.strip(leading = false, trailing = true, chars = {'\n'}))
        if testRes.stderrRaw.len > 0:
          writeErr(testRes.stderrRaw.strip(leading = false, trailing = true, chars = {'\n'}))
      return if ok: 0 else: 1
    finally:
      try:
        removeDir(tmpDir)
      except OSError:
        discard

  var tierFilter: Option[HashSet[int]]
  var featureFilter: Option[HashSet[string]]
  var idFilter: Option[HashSet[string]]
  try:
    tierFilter = parseTierFilters(args.tiers)
    featureFilter = parseFeatureFilters(args.features)
    idFilter = parseIdFilters(args.ids)
  except ValueError as exc:
    writeErr("Argument error: " & exc.msg)
    return 2

  var realApiEnabled = false
  var realApiEnv = initTable[string, string]()
  for envKey in ["GEMINI_API_KEY", "OPENAI_API_KEY"]:
    let val = getEnv(envKey, "").strip()
    if val.len > 0:
      realApiEnv[envKey] = val
      registerSecret(val)
  for cfgKey in ["NIMFACTORY_PROVIDER", "NIMFACTORY_MODEL"]:
    let val = getEnv(cfgKey, "").strip()
    if val.len > 0:
      realApiEnv[cfgKey] = val
  var budgetGuard: BudgetGuard = nil

  if args.realApi:
    let (allowed, reason) = isRealApiAllowed(true)
    if not allowed:
      writeErr("Real-API gate refused (" & reason & "): BOTH --real-api and NIMFACTORY_E2E_REAL_API=1 are required.")
      return 2
    let (keyOk, keySource) = loadApiKeysSafely(repoRoot, realApiEnv)
    if not keyOk:
      writeErr("Real-API gate refused: API key unavailable (" & keySource & ").")
      return 2
    realApiEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = ""
    try:
      budgetGuard = initBudgetGuard(ledgerPath)
    except ValueError as exc:
      writeErr("Budget guard error: " & exc.msg)
      return 2
    let st = budgetGuard.status()
    if budgetGuard.isExhausted():
      writeErr(
        "Real-API budget exhausted: committed=" & st["committed_eur"].getStr() &
          " EUR / max=" & st["max_eur"].getStr() & " EUR."
      )
      return 3
    realApiEnabled = true
  elif args.mode == "real_api":
    writeErr("Mode 'real_api' requires --real-api and NIMFACTORY_E2E_REAL_API=1.")
    return 2

  var allCases: seq[TestCaseSpec] = @[]
  var selectedCases: seq[TestCaseSpec] = @[]
  try:
    allCases = discoverCases(suitesDir)
    selectedCases = discoverCases(
      suitesDir,
      tiers = tierFilter,
      features = featureFilter,
      ids = idFilter,
    )
  except CaseValidationError as exc:
    writeErr("Case discovery/validation error: " & exc.msg)
    return 2

  if args.mode == "real_api":
    var filteredReal: seq[TestCaseSpec] = @[]
    for c in selectedCases:
      if c.mode == "real_api":
        filteredReal.add(c)
    selectedCases = filteredReal

  var coverageReport = none(CoverageReport)
  if args.verifyCoverage:
    coverageReport = some(checkCoverage(allCases))

  let runId = randomRunId()
  var outcomes: seq[TestOutcome] = @[]
  var strictBinaryFailure = false
  var budgetExceeded = false

  for caseSpec in selectedCases:
    var missingTools: seq[string] = @[]
    for t in caseSpec.requiresToolchains:
      if findExe(t).len == 0:
        missingTools.add(t)
    if missingTools.len > 0:
      outcomes.add(
        initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsSkipToolchainMissing,
          message = "Missing required toolchain(s): " & missingTools.join(", "),
        )
      )
      continue

    if caseSpec.mode == "real_api" and not realApiEnabled:
      outcomes.add(
        initTestOutcome(
          caseId = caseSpec.id,
          tier = caseSpec.tier,
          featureArea = caseSpec.featureArea,
          status = tsSkipRealApiDisabled,
          message = "Real-API test skipped (enable with NIMFACTORY_E2E_REAL_API=1 and --real-api)",
        )
      )
      continue

    if caseSpec.mode == "real_api" and caseSpec.runnerKind == "declarative_cli":
      var hasMock = false
      for s in caseSpec.steps:
        if s.hasKey("use_mock_llm") and s["use_mock_llm"].kind == JBool and s["use_mock_llm"].getBool():
          hasMock = true
          break
      if hasMock:
        outcomes.add(
          initTestOutcome(
            caseId = caseSpec.id,
            tier = caseSpec.tier,
            featureArea = caseSpec.featureArea,
            status = tsError,
            message = "real_api case cannot set step.use_mock_llm=True",
            assertionsFailed = 1,
          )
        )
        continue

    var reservationId = none(string)
    if caseSpec.mode == "real_api" and realApiEnabled and budgetGuard != nil:
      var estMicro = 0'i64
      try:
        let estNode =
          if caseSpec.expected.hasKey("estimated_max_micro_usd"): caseSpec.expected["estimated_max_micro_usd"]
          else: %500_000
        estMicro = parseMicroUsd(estNode)
      except ValueError as exc:
        outcomes.add(
          initTestOutcome(
            caseId = caseSpec.id,
            tier = caseSpec.tier,
            featureArea = caseSpec.featureArea,
            status = tsError,
            message = "Invalid estimated_max_micro_usd: " & exc.msg,
            assertionsFailed = 1,
          )
        )
        continue
      try:
        reservationId = some(budgetGuard.reserve(runId, estMicro, note = caseSpec.id))
      except BudgetExceededError as exc:
        budgetExceeded = true
        outcomes.add(
          initTestOutcome(
            caseId = caseSpec.id,
            tier = caseSpec.tier,
            featureArea = caseSpec.featureArea,
            status = tsFail,
            exitCode = some(3),
            message = exc.msg,
            assertionsFailed = 1,
          )
        )
        break

    var outcome: TestOutcome
    case caseSpec.runnerKind
    of "declarative_cli":
      let (o, hitStrict) = runDeclarativeCliCase(
        caseSpec,
        repoRoot = repoRoot,
        strictBinaries = args.strictBinaries,
        realApiEnv = realApiEnv,
      )
      outcome = o
      if hitStrict:
        strictBinaryFailure = true
    of "studio_e2e":
      let (o, hitStrict) = runStudioE2ECase(
        caseSpec,
        repoRoot = repoRoot,
        strictBinaries = args.strictBinaries,
      )
      outcome = o
      if hitStrict:
        strictBinaryFailure = true
    of "security_audit":
      outcome = runSecurityAuditCase(caseSpec, repoRoot = repoRoot)
    of "nim_case":
      outcome = runNimCase(
        caseSpec,
        repoRoot = repoRoot,
        ledgerPath = ledgerPath,
        runId = runId,
        realApiEnabled = realApiEnabled,
        realApiEnv = realApiEnv,
        strictBinaries = args.strictBinaries,
      )
      if args.strictBinaries:
        let isBinMissDetail =
          not outcome.details.isNil and outcome.details.kind == JObject and
          outcome.details.hasKey("binary_missing") and
          outcome.details["binary_missing"].kind == JBool and
          outcome.details["binary_missing"].getBool()
        if outcome.status == tsSkipBinaryMissing:
          var updatedDetails = if outcome.details.isNil: newJObject() else: copy(outcome.details)
          updatedDetails["binary_missing"] = %true
          outcome = initTestOutcome(
            caseId = outcome.caseId,
            tier = outcome.tier,
            featureArea = outcome.featureArea,
            status = tsFail,
            exitCode = some(3),
            message = if outcome.message.len > 0: outcome.message else: "Binary missing under --strict-binaries",
            assertionsPassed = outcome.assertionsPassed,
            assertionsFailed = max(1, outcome.assertionsFailed),
            telemetry = outcome.telemetry,
            artifacts = outcome.artifacts,
            details = updatedDetails,
          )
          strictBinaryFailure = true
        elif outcome.status == tsFail and outcome.exitCode == some(3) and
             (caseSpec.mode in ["requires_binary", "requires_studio"] or isBinMissDetail):
          strictBinaryFailure = true
    else:
      outcome = initTestOutcome(
        caseId = caseSpec.id,
        tier = caseSpec.tier,
        featureArea = caseSpec.featureArea,
        status = tsError,
        message = "Unsupported runner_kind: " & caseSpec.runnerKind,
      )

    if reservationId.isSome and budgetGuard != nil:
      let resId = reservationId.get()
      let isBinMissDetail =
        not outcome.details.isNil and outcome.details.kind == JObject and
        outcome.details.hasKey("binary_missing") and
        outcome.details["binary_missing"].kind == JBool and
        outcome.details["binary_missing"].getBool()
      if outcome.status.isSkip or isBinMissDetail:
        let releaseReason =
          if isBinMissDetail: $tsSkipBinaryMissing
          else: $outcome.status
        discard budgetGuard.releaseBeforeSend(resId, reason = releaseReason)
      else:
        let costMicro = parseMicroUsd(outcome.telemetry.costMicroUsd)
        let accKind = outcome.telemetry.accountingKind
        # E2E-M1 Caveat 3 fix: never settle 0 when totalTokens > 0 with 0 prompt/completion tokens & 0 cost,
        # and never settle partial-unknown runs as 0 unknown_micro_usd!
        if accKind == "unknown":
          discard budgetGuard.markUnknown(
            resId,
            reason = if outcome.message.len > 0: outcome.message else: "unknown_accounting:cost_micro=" & $costMicro,
          )
        elif costMicro > 0'i64:
          discard budgetGuard.settle(
            resId,
            promptTokens = outcome.telemetry.promptTokens,
            completionTokens = outcome.telemetry.completionTokens,
            actualMicroUsd = some(costMicro),
          )
        elif accKind == "reported" and outcome.telemetry.totalTokens == 0'i64 and outcome.status == tsPass:
          discard budgetGuard.settle(
            resId,
            promptTokens = outcome.telemetry.promptTokens,
            completionTokens = outcome.telemetry.completionTokens,
            actualMicroUsd = some(0'i64),
          )
        elif accKind in ["reported", "estimated"] and
             (outcome.telemetry.promptTokens > 0'i64 or outcome.telemetry.completionTokens > 0'i64):
          let activeProvider = realApiEnv.getOrDefault("NIMFACTORY_PROVIDER", "").strip().toLowerAscii()
          let activeModel =
            if caseSpec.expected.hasKey("model") and caseSpec.expected["model"].kind == JString and
               caseSpec.expected["model"].getStr("").strip().len > 0:
              caseSpec.expected["model"].getStr("").strip()
            elif realApiEnv.getOrDefault("NIMFACTORY_MODEL", "").strip().len > 0:
              realApiEnv["NIMFACTORY_MODEL"].strip()
            elif activeProvider == "gemini":
              "gemini-3.8-flash" # keep aligned with mission/provider.DefaultGeminiModel
            elif activeProvider == "openai":
              "gpt-4o-mini"
            elif realApiEnv.getOrDefault("GEMINI_API_KEY", "").strip().len > 0 and
                 realApiEnv.getOrDefault("OPENAI_API_KEY", "").strip().len == 0:
              "gemini-3.8-flash" # keep aligned with mission/provider.DefaultGeminiModel
            else:
              "gpt-4o-mini"
          let estOpt = tryEstimateModelMicroUsd(
            activeModel,
            outcome.telemetry.promptTokens,
            outcome.telemetry.completionTokens,
          )
          if estOpt.isSome:
            discard budgetGuard.settle(
              resId,
              promptTokens = outcome.telemetry.promptTokens,
              completionTokens = outcome.telemetry.completionTokens,
              actualMicroUsd = some(estOpt.get()),
              model = activeModel,
            )
          else:
            discard budgetGuard.markUnknown(
              resId,
              reason = "unpriced_model:" & activeModel,
            )
        else:
          discard budgetGuard.markUnknown(
            resId,
            reason = if outcome.message.len > 0: outcome.message else: "unreported_telemetry:" & accKind,
          )

    outcomes.add(outcome)

  var countsByStatus = initTable[string, int]()
  var telRecords: seq[TelemetryRecord] = @[]
  var anyFailures = false
  for outItem in outcomes:
    let stKey = $outItem.status
    countsByStatus[stKey] = countsByStatus.getOrDefault(stKey, 0) + 1
    telRecords.add(outItem.telemetry)
    if outItem.status.isFailure:
      anyFailures = true

  let telemetryTotals = aggregateTelemetry(telRecords)
  let coverageOk = if coverageReport.isNone: true else: coverageReport.get().passed

  let summary = initSuiteSummary(
    runId = runId,
    timestampUtc = now().utc.format("yyyy-MM-dd'T'HH:mm:ss'Z'"),
    repoHead = gitHead(repoRoot),
    mode = args.mode,
    realApiEnabled = realApiEnabled,
    strictBinaries = args.strictBinaries,
    outcomes = outcomes,
    countsByStatus = countsByStatus,
    telemetryTotals = telemetryTotals,
    coverage = coverageReport,
    ok = (not anyFailures and coverageOk and not budgetExceeded and not strictBinaryFailure),
  )

  if args.jsonOut.len > 0:
    discard writeSummaryReport(summary, args.jsonOut)

  let humanText = formatHumanSummary(summary)
  if args.emitJson:
    writeOut(toSortedJsonString(summary.toJson()).strip(leading = false, trailing = true, chars = {'\n'}))
    writeErr(humanText)
  else:
    writeOut(humanText)

  if budgetExceeded or strictBinaryFailure:
    return 3
  if coverageReport.isSome and not coverageReport.get().passed:
    return 2
  if anyFailures:
    return 1
  0

when isMainModule:
  quit(runE2eMain(commandLineParams()))
