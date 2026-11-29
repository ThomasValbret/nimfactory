## Opaque-box CLI driver for nimfactory / nimfactory_cli.

import std/[json, monotimes, options, os, osproc, posix, strtabs, strutils, tables, times]
import ./budget_guard
import ./telemetry

type
  BinaryMissingError* = object of IOError

  CliResult* = object
    argv*: seq[string]
    returncode*: int
    stdoutRaw*: string
    stderrRaw*: string
    ndjsonRecords*: seq[JsonNode]
    stdoutParseErrors*: seq[string]
    lastJson*: Option[JsonNode]
    durationMs*: int64
    crashed*: bool
    signalNum*: Option[int]
    interrupted*: bool
    timedOut*: bool
    exitKind*: string

  CliDriver* = ref object
    repoRoot*: string
    binary*: Option[string]

proc isExecutableFile*(path: string): bool =
  try:
    fileExists(path) and posix.access(path.cstring, X_OK) == 0
  except OSError:
    false

proc resolveCliBinary*(repoRoot: string; strict: bool = false): Option[string] =
  let envBin = getEnv("NIMFACTORY_CLI_BIN", "").strip()
  if envBin.len > 0:
    if isExecutableFile(envBin):
      return some(envBin)
    if strict:
      raise newException(BinaryMissingError, "NIMFACTORY_CLI_BIN is not an executable file: " & envBin)
    return none(string)

  let relCandidates = @[
    repoRoot / "build" / "nimfactory_cli",
    repoRoot / "build" / "nimfactory",
    repoRoot / "bin" / "nimfactory_cli",
    repoRoot / "bin" / "nimfactory",
  ]
  for candidate in relCandidates:
    if isExecutableFile(candidate):
      return some(candidate)

  for name in ["nimfactory_cli", "nimfactory"]:
    let found = findExe(name)
    if found.len > 0 and isExecutableFile(found):
      return some(found)

  if strict:
    raise newException(BinaryMissingError, "nimfactory_cli / nimfactory binary not found")
  none(string)

proc parseNdjsonLines*(stdout: string): tuple[records: seq[JsonNode], errors: seq[string]] =
  var records: seq[JsonNode] = @[]
  var errors: seq[string] = @[]
  let lines = stdout.splitLines()
  for idx, line in lines:
    let stripped = line.strip()
    if stripped.len == 0:
      continue
    try:
      let node = parseJson(stripped)
      if node.kind != JObject:
        errors.add("line " & $(idx + 1) & ": expected JSON object, got " & $node.kind)
        continue
      records.add(node)
    except CatchableError as exc:
      errors.add("line " & $(idx + 1) & ": invalid JSON: " & exc.msg)
  (records, errors)

proc classifyExit*(
    returncode: int;
    timedOut: bool = false;
): tuple[exitKind: string, crashed: bool, signalNum: Option[int], interrupted: bool] =
  if timedOut:
    return ("timeout", false, none(int), false)

  let interrupted = returncode in [5, 130]
  let crashed = (returncode < 0) or (returncode >= 128 and returncode != 130)
  let signalNum =
    if returncode < 0:
      some(-returncode)
    elif returncode >= 128:
      some(returncode - 128)
    else:
      none(int)

  let exitKind =
    if returncode == 0: "ok"
    elif returncode == 2: "invalid"
    elif returncode == 3: "blocked"
    elif returncode == 4: "failed"
    elif interrupted: "interrupted"
    elif crashed: "crash"
    else: "unknown"

  (exitKind, crashed, signalNum, interrupted)

proc setNonBlocking*(fd: cint) =
  let flags = posix.fcntl(fd, F_GETFL, 0)
  if flags >= 0:
    discard posix.fcntl(fd, F_SETFL, flags or O_NONBLOCK)

proc drainNonBlocking*(fd: cint; buf: var string): bool =
  ## Read all available bytes without blocking. Returns true on EOF/error.
  var tmp: array[4096, char]
  while true:
    let n = posix.read(fd, addr tmp[0], tmp.len)
    if n > 0:
      let prevLen = buf.len
      buf.setLen(prevLen + n)
      copyMem(addr buf[prevLen], addr tmp[0], n)
    elif n == 0:
      return true
    else:
      let err = errno
      if err == EAGAIN or err == EWOULDBLOCK:
        return false
      elif err == EINTR:
        continue
      else:
        return true

