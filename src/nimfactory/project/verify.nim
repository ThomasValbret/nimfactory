## Deterministic project verification driven by declarative nimfactory.recipe/0.2
## and CheckRunnerPort / LocalCheckRunner (language-agnostic, zero domain hardcoding).

import std/[os, osproc, streams, strutils, json, sequtils, strtabs, times, tables, options, tempfiles]
import ../contracts/[ids, checks, ports, command_cases, host_constraints]
import ../artifacts/[sha256, store]
import ../adapters/checks/check_runner
import ./tree_id
import ./recipe

type
  ProjectVerifyResult* = object
    ok*: bool
    kind*: string
    message*: string
    compileExit*: int
    details*: JsonNode
    treeId*: TreeId
    checkResults*: seq[CheckResult]

  LocalizedCompileHit* = object
    hit*: bool
    path*: string
    line*: int
    col*: int
    message*: string
    snippet*: string
    finding*: string          ## language-agnostic diagnostic for repair

var
  gDefaultCheckRunner {.threadvar.}: CheckRunnerPort
  gDefaultArtifactStore {.threadvar.}: ArtifactStore

proc registerDefaultCheckRunner*(r: CheckRunnerPort) =
  gDefaultCheckRunner = r

proc defaultCheckRunner*(): CheckRunnerPort =
  gDefaultCheckRunner

proc registerDefaultArtifactStore*(a: ArtifactStore) =
  gDefaultArtifactStore = a

proc defaultArtifactStore*(): ArtifactStore =
  gDefaultArtifactStore

proc effectiveRunner(runner: CheckRunnerPort): CheckRunnerPort =
  if not runner.isNil: runner else: gDefaultCheckRunner

proc effectiveArtifactStore(store: ArtifactStore): ArtifactStore =
  if not store.isNil: store else: gDefaultArtifactStore

proc nowVerifyMs(): int64 =
  int64(epochTime() * 1000.0)

proc makeLocalObservationRef(obs: JsonNode; artifactStore: ArtifactStore = nil): ArtifactRef =
  let effStore = effectiveArtifactStore(artifactStore)
  if not effStore.isNil:
    return effStore.put($obs, "application/json", "verify").id
  artifactRef("art-sha256-" & sha256Hex($obs))

proc readRunnerObservation(runner: CheckRunnerPort; id: ArtifactRef;
                           artifactStore: ArtifactStore = nil): string =
  let effStore = effectiveArtifactStore(artifactStore)
  if not effStore.isNil:
    try:
      return effStore.read(id)
    except CatchableError:
      discard
  if not runner.isNil:
    try:
      return runner.readObservation(id)
    except CatchableError:
      discard
  ""

proc makeStructuralResult(runner: CheckRunnerPort; cid, rule: string;
                          expectedArts: seq[string]; treeDir: string;
                          tid: TreeId; fallbackOk: bool;
                          fallbackObs: JsonNode;
                          artifactStore: ArtifactStore = nil): CheckResult =
  if not runner.isNil:
    var expect = Expectation(expectedArtifacts: expectedArts)
    if rule.len > 0:
      expect.customRule = rule
    let spec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId(cid),
      kind: ckStructural,
      structuralRule: rule,
      expect: expect,
      mandatory: true,
      timeoutMs: 5_000'i64
    )
    return runner.runCheck(spec, treeDir, tid)
  CheckResult(
    schema: CheckResultSchema,
    checkId: checkId(cid),
    kind: ckStructural,
    status: csExecuted,
    outcome: (if fallbackOk: coPass else: coFail),
    treeRef: tid,
    observation: makeLocalObservationRef(fallbackObs, artifactStore),
    exitCode: (if fallbackOk: 0 else: 1),
    ranAt: nowVerifyMs(),
    diagnostic: (if fallbackOk: "" else: fallbackObs{"reason"}.getStr("structural check failed"))
  )

proc makeCommandResult(runner: CheckRunnerPort; cid: string; cmd: seq[string];
                       expect: Expectation; treeDir: string; tid: TreeId;
                       fallbackExit: int; fallbackStdout: string;
                       fallbackOk: bool; fallbackDiag = "";
                       artifactStore: ArtifactStore = nil): CheckResult =
  if not runner.isNil and cmd.len > 0:
    let spec = CheckSpec(
      schema: CheckSpecSchema,
      checkId: checkId(cid),
      kind: ckCommand,
      cmd: cmd,
      expect: expect,
      mandatory: true,
      timeoutMs: 60_000'i64
    )
    return runner.runCheck(spec, treeDir, tid)
  let obs = %*{
    "kind": "command",
    "check_id": cid,
    "tree_id": $tid,
    "cmd": cmd,
    "exit_code": fallbackExit,
    "stdout": fallbackStdout,
    "ok": fallbackOk
  }
  CheckResult(
    schema: CheckResultSchema,
    checkId: checkId(cid),
    kind: ckCommand,
    status: csExecuted,
    outcome: (if fallbackOk: coPass else: coFail),
    treeRef: tid,
    observation: makeLocalObservationRef(obs, artifactStore),
    exitCode: fallbackExit,
    ranAt: nowVerifyMs(),
    diagnostic: (if fallbackOk: "" else: fallbackDiag)
  )

proc runCmd*(dir, bin: string; args: seq[string]): tuple[exit: int; outp: string] =
  when defined(posix):
    if dir.len > 0:
      let p = startProcess(
        "/bin/sh",
        workingDir = "",
        args = @["-c", "cd \"$1\" && shift && exec \"$@\"", "_", dir, bin] & args,
        options = {poStdErrToStdOut}
      )
      try:
        if not p.inputStream.isNil:
          try: p.inputStream.close()
          except CatchableError: discard
        let outp = p.outputStream.readAll()
        let ec = p.waitForExit()
        return (ec, outp)
      finally:
        p.close()
  let cmdline = quoteShell(bin) & " " & args.mapIt(quoteShell(it)).join(" ")
  let r = execCmdEx(cmdline, workingDir = dir)
  (r.exitCode, r.output)

proc parseIntSafe(s: string; def = 0): int =
  try: parseInt(s)
  except ValueError: def

proc localizeCompileDiagnosis*(
    compileOut, worktree: string; targetRel = ""): LocalizedCompileHit =
  ## Extract first localized error from a compiler transcript.
  ## Accepts common shapes (Nim `file(line, col)`, gcc/clang/rustc/go
  ## `file:line:col:`, Python `File "path", line N`) so repair stays language-agnostic.
  result.hit = false
  result.line = 0
  result.col = 0
  let text = compileOut.replace("\r\n", "\n")
  for line in text.splitLines():
    let t = line.strip()
    if t.len == 0: continue
    # path(line, col) Error: msg
    let paren = t.find('(')
    let parenEnd = if paren >= 0: t.find(')', paren + 1) else: -1
    if paren > 0 and parenEnd > paren:
      let inside = t[paren + 1 ..< parenEnd]
      let comma = inside.find(',')
      var lineNo = 0
      var colNo = 0
      if comma >= 0:
        lineNo = parseIntSafe(inside[0 ..< comma].strip())
        colNo = parseIntSafe(inside[comma + 1 .. ^1].strip())
      else:
        lineNo = parseIntSafe(inside.strip())
      let after = t[parenEnd + 1 .. ^1].strip()
      let errAt = after.find("Error:")
      let errAt2 = after.find("error:")
      let mark = if errAt >= 0: errAt elif errAt2 >= 0: errAt2 else: -1
      if lineNo > 0 and mark >= 0:
        result.hit = true
        result.path = t[0 ..< paren]
        result.line = lineNo
        result.col = colNo
        result.message = after[mark .. ^1].strip()
        for prefix in ["Error:", "error:", "Warning:", "warning:"]:
          if result.message.startsWith(prefix):
            result.message = result.message[prefix.len .. ^1].strip()
            break
        break
    # path:line:col: error: msg  OR  path:line: error: msg
    if not result.hit:
      let c1 = t.find(':')
      if c1 > 0:
        let c2 = t.find(':', c1 + 1)
        if c2 > c1:
          let pathPart = t[0 ..< c1]
          let linePart = t[c1 + 1 ..< c2]
          let lineNo = parseIntSafe(linePart)
          if lineNo > 0 and (pathPart.contains('/') or pathPart.contains('.') or
                             pathPart.contains('\\')):
            var rest = t[c2 + 1 .. ^1]
            var colNo = 0
            let c3 = rest.find(':')
            if c3 > 0 and rest[0 ..< c3].strip().allCharsInSet({'0'..'9'}):
              colNo = parseIntSafe(rest[0 ..< c3].strip())
              rest = rest[c3 + 1 .. ^1].strip()
            let low = rest.toLowerAscii
            if "error" in low or "warning" in low or "undeclared" in low:
              result.hit = true
              result.path = pathPart
              result.line = lineNo
              result.col = colNo
              result.message = rest
              break
    # Python traceback / SyntaxError: File "path", line N
    if not result.hit and t.startsWith("File \""):
      let q2 = t.find('"', 6)
      if q2 > 6:
        let pathPart = t[6 ..< q2]
        let lnIdx = t.find(", line ", q2)
        if lnIdx > 0:
          let lnStr = t[lnIdx + 7 .. ^1].split(',')[0].strip()
          let lineNo = parseIntSafe(lnStr)
          if lineNo > 0:
            result.hit = true
            result.path = pathPart
            result.line = lineNo
            result.col = 0
            result.message = t
            break
  if not result.hit and ("Error:" in text or "error:" in text or "SyntaxError:" in text):
    result.hit = true
    result.message = text.strip()
    result.path = targetRel
  if result.hit and result.line > 0 and worktree.len > 0:
    var absPath = result.path
    if not fileExists(absPath):
      if result.path.len > 0 and fileExists(worktree / result.path):
        absPath = worktree / result.path
      elif targetRel.len > 0 and fileExists(worktree / targetRel):
        absPath = worktree / targetRel
      else:
        let idx = result.path.find("/src/")
        if idx >= 0 and fileExists(worktree / result.path[idx+1 .. ^1]):
          absPath = worktree / result.path[idx+1 .. ^1]
    if fileExists(absPath):
      let lines = readFile(absPath).replace("\r\n", "\n").splitLines()
      let idx = result.line - 1
      if idx >= 0 and idx < lines.len:
        var parts: seq[string] = @[]
        let lo = max(0, idx - 2)
        let hi = min(lines.high, idx + 2)
        for i in lo .. hi:
          let mark = if i == idx: ">>" else: "  "
          parts.add(mark & " " & $(i + 1) & "| " & lines[i])
        result.snippet = parts.join("\n")
  var findingParts: seq[string] = @[]
  findingParts.add("Localized compile diagnosis (language-agnostic).")
  if result.path.len > 0:
    findingParts.add("path=" & result.path & " line=" & $result.line &
                     " col=" & $result.col)
  if result.message.len > 0:
    findingParts.add("message: " & result.message)
  if result.snippet.len > 0:
    findingParts.add("snippet:")
    findingParts.add(result.snippet)
  result.finding = findingParts.join("\n")

