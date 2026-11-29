## Shared pure-Nim stdlib helpers for Tier 3 and Tier 4 E2E nim_case tests.
## Must compile with zero warnings on both Nim 2.4.2 and Nim 2.2.10.

import std/[json, net, options, os, strutils, tables, uri]
import ../../lib/e2e_lib

type
  CheckTracker* = object
    passed*: int
    failed*: int
    failures*: seq[string]

proc initCheckTracker*(): CheckTracker =
  CheckTracker(passed: 0, failed: 0, failures: @[])

proc check*(t: var CheckTracker; cond: bool; errMsg: string) =
  if cond:
    inc t.passed
  else:
    inc t.failed
    t.failures.add(errMsg)

proc skipBinaryMissing*(ctx: CaseContext; binName: string = "nimfactory_cli"): TestOutcome =
  var det = newJObject()
  det["binary_missing"] = %true
  det["missing_binary"] = %binName
  initTestOutcome(
    caseId = ctx.caseSpec.id,
    tier = ctx.caseSpec.tier,
    featureArea = ctx.caseSpec.featureArea,
    status = tsSkipBinaryMissing,
    message = binName & " binary not found",
    details = det,
  )

proc skipStudioMissing*(ctx: CaseContext): TestOutcome =
  skipBinaryMissing(ctx, "nimfactory-studio")

proc skipToolchainMissing*(ctx: CaseContext; toolName: string): TestOutcome =
  initTestOutcome(
    caseId = ctx.caseSpec.id,
    tier = ctx.caseSpec.tier,
    featureArea = ctx.caseSpec.featureArea,
    status = tsSkipToolchainMissing,
    message = "Required toolchain missing: " & toolName,
  )

proc passOutcome*(
    ctx: CaseContext;
    message: string = "OK";
    passed: int = 1;
    telemetry: TelemetryRecord = initTelemetryRecord();
    artifacts: seq[string] = @[];
    details: JsonNode = newJObject();
    exitCode: Option[int] = none(int);
): TestOutcome =
  initTestOutcome(
    caseId = ctx.caseSpec.id,
    tier = ctx.caseSpec.tier,
    featureArea = ctx.caseSpec.featureArea,
    status = tsPass,
    exitCode = exitCode,
    message = redactSecrets(message),
    assertionsPassed = passed,
    assertionsFailed = 0,
    telemetry = telemetry,
    artifacts = artifacts,
    details = details,
  )

proc failOutcome*(
    ctx: CaseContext;
    message: string;
    passed: int = 0;
    failed: int = 1;
    telemetry: TelemetryRecord = initTelemetryRecord();
    artifacts: seq[string] = @[];
    details: JsonNode = newJObject();
    exitCode: Option[int] = none(int);
): TestOutcome =
  initTestOutcome(
    caseId = ctx.caseSpec.id,
    tier = ctx.caseSpec.tier,
    featureArea = ctx.caseSpec.featureArea,
    status = tsFail,
    exitCode = exitCode,
    message = redactSecrets(message),
    assertionsPassed = passed,
    assertionsFailed = max(1, failed),
    telemetry = telemetry,
    artifacts = artifacts,
    details = details,
  )

proc trackerToOutcome*(
    ctx: CaseContext;
    t: CheckTracker;
    telemetry: TelemetryRecord = initTelemetryRecord();
    artifacts: seq[string] = @[];
    details: JsonNode = newJObject();
    exitCode: Option[int] = none(int);
): TestOutcome =
  if t.failed == 0:
    passOutcome(
      ctx,
      message = "OK (" & $t.passed & " assertions passed)",
      passed = t.passed,
      telemetry = telemetry,
      artifacts = artifacts,
      details = details,
      exitCode = exitCode,
    )
  else:
    failOutcome(
      ctx,
      message = t.failures.join("; "),
      passed = t.passed,
      failed = t.failed,
      telemetry = telemetry,
      artifacts = artifacts,
      details = details,
      exitCode = exitCode,
    )

proc resolveCli*(ctx: CaseContext): Option[string] =
  if ctx.cliBinary.isSome and isExecutableFile(ctx.cliBinary.get()):
    return ctx.cliBinary
  resolveCliBinary(ctx.repoRoot, strict = false)

proc resolveStudio*(ctx: CaseContext): Option[string] =
  if ctx.studioBinary.isSome and isExecutableFile(ctx.studioBinary.get()):
    return ctx.studioBinary
  resolveStudioBinary(ctx.repoRoot, strict = false)