proc redirectFdToDevNull(targetFd: cint) =
  let nullFd = posix.open("/dev/null", O_RDONLY)
  if nullFd >= 0:
    discard posix.dup2(nullFd, targetFd)
    discard posix.close(nullFd)

proc runCli*(
    args: openArray[string];
    cwd: Option[string] = none(string);
    env: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 60.0;
    binary: Option[string] = none(string);
    repoRoot: Option[string] = none(string);
    extraSecrets: openArray[string] = [];
): CliResult =
  var binPath: string
  if binary.isSome:
    binPath = binary.get()
  else:
    let root = if repoRoot.isSome: repoRoot.get() else: getCurrentDir()
    let resolved = resolveCliBinary(root, strict = true)
    binPath = resolved.get()

  let absBin = absolutePath(binPath)

  var mergedEnv = newStringTable(modeCaseSensitive)
  for k, v in envPairs():
    mergedEnv[k] = v
  if not mergedEnv.hasKey("NIMFACTORY_DISABLE_KEYS_FILE"):
    mergedEnv["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"
  for k, v in env.pairs:
    mergedEnv[k] = v

  var secretList: seq[string] = @[]
  for s in extraSecrets:
    secretList.add(s)
  for envKey in ["OPENAI_API_KEY", "GEMINI_API_KEY", "ANTHROPIC_API_KEY"]:
    let apiKey = mergedEnv.getOrDefault(envKey, "")
    if apiKey.len > 0 and not apiKey.startsWith("sk-mock-") and not apiKey.startsWith("mock-"):
      secretList.add(apiKey)

  let argv = @[absBin] & @args
  var sw = initStopwatch()
  sw.start()

  var opts = {poDaemon}
  if '/' notin absBin:
    opts.incl(poUsePath)

  let origCwd = getCurrentDir()
  var p: Process
  try:
    let workDirStr = if cwd.isSome: cwd.get() else: ""
    p = startProcess(
      absBin,
      workingDir = workDirStr,
      args = args,
      env = mergedEnv,
      options = opts,
    )
  finally:
    if cwd.isSome and getCurrentDir() != origCwd:
      try:
        setCurrentDir(origCwd)
      except OSError:
        discard

  var stdoutRaw = ""
  var stderrRaw = ""
  var timedOut = false
  var rc = -1

  try:
    redirectFdToDevNull(cint(p.inputHandle))
    let outFd = cint(p.outputHandle)
    let errFd = cint(p.errorHandle)
    setNonBlocking(outFd)
    setNonBlocking(errFd)

    let timeoutMs = max(1'i64, int64(timeoutS * 1000.0))
    let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)

    var outEof = false
    var errEof = false
    var reaped = false
    var status: cint = 0

    let pid = Pid(processID(p))
    let parentPgid = posix.getpgrp()
    let childPgid = posix.getpgid(pid)
    let canSignalGroup = (pid > 0) and (pid != parentPgid) and (childPgid <= 0 or childPgid != parentPgid)
    let signalGroupId = if childPgid > 0 and childPgid != parentPgid: childPgid else: pid

    while not (outEof and errEof and reaped):
      let now = getMonoTime()
      if now >= deadline:
        timedOut = true
        if canSignalGroup:
          discard posix.kill(-signalGroupId, SIGKILL)
        if not reaped:
          discard posix.kill(pid, SIGKILL)
          discard posix.waitpid(pid, status, 0)
          reaped = true
        discard drainNonBlocking(outFd, stdoutRaw)
        discard drainNonBlocking(errFd, stderrRaw)
        rc = -1
        break

      var fds: array[2, TPollfd]
      var nfds: Tnfds = 0
      if not outEof:
        fds[int(nfds)] = TPollfd(fd: outFd, events: POLLIN, revents: 0)
        inc nfds
      if not errEof:
        fds[int(nfds)] = TPollfd(fd: errFd, events: POLLIN, revents: 0)
        inc nfds

      let remMs = inMilliseconds(deadline - now)
      if nfds > 0:
        let sliceMs = cint(min(20'i64, max(1'i64, remMs)))
        discard posix.poll(addr fds[0], nfds, sliceMs)
      else:
        sleep(int(min(5'i64, max(1'i64, remMs))))

      if not outEof:
        outEof = drainNonBlocking(outFd, stdoutRaw)
      if not errEof:
        errEof = drainNonBlocking(errFd, stderrRaw)

      if not reaped:
        let wp = posix.waitpid(pid, status, WNOHANG)
        if wp == pid:
          reaped = true
          # Drain any final buffered bytes after child exited
          outEof = drainNonBlocking(outFd, stdoutRaw)
          errEof = drainNonBlocking(errFd, stderrRaw)
          if WIFSIGNALED(status):
            rc = 128 + int(WTERMSIG(status))
          else:
            rc = int(WEXITSTATUS(status))
          if outEof and errEof:
            break
  finally:
    p.close()

  let durationMs = sw.stop()
  let stdoutClean = redactSecrets(stdoutRaw, secretList)
  let stderrClean = redactSecrets(stderrRaw, secretList)
  let (records, rawParseErrors) = parseNdjsonLines(stdoutClean)
  var parseErrors: seq[string] = @[]
  for err in rawParseErrors:
    parseErrors.add(redactSecrets(err, secretList))
  let (exitKind, crashed, signalNum, interrupted) = classifyExit(rc, timedOut = timedOut)

  CliResult(
    argv: argv,
    returncode: rc,
    stdoutRaw: stdoutClean,
    stderrRaw: stderrClean,
    ndjsonRecords: records,
    stdoutParseErrors: parseErrors,
    lastJson: if records.len > 0: some(records[^1]) else: none(JsonNode),
    durationMs: durationMs,
    crashed: crashed,
    signalNum: signalNum,
    interrupted: interrupted,
    timedOut: timedOut,
    exitKind: exitKind,
  )