proc fileContentFingerprint*(path: string): string =
  ## Cryptographic SHA-256 hex digest of a verified file.
  if not fileExists(path): return ""
  sha256Hex(readFile(path))

proc controlNode*(
    name: string; ok: bool; status, observations: string;
    fingerprints: JsonNode; attempt: JsonNode = nil): JsonNode =
  result = %*{
    "name": name,
    "ok": ok,
    "status": status,           ## passed | failed | absent | unexecuted | stale
    "observations": observations,
    "file_fingerprints": fingerprints,
    "attempt": if attempt.isNil: newJObject() else: attempt
  }

proc normalizeControlNode*(n: JsonNode; fingerprints: JsonNode = nil): JsonNode =
  ## Unify Studio (observation/status) and engine (observations/ok/fingerprints).
  result = if n.isNil: newJObject() else: n.copy()
  let st = result{"status"}.getStr
  if not result.hasKey("ok"):
    result["ok"] = %(st == "passed")
  if not result.hasKey("observations"):
    let obs = result{"observation"}
    if obs != nil and obs.kind == JString:
      result["observations"] = obs
    elif obs != nil:
      result["observations"] = %($obs)
    else:
      result["observations"] = %""
  if not result.hasKey("file_fingerprints"):
    result["file_fingerprints"] =
      if fingerprints.isNil: newJObject() else: fingerprints
  if st in ["not_run", "skipped", "unexecuted"]:
    result["ok"] = %false

proc stdoutRuleFromCriterion*(c: string): tuple[kind, expected, name: string] =
  ## kind: exact | contains | missing_expectation | none
  let cl = c.strip()
  let low = cl.toLowerAscii
  if low.startsWith("stdout_exact:"):
    let exp = cl[cl.find(':')+1 .. ^1].strip()
    if exp.len == 0:
      return ("missing_expectation", "", cl)
    return ("exact", exp, cl)
  if low.startsWith("stdout_contains:"):
    let exp = cl[cl.find(':')+1 .. ^1].strip()
    if exp.len == 0:
      return ("missing_expectation", "", cl)
    return ("contains", exp, cl)
  if low == "stdout_bonjour":
    return ("contains", "bonjour", "stdout_bonjour")
  if low == "run_stdout":
    return ("missing_expectation", "", "run_stdout")
  ("none", "", c)

proc cliCaseFromCriterion*(c: string): tuple[ok: bool; input, expected, name: string] =
  ## `cli_case:INPUT::EXPECTED` — invoke the entry with INPUT as argv[1].
  let cl = c.strip()
  let low = cl.toLowerAscii
  if not low.startsWith("cli_case:"):
    return (false, "", "", c)
  let body = cl[cl.find(':')+1 .. ^1]
  let sep = body.find("::")
  if sep < 0:
    return (false, "", "", c)
  let input = body[0 ..< sep].strip().replace('\\', '/')
  let expected = body[sep+2 .. ^1]
  if input.len == 0 or expected.strip().len == 0:
    return (false, "", "", c)
  (true, input, expected, cl)

proc fileTargetFromCriterion*(c: string): tuple[kind, path, name: string] =
  ## kind: exists | created | none — path is relative when bound to a plan target.
  let cl = c.strip()
  let low = cl.toLowerAscii
  if low.startsWith("file_exists:"):
    return ("exists", cl[cl.find(':')+1 .. ^1].strip().replace('\\', '/'), cl)
  if low.startsWith("file_created:"):
    return ("created", cl[cl.find(':')+1 .. ^1].strip().replace('\\', '/'), cl)
  if low == "file_exists":
    return ("exists", "", "file_exists")
  if low == "file_created":
    return ("created", "", "file_created")
  ("none", "", c)

proc namedFileExistsIdentity*(control: JsonNode): bool =
  ## A named presence proof can cover the legacy bare presence criterion only
  ## when its actual path identity is explicit. Never alias different named files.
  if control.isNil or control.kind != JObject: return false
  let name = control{"name"}.getStr
  let ft = fileTargetFromCriterion(name)
  ft.kind == "exists" and ft.path.len > 0 and
    name == "file_exists:" & ft.path and
    not isUnsafeRelativePath(ft.path) and not pathSkipped(ft.path) and
    control{"expected_path"}.getStr == ft.path and
    control{"observed_path"}.getStr == ft.path

proc extractLikelyFilename*(text: string): string =
  ## Pull a relative file path mentioned in a step title / objective.
  const exts = ["txt", "py", "nim", "c", "h", "cpp", "hpp", "go", "rs",
                "js", "mjs", "ts", "md", "json", "sql", "yml", "yaml",
                "toml", "cfg", "ini", "sh"]
  for raw in text.split({' ', '\t', '\n', '\r', ',', ';', '"', '\'', '`',
                         '(', ')', '[', ']', '{', '}'}):
    var w = raw.strip(chars = {'.', ':', '!', '?'})
    if w.len < 3 or w.startsWith(".") or ".." in w or w.startsWith("/") or
       w.startsWith("\\"):
      continue
    w = w.replace('\\', '/')
    let dot = w.rfind('.')
    if dot <= 0 or dot >= w.high: continue
    let ext = w[dot+1 .. ^1].toLowerAscii
    if ext in exts:
      return w
  ""

proc resolvePathInTree*(worktree, expected: string): string =
  ## Exact relative hit, else first basename match under the examined tree.
  if expected.len == 0 or worktree.len == 0: return ""
  let want = expected.replace('\\', '/')
  if fileExists(worktree / want): return want
  let base = extractFilename(want)
  if base.len == 0: return ""
  for path in walkDirRec(worktree):
    if fileExists(path) and extractFilename(path) == base and not pathSkipped(relativePath(path, worktree)):
      return relativePath(path, worktree).replace('\\', '/')
  ""

proc collectTreeFingerprints(worktree: string; rels: openArray[string] = @[]): JsonNode =
  result = newJObject()
  for rel in rels:
    if rel.len == 0 or pathSkipped(rel): continue
    let absPath = worktree / rel
    if fileExists(absPath):
      result[rel] = %fileContentFingerprint(absPath)
  if result.len == 0:
    let manifest = servedTreeManifest(worktree)
    let fhashes = manifest{"file_hashes"}
    if not fhashes.isNil and fhashes.kind == JObject:
      result = fhashes

proc commandForGenericEntry(entry, buildDir: string): tuple[ok: bool; cmd: seq[string]; err: string] =
  let ext = splitFile(entry).ext.toLowerAscii
  case ext
  of ".py":
    let py = findExe("python3")
    if py.len == 0:
      return (false, @[], "python3 not on PATH")
    (true, @[py, entry], "")
  of ".js", ".mjs":
    let nodeExe = findExe("node")
    if nodeExe.len == 0:
      return (false, @[], "node not on PATH")
    (true, @[nodeExe, entry], "")
  of ".nim":
    let nimExe = findExe("nim")
    if nimExe.len == 0:
      return (false, @[], "nim not on PATH")
    (true, @[nimExe, "c", "-r", "--hints:off", "--warnings:off",
      "--nimcache:" & (buildDir / "nimcache"), "--out:" & (buildDir / "program"), entry], "")
  of ".go":
    let goExe = findExe("go")
    if goExe.len == 0:
      return (false, @[], "go not on PATH")
    (true, @[goExe, "run", entry], "")
  of ".sh":
    let shExe = findExe("sh")
    if shExe.len == 0:
      return (false, @[], "sh not on PATH")
    (true, @[shExe, entry], "")
  else:
    (false, @[], "unsupported entry language for generic run without recipe: " & entry)