proc fixturesTier34Dir*(ctx: CaseContext): string =
  ctx.repoRoot / "tests" / "e2e" / "fixtures" / "tier3_4"

proc recipePath*(ctx: CaseContext; name: string): string =
  fixturesTier34Dir(ctx) / "recipes" / name

proc graphPath*(ctx: CaseContext; name: string): string =
  fixturesTier34Dir(ctx) / "graphs" / name

proc mockLlmPath*(ctx: CaseContext; name: string): string =
  fixturesTier34Dir(ctx) / "mock_llm" / name

proc workspaceFixtureDir*(ctx: CaseContext; name: string): string =
  fixturesTier34Dir(ctx) / "workspaces" / name

proc oraclePath*(ctx: CaseContext; name: string): string =
  fixturesTier34Dir(ctx) / "oracles" / name

proc ensureWorkSubdir*(ctx: CaseContext; name: string): string =
  result = ctx.workdir / name
  createDir(result)

proc writeProjectFile*(root, relPath, content: string) =
  let full = root / relPath
  let parent = parentDir(full)
  if parent.len > 0:
    createDir(parent)
  writeFile(full, content)

proc copyTreeRec*(srcDir, dstDir: string) =
  createDir(dstDir)
  for kind, path in walkDir(srcDir):
    let name = extractFilename(path)
    let dst = dstDir / name
    case kind
    of pcDir, pcLinkToDir:
      copyTreeRec(path, dst)
    of pcFile, pcLinkToFile:
      copyFileWithPermissions(path, dst)

proc parseMockResponseNode(node: JsonNode): MockResponse =
  var content = ""
  if node.hasKey("content"):
    if node["content"].kind == JString:
      content = node["content"].getStr()
    else:
      content = $node["content"]
  let modelOpt =
    if node.hasKey("model") and node["model"].kind == JString:
      some(node["model"].getStr())
    else:
      none(string)
  let rawOpt =
    if node.hasKey("raw_body") and node["raw_body"].kind == JString:
      some(node["raw_body"].getStr())
    else:
      none(string)
  let faultOpt =
    if node.hasKey("fault_mode") and node["fault_mode"].kind == JString:
      some(node["fault_mode"].getStr())
    else:
      none(string)
  initMockResponse(
    content = content,
    promptTokens = node.getOrDefault("prompt_tokens").getInt(120),
    completionTokens = node.getOrDefault("completion_tokens").getInt(45),
    cachedTokens = node.getOrDefault("cached_tokens").getInt(0),
    reasoningTokens = node.getOrDefault("reasoning_tokens").getInt(0),
    status = node.getOrDefault("status").getInt(200),
    model = modelOpt,
    delayS = node.getOrDefault("delay_s").getFloat(0.0),
    rawBody = rawOpt,
    faultMode = faultOpt,
  )

proc configureMockFromFile*(srv: MockLlmServer; jsonPath: string) =
  let root = parseJson(readFile(jsonPath))
  if root.hasKey("role_map") and root["role_map"].kind == JObject:
    var roleTab = initTable[string, MockResponse]()
    for k, v in root["role_map"].pairs:
      if v.kind == JObject:
        roleTab[k] = parseMockResponseNode(v)
      elif v.kind == JString:
        roleTab[k] = initMockResponse(v.getStr())
    srv.setRoleMap(roleTab)
  if root.hasKey("queue") and root["queue"].kind == JArray:
    var q: seq[MockResponse] = @[]
    for item in root["queue"].elems:
      if item.kind == JObject:
        q.add(parseMockResponseNode(item))
    if q.len > 0:
      srv.enqueueMany(q)

