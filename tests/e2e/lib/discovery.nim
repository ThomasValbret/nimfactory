## Test case discovery, strict schema validation, filtering, and 4-tier coverage checks.

import std/[algorithm, json, options, os, parsejson, sets, streams, strutils, tables]
import ./types

type
  CaseValidationError* = object of ValueError

const
  AllowedCaseKeys* = [
    "schema",
    "id",
    "tier",
    "feature_area",
    "covered_features",
    "title",
    "mode",
    "requires_toolchains",
    "runner_kind",
    "timeout_sec",
    "entrypoint",
    "steps",
    "expected",
    "requires_browser",
    "description",
  ]

  RequiredCaseKeys* = [
    "schema",
    "id",
    "tier",
    "feature_area",
    "covered_features",
    "title",
    "mode",
    "runner_kind",
  ]

proc checkJsonValueNoDupes(p: var JsonParser; sourcePath: string) =
  case p.tok
  of tkCurlyLe:
    discard getTok(p)
    var seen = initHashSet[string]()
    while p.tok != tkCurlyRi:
      if p.tok != tkString:
        raise newException(CaseValidationError, sourcePath & ": invalid JSON object key")
      let key = p.a
      if key in seen:
        raise newException(CaseValidationError, sourcePath & ": duplicate JSON key '" & key & "'")
      seen.incl(key)
      discard getTok(p)
      if p.tok != tkColon:
        raise newException(CaseValidationError, sourcePath & ": expected ':' after key '" & key & "'")
      discard getTok(p)
      checkJsonValueNoDupes(p, sourcePath)
      if p.tok == tkComma:
        discard getTok(p)
        if p.tok == tkCurlyRi:
          raise newException(CaseValidationError, sourcePath & ": trailing comma in JSON object")
      elif p.tok != tkCurlyRi:
        raise newException(CaseValidationError, sourcePath & ": expected ',' or '}' in JSON object")
    discard getTok(p)
  of tkBracketLe:
    discard getTok(p)
    while p.tok != tkBracketRi:
      checkJsonValueNoDupes(p, sourcePath)
      if p.tok == tkComma:
        discard getTok(p)
        if p.tok == tkBracketRi:
          raise newException(CaseValidationError, sourcePath & ": trailing comma in JSON array")
      elif p.tok != tkBracketRi:
        raise newException(CaseValidationError, sourcePath & ": expected ',' or ']' in JSON array")
    discard getTok(p)
  of tkString, tkInt, tkFloat, tkTrue, tkFalse, tkNull:
    discard getTok(p)
  else:
    raise newException(CaseValidationError, sourcePath & ": invalid JSON token")

proc parseJsonStrict*(raw: string; sourcePath: string): JsonNode =
  var p: JsonParser
  var s = newStringStream(raw)
  open(p, s, sourcePath)
  try:
    discard getTok(p)
    checkJsonValueNoDupes(p, sourcePath)
    if p.tok != tkEof:
      raise newException(CaseValidationError, sourcePath & ": trailing non-JSON content")
  except JsonParsingError as exc:
    raise newException(CaseValidationError, sourcePath & ": invalid JSON: " & exc.msg)
  finally:
    close(p)

  try:
    result = parseJson(raw)
  except CatchableError as exc:
    raise newException(CaseValidationError, sourcePath & ": invalid JSON: " & exc.msg)

proc requireNonEmptyStr(val: JsonNode; fieldName: string; sourcePath: string): string =
  if val.isNil or val.kind != JString or val.getStr().strip().len == 0:
    raise newException(CaseValidationError, sourcePath & ": '" & fieldName & "' must be a non-empty string")
  val.getStr().strip()

proc requireStrList(
    val: JsonNode;
    fieldName: string;
    sourcePath: string;
    nonEmpty: bool = false;
): seq[string] =
  if val.isNil or val.kind != JArray:
    raise newException(CaseValidationError, sourcePath & ": '" & fieldName & "' must be a list of non-empty strings")
  result = @[]
  for item in val.elems:
    if item.kind != JString or item.getStr().strip().len == 0:
      raise newException(CaseValidationError, sourcePath & ": '" & fieldName & "' must be a list of non-empty strings")
    result.add(item.getStr().strip())
  if nonEmpty and result.len == 0:
    raise newException(CaseValidationError, sourcePath & ": '" & fieldName & "' must not be empty")