proc executeTypedCase(token, worktree: string; tid: TreeId;
                      runner: CheckRunnerPort; artifacts: ArtifactStore):
                      tuple[proof: CheckResult; control: JsonNode] =
  let parsed = parseCommandCase(token)
  var raw = newJObject()
  if not parsed.ok:
    result.proof = CheckResult(schema: CheckResultSchema, checkId: checkId(token),
      kind: ckCommand, status: csNotExecuted, outcome: coFail, treeRef: tid,
      observation: makeLocalObservationRef(%*{"error": parsed.reason}, artifacts),
      exitCode: -1, ranAt: nowVerifyMs(), diagnostic: parsed.reason)
  else:
    var rr = runner
    var st = artifacts
    if rr.isNil:
      if st.isNil: st = newDirectoryArtifactStore(getTempDir() / "nf_verify_check_artifacts")
      rr = newCheckRunner(st)
    result.proof = rr.runCheck(parsed.spec, worktree, tid)
    try:
      raw = parseJson(readRunnerObservation(rr, result.proof.observation, st))
    except CatchableError:
      raw = newJObject()
    # Do not let a projection-only pass stand in for the actual runner receipt.
    var compiledProofOk = true
    var inputProofOk = true
    let inputDir = raw{"input_dir"}.getStr
    if parsed.hasIndependentInputs:
      inputProofOk = inputDir.isAbsolute and
        not isPathInsideOrEqual(canonicalPath(inputDir),canonicalPath(worktree)) and
        raw{"inputs_intact"}.getBool and raw{"inputs"} == caseInputManifest(parsed,inputDir)
      if inputProofOk and parsed.compiler.len == 0:
        inputProofOk = raw{"execution_cmd"} == %materializedCaseArgv(parsed,parsed.spec.cmd,inputDir)
    if parsed.compiler.len > 0:
      let build = raw{"compile"}
      let actual = raw{"execution_cmd"}.getElems
      let buildArgs = build{"cmd"}.getElems
      compiledProofOk = build{"spawn_ok"}.getBool and not build{"timed_out"}.getBool and
        build{"exit_code"}.getInt(-1) == 0 and build{"tree_id_after"}.getStr == $tid and
        raw{"binary_sha256"}.getStr.len == 64 and actual.len > 0 and buildArgs.len > 0
      if compiledProofOk:
        let binary = actual[0].getStr
        let compiler = buildArgs[0].getStr
        let expected = compiledCaseCommands(parsed, compiler, parentDir(binary))
        compiledProofOk = binary.isAbsolute and compiler.isAbsolute and
          not isPathInsideOrEqual(canonicalPath(binary), canonicalPath(worktree)) and
          extractFilename(compiler) == parsed.compiler and
          raw{"execution_cmd"} == %materializedCaseArgv(parsed,expected.run,inputDir) and build{"cmd"} == %expected.build
    if result.proof.status == csExecuted and result.proof.outcome == coPass:
      if not compiledProofOk or not inputProofOk or result.proof.checkId != parsed.spec.checkId or result.proof.treeRef != tid or
         raw{"tree_id"}.getStr != $tid or raw{"cmd"} != %parsed.spec.cmd or
         not raw{"spawn_ok"}.getBool or raw{"timed_out"}.getBool or
         not raw.hasKey("stdout") or not raw.hasKey("stderr") or
         raw{"exit_code"}.getInt(-1) != parsed.spec.expect.exitCode or
         raw{"tree_id_after"}.getStr != $tid:
        result.proof.status = csFailed
        result.proof.outcome = coFail
        result.proof.diagnostic = "command_case raw observation does not match admitted execution"
  let passed = result.proof.status == csExecuted and result.proof.outcome == coPass
  let status = if passed: "passed"
               elif result.proof.status == csNotExecuted: "unexecuted"
               else: "failed"
  result.control = controlNode(token, passed, status,
    (if passed: "command_case executed with expected result" else: result.proof.diagnostic),
    collectTreeFingerprints(worktree), %*{"kind": "command_case", "examined_tree": worktree})
  result.control["examined_tree"] = %worktree
  result.control["exit"] = %result.proof.exitCode
  result.control["observation_ref"] = %($result.proof.observation)
  if parsed.ok:
    result.control["arguments"] = %parsed.spec.cmd
    result.control["expected_exit"] = %parsed.spec.expect.exitCode
    for key in ["stdout_exact", "stderr_exact", "stdout_json", "stdout_contains", "stderr_contains"]:
      if parsed.payload.hasKey(key): result.control["expected_" & key] = parsed.payload[key]
  if parsed.hasIndependentInputs:
    result.control["inputs"] = if raw.hasKey("inputs"): raw["inputs"] else: newJNull()
    result.control["inputs_intact"] = %raw{"inputs_intact"}.getBool
    result.control["execution_cmd"] = if raw.hasKey("execution_cmd"): raw["execution_cmd"] else: newJArray()
  if parsed.compiler.len > 0:
    let compileInfo = raw{"compile"}
    result.control["compile"] = if compileInfo.isNil: newJNull() else: compileInfo.copy()
    if not compileInfo.isNil and compileInfo.kind == JObject:
      for key in ["stdout", "stderr"]:
        let observed = compileInfo{key}.getStr
        if observed.len > 4096:
          result.control["compile"][key] = %observed[0..<4096]
          result.control["compile"][key & "_truncated"] = %true
    result.control["execution_cmd"] = if raw.hasKey("execution_cmd"): raw["execution_cmd"] else: newJArray()
    result.control["binary_sha256"] = %raw{"binary_sha256"}.getStr
  for key in ["stdout", "stderr"]:
    if raw.hasKey(key):
      let observed = raw[key].getStr
      result.control["observed_" & key] = %(if observed.len <= 4096: observed else: observed[0..<4096])
      if observed.len > 4096: result.control["observed_" & key & "_truncated"] = %true