proc httpPostJson*(
    baseUrl, path: string;
    payload: JsonNode;
    timeoutMs: int = 5000;
): tuple[ok: bool, status: int, body: string, json: Option[JsonNode], err: string] =
  let parsed = parseUri(baseUrl)
  let host = if parsed.hostname.len > 0: parsed.hostname else: "127.0.0.1"
  let portNum = if parsed.port.len > 0: parseInt(parsed.port) else: 80
  let bodyStr = $payload
  let sock = newSocket()
  try:
    sock.connect(host, Port(portNum), timeout = timeoutMs)
    let req =
      "POST " & path & " HTTP/1.1\r\n" &
      "Host: " & host & ":" & $portNum & "\r\n" &
      "Content-Type: application/json\r\n" &
      "Content-Length: " & $bodyStr.len & "\r\n" &
      "Connection: close\r\n\r\n" &
      bodyStr
    sock.send(req)
    var rawResp = ""
    while true:
      let chunk = sock.recv(4096, timeout = timeoutMs)
      if chunk.len == 0:
        break
      rawResp.add(chunk)
    let sep = rawResp.find("\r\n\r\n")
    if sep < 0:
      return (false, 0, rawResp, none(JsonNode), "missing HTTP header terminator")
    let hdrBlock = rawResp[0 ..< sep]
    let respBody = rawResp[sep + 4 .. ^1]
    let firstLine = hdrBlock.splitLines()[0]
    let parts = firstLine.split(' ')
    let code = if parts.len >= 2: parseInt(parts[1]) else: 0
    var parsedJson = none(JsonNode)
    try:
      let node = parseJson(respBody)
      if node.kind == JObject:
        parsedJson = some(node)
    except CatchableError:
      discard
    return (code >= 200 and code < 300, code, respBody, parsedJson, "")
  except CatchableError as exc:
    return (false, 0, "", none(JsonNode), exc.msg)
  finally:
    sock.close()

proc runExternalCommand*(
    exe: string;
    args: openArray[string];
    cwd: string;
    env: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 30.0;
): CliResult =
  let exePath = if '/' in exe: exe else: findExe(exe)
  runCli(
    args = args,
    cwd = some(cwd),
    env = env,
    timeoutS = timeoutS,
    binary = some(exePath),
  )

proc telemetryFromCli*(res: CliResult): TelemetryRecord =
  extractTelemetryFromNdjson(res.ndjsonRecords, wallClockMs = res.durationMs)

proc checkRealApiReady*(ctx: CaseContext): tuple[ok: bool, reason: string] =
  if not ctx.realApiEnabled:
    return (false, "real_api_enabled is false")
  let gateFlag = ctx.realApiEnv.getOrDefault("NIMFACTORY_E2E_REAL_API", getEnv("NIMFACTORY_E2E_REAL_API", "")).strip()
  if gateFlag != "1":
    return (false, "NIMFACTORY_E2E_REAL_API=1 is required")
  let geminiKey = ctx.realApiEnv.getOrDefault("GEMINI_API_KEY", "").strip()
  let openaiKey = ctx.realApiEnv.getOrDefault("OPENAI_API_KEY", "").strip()
  if geminiKey.len == 0 and openaiKey.len == 0:
    return (false, "GEMINI_API_KEY and OPENAI_API_KEY missing from ctx.realApiEnv")
  (true, "ready")

proc buildRealApiEnv*(ctx: CaseContext): Table[string, string] =
  result = initTable[string, string]()
  for k, v in ctx.realApiEnv.pairs:
    result[k] = v

proc safeGetSnapshot*(sess: StudioSession): tuple[ok: bool, snap: StudioSnapshot, err: string] =
  try:
    let s = sess.getSnapshot()
    (true, s, "")
  except CatchableError as exc:
    (false, StudioSnapshot(), exc.msg)

proc safeProbeRaw*(
    sess: StudioSession;
    httpMethod, path: string;
    body: Option[string] = none(string);
    headers: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 10.0;
): tuple[ok: bool, res: HttpResult, err: string, crashed: bool] =
  try:
    let r = sess.probeRaw(httpMethod, path, body = body, headers = headers, timeoutS = timeoutS)
    (true, r, "", false)
  except StudioCrashError as exc:
    (false, HttpResult(), exc.msg, true)
  except CatchableError as exc:
    (false, HttpResult(), exc.msg, false)

proc safeWaitCommandDone*(
    sess: StudioSession;
    commandId: string;
    timeoutS: float64 = 30.0;
): tuple[ok: bool, data: JsonNode, err: string] =
  try:
    let d = sess.waitCommandDone(commandId, timeoutS = timeoutS)
    (true, d, "")
  except CatchableError as exc:
    (false, newJObject(), exc.msg)

proc jsonStr*(n: JsonNode; key: string; default: string = ""): string =
  if n.isNil or n.kind != JObject or not n.hasKey(key):
    return default
  let v = n[key]
  if v.kind == JString: v.getStr() else: default

proc jsonBool*(n: JsonNode; key: string; default: bool = false): bool =
  if n.isNil or n.kind != JObject or not n.hasKey(key):
    return default
  let v = n[key]
  if v.kind == JBool: v.getBool() else: default

proc jsonInt*(n: JsonNode; key: string; default: int = 0): int =
  if n.isNil or n.kind != JObject or not n.hasKey(key):
    return default
  let v = n[key]
  if v.kind == JInt: v.getInt() else: default