proc validateCaseDict*(
    data: JsonNode;
    sourcePath: string;
    expectedTierFromDir: Option[int] = none(int);
): TestCaseSpec =
  if data.isNil or data.kind != JObject:
    raise newException(CaseValidationError, sourcePath & ": case specification must be a JSON object/dict")

  var unknown: seq[string] = @[]
  for k in data.keys:
    if k notin AllowedCaseKeys:
      unknown.add(k)
  unknown.sort()
  if unknown.len > 0:
    raise newException(CaseValidationError, sourcePath & ": unknown case keys: " & $unknown)

  var missing: seq[string] = @[]
  for req in RequiredCaseKeys:
    if not data.hasKey(req):
      missing.add(req)
  missing.sort()
  if missing.len > 0:
    raise newException(CaseValidationError, sourcePath & ": missing required case keys: " & $missing)

  let schemaNode = data["schema"]
  if schemaNode.kind != JString or schemaNode.getStr() != CaseSchema:
    raise newException(
      CaseValidationError,
      sourcePath & ": unsupported schema " & $schemaNode & " (expected '" & CaseSchema & "')",
    )

  let caseId = requireNonEmptyStr(data["id"], "id", sourcePath)
  let title = requireNonEmptyStr(data["title"], "title", sourcePath)

  let tierNode = data["tier"]
  if tierNode.kind != JInt:
    raise newException(CaseValidationError, sourcePath & ": 'tier' must be one of [1, 2, 3, 4], got " & $tierNode)
  let tierBig = tierNode.getBiggestInt()
  if tierBig < 1 or tierBig > 4:
    raise newException(CaseValidationError, sourcePath & ": 'tier' must be one of [1, 2, 3, 4], got " & $tierBig)
  let tier = int(tierBig)
  if expectedTierFromDir.isSome and tier != expectedTierFromDir.get():
    raise newException(
      CaseValidationError,
      sourcePath & ": tier " & $tier & " does not match directory tier" & $expectedTierFromDir.get(),
    )

  let faNode = data["feature_area"]
  if faNode.kind != JString or faNode.getStr() notin FeatureAreas:
    raise newException(
      CaseValidationError,
      sourcePath & ": 'feature_area' must be one of " & $FeatureAreas & ", got " & $faNode,
    )
  let featureArea = faNode.getStr()

  let coveredFeatures = requireStrList(data["covered_features"], "covered_features", sourcePath, nonEmpty = true)

  let modeNode = data["mode"]
  if modeNode.kind != JString or modeNode.getStr() notin AllowedModes:
    raise newException(
      CaseValidationError,
      sourcePath & ": 'mode' must be one of " & $AllowedModes & ", got " & $modeNode,
    )
  let mode = modeNode.getStr()

  let rkNode = data["runner_kind"]
  if rkNode.kind != JString or rkNode.getStr() notin AllowedRunnerKinds:
    raise newException(
      CaseValidationError,
      sourcePath & ": 'runner_kind' must be one of " & $AllowedRunnerKinds & ", got " & $rkNode,
    )
  let runnerKind = rkNode.getStr()

  let requiresToolchains =
    if data.hasKey("requires_toolchains"):
      requireStrList(data["requires_toolchains"], "requires_toolchains", sourcePath, nonEmpty = false)
    else:
      @[]

  var timeoutSec = 60
  if data.hasKey("timeout_sec"):
    let tsNode = data["timeout_sec"]
    if tsNode.kind != JInt or tsNode.getBiggestInt() <= 0'i64 or tsNode.getBiggestInt() > int64(high(int)):
      raise newException(CaseValidationError, sourcePath & ": 'timeout_sec' must be a positive int")
    timeoutSec = int(tsNode.getBiggestInt())

  var entrypoint = ""
  if data.hasKey("entrypoint"):
    let epNode = data["entrypoint"]
    if epNode.kind != JString:
      raise newException(CaseValidationError, sourcePath & ": 'entrypoint' must be a string")
    entrypoint = epNode.getStr()

  var steps: seq[JsonNode] = @[]
  if data.hasKey("steps"):
    let stepsNode = data["steps"]
    if stepsNode.kind != JArray:
      raise newException(CaseValidationError, sourcePath & ": 'steps' must be a list of objects")
    for s in stepsNode.elems:
      if s.kind != JObject:
        raise newException(CaseValidationError, sourcePath & ": 'steps' must be a list of objects")
      steps.add(s)
  if runnerKind == "declarative_cli" and steps.len == 0:
    raise newException(CaseValidationError, sourcePath & ": declarative_cli case requires at least one step")

  var expected = newJObject()
  if data.hasKey("expected"):
    let expNode = data["expected"]
    if expNode.kind != JObject:
      raise newException(CaseValidationError, sourcePath & ": 'expected' must be an object")
    expected = expNode

  var requiresBrowser = false
  if data.hasKey("requires_browser"):
    let rbNode = data["requires_browser"]
    if rbNode.kind != JBool:
      raise newException(CaseValidationError, sourcePath & ": 'requires_browser' must be a boolean")
    requiresBrowser = rbNode.getBool()

  var description = ""
  if data.hasKey("description"):
    let descNode = data["description"]
    if descNode.kind != JString:
      raise newException(CaseValidationError, sourcePath & ": 'description' must be a string")
    description = descNode.getStr()

  initTestCaseSpec(
    id = caseId,
    tier = tier,
    featureArea = featureArea,
    coveredFeatures = coveredFeatures,
    title = title,
    mode = mode,
    requiresToolchains = requiresToolchains,
    runnerKind = runnerKind,
    entrypoint = entrypoint,
    steps = steps,
    expected = expected,
    timeoutSec = timeoutSec,
    sourcePath = some(sourcePath),
    requiresBrowser = requiresBrowser,
    description = description,
  )