proc executeHostConstraint(token, worktree: string; tid: TreeId;
                           runner: CheckRunnerPort; artifacts: ArtifactStore):
                           tuple[proof: CheckResult; control: JsonNode] =
  var rr = runner
  var st = artifacts
  if rr.isNil:
    if st.isNil: st = newDirectoryArtifactStore(getTempDir() / "nf_verify_check_artifacts")
    rr = newCheckRunner(st)
  let spec = CheckSpec(schema: CheckSpecSchema, checkId: checkId(token),
    kind: ckStructural, structuralRule: token, expect: Expectation(customRule: token),
    mandatory: true, timeoutMs: 5000'i64)
  result.proof = rr.runCheck(spec, worktree, tid)
  let parsed = parseHostConstraint(token)
  var fp = newJObject()
  if parsed.ok:
    let path = isStrictlyInsideTree(parsed.path, worktree)
    if path.ok and fileExists(path.absPath):
      fp[parsed.path] = %fileContentFingerprint(path.absPath)
  let ok = result.proof.status == csExecuted and result.proof.outcome == coPass
  result.control = controlNode(token, ok, (if ok: "passed" else: "failed"),
    result.proof.diagnostic, fp)
  result.control["observation_ref"] = %($result.proof.observation)
  result.control["examined_tree"] = %worktree

proc verifyGenericProgram*(
    worktree, repoRoot: string; criteria: seq[string];
    expectedPath = ""; runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil): ProjectVerifyResult =
  ## Generic programs without a recipe: file presence, program exit, and stdout/cli rules.
  result.kind = "generic_program"
  result.compileExit = -1
  result.details = newJObject()
  result.details["criteria"] = %criteria
  result.details["examined_tree"] = %worktree
  let tid = treeIdForDir(worktree)
  result.treeId = tid
  let effRunner = effectiveRunner(runner)
  let effStore = effectiveArtifactStore(artifactStore)
  var controls = newJArray()
  let attempt = %*{"kind": "generic_program", "worktree": worktree,
                   "examined_tree": worktree}

  proc findEntry(prefer = ""): string =
    if prefer.len > 0:
      let hit = resolvePathInTree(worktree, prefer)
      if hit.len > 0: return hit
    for name in ["hello.py", "main.py", "app.py", "salut.py", "pair_diff.py",
                 "cli.py", "hello.nim", "main.nim", "app.nim",
                 "src/main.py", "src/pair_diff.py", "src/app.nim", "src/index.mjs",
                 "src/cli.py", "main.go", "src/main.c"]:
      let hit = resolvePathInTree(worktree, name)
      if hit.len > 0: return hit
    # Prefer shallow runnable scripts; skip package __init__ and tests.
    var fallback = ""
    for path in walkDirRec(worktree):
      let rel = relativePath(path, worktree).replace('\\', '/')
      if not fileExists(path) or pathSkipped(rel): continue
      let base = splitFile(path).name.toLowerAscii
      let ext = splitFile(path).ext.toLowerAscii
      if ext notin [".py", ".nim", ".mjs", ".js", ".go", ".c"]: continue
      if base in ["__init__", "conftest"] or rel.contains("/tests/") or
         rel.startsWith("tests/"):
        continue
      if base in ["cli", "main", "app", "run"] or '/' notin rel:
        return rel
      if fallback.len == 0:
        fallback = rel
    fallback

  var boundTarget = expectedPath.replace('\\', '/')
  var fileCriteria: seq[tuple[kind, path, name: string]] = @[]
  var wantFile = false
  for c in criteria:
    let ft = fileTargetFromCriterion(c)
    if ft.kind != "none":
      wantFile = true
      if ft notin fileCriteria: fileCriteria.add(ft)
      if ft.path.len > 0 and boundTarget.len == 0:
        boundTarget = ft.path
  if boundTarget.len == 0:
    for c in criteria:
      if isCommandCase(c): continue
      let guess = extractLikelyFilename(c)
      if guess.len > 0:
        boundTarget = guess
        break

  var needStdout = false
  var cliCases: seq[tuple[input, expected, name: string]] = @[]
  var invalidCliCriteria: seq[string] = @[]
  for c in criteria:
    if stdoutRuleFromCriterion(c).kind != "none" or c == "run_stdout":
      needStdout = true
    let cc = cliCaseFromCriterion(c)
    if cc.ok:
      cliCases.add((cc.input, cc.expected, cc.name))
    elif c.strip().toLowerAscii().startsWith("cli_case:"):
      invalidCliCriteria.add(c.strip())
  let needRun = "program_runs" in criteria or needStdout or cliCases.len > 0
  if criteria.len == 0:
    wantFile = true

  proc isWeakVerifyTarget(rel: string): bool =
    ## Package markers / tests are not runnable entrypoints for program_runs.
    let r = rel.replace('\\', '/')
    let base = splitFile(r).name.toLowerAscii
    base in ["__init__", "conftest"] or
      r.contains("/tests/") or r.startsWith("tests/") or
      r.contains("/test/") or r.startsWith("test/")

  let entryPrefer =
    if boundTarget.len > 0 and not isWeakVerifyTarget(boundTarget) and
       splitFile(boundTarget).ext.toLowerAscii in
       [".py", ".nim", ".mjs", ".js", ".go", ".c", ".sh"]:
      boundTarget
    elif needRun:
      "main.py"
    else:
      ""
  let entry = if needRun: findEntry(entryPrefer) else: ""
  let entryAbs = if entry.len > 0: worktree / entry else: ""

  var fp = newJObject()
  proc noteFingerprint(rel: string) =
    if rel.len == 0: return
    let absPath = worktree / rel
    if fileExists(absPath):
      fp[rel] = %fileContentFingerprint(absPath)
  if boundTarget.len > 0:
    let resolved = resolvePathInTree(worktree, boundTarget)
    if resolved.len > 0: noteFingerprint(resolved)
    else: noteFingerprint(boundTarget)
  if entry.len > 0: noteFingerprint(entry)
  if entry.len > 0:
    let siblingDir =
      if '/' in entry or '\\' in entry: parentDir(entryAbs) else: worktree
    if dirExists(siblingDir):
      for path in walkDirRec(siblingDir):
        let rel = relativePath(path, worktree).replace('\\', '/')
        if fileExists(path) and not pathSkipped(rel):
          let ext = splitFile(path).ext.toLowerAscii
          if ext in [".py", ".nim", ".mjs", ".js", ".go", ".c", ".h"]:
            fp[rel] = %fileContentFingerprint(path)

  proc findAnySource(): string =
    ## Presence-only: any non-skipped source file (incl. package __init__).
    for path in walkDirRec(worktree):
      let rel = relativePath(path, worktree).replace('\\', '/')
      if not fileExists(path) or pathSkipped(rel): continue
      let ext = splitFile(path).ext.toLowerAscii
      if ext in [".py", ".nim", ".mjs", ".js", ".go", ".c", ".h", ".md"]:
        return rel
    ""

  if wantFile and fileCriteria.len == 0:
    fileCriteria.add(fileTargetFromCriterion("file_exists"))
  for ft in fileCriteria:
    let fileCritName = ft.name
    let expected = if ft.path.len > 0: ft.path else: boundTarget
    var observed = ""
    var ok = false
    if expected.len > 0:
      # An explicitly named obligation cannot be satisfied by another
      # candidate file or a basename match in a different directory.
      if ft.path.len > 0:
        if not expected.isAbsolute and expected.split('/').allIt(it notin ["", ".", ".."]) and
           not pathSkipped(expected) and fileExists(worktree / expected):
          observed = expected
      else:
        observed = resolvePathInTree(worktree, expected)
      ok = observed.len > 0
    else:
      # Entry script only when execution is also required; bare file_exists
      # on package-init steps must accept any source artifact.
      observed = if needRun: findEntry() else: findAnySource()
      if observed.len == 0 and needRun:
        observed = findAnySource()
      ok = observed.len > 0 and fileExists(worktree / observed)
    # Top-level .py entry must import without ModuleNotFoundError (self-contained
    # or package already present) — catches thin wrappers over missing modules.
    var importDiag = ""
    if ok and observed.len > 0 and '/' notin observed and
       splitFile(observed).ext.toLowerAscii == ".py" and
       not criteria.anyIt(isCommandCase(it)):
      let py = findExe("python3")
      if py.len > 0:
        let probe = runCmd(worktree, py, @[observed])
        let blob = probe.outp
        if "ModuleNotFoundError" in blob or "ImportError" in blob:
          ok = false
          importDiag = "entry import failed: " & blob.strip().splitLines()[^1]
    var other = ""
    if not ok:
      other = if needRun: findEntry() else: findAnySource()
      if other.len == 0: other = findAnySource()
    if observed.len > 0: noteFingerprint(observed)
    var node = controlNode(
      fileCritName, ok, if ok: "passed" else: "failed",
      if ok: "target present: " & observed
      elif importDiag.len > 0: importDiag
      elif expected.len > 0: "expected target missing: " & expected &
           (if other.len > 0: " (found other: " & other & ")" else: "")
      else: (if needRun: "no entry script found" else: "no source file found"),
      fp, attempt)
    node["expected_path"] = %expected
    node["observed_path"] = %observed
    node["examined_tree"] = %worktree
    controls.add(node)
    result.details["expected_path"] = %expected
    result.details["observed_path"] = %observed
    let targetForCheck = if observed.len > 0: observed elif expected.len > 0: expected else: "__missing__"
    result.checkResults.add(makeStructuralResult(
      effRunner, fileCritName, "file_exists:" & targetForCheck,
      @[targetForCheck], worktree, tid, ok,
      %*{"rule": "file_exists:" & targetForCheck, "ok": ok, "observed": observed},
      artifactStore = effStore
    ))

  var exitCode = -1
  var observedOut = ""
  var ran = false
  var cliAllOk = cliCases.len == 0
  if needRun:
    if entry.len == 0 or not fileExists(entryAbs):
      if "program_runs" in criteria or cliCases.len > 0:
        var n = controlNode("program_runs", false, "absent",
          "program_runs absent — no file to execute", fp, attempt)
        n["expected_path"] = %entryPrefer
        n["observed_path"] = %entry
        n["examined_tree"] = %worktree
        controls.add(n)
        result.checkResults.add(makeCommandResult(
          nil, "program_runs", @[], Expectation(hasExitCode: true, exitCode: 0),
          worktree, tid, -1, "", false, "program_runs absent — no file to execute",
          artifactStore = effStore
        ))
      for cc in cliCases:
        var n = controlNode(cc.name, false, "absent",
          "cli_case absent — no program to invoke", fp, attempt)
        n["input"] = %cc.input
        n["arguments"] = %*[entryPrefer, cc.input]
        n["expected"] = %cc.expected
        n["observed"] = %""
        n["examined_tree"] = %worktree
        controls.add(n)
        result.checkResults.add(makeCommandResult(
          nil, cc.name, @[], Expectation(hasExitCode: true, exitCode: 0, customRule: "stdout_exact:" & cc.expected),
          worktree, tid, -1, "", false, "cli_case absent — no program to invoke",
          artifactStore = effStore
        ))
      cliAllOk = false
    else:
      let ext = splitFile(entryAbs).ext
      let rawEntrySrc = readFile(entryAbs)
      let strippedCode = stripCodeComments(rawEntrySrc, ext, stripStrings = false)
      let nonCommentOk = strippedCode.strip().len > 0
      let codeCheckRes = makeStructuralResult(
        effRunner, "non_comment_code:" & entry, "non_comment_code:" & entry,
        @[entry], worktree, tid, nonCommentOk,
        %*{"rule": "non_comment_code:" & entry, "ok": nonCommentOk,
           "reason": (if nonCommentOk: "" else: "comment-only or empty source: " & entry)},
        artifactStore = effStore
      )
      if not nonCommentOk:
        result.checkResults.add(codeCheckRes)
        if "program_runs" in criteria or cliCases.len > 0:
          var n = controlNode("program_runs", false, "failed",
            "comment-only or empty source (Witness T1 blocked): " & entry, fp, attempt)
          n["expected_path"] = %(if entryPrefer.len > 0: entryPrefer else: entry)
          n["observed_path"] = %entry
          n["examined_tree"] = %worktree
          controls.add(n)
          result.checkResults.add(makeCommandResult(
            nil, "program_runs", @[entry], Expectation(hasExitCode: true, exitCode: 0),
            worktree, tid, -1, "", false, "comment-only or empty source: " & entry,
            artifactStore = effStore
          ))
        cliAllOk = false
      else:
        # Legacy compilation must not change the tree being verified.
        let buildDir = if ext.toLowerAscii in [".nim", ".c"]:
                         createTempDir("nf-generic-check-", "")
                       else: ""
        defer:
          if buildDir.len > 0 and dirExists(buildDir): removeDir(buildDir)
        let cmdInfo =
          if ext.toLowerAscii == ".c":
            let ccExe = findExe("gcc")
            let compiler = if ccExe.len > 0: ccExe else: findExe("cc")
            if compiler.len == 0:
              (ok: false, cmd: newSeq[string](), err: "C compiler (gcc/cc) not on PATH")
            else:
              let binPath = buildDir / "program"
              let compRes = runCmd(worktree, compiler, @["-O2", entry, "-o", binPath])
              if compRes.exit != 0:
                result.compileExit = compRes.exit
                result.details["compile_out"] = %compRes.outp
                (ok: false, cmd: newSeq[string](), err: "C compile failed: " & compRes.outp)
              else:
                (ok: true, cmd: @[binPath], err: "")
          else:
            commandForGenericEntry(entry, buildDir)
        if not cmdInfo.ok:
          if "program_runs" in criteria or cliCases.len > 0:
            controls.add(controlNode("program_runs", false, "failed",
              cmdInfo.err, fp, attempt))
            result.checkResults.add(makeCommandResult(
              nil, "program_runs", @[], Expectation(hasExitCode: true, exitCode: 0),
              worktree, tid, 127, "", false, cmdInfo.err,
              artifactStore = effStore
            ))
          cliAllOk = false
        else:
          let workDir = worktree
          let baseCmd = cmdInfo.cmd
          if cliCases.len > 0:
            cliAllOk = true
            var caseNodes = newJArray()
            for cc in cliCases:
              noteFingerprint(cc.input)
              let inputAbs = worktree / cc.input
              let fullArgs = baseCmd & @[cc.input]
              let displayArgs = if baseCmd.len > 1: baseCmd[1 .. ^1] & @[cc.input] else: @[cc.input]
              var got = ""
              var ex = -1
              var ok = false
              var status = "failed"
              var obs = ""
              if not fileExists(inputAbs):
                status = "absent"
                obs = "cli input missing: " & cc.input
                cliAllOk = false
                result.checkResults.add(makeCommandResult(
                  nil, cc.name, fullArgs,
                  Expectation(hasExitCode: true, exitCode: 0, customRule: "stdout_exact:" & cc.expected.strip()),
                  workDir, tid, -1, "", false, obs,
                  artifactStore = effStore
                ))
              else:
                let expRule = Expectation(
                  hasExitCode: true,
                  exitCode: 0,
                  customRule: "stdout_exact:" & cc.expected.strip()
                )
                if not effRunner.isNil:
                  let cr = effRunner.runCheck(CheckSpec(
                    schema: CheckSpecSchema, checkId: checkId(cc.name), kind: ckCommand,
                    cmd: fullArgs, expect: expRule,
                    mandatory: true, timeoutMs: 30_000'i64
                  ), workDir, tid)
                  ex = cr.exitCode
                  try:
                    got = parseJson(readRunnerObservation(effRunner, cr.observation, effStore)){"stdout"}.getStr("").replace("\r\n", "\n").strip()
                  except CatchableError:
                    got = ""
                  ok = cr.status == csExecuted and cr.outcome == coPass
                  result.checkResults.add(cr)
                else:
                  let r = runCmd(workDir, fullArgs[0], fullArgs[1 .. ^1])
                  ex = r.exit
                  got = r.outp.replace("\r\n", "\n").strip()
                  ok = cc.expected.strip().len > 0 and ex == 0 and got == cc.expected.strip()
                  result.checkResults.add(makeCommandResult(
                    nil, cc.name, fullArgs, expRule,
                    workDir, tid, ex, got, ok,
                    "expected=" & cc.expected.strip() & " observed=" & got,
                    artifactStore = effStore
                  ))
                status = if ok: "passed" else: "failed"
                obs = "input=" & cc.input & " argv=" & displayArgs.join(" ") &
                      " expected=" & cc.expected.strip() &
                      " observed=" & got & " exit=" & $ex
                if not ok: cliAllOk = false
              var n = controlNode(cc.name, ok, status, obs, fp, attempt)
              n["input"] = %cc.input
              n["arguments"] = %displayArgs
              n["expected"] = %cc.expected.strip()
              n["observed"] = %got
              n["exit"] = %ex
              n["examined_tree"] = %worktree
              n["expected_path"] = %entry
              n["observed_path"] = %entry
              controls.add(n)
              caseNodes.add(n)
            result.details["cli_cases"] = caseNodes
            ran = true
            if "program_runs" in criteria:
              var n = controlNode(
                "program_runs", cliAllOk,
                if cliAllOk: "passed" else: "failed",
                "cli_cases exit/stdout aggregate ok=" & $cliAllOk,
                fp, attempt)
              n["expected_path"] = %entry
              n["observed_path"] = %entry
              n["examined_tree"] = %worktree
              controls.add(n)
              result.checkResults.add(makeCommandResult(
                nil, "program_runs", baseCmd,
                Expectation(hasExitCode: true, exitCode: 0),
                workDir, tid, (if cliAllOk: 0 else: 1), "", cliAllOk,
                "cli_cases aggregate ok=" & $cliAllOk,
                artifactStore = effStore
              ))
          if needStdout or ("program_runs" in criteria and cliCases.len == 0):
            var errOut = ""
            if not effRunner.isNil:
              let cr = effRunner.runCheck(CheckSpec(
                schema: CheckSpecSchema, checkId: checkId("program_runs"), kind: ckCommand,
                cmd: baseCmd,
                expect: Expectation(hasExitCode: true, exitCode: 0),
                mandatory: true, timeoutMs: 30_000'i64
              ), workDir, tid)
              exitCode = cr.exitCode
              try:
                let obsJson = parseJson(readRunnerObservation(effRunner, cr.observation, effStore))
                observedOut = obsJson{"stdout"}.getStr("").replace("\r\n", "\n")
                errOut = obsJson{"stderr"}.getStr("")
              except CatchableError:
                observedOut = ""
              ran = true
              if "program_runs" in criteria and cliCases.len == 0:
                result.checkResults.add(cr)
            else:
              let r = runCmd(workDir, baseCmd[0], if baseCmd.len > 1: baseCmd[1 .. ^1] else: @[])
              exitCode = r.exit
              observedOut = r.outp.replace("\r\n", "\n")
              ran = true
              if "program_runs" in criteria and cliCases.len == 0:
                result.checkResults.add(makeCommandResult(
                  nil, "program_runs", baseCmd,
                  Expectation(hasExitCode: true, exitCode: 0),
                  workDir, tid, exitCode, observedOut, exitCode == 0,
                  "exit=" & $exitCode,
                  artifactStore = effStore
                ))
            if exitCode != 0:
              result.compileExit = exitCode
              let comb = (observedOut & "\n" & errOut).strip()
              if comb.len > 0:
                result.details["compile_out"] = %comb
            result.details["stdout"] = %observedOut
            result.details["exit"] = %exitCode
            if "program_runs" in criteria and cliCases.len == 0:
              let ok = exitCode == 0
              var n = controlNode(
                "program_runs", ok, if ok: "passed" else: "failed",
                "exit=" & $exitCode & " stdout=" & observedOut.strip(),
                fp, attempt)
              n["expected_path"] = %(if entryPrefer.len > 0: entryPrefer else: entry)
              n["observed_path"] = %entry
              n["examined_tree"] = %worktree
              n["arguments"] = %(if baseCmd.len > 1: baseCmd[1 .. ^1] else: @[entry])
              controls.add(n)

  for badCli in invalidCliCriteria:
    let diag = "cli_case missing concrete expectation: " & badCli
    var n = controlNode(badCli, false, "failed", diag, fp, attempt)
    n["examined_tree"] = %worktree
    controls.add(n)
    result.checkResults.add(CheckResult(
      schema: CheckResultSchema,
      checkId: checkId(badCli),
      kind: ckCommand,
      status: csFailed,
      outcome: coFail,
      treeRef: tid,
      observation: makeLocalObservationRef(%*{"criterion": badCli, "error": diag}, effStore),
      exitCode: -1,
      ranAt: nowVerifyMs(),
      diagnostic: diag
    ))

  for c in criteria:
    let rule = stdoutRuleFromCriterion(c)
    if rule.kind == "none": continue
    var ok = false
    var status = "failed"
    var obs = ""
    let expected = rule.expected
    if rule.kind == "missing_expectation":
      ok = false
      status = "failed"
      obs = "missing concrete Expectation for " & rule.name &
            " (non-empty stdout is never proof without Expectation)"
      result.checkResults.add(CheckResult(
        schema: CheckResultSchema,
        checkId: checkId(rule.name),
        kind: ckCommand,
        status: csFailed,
        outcome: coFail,
        treeRef: tid,
        observation: makeLocalObservationRef(%*{"criterion": rule.name, "error": obs}, effStore),
        exitCode: exitCode,
        ranAt: nowVerifyMs(),
        diagnostic: obs
      ))
    elif not ran:
      status = "absent"
      obs = "stdout not observed — program did not run"
      result.checkResults.add(CheckResult(
        schema: CheckResultSchema,
        checkId: checkId(rule.name),
        kind: ckCommand,
        status: csFailed,
        outcome: coFail,
        treeRef: tid,
        observation: makeLocalObservationRef(%*{"criterion": rule.name, "error": obs}, effStore),
        exitCode: exitCode,
        ranAt: nowVerifyMs(),
        diagnostic: obs
      ))
    else:
      let got = observedOut.strip()
      let cmp =
        if rule.kind == "exact":
          if exitCode == 0 and got == expected: "exact_match" else: "exact_mismatch"
        else:
          if expected.len == 0: "missing_expectation"
          elif exitCode == 0 and expected.toLowerAscii in got.toLowerAscii: "contains_match"
          else: "contains_mismatch"
      ok = cmp in ["exact_match", "contains_match"]
      status = if ok: "passed" else: "failed"
      obs = "rule=" & rule.kind & " expected=" & expected &
            " observed=" & got & " comparison=" & cmp
      if exitCode != 0 and rule.kind != "none":
        obs = obs & " exit=" & $exitCode
      let customStr =
        if rule.kind == "exact": "stdout_exact:" & expected
        else: "stdout_contains_ci:" & expected
      result.checkResults.add(makeCommandResult(
        nil, rule.name, @[entry],
        Expectation(hasExitCode: true, exitCode: 0, customRule: customStr),
        worktree, tid, exitCode, observedOut, ok, obs,
        artifactStore = effStore
      ))
    var node = controlNode(rule.name, ok, status, obs, fp, attempt)
    node["expected"] = %expected
    node["observed"] = %observedOut.strip()
    node["comparison_rule"] = %rule.kind
    node["expected_path"] = %(if entryPrefer.len > 0: entryPrefer else: entry)
    node["observed_path"] = %entry
    node["examined_tree"] = %worktree
    controls.add(node)

  for token in criteria:
    if isCommandCase(token):
      let execution = executeTypedCase(token, worktree, tid, effRunner, effStore)
      result.checkResults.add(execution.proof)
      controls.add(execution.control)
    elif isHostConstraint(token):
      let execution = executeHostConstraint(token, worktree, tid, effRunner, effStore)
      result.checkResults.add(execution.proof)
      controls.add(execution.control)

  for c in criteria:
    var found = false
    let ft = fileTargetFromCriterion(c)
    let cc = cliCaseFromCriterion(c)
    for n in controls:
      let nm = n{"name"}.getStr
      if nm == c: found = true
      if ft.kind != "none" and nm == ft.name:
        found = true
      if stdoutRuleFromCriterion(c).name == nm: found = true
      if cc.ok and nm == cc.name: found = true
      if c == "cli_cases" and nm.startsWith("cli_case:"): found = true
    if not found:
      controls.add(controlNode(c, false, "unexecuted",
        "control " & c & " requested but not executed", newJObject(), attempt))

  result.details["controls"] = controls
  var allOk = controls.len > 0
  var messages: seq[string] = @[]
  for n in controls:
    if not n{"ok"}.getBool:
      allOk = false
      messages.add(n{"name"}.getStr & ":" & n{"observations"}.getStr)
  for cr in result.checkResults:
    if cr.status != csExecuted or cr.outcome != coPass:
      allOk = false
      if cr.diagnostic.len > 0: messages.add($cr.checkId & ":" & cr.diagnostic)
  result.ok = allOk
  result.message =
    if result.ok and controls.len > 0: controls[^1]{"observations"}.getStr
    elif messages.len > 0: messages.join(" | ")
    else: "no generic controls executed"

proc verifyStepCriteriaUnchecked(
    loaded: LoadedRecipe; worktree, repoRoot: string;
    criteria: seq[string]; finalStep = false;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil;
    preferredTarget = ""): ProjectVerifyResult =
  ## Declarative nimfactory.recipe/0.2 verification via CheckRunnerPort / LocalCheckRunner.
  ## Fails closed on malformed recipe.json; falls back to generic verification when no recipe exists.
  if loaded.error.len > 0:
    result.ok = false
    result.kind = "recipe_error"
    result.compileExit = -1
    result.message = "invalid recipe.json: " & loaded.error
    result.treeId = treeIdForDir(worktree)
    result.details = %*{
      "error": loaded.error,
      "recipe_path": loaded.path,
      "criteria": criteria
    }
    return

  if not loaded.found:
    var expectedPath = ""
    for c in criteria:
      let ft = fileTargetFromCriterion(c)
      if ft.kind != "none" and ft.path.len > 0:
        expectedPath = ft.path
        break
    if expectedPath.len == 0 and preferredTarget.len > 0:
      let pref = preferredTarget.replace('\\', '/')
      let base = splitFile(pref).name.toLowerAscii
      let weak = base in ["__init__", "conftest"] or
        pref.contains("/tests/") or pref.startsWith("tests/")
      # Presence-only may still bind a package marker; runnable checks must not.
      let needsRun = criteria.anyIt(
        it == "program_runs" or it.startsWith("stdout_") or it.startsWith("cli_case:"))
      if not needsRun or not weak:
        expectedPath = pref
    return verifyGenericProgram(
      worktree, repoRoot,
      if criteria.len > 0: criteria else: @["file_exists", "program_runs"],
      expectedPath = expectedPath,
      runner = runner,
      artifactStore = artifactStore
    )

  let recipe = loaded.recipe
  result.kind = $recipe.recipeId
  result.compileExit = -1
  result.details = newJObject()
  result.details["recipe_id"] = %($recipe.recipeId)
  result.details["language"] = %recipe.detect.language
  result.details["criteria"] = %criteria
  result.details["examined_tree"] = %worktree
  let tid = treeIdForDir(worktree)
  result.treeId = tid

  let effStore = effectiveArtifactStore(artifactStore)
  let rawRunner = effectiveRunner(runner)
  var ownStore: ArtifactStore = nil
  var runRunner: CheckRunnerPort = rawRunner
  let envPairs = recipeEnvPairs(recipe)
  let baseDir = if repoRoot.strip().len > 0: absolutePath(repoRoot) else: getCurrentDir()
  if runRunner.isNil:
    let st =
      if not effStore.isNil: effStore
      else:
        ownStore = newDirectoryArtifactStore(getTempDir() / "nf_verify_check_artifacts")
        ownStore
    runRunner = newCheckRunner(st, oracleBaseDir = baseDir, extraEnv = envPairs)
  elif runRunner of LocalCheckRunner:
    runRunner = LocalCheckRunner(runRunner).withEnv(envPairs, oracleBaseDir = baseDir)

  let served = servedTreeManifest(worktree)
  let allTreeFp = collectTreeFingerprints(worktree, recipe.detect.files)
  let attempt = %*{
    "kind": "recipe_v02",
    "recipe_id": $recipe.recipeId,
    "language": recipe.detect.language,
    "worktree": worktree
  }

  var controls = newJArray()
  var executedCheckIds = initTable[string, bool]()
  var executedCheckPassed = initTable[string, bool]()

  proc obsTextFromResult(cr: CheckResult): tuple[stdout, stderr, combined: string] =
    let rawObs = readRunnerObservation(runRunner, cr.observation, effStore)
    if rawObs.len > 0:
      try:
        let j = parseJson(rawObs)
        result.stdout = j{"stdout"}.getStr("")
        result.stderr = j{"stderr"}.getStr("")
        result.combined = (result.stdout & "\n" & result.stderr).strip()
      except CatchableError:
        discard

  proc recordCheckResult(res: var ProjectVerifyResult; spec: CheckSpec; cr: CheckResult;
                         extraCtrlFields: JsonNode = nil) =
    res.checkResults.add(cr)
    let cid = $cr.checkId
    let passed = cr.status == csExecuted and cr.outcome == coPass
    executedCheckIds[cid] = true
    executedCheckPassed[cid] = passed

    let obsTexts = obsTextFromResult(cr)
    if not passed and spec.kind == ckCommand:
      if res.compileExit == -1 or res.compileExit == 0:
        res.compileExit = cr.exitCode
      if obsTexts.combined.len > 0:
        let prev = res.details{"compile_out"}.getStr("")
        res.details["compile_out"] = %(
          if prev.len > 0: prev & "\n" & obsTexts.combined else: obsTexts.combined
        )

    var fp = allTreeFp
    if spec.expect.expectedArtifacts.len > 0:
      fp = collectTreeFingerprints(worktree, spec.expect.expectedArtifacts)
    var obsMsg =
      if cr.diagnostic.len > 0: cr.diagnostic
      elif passed:
        if obsTexts.stdout.strip().len > 0 and spec.kind == ckCommand:
          "exit=" & $cr.exitCode & " stdout=" & obsTexts.stdout.strip()
        else:
          "check passed: " & cid
      else:
        "check failed: " & cid
    var node = controlNode(
      cid, passed,
      if passed: "passed"
      elif cr.status == csNotExecuted: "unexecuted"
      else: "failed",
      obsMsg, fp, attempt
    )
    node["exit"] = %cr.exitCode
    node["examined_tree"] = %worktree
    if spec.kind == ckCommand and obsTexts.stdout.len > 0:
      node["observed"] = %obsTexts.stdout.replace("\r\n", "\n").strip()
    if cid.startsWith("cli_case:"):
      let cc = cliCaseFromCriterion(cid)
      if cc.ok:
        node["input"] = %cc.input
        node["arguments"] = %spec.cmd
        node["expected"] = %cc.expected.strip()
      else:
        if spec.cmd.len >= 2:
          node["input"] = %spec.cmd[^1]
        node["arguments"] = %spec.cmd
        if spec.expect.customRule.startsWith("stdout_exact:"):
          node["expected"] = %spec.expect.customRule["stdout_exact:".len .. ^1].strip()
    if not extraCtrlFields.isNil and extraCtrlFields.kind == JObject:
      for k, v in extraCtrlFields.pairs:
        node[k] = v

    if spec.kind == ckOracle and obsTexts.stdout.strip().len > 0:
      try:
        let oracleJson = parseJson(obsTexts.stdout)
        res.details["oracle"] = oracleJson
        if oracleJson{"served_tree"}.kind == JObject:
          var enrichedServed = served.copy()
          let oracleServed = oracleJson["served_tree"]
          enrichedServed["oracle_hash"] = oracleServed{"hash"}
          if oracleServed{"files"}.kind == JArray and served{"files"}.kind == JArray:
            enrichedServed["files_match"] = %($oracleServed["files"] == $served["files"])
          res.details["served_tree"] = enrichedServed
        if oracleJson{"controls"}.kind == JArray:
          for oc in oracleJson["controls"]:
            if oc.kind != JObject: continue
            let oName = oc{"name"}.getStr("")
            if oName.len == 0: continue
            var dup = false
            for existing in controls:
              if existing{"name"}.getStr("") == oName:
                dup = true
                break
            if not dup:
              controls.add(normalizeControlNode(oc, fp))
      except CatchableError:
        discard

    var alreadyControl = false
    for existing in controls:
      if existing{"name"}.getStr("") == cid:
        alreadyControl = true
        break
    if not alreadyControl:
      controls.add(node)

  # 1. Collect matching CheckSpecs from recipe.checks + mandatory checks when finalStep or criteria empty.
  var byId = initTable[string, CheckSpec]()
  for chk in recipe.checks:
    if isCommandCase($chk.checkId):
      result.ok = false
      result.message = "recipe check_id uses reserved inline command_case prefix"
      result.details["error"] = %result.message
      return
    byId[$chk.checkId] = chk

  var orderedSpecs: seq[CheckSpec] = @[]
  var queuedIds = initTable[string, bool]()
  template enqueueSpec(s: CheckSpec) =
    let sid = $s.checkId
    if sid notin queuedIds:
      queuedIds[sid] = true
      orderedSpecs.add(s)

  for c in criteria:
    if isCommandCase(c): continue
    if c in byId:
      enqueueSpec(byId[c])
    elif c == "cli_cases":
      for chk in recipe.checks:
        if ($chk.checkId).startsWith("cli_case:"):
          enqueueSpec(chk)
    elif c == "build" and "compile" in byId:
      enqueueSpec(byId["compile"])
    elif c == "compile" and "build" in byId:
      enqueueSpec(byId["build"])

  if finalStep or criteria.len == 0:
    for chk in recipe.checks:
      if chk.mandatory:
        enqueueSpec(chk)

  # 2. Implicit build check when requested or needed before running program_runs / cli / stdout checks.
  let hasRunToken = criteria.anyIt(
    it == "program_runs" or it == "run_stdout" or it == "cli_cases" or
    stdoutRuleFromCriterion(it).kind != "none" or cliCaseFromCriterion(it).ok
  )
  let wantsBuild = "build" in criteria or "compile" in criteria or
                   criteria.len == 0 or (hasRunToken and recipe.build.len > 0)
  var buildCheckOpt = none(CheckSpec)
  if wantsBuild and recipe.build.len > 0:
    var hasIdenticalBuildCmd = false
    for s in orderedSpecs:
      if s.kind == ckCommand and ($s.checkId in ["build", "compile"] or s.cmd == recipe.build):
        hasIdenticalBuildCmd = true
        break
    if not hasIdenticalBuildCmd:
      let buildId = if "compile" in criteria: "compile" else: "build"
      buildCheckOpt = recipeBuildCheck(recipe, id = buildId)

  # Execute build/structural checks first; fail fast if compilation/build fails.
  var buildFailed = false
  if buildCheckOpt.isSome:
    let bSpec = buildCheckOpt.get()
    let bRes = runRunner.runCheck(bSpec, worktree, tid)
    recordCheckResult(result, bSpec, bRes)
    if bRes.status != csExecuted or bRes.outcome != coPass:
      buildFailed = true

  if not buildFailed:
    for s in orderedSpecs:
      if s.kind == ckStructural or (s.kind == ckCommand and ($s.checkId in ["build", "compile"] or s.cmd == recipe.build)):
        let cr = runRunner.runCheck(s, worktree, tid)
        recordCheckResult(result, s, cr)
        if ($s.checkId in ["build", "compile"] or s.cmd == recipe.build) and
           (cr.status != csExecuted or cr.outcome != coPass):
          buildFailed = true
          break

  if not buildFailed:
    for s in orderedSpecs:
      if $s.checkId in queuedIds and $s.checkId notin executedCheckIds:
        let cr = runRunner.runCheck(s, worktree, tid)
        recordCheckResult(result, s, cr)

  # 3. Handle generic criteria not already executed as a named recipe.checks entry.
  var cliCases: seq[tuple[input, expected, name: string]] = @[]
  var invalidCli: seq[string] = @[]
  var stdoutRules: seq[tuple[kind, expected, name: string]] = @[]
  var wantProgramRuns = "program_runs" in criteria
  for c in criteria:
    if c in executedCheckIds:
      continue
    let ft = fileTargetFromCriterion(c)
    if ft.kind != "none":
      var target = ft.path
      if target.len == 0:
        for df in recipe.detect.files:
          if fileExists(worktree / df):
            target = df
            break
        if target.len == 0 and recipe.detect.files.len > 0:
          target = recipe.detect.files[0]
      let rule = if target.len > 0: "file_exists:" & target else: "tree_manifest"
      let spec = CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId(c),
        kind: ckStructural,
        structuralRule: rule,
        expect: (if target.len > 0: Expectation(expectedArtifacts: @[target], customRule: rule)
                 else: Expectation(customRule: rule)),
        mandatory: true,
        timeoutMs: 5_000'i64
      )
      let cr = runRunner.runCheck(spec, worktree, tid)
      recordCheckResult(result, spec, cr, %*{
        "expected_path": (if ft.path.len > 0: ft.path else: target),
        "observed_path": (if cr.outcome == coPass: target else: "")
      })
      continue
    if isHostConstraint(c) or c.startsWith("non_empty_file:") or
       c.startsWith("non_comment_code:") or c.startsWith("code_defines:"):
      let spec = CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId(c),
        kind: ckStructural,
        structuralRule: c,
        expect: Expectation(customRule: c),
        mandatory: true,
        timeoutMs: 5_000'i64
      )
      let cr = runRunner.runCheck(spec, worktree, tid)
      recordCheckResult(result, spec, cr)
      continue
    let cc = cliCaseFromCriterion(c)
    if cc.ok:
      cliCases.add((cc.input, cc.expected, cc.name))
    elif c.strip().toLowerAscii().startsWith("cli_case:"):
      invalidCli.add(c.strip())
    let sr = stdoutRuleFromCriterion(c)
    if sr.kind != "none":
      stdoutRules.add(sr)

  for badCli in invalidCli:
    let diag = "cli_case missing concrete expectation: " & badCli
    controls.add(controlNode(badCli, false, "failed", diag, allTreeFp, attempt))
    result.checkResults.add(CheckResult(
      schema: CheckResultSchema,
      checkId: checkId(badCli),
      kind: ckCommand,
      status: csFailed,
      outcome: coFail,
      treeRef: tid,
      observation: makeLocalObservationRef(%*{"criterion": badCli, "error": diag}, effStore),
      exitCode: -1,
      ranAt: nowVerifyMs(),
      diagnostic: diag
    ))

  if not buildFailed and (wantProgramRuns or cliCases.len > 0 or stdoutRules.len > 0):
    var ranRecipeCliCases = false
    var allRecipeCliPass = true
    for cid, passed in executedCheckPassed.pairs:
      if cid.startsWith("cli_case:"):
        ranRecipeCliCases = true
        if not passed:
          allRecipeCliPass = false

    # Witness T1 guard for recipe.run: verify primary source file is non-comment code.
    var primarySrc = ""
    for df in recipe.detect.files:
      let ext = splitFile(df).ext.toLowerAscii
      if ext in [".py", ".nim", ".c", ".cpp", ".go", ".rs", ".js", ".mjs", ".ts"] and
         not df.startsWith("tests/"):
        primarySrc = df
        break
    if primarySrc.len == 0 and recipe.run.len > 0:
      for tok in recipe.run:
        let ext = splitFile(tok).ext.toLowerAscii
        if ext in [".py", ".nim", ".c", ".cpp", ".go", ".rs", ".js", ".mjs", ".ts"] and
           fileExists(worktree / tok):
          primarySrc = tok
          break
    var stubBlocked = false
    if primarySrc.len > 0 and fileExists(worktree / primarySrc):
      let ncSpec = CheckSpec(
        schema: CheckSpecSchema,
        checkId: checkId("non_comment_code:" & primarySrc),
        kind: ckStructural,
        structuralRule: "non_comment_code:" & primarySrc,
        expect: Expectation(customRule: "non_comment_code:" & primarySrc),
        mandatory: true,
        timeoutMs: 5_000'i64
      )
      let ncRes = runRunner.runCheck(ncSpec, worktree, tid)
      if ncRes.outcome != coPass:
        stubBlocked = true
        result.checkResults.add(ncRes)
        controls.add(controlNode("program_runs", false, "failed",
          "comment-only or empty source (Witness T1 blocked): " & primarySrc,
          allTreeFp, attempt))

    if not stubBlocked:
      if ranRecipeCliCases and cliCases.len == 0 and stdoutRules.len == 0:
        if wantProgramRuns and "program_runs" notin executedCheckIds:
          controls.add(controlNode("program_runs", allRecipeCliPass,
            if allRecipeCliPass: "passed" else: "failed",
            "cli_cases exit/stdout aggregate ok=" & $allRecipeCliPass,
            allTreeFp, attempt))
      elif recipe.run.len > 0:
        var allCliPass = true
        if cliCases.len > 0:
          for cc in cliCases:
            let runOpt = recipeRunCheck(
              recipe,
              extraArgs = @[cc.input],
              expect = Expectation(
                hasExitCode: true, exitCode: 0,
                customRule: "stdout_exact:" & cc.expected.strip()
              ),
              id = cc.name
            )
            if runOpt.isSome:
              let sp = runOpt.get()
              let cr = runRunner.runCheck(sp, worktree, tid)
              if cr.status != csExecuted or cr.outcome != coPass:
                allCliPass = false
              recordCheckResult(result, sp, cr, %*{
                "input": cc.input,
                "arguments": sp.cmd,
                "expected": cc.expected.strip()
              })
        var allStdoutPass = true
        if stdoutRules.len > 0:
          for sr in stdoutRules:
            if sr.kind == "missing_expectation":
              allStdoutPass = false
              let diag = "missing concrete Expectation for " & sr.name
              controls.add(controlNode(sr.name, false, "failed", diag, allTreeFp, attempt))
              result.checkResults.add(CheckResult(
                schema: CheckResultSchema,
                checkId: checkId(sr.name),
                kind: ckCommand,
                status: csFailed,
                outcome: coFail,
                treeRef: tid,
                observation: makeLocalObservationRef(%*{"criterion": sr.name, "error": diag}, effStore),
                exitCode: -1,
                ranAt: nowVerifyMs(),
                diagnostic: diag
              ))
            else:
              let customRuleStr =
                if sr.kind == "exact": "stdout_exact:" & sr.expected
                else: "stdout_contains_ci:" & sr.expected
              let srExpect = Expectation(
                hasExitCode: true,
                exitCode: 0,
                customRule: customRuleStr
              )
              let runOpt = recipeRunCheck(recipe, expect = srExpect, id = sr.name)
              if runOpt.isSome:
                let sp = runOpt.get()
                let cr = runRunner.runCheck(sp, worktree, tid)
                if cr.status != csExecuted or cr.outcome != coPass:
                  allStdoutPass = false
                recordCheckResult(result, sp, cr, %*{
                  "expected": sr.expected,
                  "comparison_rule": sr.kind
                })
        if wantProgramRuns and "program_runs" notin executedCheckIds:
          if cliCases.len > 0 or ranRecipeCliCases:
            let aggOk = allCliPass and allRecipeCliPass and allStdoutPass
            controls.add(controlNode("program_runs", aggOk,
              if aggOk: "passed" else: "failed",
              "cli_cases exit/stdout aggregate ok=" & $aggOk,
              allTreeFp, attempt))
          else:
            let runOpt = recipeRunCheck(recipe, expect = Expectation(hasExitCode: true, exitCode: 0), id = "program_runs")
            if runOpt.isSome:
              let sp = runOpt.get()
              let cr = runRunner.runCheck(sp, worktree, tid)
              recordCheckResult(result, sp, cr)
      else:
        let remCrit = criteria.filterIt(it notin executedCheckIds and not isCommandCase(it))
        if remCrit.len > 0:
          let gen = verifyGenericProgram(worktree, repoRoot, remCrit, runner = runRunner, artifactStore = effStore)
          for cr in gen.checkResults:
            result.checkResults.add(cr)
          if gen.details.hasKey("controls") and gen.details["controls"].kind == JArray:
            for gc in gen.details["controls"]:
              controls.add(gc)

  # Typed cases are not implicit recipe runs. Each has its own argv and
  # observation, and must not be executed if an earlier build failed.
  if not buildFailed:
    for token in criteria:
      if isCommandCase(token):
        let execution = executeTypedCase(token, worktree, tid, runRunner, effStore)
        result.checkResults.add(execution.proof)
        controls.add(execution.control)

  # Ensure EVERY requested criterion was executed/covered (never fail open).
  for c in criteria:
    let cTrim = c.strip()
    var found = c in executedCheckIds or cTrim in executedCheckIds
    if not found:
      if cTrim == "build" and "compile" in executedCheckIds:
        found = true
      elif cTrim == "compile" and "build" in executedCheckIds:
        found = true
    if not found:
      let ft = fileTargetFromCriterion(c)
      let cc = cliCaseFromCriterion(c)
      let sr = stdoutRuleFromCriterion(c)
      for n in controls:
        let nm = n{"name"}.getStr("")
        if nm == c or nm == cTrim:
          found = true
          break
        if cTrim == "build" and nm == "compile":
          found = true
          break
        if cTrim == "compile" and nm == "build":
          found = true
          break
        if ft.kind != "none" and nm == ft.name:
          found = true
          break
        if sr.kind != "none" and nm == sr.name:
          found = true
          break
        if cc.ok and nm == cc.name:
          found = true
          break
        if cTrim == "cli_cases" and nm.startsWith("cli_case:"):
          found = true
          break
    if not found:
      controls.add(controlNode(c, false, "unexecuted",
        "control " & c & " requested but not executed", allTreeFp, attempt))

  if not result.details.hasKey("served_tree"):
    result.details["served_tree"] = served
  result.details["controls"] = controls

  var allOk = controls.len > 0 and not buildFailed
  var failMsgs: seq[string] = @[]
  for n in controls:
    if not n{"ok"}.getBool(false):
      allOk = false
      failMsgs.add(n{"name"}.getStr & ": " & n{"observations"}.getStr)
  for cr in result.checkResults:
    if cr.status != csExecuted or cr.outcome != coPass:
      allOk = false
      if cr.diagnostic.len > 0 and cr.diagnostic notin failMsgs:
        failMsgs.add($cr.checkId & ": " & cr.diagnostic)
  if buildFailed and result.compileExit == 0:
    result.compileExit = 1

  result.ok = allOk
  result.message =
    if result.ok:
      if controls.len > 0: controls[^1]{"observations"}.getStr("all recipe checks passed")
      else: "all recipe checks passed"
    elif failMsgs.len > 0:
      failMsgs.join(" | ")
    else:
      "no recipe controls executed"