proc initCliDriver*(repoRoot: string; binary: Option[string] = none(string); strict: bool = false): CliDriver =
  let resolved = if binary.isSome: binary else: resolveCliBinary(repoRoot, strict = strict)
  CliDriver(repoRoot: repoRoot, binary: resolved)

proc available*(d: CliDriver): bool =
  d.binary.isSome

proc run*(
    d: CliDriver;
    args: openArray[string];
    cwd: Option[string] = none(string);
    env: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 60.0;
    extraSecrets: openArray[string] = [];
): CliResult =
  if d.binary.isNone:
    raise newException(BinaryMissingError, "nimfactory_cli / nimfactory binary not available")
  runCli(
    args,
    cwd = cwd,
    env = env,
    timeoutS = timeoutS,
    binary = d.binary,
    repoRoot = some(d.repoRoot),
    extraSecrets = extraSecrets,
  )

proc validate*(d: CliDriver; graph: string; timeoutS: float64 = 60.0): CliResult =
  d.run(["validate", "--graph", graph], timeoutS = timeoutS)

proc runGraph*(
    d: CliDriver;
    graph, store, runId: string;
    mode: Option[string] = none(string);
    maxConcurrency: Option[int] = none(int);
    pipeCapacity: Option[int] = none(int);
    pipePolicy: Option[string] = none(string);
    checkpointAfter: Option[int] = none(int);
    deadlineMs: Option[int] = none(int);
    inputPath: Option[string] = none(string);
    timeoutS: float64 = 60.0;
): CliResult =
  var args = @["run", "--graph", graph, "--store", store, "--run-id", runId]
  if mode.isSome: args.add(["--mode", mode.get()])
  if maxConcurrency.isSome: args.add(["--max-concurrency", $maxConcurrency.get()])
  if pipeCapacity.isSome: args.add(["--pipe-capacity", $pipeCapacity.get()])
  if pipePolicy.isSome: args.add(["--pipe-policy", pipePolicy.get()])
  if checkpointAfter.isSome: args.add(["--checkpoint-after", $checkpointAfter.get()])
  if deadlineMs.isSome: args.add(["--deadline-ms", $deadlineMs.get()])
  if inputPath.isSome: args.add(["--input", inputPath.get()])
  d.run(args, timeoutS = timeoutS)