proc isNimIdentChar(ch: char): bool {.inline.} =
  ch in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc extractCaseSpecJsonLiteral*(nimSource: string; sourcePath: string): string =
  ## Extract the string literal value assigned to `const CaseSpecJson* = ...` without compiling.
  let n = nimSource.len
  var i = 0
  while i < n:
    # Skip line comments
    if nimSource[i] == '#':
      while i < n and nimSource[i] != '\n':
        inc i
      continue
    # Skip unrelated string literals while scanning
    if i + 2 < n and nimSource[i ..< i + 3] == "\"\"\"":
      i += 3
      while i < n:
        if i + 2 < n and nimSource[i ..< i + 3] == "\"\"\"":
          i += 3
          while i < n and nimSource[i] == '"':
            inc i
          break
        inc i
      continue
    if nimSource[i] == '"':
      inc i
      while i < n:
        if nimSource[i] == '\\' and i + 1 < n:
          i += 2
        elif nimSource[i] == '"':
          inc i
          break
        else:
          inc i
      continue

    const sym = "CaseSpecJson"
    if i + sym.len <= n and nimSource[i ..< i + sym.len] == sym:
      let prevOk = (i == 0) or (not isNimIdentChar(nimSource[i - 1]))
      var j = i + sym.len
      if j < n and nimSource[j] == '*':
        inc j
      let nextOk = (j == n) or (not isNimIdentChar(nimSource[j]))
      if prevOk and nextOk:
        while j < n and nimSource[j] in {' ', '\t', '\r', '\n'}:
          inc j
        if j < n and nimSource[j] == ':':
          inc j
          while j < n and nimSource[j] notin {'=', '\n'}:
            inc j
        if j < n and nimSource[j] == '=':
          inc j
          while j < n and nimSource[j] in {' ', '\t', '\r', '\n'}:
            inc j
          if j + 2 < n and nimSource[j ..< j + 3] == "\"\"\"":
            j += 3
            if j < n and nimSource[j] == '\r':
              inc j
            if j < n and nimSource[j] == '\n':
              inc j
            let startPos = j
            while j < n:
              if j + 2 < n and nimSource[j ..< j + 3] == "\"\"\"":
                var extraQuotes = 0
                while j + 3 + extraQuotes < n and nimSource[j + 3 + extraQuotes] == '"':
                  inc extraQuotes
                return nimSource[startPos ..< j + extraQuotes]
              inc j
            raise newException(CaseValidationError, sourcePath & ": unterminated CaseSpecJson triple-quoted string")
          elif j < n and nimSource[j] == '"':
            inc j
            var buf = ""
            while j < n:
              let ch = nimSource[j]
              if ch == '"':
                return buf
              elif ch == '\\' and j + 1 < n:
                inc j
                case nimSource[j]
                of 'n': buf.add('\n')
                of 'r': buf.add('\r')
                of 't': buf.add('\t')
                of '\\': buf.add('\\')
                of '"': buf.add('"')
                of '\'': buf.add('\'')
                else: buf.add(nimSource[j])
              else:
                buf.add(ch)
              inc j
            raise newException(CaseValidationError, sourcePath & ": unterminated CaseSpecJson string")
          else:
            raise newException(CaseValidationError, sourcePath & ": CaseSpecJson must be a string literal")
    inc i

  raise newException(CaseValidationError, sourcePath & ": nim_case must define const CaseSpecJson* = \"\"\"...\"\"\"")

proc loadNimCase*(nimPath: string; expectedTier: int): TestCaseSpec =
  let src = readFile(nimPath)
  let rawJson = extractCaseSpecJsonLiteral(src, nimPath)
  let parsedJson = parseJsonStrict(rawJson, nimPath)
  result = validateCaseDict(parsedJson, nimPath, expectedTierFromDir = some(expectedTier))
  if result.runnerKind != "nim_case":
    raise newException(
      CaseValidationError,
      nimPath & ": Nim case CaseSpecJson['runner_kind'] must be 'nim_case'",
    )