proc verifyStepCriteria*(
    loaded: LoadedRecipe; worktree, repoRoot: string;
    criteria: seq[string]; finalStep = false;
    runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil;
    preferredTarget = ""): ProjectVerifyResult =
  ## A successful control must remain bound to the exact observed tree.
  ## Keep invalidated receipts for diagnosis, never as active proof.
  let before = treeFingerprint(worktree)
  result = verifyStepCriteriaUnchecked(loaded, worktree, repoRoot, criteria,
    finalStep = finalStep, runner = runner, artifactStore = artifactStore,
    preferredTarget = preferredTarget)
  let after = treeFingerprint(worktree)
  let expectedId = if before.len > 0: "tree-sha256-" & before else: ""
  let stable = before.len > 0 and after == before and $result.treeId == expectedId
  if result.details.isNil or result.details.kind != JObject:
    result.details = newJObject()
  result.details["tree_identity"] = %*{
    "before": before, "after": after, "reported_tree_id": $result.treeId,
    "valid": stable}
  if not stable:
    let previousOk = result.ok
    let previousMessage = result.message
    result.details["observed_verify_ok"] = %previousOk
    result.details["observed_verify_message"] = %previousMessage
    var raw = newJArray()
    for cr in result.checkResults:
      raw.add(checkResultToJson(cr))
    result.details["invalidated_check_results"] = raw
    result.checkResults = @[]
    result.ok = false
    result.message = "verification tree identity changed or unavailable; proofs invalidated"
    if previousMessage.len > 0:
      result.message.add(" | " & previousMessage)

