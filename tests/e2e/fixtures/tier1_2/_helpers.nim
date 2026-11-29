## Shared pure-Nim stdlib helpers for Tier 1 and Tier 2 E2E nim_case tests.
## Zero external Nimble packages, zero src/nimfactory/ imports.

import std/[algorithm, json, options, os, sets, strutils, tables]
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

proc ensureWorkSubdir*(ctx: CaseContext; name: string): string =
  result = ctx.workdir / name
  createDir(result)

proc writeProjectFile*(root, relPath, content: string) =
  let full = root / relPath
  let parent = parentDir(full)
  if parent.len > 0:
    createDir(parent)
  writeFile(full, content)

proc copyDirExcluding*(srcDir, dstDir: string; skipNames: openArray[string] = ["inject", ".git"]) =
  var skipSet = initHashSet[string]()
  for s in skipNames:
    skipSet.incl(s)
  createDir(dstDir)
  for kind, path in walkDir(srcDir):
    let name = extractFilename(path)
    if name in skipSet:
      continue
    let dst = dstDir / name
    case kind
    of pcDir, pcLinkToDir:
      copyDirExcluding(path, dst, skipNames)
    of pcFile, pcLinkToFile:
      copyFileWithPermissions(path, dst)

proc snapshotFiles*(root: string; skipDirs: openArray[string] = [".git", "nimcache", "build"]): Table[string, string] =
  result = initTable[string, string]()
  var skipSet = initHashSet[string]()
  for s in skipDirs:
    skipSet.incl(s)
  var stack = @[root]
  while stack.len > 0:
    let cur = stack.pop()
    for kind, path in walkDir(cur):
      let name = extractFilename(path)
      if kind in {pcDir, pcLinkToDir}:
        if name notin skipSet:
          stack.add(path)
      elif kind in {pcFile, pcLinkToFile}:
        let rel = relativePath(path, root)
        result[rel] = readFile(path)

proc snapshotsMatch*(a, b: Table[string, string]): bool =
  if a.len != b.len:
    return false
  for k, v in a.pairs:
    if not b.hasKey(k) or b[k] != v:
      return false
  true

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

proc compileAndRunRepoNimTest*(
    ctx: CaseContext;
    relNimPath: string;
    binName: string;
    timeoutS: float64 = 60.0;
): tuple[compiled: bool, compRes: CliResult, runRes: CliResult] =
  let nimExe = findExe("nim")
  if nimExe.len == 0:
    return (false, CliResult(returncode: -1, stderrRaw: "nim not found"), CliResult())
  let ncDir = ctx.workdir / ("nc_" & binName)
  let outBin = ctx.workdir / binName
  createDir(ncDir)
  var env = initTable[string, string]()
  env["TMPDIR"] = ctx.workdir
  let compRes = runCli(
    args = [
      "c",
      "--hints:off",
      "--warnings:off",
      "--threads:on",
      "--nimcache:" & ncDir,
      "-o:" & outBin,
      relNimPath,
    ],
    cwd = some(ctx.repoRoot),
    env = env,
    timeoutS = timeoutS,
    binary = some(nimExe),
  )
  if compRes.returncode != 0:
    return (false, compRes, CliResult())
  let runRes = runCli(
    args = [],
    cwd = some(ctx.repoRoot),
    env = env,
    timeoutS = timeoutS,
    binary = some(outBin),
  )
  (true, compRes, runRes)

proc safeGetSnapshot*(sess: StudioSession): tuple[ok: bool, snap: StudioSnapshot, err: string, crashed: bool] =
  try:
    let s = sess.getSnapshot()
    (true, s, "", false)
  except StudioCrashError as exc:
    (false, StudioSnapshot(), exc.msg, true)
  except CatchableError as exc:
    (false, StudioSnapshot(), exc.msg, false)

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
): tuple[ok: bool, data: JsonNode, err: string, crashed: bool] =
  try:
    let d = sess.waitCommandDone(commandId, timeoutS = timeoutS)
    (true, d, "", false)
  except StudioCrashError as exc:
    (false, newJObject(), exc.msg, true)
  except CatchableError as exc:
    (false, newJObject(), exc.msg, false)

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

proc isHex64*(s: string): bool =
  if s.len != 64:
    return false
  for ch in s:
    if ch notin {'0'..'9', 'a'..'f', 'A'..'F'}:
      return false
  true