proc discoverCases*(
    suitesDir: string;
    tiers: Option[HashSet[int]] = none(HashSet[int]);
    features: Option[HashSet[string]] = none(HashSet[string]);
    ids: Option[HashSet[string]] = none(HashSet[string]);
): seq[TestCaseSpec] =
  if not dirExists(suitesDir):
    if fileExists(suitesDir):
      raise newException(CaseValidationError, "suites_dir is not a directory: " & suitesDir)
    return @[]

  var allCases: seq[TestCaseSpec] = @[]
  var seenIds = initTable[string, string]()

  for tierNum in AllowedTiers:
    let tierDir = suitesDir / ("tier" & $tierNum)
    if not dirExists(tierDir):
      if fileExists(tierDir):
        raise newException(CaseValidationError, "Expected directory at " & tierDir)
      continue

    var entries: seq[string] = @[]
    for kind, path in walkDir(tierDir):
      let name = extractFilename(path)
      if name.startsWith(".") or name.startsWith("_"):
        continue
      if kind in {pcDir, pcLinkToDir}:
        continue
      entries.add(path)
    entries.sort()

    for entry in entries:
      var caseSpec: TestCaseSpec
      if entry.endsWith(".json"):
        let rawObj = parseJsonStrict(readFile(entry), entry)
        caseSpec = validateCaseDict(rawObj, entry, expectedTierFromDir = some(tierNum))
        if caseSpec.runnerKind == "nim_case":
          raise newException(
            CaseValidationError,
            entry & ": runner_kind 'nim_case' is only valid in .nim test case files",
          )
      elif entry.endsWith(".nim"):
        caseSpec = loadNimCase(entry, expectedTier = tierNum)
      else:
        continue

      if seenIds.hasKey(caseSpec.id):
        raise newException(
          CaseValidationError,
          "Duplicate test case id '" & caseSpec.id & "': " & seenIds[caseSpec.id] & " and " & entry,
        )
      seenIds[caseSpec.id] = entry
      allCases.add(caseSpec)

  var filtered: seq[TestCaseSpec] = @[]
  for c in allCases:
    if tiers.isSome and c.tier notin tiers.get():
      continue
    if features.isSome and c.featureArea notin features.get():
      continue
    if ids.isSome and c.id notin ids.get():
      continue
    filtered.add(c)

  filtered.sort(
    proc(a, b: TestCaseSpec): int =
      result = cmp(a.tier, b.tier)
      if result == 0:
        result = cmp(a.featureArea, b.featureArea)
      if result == 0:
        result = cmp(a.id, b.id)
  )
  filtered

proc checkCoverage*(cases: openArray[TestCaseSpec]): CoverageReport =
  var totalByTier = initTable[int, int]()
  for t in AllowedTiers:
    totalByTier[t] = 0

  var byFaTier = initTable[string, Table[int, int]]()
  for fa in FeatureAreas:
    var tierMap = initTable[int, int]()
    for t in AllowedTiers:
      tierMap[t] = 0
    byFaTier[fa] = tierMap

  for c in cases:
    totalByTier[c.tier] = totalByTier.getOrDefault(c.tier, 0) + 1
    if byFaTier.hasKey(c.featureArea):
      byFaTier[c.featureArea][c.tier] = byFaTier[c.featureArea].getOrDefault(c.tier, 0) + 1

  var violations: seq[string] = @[]
  for tier in AllowedTiers:
    let minTotal = TierMinCounts.getOrDefault(tier, 0)
    let actual = totalByTier.getOrDefault(tier, 0)
    if actual < minTotal:
      violations.add("Tier " & $tier & " count " & $actual & " < required minimum " & $minTotal)

  for tier in [1, 2]:
    let minPerFa = PerFaMinCounts.getOrDefault(tier, 0)
    for fa in FeatureAreas:
      let actual = byFaTier[fa][tier]
      if actual < minPerFa:
        violations.add(
          "Tier " & $tier & " feature " & fa & " count " & $actual & " < required minimum " & $minPerFa
        )

  var thresholds = newJObject()
  thresholds["N"] = %FeatureAreas.len
  var perFaObj = newJObject()
  for t, cnt in PerFaMinCounts:
    perFaObj[$t] = %cnt
  thresholds["per_fa_min_counts"] = perFaObj
  var tierMinObj = newJObject()
  for t, cnt in TierMinCounts:
    tierMinObj[$t] = %cnt
  thresholds["tier_min_counts"] = tierMinObj

  CoverageReport(
    totalByTier: totalByTier,
    byFeatureAndTier: byFaTier,
    thresholds: thresholds,
    passed: violations.len == 0,
    violations: violations,
  )