proc verifyForRecipe*(
    loaded: LoadedRecipe; worktree, repoRoot: string;
    finalStep = true; runner: CheckRunnerPort = nil;
    artifactStore: ArtifactStore = nil): ProjectVerifyResult =
  verifyStepCriteria(
    loaded, worktree, repoRoot, @[],
    finalStep = finalStep, runner = runner, artifactStore = artifactStore
  )

proc proofCoversCriteria*(verifyNode: JsonNode; criteria: seq[string]): bool =
  ## Prior accepted verify proof still covers the (possibly revised) criteria.
  if verifyNode.isNil or verifyNode.kind != JObject:
    return false
  if not verifyNode{"ok"}.getBool(false):
    return false
  let directControls = verifyNode{"controls"}
  let detailedControls = verifyNode{"details", "controls"}
  if not directControls.isNil and not detailedControls.isNil and
     directControls != detailedControls:
    return false
  var controls: JsonNode = nil
  if verifyNode.hasKey("controls") and verifyNode["controls"].kind == JArray:
    controls = verifyNode["controls"]
  elif verifyNode.hasKey("details") and verifyNode["details"].kind == JObject and
       verifyNode["details"].hasKey("controls") and
       verifyNode["details"]["controls"].kind == JArray:
    controls = verifyNode["details"]["controls"]
  let checkResults = verifyNode{"check_results"}

  proc checkResultPassed(name: string): bool =
    if checkResults.isNil or checkResults.kind != JArray:
      return false
    for item in checkResults:
      if item.kind != JObject: continue
      let cid = item{"check_id"}.getStr("")
      let matches =
        cid == name or
        (name == "compile" and cid == "build") or
        (name == "build" and cid == "compile")
      if matches and item{"status"}.getStr("") == "executed" and
         item{"outcome"}.getStr("") == "pass":
        return true
    false

  proc controlPassed(name: string): bool =
    if controls.isNil or controls.kind != JArray:
      return false
    for n in controls:
      if n.kind != JObject: continue
      let nm = n{"name"}.getStr("")
      let matches =
        nm == name or
        (name == "file_created" and (nm == "file_exists" or nm.startsWith("file_created:"))) or
        (name == "file_exists" and namedFileExistsIdentity(n)) or
        (name == "cli_cases" and nm.startsWith("cli_case:")) or
        (name == "compile" and nm == "build") or
        (name == "build" and nm == "compile")
      if matches:
        let st = n{"status"}.getStr("")
        if st in ["failed", "failed_legacy", "absent", "unexecuted", "not_run", "skipped", "stale"]:
          return false
        if n{"ok"}.getBool(false) or st in ["passed", "passed_legacy"]:
          return true
    false

  for c in criteria:
    if isCommandCase(c) or isHostConstraint(c):
      if not checkResultPassed(c): return false
      continue
    let ft = fileTargetFromCriterion(c)
    if ft.kind != "none" and ft.path.len > 0:
      # Historical generic receipts could label a proof with the last
      # criterion while examining the first. Require path-level evidence.
      var witnessed = false
      if controls != nil and controls.kind == JArray:
        for n in controls:
          if n{"name"}.getStr == ft.name and n{"ok"}.getBool and
             n{"expected_path"}.getStr == ft.path and n{"observed_path"}.getStr == ft.path:
            witnessed = true
      if not witnessed: return false
    elif not checkResultPassed(c) and not controlPassed(c):
      return false
  true