proc resumeGraph*(d: CliDriver; store, runId, graph: string; timeoutS: float64 = 60.0): CliResult =
  d.run(["resume", "--store", store, "--run-id", runId, "--graph", graph], timeoutS = timeoutS)

proc inspectRun*(d: CliDriver; store, runId: string; timeoutS: float64 = 60.0): CliResult =
  d.run(["inspect", "--store", store, "--run-id", runId], timeoutS = timeoutS)

proc events*(d: CliDriver; store, runId: string; timeoutS: float64 = 60.0): CliResult =
  d.run(["events", "--store", store, "--run-id", runId], timeoutS = timeoutS)

proc missionFix*(
    d: CliDriver;
    repo, oracle, route: string;
    symptom: Option[string] = none(string);
    worktree: Option[string] = none(string);
    inject: Option[string] = none(string);
    injectRecovery: Option[string] = none(string);
    localModel: Option[string] = none(string);
    target: Option[string] = none(string);
    diagnosis: Option[string] = none(string);
    constraint: Option[string] = none(string);
    recoveryApi: bool = false;
    timeoutS: float64 = 60.0;
): CliResult =
  var args = @["mission-fix", "--repo", repo, "--oracle", oracle, "--route", route]
  if symptom.isSome: args.add(["--symptom", symptom.get()])
  if worktree.isSome: args.add(["--worktree", worktree.get()])
  if inject.isSome: args.add(["--inject", inject.get()])
  if injectRecovery.isSome: args.add(["--inject-recovery", injectRecovery.get()])
  if localModel.isSome: args.add(["--local-model", localModel.get()])
  if target.isSome: args.add(["--target", target.get()])
  if diagnosis.isSome: args.add(["--diagnosis", diagnosis.get()])
  if constraint.isSome: args.add(["--constraint", constraint.get()])
  if recoveryApi: args.add("--recovery-api")
  d.run(args, timeoutS = timeoutS)

proc project*(
    d: CliDriver;
    subcmd, store: string;
    projectId: Option[string] = none(string);
    cwdPath: Option[string] = none(string);
    objective: Option[string] = none(string);
    refinement: Option[string] = none(string);
    route: Option[string] = none(string);
    inject: Option[string] = none(string);
    injectDir: Option[string] = none(string);
    artifactDir: Option[string] = none(string);
    worktree: Option[string] = none(string);
    commandId: Option[string] = none(string);
    expectedPlanVersion: Option[int] = none(int);
    pauseAfterStep: bool = false;
    maxSteps: Option[int] = none(int);
    execute: bool = false;
    env: Table[string, string] = initTable[string, string]();
    timeoutS: float64 = 60.0;
): CliResult =
  var args = @["project", subcmd, "--store", store]
  if projectId.isSome: args.add(["--project-id", projectId.get()])
  if cwdPath.isSome: args.add(["--cwd", cwdPath.get()])
  if objective.isSome: args.add(["--objective", objective.get()])
  if refinement.isSome: args.add(["--refinement", refinement.get()])
  if route.isSome: args.add(["--route", route.get()])
  if inject.isSome: args.add(["--inject", inject.get()])
  if injectDir.isSome: args.add(["--inject-dir", injectDir.get()])
  if artifactDir.isSome: args.add(["--artifact-dir", artifactDir.get()])
  if worktree.isSome: args.add(["--worktree", worktree.get()])
  if commandId.isSome: args.add(["--command-id", commandId.get()])
  if expectedPlanVersion.isSome: args.add(["--expected-plan-version", $expectedPlanVersion.get()])
  if pauseAfterStep: args.add("--pause-after-step")
  if maxSteps.isSome: args.add(["--max-steps", $maxSteps.get()])
  if execute: args.add("--execute")
  d.run(args, env = env, timeoutS = timeoutS)