const SemanticCodeExts = [
  ".py", ".nim", ".c", ".h", ".cc", ".cpp", ".hpp", ".go", ".rs",
  ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".java", ".cs",
  ".swift", ".kt", ".sh", ".bash", ".rb"
]

proc normalizeSemanticCode(src, ext: string): string =
  let stripped = stripCodeComments(src, ext, stripStrings = false).replace("\r\n", "\n")
  var linesOut: seq[string] = @[]
  for rawLine in stripped.split('\n'):
    let rtrimmed = rawLine.strip(leading = false, trailing = true)
    if rtrimmed.strip().len > 0:
      linesOut.add(rtrimmed)
  linesOut.join("\n")

proc hasNonCommentDiff*(
    sourceRoot, worktree: string;
    changedFiles: seq[string];
    fallbackTarget: string = "";
): tuple[hasChange: bool; checkedFiles: seq[string]; reason: string] =
  let files =
    if changedFiles.len > 0: changedFiles
    elif fallbackTarget.len > 0: @[fallbackTarget]
    else: @[]
  if files.len == 0:
    return (true, @[], "")
  for rel in files:
    let beforePath = sourceRoot / rel
    let afterPath = worktree / rel
    let ext = splitFile(rel).ext.toLowerAscii()
    if not fileExists(beforePath):
      if not fileExists(afterPath):
        continue
      let afterRaw = readFile(afterPath)
      if ext in SemanticCodeExts:
        if normalizeSemanticCode(afterRaw, ext).len > 0:
          return (true, files, "")
      else:
        if afterRaw.strip().len > 0:
          return (true, files, "")
    else:
      if not fileExists(afterPath):
        return (true, files, "")
      let beforeRaw = readFile(beforePath)
      let afterRaw = readFile(afterPath)
      if ext in SemanticCodeExts:
        if normalizeSemanticCode(beforeRaw, ext) != normalizeSemanticCode(afterRaw, ext):
          return (true, files, "")
      else:
        if beforeRaw.replace("\r\n", "\n").strip() != afterRaw.replace("\r\n", "\n").strip():
          return (true, files, "")
  (
    false,
    files,
    "comment-only or whitespace-only diff has no executable code change (Witness T1 blocked): " &
      files.join(", "),
  )

proc enforceNonCommentDiff*(
    v: var ProjectVerifyResult;
    sourceRoot, worktree: string;
    changedFiles: seq[string];
    fallbackTarget: string = "";
    artifactStore: ArtifactStore = nil;
) =
  if not v.ok:
    return
  let sem = hasNonCommentDiff(sourceRoot, worktree, changedFiles, fallbackTarget)
  if sem.hasChange:
    return
  v.ok = false
  v.message = sem.reason
  if ($v.treeId).len == 0:
    v.treeId = treeIdForDir(worktree)
  let obsRef = makeLocalObservationRef(
    %*{"rule": "non_comment_diff", "files": sem.checkedFiles, "reason": sem.reason},
    artifactStore,
  )
  v.checkResults.add(CheckResult(
    schema: CheckResultSchema,
    checkId: checkId("non_comment_diff"),
    kind: ckStructural,
    status: csExecuted,
    outcome: coFail,
    treeRef: v.treeId,
    observation: obsRef,
    exitCode: 1,
    ranAt: nowVerifyMs(),
    diagnostic: sem.reason,
  ))
  if v.details.isNil or v.details.kind != JObject:
    v.details = newJObject()
  if not v.details.hasKey("controls") or v.details["controls"].kind != JArray:
    v.details["controls"] = newJArray()
  v.details["controls"].add(
    controlNode("non_comment_diff", false, "failed", sem.reason, newJObject(), %*{"kind": "non_comment_diff"})
  )

proc verifyToJson*(v: ProjectVerifyResult): JsonNode =
  var checkResultsArr = newJArray()
  for cr in v.checkResults:
    checkResultsArr.add(checkResultToJson(cr))
  result = %*{
    "ok": v.ok,
    "kind": v.kind,
    "message": v.message,
    "compile_exit": v.compileExit,
    "tree_id": $v.treeId,
    "check_results": checkResultsArr,
    "details": if v.details.isNil: newJObject() else: v.details
  }
  if not v.details.isNil:
    if v.details{"controls"} != nil:
      result["controls"] = v.details["controls"]
    if v.details{"served_tree"} != nil:
      result["served_tree"] = v.details["served_tree"]
