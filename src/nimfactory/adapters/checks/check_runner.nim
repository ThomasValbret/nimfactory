## Local CheckRunner adapter implementing CheckRunnerPort.
## Supports ckCommand, ckStructural, and out-of-tree ckOracle with
## canonical realpath containment checks, deadlock-free stdout/stderr capture,
## strict Expectation evaluation, and raw ArtifactStore observations.

import std/[os, osproc, streams, strutils, strtabs, tables, locks, json, times, tempfiles]
when defined(posix):
  import std/posix
import ../../contracts/[ids, errors, checks, ports, command_cases, host_constraints]
import ../../contracts/canonical as caseCanonical
import ../../project/tree_id

var spawnLock: Lock
initLock(spawnLock)

# Cached unshare -n probe. Must only be read/written while spawnLock is held:
# execCmdEx races with concurrent startProcess/close on FD tables (E2E-T1-FA2-006 /
# multithreadedConcurrentRunCheckStress flake: exit 120, empty stdout, EBADF).
var unshareNetProbed = false
var unshareNetCached = false

type
  LocalCheckRunner* = ref object of CheckRunnerPort
    artifacts*: ArtifactStore
    defaultTimeoutMs*: int64
    oracleBaseDir*: string
    extraEnv*: seq[(string, string)]

  ProcessCaptureResult* = object
    spawnOk*: bool
    exitCode*: int
    stdoutText*: string
    stderrText*: string
    errorMsg*: string
    timedOut*: bool

proc newCheckRunner*(artifacts: ArtifactStore;
                     defaultTimeoutMs = 60_000'i64;
                     oracleBaseDir = "";
                     extraEnv: openArray[(string, string)] = @[]): LocalCheckRunner =
  if artifacts.isNil:
    raise newFactoryError(fecMissingRequiredInput,
      "LocalCheckRunner requires non-nil ArtifactStore", phase = "checks")
  LocalCheckRunner(
    artifacts: artifacts,
    defaultTimeoutMs: (if defaultTimeoutMs > 0: defaultTimeoutMs else: 60_000'i64),
    oracleBaseDir: oracleBaseDir,
    extraEnv: @extraEnv
  )

proc withEnv*(r: LocalCheckRunner; extraEnv: openArray[(string, string)];
              oracleBaseDir = ""): LocalCheckRunner =
  if r.isNil:
    raise newFactoryError(fecMissingRequiredInput,
      "LocalCheckRunner requires non-nil instance", phase = "checks")
  var merged: seq[(string, string)] = @[]
  var idxByKey = initTable[string, int]()
  for (k, v) in r.extraEnv:
    let key = k.strip()
    if key.len == 0:
      continue
    if key in idxByKey:
      merged[idxByKey[key]] = (key, v)
    else:
      idxByKey[key] = merged.len
      merged.add((key, v))
  for (k, v) in extraEnv:
    let key = k.strip()
    if key.len == 0:
      continue
    if key in idxByKey:
      merged[idxByKey[key]] = (key, v)
    else:
      idxByKey[key] = merged.len
      merged.add((key, v))
  LocalCheckRunner(
    artifacts: r.artifacts,
    defaultTimeoutMs: r.defaultTimeoutMs,
    oracleBaseDir: (if oracleBaseDir.len > 0: oracleBaseDir else: r.oracleBaseDir),
    extraEnv: merged
  )

proc stripTrailingSlash(p: string): string =
  result = p
  while result.len > 1 and result[^1] == '/':
    result.setLen(result.len - 1)

proc resolveSymlinkChain(path: string; depth = 0): string =
  if depth > 40:
    raise newFactoryError(fecValidationFailed,
      "symlink loop resolving path: " & path, phase = "checks")
  try:
    if fileExists(path) or dirExists(path):
      return stripTrailingSlash(expandFilename(path))
  except OSError:
    discard
  if symlinkExists(path):
    let target = expandSymlink(path)
    let nextPath =
      if isAbsolute(target): target
      else: parentDir(path) / target
    return resolveSymlinkChain(nextPath, depth + 1)
  path

proc canonicalPath*(p: string): string =
  ## Resolve symlinks and `..` / `.` segments cleanly even when leaf does not exist.
  if p.len == 0:
    return ""
  let absP = if isAbsolute(p): p else: absolutePath(p)
  try:
    if fileExists(absP) or dirExists(absP):
      return stripTrailingSlash(expandFilename(absP))
  except OSError:
    discard
  var cur = "/"
  for seg in absP.split('/'):
    if seg.len == 0 or seg == ".":
      continue
    if seg == "..":
      cur = resolveSymlinkChain(cur)
      let par = parentDir(cur)
      cur = if par.len == 0: "/" else: stripTrailingSlash(par)
    else:
      cur = if cur == "/": "/" & seg else: cur & "/" & seg
      cur = resolveSymlinkChain(cur)
  stripTrailingSlash(cur)

proc isPathInsideOrEqual*(childPath, parentPath: string): bool =
  let c = stripTrailingSlash(childPath)
  let p = stripTrailingSlash(parentPath)
  if c.len == 0 or p.len == 0:
    return false
  if p == "/":
    return c.startsWith("/")
  c == p or c.startsWith(p & "/")

proc isStrictlyInsideTree*(relPath, treeDir: string): tuple[ok: bool; absPath, reason: string] =
  if relPath.strip().len == 0:
    return (false, "", "empty relative path")
  if isAbsolute(relPath):
    return (false, "", "path must be relative: " & relPath)
  for seg in relPath.replace('\\', '/').split('/'):
    if seg == "..":
      return (false, "", "path traversal '..' forbidden: " & relPath)
  let treeCanon = canonicalPath(treeDir)
  let cand = absolutePath(treeDir) / relPath.replace('\\', '/')
  let candLex = stripTrailingSlash(normalizedPath(cand))
  if not isPathInsideOrEqual(candLex, stripTrailingSlash(normalizedPath(absolutePath(treeDir)))) or
     candLex == stripTrailingSlash(normalizedPath(absolutePath(treeDir))):
    return (false, "", "path outside candidate tree: " & relPath)
  let candCanon = canonicalPath(cand)
  if not isPathInsideOrEqual(candCanon, treeCanon) or candCanon == treeCanon:
    return (false, "", "canonical path outside candidate tree: " & relPath)
  (true, cand, "")

const
  CandidateTreeToken* = "$NF_CANDIDATE_TREE"
  CandidateTreeBraceToken* = "{candidate_tree}"

proc expandCheckCmdTokens*(cmd: openArray[string]; treeDir: string): seq[string] =
  ## Explicit argv convention only — never invent missing args.
  ## `$NF_CANDIDATE_TREE` / `{candidate_tree}` → absolute candidate root.
  let root = absolutePath(treeDir)
  result = newSeq[string](cmd.len)
  for i, tok in cmd:
    if tok == CandidateTreeToken or tok == CandidateTreeBraceToken:
      result[i] = root
    else:
      result[i] = tok

proc classifyCheckDiagnostic*(
    spawnOk, timedOut: bool; spawnErr: string; expectFailures: seq[string]
): string =
  ## Distinct classes: config / spawn / timeout / behavior.
  if not spawnOk:
    return "spawn:" & (if spawnErr.len > 0: spawnErr else: "process spawn failed")
  if timedOut:
    return "timeout: check exceeded timeout"
  if expectFailures.len > 0:
    var hasConfig = false
    for f in expectFailures:
      let low = f.toLowerAscii
      if "missing" in low and "input" in low:
        hasConfig = true
      elif low.startsWith("expected_artifact invalid") or
           "empty cmd" in low or "tree_dir does not exist" in low:
        hasConfig = true
    if hasConfig:
      return "config:" & expectFailures.join("; ")
    return "behavior:" & expectFailures.join("; ")
  ""

proc assertOracleOutsideTree*(oracleRaw, treeDir: string;
                              checkId = ""; baseDir = "") =
  ## Enforce P1 oracle isolation: oracle executable/script must never live inside
  ## or resolve inside the candidate modifiable tree.
  let trimmed = oracleRaw.strip()
  if trimmed.len == 0:
    raise newFactoryError(fecMissingRequiredInput,
      "oracle_ref must be non-empty", phase = "checks", refs = @[checkId])
  let base = if baseDir.len > 0: baseDir else: getCurrentDir()
  let oracleAbs = if isAbsolute(trimmed): trimmed else: base / trimmed
  let oracleLex = stripTrailingSlash(normalizedPath(oracleAbs))
  let oracleCanon = canonicalPath(oracleAbs)
  let treeAbs = absolutePath(treeDir)
  let treeLex = stripTrailingSlash(normalizedPath(treeAbs))
  let treeCanon = canonicalPath(treeAbs)
  if isPathInsideOrEqual(oracleCanon, treeCanon) or
     isPathInsideOrEqual(oracleLex, treeCanon) or
     isPathInsideOrEqual(oracleCanon, treeLex) or
     isPathInsideOrEqual(oracleLex, treeLex):
    raise newFactoryError(fecOracleBoundaryViolation,
      "oracle path inside candidate modifiable tree: " & trimmed &
      " (resolved=" & oracleCanon & ", tree=" & treeCanon & ")",
      phase = "checks", refs = @[checkId, oracleCanon, treeCanon])

const
  OracleDangerousEnvPrefixes = [
    "LD_", "DYLD_", "PYTHON", "LUA_PATH", "LUA_CPATH", "LUA_INIT",
    "PERL5", "PERLLIB", "RUBY", "GEM_", "NODE_", "PHP", "DENO_", "BUN_", "XDG_"
  ]
  OracleDangerousEnvExact = [
    "PATH", "CDPATH", "IFS", "ENV", "BASH_ENV", "FPATH", "ZDOTDIR",
    "SHELLOPTS", "BASHOPTS", "PROMPT_COMMAND", "PS4", "EXECIGNORE",
    "GCONV_PATH", "LOCPATH", "NLSPATH", "HOSTALIASES", "POSIXLY_CORRECT",
    "TMPDIR", "TEMP", "TMP", "HOME", "MAKEFLAGS", "CC", "CXX",
    "CFLAGS", "LDFLAGS", "NIMBLE_DIR", "NF_CANDIDATE_TREE", "NF_TREE_ID"
  ]

proc isDangerousOracleEnvKey(key: string): bool =
  let up = key.toUpperAscii()
  if up in OracleDangerousEnvExact:
    return true
  for pref in OracleDangerousEnvPrefixes:
    if up.startsWith(pref):
      return true
  false

proc isValidEnvAssign(tok: string; key, val: var string): bool =
  if tok.len == 0 or tok.startsWith("-"):
    return false
  let eqPos = tok.find('=')
  if eqPos <= 0:
    return false
  let k = tok[0 ..< eqPos]
  if k[0] notin {'A'..'Z', 'a'..'z', '_'}:
    return false
  for ch in k:
    if ch notin {'A'..'Z', 'a'..'z', '0'..'9', '_'}:
      return false
  key = k
  val = tok[eqPos + 1 .. ^1]
  true

proc matchesVersionedPrefix(base, prefix: string): bool =
  if base == prefix:
    return true
  if base.startsWith(prefix) and base.len > prefix.len:
    return base[prefix.len] in {'0'..'9', '.', '-'}
  false

proc isInterpreterOrWrapperExe(rawExe: string): bool =
  let base = extractFilename(rawExe.strip()).toLowerAscii()
  if base.len == 0:
    return false
  if base in [
    # Shells
    "sh", "bash", "dash", "zsh", "ash", "ksh", "fish", "csh", "tcsh",
    "mksh", "yash", "osh", "rc", "busybox",
    # Language runtimes / exact names
    "nodejs", "deno", "bun", "luajit", "nim", "awk", "gawk", "mawk", "nawk",
    "pwsh", "tsx", "ts-node", "expect",
    # Process / build / privilege wrappers
    "env", "timeout", "nice", "ionice", "stdbuf", "nohup", "exec", "setsid",
    "taskset", "chrt", "time", "strace", "ltrace", "xargs", "find", "parallel",
    "command", "watch", "script", "rlwrap", "sudo", "doas", "su", "runuser",
    "chroot", "unshare", "bwrap", "nsenter", "flock", "make", "cmake", "ninja",
    "git", "go", "cargo", "npm", "npx", "nimble"
  ]:
    return true
  for pref in ["python", "pypy", "node", "ruby", "perl", "php", "lua", "tclsh", "wish"]:
    if matchesVersionedPrefix(base, pref):
      return true
  false

proc isAllowlistedOracleInterpreter(rawExe: string): bool =
  let base = extractFilename(rawExe.strip()).toLowerAscii()
  if base in ["python", "python2", "python3", "node", "nodejs", "luajit"]:
    return true
  if base.startsWith("python2.") or base.startsWith("python3."):
    return true
  for pref in ["ruby", "perl", "php", "lua"]:
    if matchesVersionedPrefix(base, pref):
      return true
  if matchesVersionedPrefix(base, "luajit"):
    return true
  false

proc isDirSegmentInsideTree(seg, treeDir: string): bool =
  if treeDir.len == 0:
    return false
  let treeAbs = absolutePath(treeDir)
  let treeLex = stripTrailingSlash(normalizedPath(treeAbs))
  let treeCanon = canonicalPath(treeAbs)
  let segAbs = if isAbsolute(seg): seg else: absolutePath(seg)
  let segLex = stripTrailingSlash(normalizedPath(segAbs))
  let segCanon = canonicalPath(segAbs)
  isPathInsideOrEqual(segCanon, treeCanon) or
    isPathInsideOrEqual(segLex, treeCanon) or
    isPathInsideOrEqual(segCanon, treeLex) or
    isPathInsideOrEqual(segLex, treeLex)

proc sanitizeOraclePathEnv(rawPath, treeDir: string): string =
  var kept: seq[string] = @[]
  for rawSeg in rawPath.split(':'):
    let seg = rawSeg.strip()
    if seg.len == 0 or seg == "." or seg == "..":
      continue
    if not isAbsolute(seg):
      continue
    if isDirSegmentInsideTree(seg, treeDir):
      continue
    kept.add(seg)
  kept.join(":")

proc stripCodeComments*(src, ext: string; stripStrings = false): string =
  ## Strip comments (and optionally string literals) for Python, Nim, and C/JS-like languages.
  let e = ext.toLowerAscii()
  if e == ".py":
    result = newStringOfCap(src.len)
    var i = 0
    while i < src.len:
      let c = src[i]
      if c == '#':
        while i < src.len and src[i] != '\n':
          inc i
        continue
      if c in {'"', '\''}:
        let q = c
        let isTriple = (i + 2 < src.len and src[i + 1] == q and src[i + 2] == q)
        if isTriple:
          if stripStrings:
            result.add("\"\"")
          else:
            result.add(q); result.add(q); result.add(q)
          i += 3
          while i < src.len:
            if src[i] == '\\' and i + 1 < src.len:
              if not stripStrings:
                result.add(src[i]); result.add(src[i + 1])
              i += 2
            elif i + 2 < src.len and src[i] == q and src[i + 1] == q and src[i + 2] == q:
              if not stripStrings:
                result.add(q); result.add(q); result.add(q)
              i += 3
              break
            else:
              if not stripStrings:
                result.add(src[i])
              inc i
        else:
          if stripStrings:
            result.add(q); result.add(q)
          else:
            result.add(q)
          inc i
          while i < src.len:
            if src[i] == '\\' and i + 1 < src.len:
              if not stripStrings:
                result.add(src[i]); result.add(src[i + 1])
              i += 2
            elif src[i] == q:
              if not stripStrings:
                result.add(q)
              inc i
              break
            elif src[i] == '\n':
              result.add('\n')
              inc i
              break
            else:
              if not stripStrings:
                result.add(src[i])
              inc i
        continue
      result.add(c)
      inc i
    return

  if e == ".nim":
    result = newStringOfCap(src.len)
    var i = 0
    while i < src.len:
      let c = src[i]
      if c == '#' and i + 1 < src.len and src[i + 1] == '[':
        var depth = 1
        i += 2
        while i < src.len and depth > 0:
          if src[i] == '#' and i + 1 < src.len and src[i + 1] == '[':
            inc depth
            i += 2
          elif src[i] == ']' and i + 1 < src.len and src[i + 1] == '#':
            dec depth
            i += 2
          else:
            if src[i] == '\n':
              result.add('\n')
            inc i
        continue
      if c == '#':
        while i < src.len and src[i] != '\n':
          inc i
        continue
      if c == '\'':
        if i + 2 < src.len and src[i + 1] != '\\' and src[i + 1] notin {'\n', '\r', '\''} and src[i + 2] == '\'':
          if not stripStrings: result.add(src[i .. i + 2])
          else: result.add("''")
          i += 3
          continue
        elif i + 1 < src.len and src[i + 1] == '\\':
          var j = i + 2
          if j < src.len and src[j] != '\n':
            inc j
            while j < src.len and src[j] notin {'\'', '\n', '\r'}:
              inc j
            if j < src.len and src[j] == '\'':
              if not stripStrings: result.add(src[i .. j])
              else: result.add("''")
              i = j + 1
              continue
      if c == '"':
        let isRaw = (i > 0 and src[i - 1] in {'a'..'z', 'A'..'Z', '0'..'9', '_'})
        let isTriple = (i + 2 < src.len and src[i + 1] == '"' and src[i + 2] == '"')
        if isTriple:
          if stripStrings: result.add("\"\"")
          else: result.add("\"\"\"")
          i += 3
          while i < src.len:
            if i + 2 < src.len and src[i] == '"' and src[i + 1] == '"' and src[i + 2] == '"':
              while i < src.len and src[i] == '"':
                if not stripStrings: result.add('"')
                inc i
              break
            if not stripStrings: result.add(src[i])
            elif src[i] == '\n': result.add('\n')
            inc i
        elif isRaw:
          if stripStrings: result.add("\"\"")
          else: result.add('"')
          inc i
          while i < src.len:
            if src[i] == '"':
              if i + 1 < src.len and src[i + 1] == '"':
                if not stripStrings: result.add("\"\"")
                i += 2
              else:
                if not stripStrings: result.add('"')
                inc i
                break
            elif src[i] == '\n':
              result.add('\n')
              inc i
              break
            else:
              if not stripStrings: result.add(src[i])
              inc i
        else:
          if stripStrings: result.add("\"\"")
          else: result.add('"')
          inc i
          while i < src.len:
            if src[i] == '\\' and i + 1 < src.len:
              if not stripStrings:
                result.add(src[i]); result.add(src[i + 1])
              i += 2
            elif src[i] == '"':
              if not stripStrings: result.add('"')
              inc i
              break
            elif src[i] == '\n':
              result.add('\n')
              inc i
              break
            else:
              if not stripStrings: result.add(src[i])
              inc i
        continue
      result.add(c)
      inc i
    return

  if e in [".js", ".ts", ".jsx", ".tsx", ".go", ".c", ".cc", ".cpp", ".h", ".hpp", ".rs", ".java"]:
    result = newStringOfCap(src.len)
    var i = 0
    while i < src.len:
      let c = src[i]
      if c == '/' and i + 1 < src.len and src[i + 1] == '/':
        while i < src.len and src[i] != '\n':
          inc i
        continue
      if c == '/' and i + 1 < src.len and src[i + 1] == '*':
        i += 2
        while i < src.len:
          if src[i] == '*' and i + 1 < src.len and src[i + 1] == '/':
            i += 2
            break
          if src[i] == '\n':
            result.add('\n')
          inc i
        continue
      if c in {'"', '\'', '`'}:
        let q = c
        if stripStrings: result.add(q); result.add(q)
        else: result.add(q)
        inc i
        while i < src.len:
          if src[i] == '\\' and i + 1 < src.len:
            if not stripStrings:
              result.add(src[i]); result.add(src[i + 1])
            i += 2
          elif src[i] == q:
            if not stripStrings: result.add(q)
            inc i
            break
          else:
            if not stripStrings: result.add(src[i])
            elif src[i] == '\n': result.add('\n')
            inc i
        continue
      result.add(c)
      inc i
    return

  # Generic fallback: strip `#` and `//` line comments outside quotes.
  result = newStringOfCap(src.len)
  var i = 0
  while i < src.len:
    let c = src[i]
    if c == '#' or (c == '/' and i + 1 < src.len and src[i + 1] == '/'):
      while i < src.len and src[i] != '\n':
        inc i
      continue
    if c in {'"', '\''}:
      let q = c
      if stripStrings: result.add(q); result.add(q)
      else: result.add(q)
      inc i
      while i < src.len:
        if src[i] == '\\' and i + 1 < src.len:
          if not stripStrings:
            result.add(src[i]); result.add(src[i + 1])
          i += 2
        elif src[i] == q:
          if not stripStrings: result.add(q)
          inc i
          break
        else:
          if not stripStrings: result.add(src[i])
          inc i
      continue
    result.add(c)
    inc i

proc isIdentChar(c: char): bool {.inline.} =
  c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc codeDefinesSymbol*(codeNoCommentsOrStrings, ext, sym: string): bool =
  if sym.len == 0:
    return false
  let e = ext.toLowerAscii()
  let prefixes =
    if e == ".nim": @["proc", "func", "method", "template", "macro", "iterator", "converter"]
    elif e == ".py": @["def", "class"]
    elif e in [".js", ".ts", ".jsx", ".tsx"]: @["function", "class", "const", "let", "var"]
    elif e == ".go": @["func", "type"]
    elif e == ".rs": @["fn", "struct", "enum", "trait"]
    else: @["proc", "func", "def", "function", "fn"]
  for line in codeNoCommentsOrStrings.splitLines():
    let t = line.strip()
    if t.len == 0:
      continue
    var rest = t
    var matchedPrefix = false
    for p in prefixes:
      if rest.startsWith(p) and rest.len > p.len and rest[p.len] in {' ', '\t'}:
        rest = rest[p.len .. ^1].strip()
        matchedPrefix = true
        break
    if e == ".py" and not matchedPrefix and rest.startsWith("async "):
      let afterAsync = rest[6 .. ^1].strip()
      if afterAsync.startsWith("def") and afterAsync.len > 3 and afterAsync[3] in {' ', '\t'}:
        rest = afterAsync[3 .. ^1].strip()
        matchedPrefix = true
    if matchedPrefix:
      var endIdx = 0
      while endIdx < rest.len and isIdentChar(rest[endIdx]):
        inc endIdx
      if endIdx > 0 and rest[0 ..< endIdx] == sym:
        return true
  false

when defined(posix):
  proc setNonBlock(fd: cint) =
    let flags = fcntl(fd, F_GETFL, 0)
    if flags >= 0:
      discard fcntl(fd, F_SETFL, flags or O_NONBLOCK)

  proc drainFd(fd: cint; buf: var string): bool =
    ## Returns true if EOF reached, false if still open (EAGAIN/more data).
    var chunk: array[4096, char]
    while true:
      let n = posix.read(fd, addr chunk[0], chunk.len)
      if n > 0:
        let oldLen = buf.len
        buf.setLen(oldLen + n)
        copyMem(addr buf[oldLen], addr chunk[0], n)
      elif n == 0:
        return true
      else:
        let err = osLastError()
        if err.int32 == EAGAIN or err.int32 == EWOULDBLOCK:
          return false
        if err.int32 == EINTR:
          continue
        return true


proc checkNetworkClosedByDefault*(): bool =
  ## M10 B1: checks run with network closed unless NF_CHECK_NETWORK=open.
  getEnv("NF_CHECK_NETWORK").strip().toLowerAscii() != "open"

proc probeUnshareNetLocked(): bool =
  ## Caller must hold spawnLock. Probes at most once per process.
  if unshareNetProbed:
    return unshareNetCached
  when defined(posix):
    let u = findExe("unshare")
    if u.len == 0:
      unshareNetCached = false
    else:
      let (outp, code) = execCmdEx(quoteShell(u) & " -n true")
      discard outp
      unshareNetCached = code == 0
  else:
    unshareNetCached = false
  unshareNetProbed = true
  unshareNetCached

proc unshareNetAvailable*(): bool =
  ## Thread-safe cached probe; serializes with process spawn via spawnLock.
  acquire(spawnLock)
  try:
    result = probeUnshareNetLocked()
  finally:
    release(spawnLock)

proc runProcessCaptured*(cmd: seq[string]; workingDir: string;
                         timeoutMs: int64;
                         extraEnv: openArray[(string, string)] = @[];
                         stripDangerEnv = false;
                         sanitizeTreeDir = "";
                         closeNetwork = false;
                         stdinPath = ""): ProcessCaptureResult =
  if stdinPath.len > 0:
    when not defined(posix):
      return ProcessCaptureResult(spawnOk: false, exitCode: -1,
        errorMsg: "file-backed stdin requires POSIX")
    if workingDir.len == 0 or not stdinPath.isAbsolute or not fileExists(stdinPath):
      return ProcessCaptureResult(spawnOk: false, exitCode: -1, errorMsg: "invalid stdin file")
  if cmd.len == 0 or cmd[0].strip().len == 0:
    return ProcessCaptureResult(spawnOk: false, exitCode: -1, errorMsg: "empty command")
  var env = newStringTable(modeCaseSensitive)
  # Provider variables and aliases must stay on the broker side. Apply the
  # same rule to inherited values and explicit check environment overrides.
  proc secretEnv(key: string): bool =
    let up = key.toUpperAscii()
    up.endsWith("_API_KEY") or up in ["API_KEY", "NIMFACTORY_KEYS_FILE",
      "NF_FAKE_SECRET", "AWS_SECRET_ACCESS_KEY", "AWS_ACCESS_KEY_ID"]
  for k, v in envPairs():
    if secretEnv(k): continue
    if stripDangerEnv:
      let up = k.toUpperAscii()
      if up == "PATH":
        let cleanPath = sanitizeOraclePathEnv(v, sanitizeTreeDir)
        if cleanPath.len > 0:
          env[k] = cleanPath
        continue
      if up in ["TMPDIR", "TEMP", "TMP"]:
        if v.strip().len > 0 and not isDirSegmentInsideTree(v.strip(), sanitizeTreeDir):
          env[k] = v
        continue
      if up == "HOME":
        if v.strip().len > 0 and not isDirSegmentInsideTree(v.strip(), sanitizeTreeDir):
          env[k] = v
        continue
      if isDangerousOracleEnvKey(k):
        continue
    env[k] = v
  if stripDangerEnv:
    for tmpKey in ["TMPDIR", "TEMP", "TMP"]:
      if tmpKey notin env and workingDir.len > 0:
        env[tmpKey] = workingDir
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    env["PYTHONNOUSERSITE"] = "1"
  for (k, v) in extraEnv:
    if secretEnv(k): continue
    env[k] = v
  let effTimeoutMs = if timeoutMs > 0: timeoutMs else: 60_000'i64
  let wantNetWrap = closeNetwork and checkNetworkClosedByDefault()
  var p: Process = nil
  var stdinClosed = false
  try:
    acquire(spawnLock)
    try:
      # Probe under spawnLock so execCmdEx cannot race concurrent captures.
      let wrapNet = wantNetWrap and probeUnshareNetLocked()
      when defined(posix):
        if workingDir.len > 0:
          if not dirExists(workingDir):
            return ProcessCaptureResult(spawnOk: false, exitCode: -1,
              errorMsg: "working directory not found: " & workingDir)
          let exeOk =
            if '/' in cmd[0]:
              fileExists(if isAbsolute(cmd[0]): cmd[0] else: workingDir / cmd[0])
            else:
              findExe(cmd[0]).len > 0
          if not exeOk:
            return ProcessCaptureResult(spawnOk: false, exitCode: -1,
              errorMsg: "executable not found: " & cmd[0])
          let launchArgs =
            if stdinPath.len > 0:
              @["-c", "cd \"$1\" && exec < \"$2\" && shift 2 && exec \"$@\"",
                "_", workingDir, stdinPath] & cmd
            else:
              @["-c", "cd \"$1\" && shift && exec \"$@\"", "_", workingDir] & cmd
          if wrapNet:
            let unshareBin = findExe("unshare")
            p = startProcess(unshareBin, workingDir = "",
              args = @["-n", "/bin/sh"] & launchArgs, env = env, options = {})
          else:
            p = startProcess("/bin/sh", workingDir = "",
              args = launchArgs, env = env, options = {})
        else:
          if wrapNet:
            let unshareBin = findExe("unshare")
            p = startProcess(
              unshareBin,
              workingDir = "",
              args = @["-n", cmd[0]] & (if cmd.len > 1: cmd[1 .. ^1] else: @[]),
              env = env,
              options = {poUsePath}
            )
          else:
            p = startProcess(
              cmd[0],
              workingDir = "",
              args = (if cmd.len > 1: cmd[1 .. ^1] else: @[]),
              env = env,
              options = {poUsePath}
            )
        p.inputStream.close()
        stdinClosed = true
      else:
        p = startProcess(
          cmd[0],
          workingDir = workingDir,
          args = (if cmd.len > 1: cmd[1 .. ^1] else: @[]),
          env = env,
          options = {poUsePath}
        )
    finally:
      release(spawnLock)
  except CatchableError as e:
    return ProcessCaptureResult(spawnOk: false, exitCode: -1, errorMsg: e.msg)

  result.spawnOk = true
  result.exitCode = -1
  try:
    when defined(posix):
      if not stdinClosed:
        p.inputStream.close()
      let outFd = cint(p.outputHandle)
      let errFd = cint(p.errorHandle)
      setNonBlock(outFd)
      setNonBlock(errFd)
      var outOpen = true
      var errOpen = true
      var exited = false
      let deadline = epochTime() + float(effTimeoutMs) / 1000.0
      while outOpen or errOpen or not exited:
        if not exited:
          let ec = p.peekExitCode()
          if ec != -1:
            exited = true
            result.exitCode = ec
        let nowSec = epochTime()
        if nowSec >= deadline:
          result.timedOut = true
          if not exited:
            try:
              p.terminate()
            except OSError:
              discard
            sleep(20)
            var stillRunning = false
            try:
              stillRunning = p.running()
            except OSError:
              stillRunning = false
            if stillRunning:
              try:
                p.kill()
              except OSError:
                discard
            try:
              discard p.waitForExit()
            except OSError:
              discard
          if outOpen:
            discard drainFd(outFd, result.stdoutText)
          if errOpen:
            discard drainFd(errFd, result.stderrText)
          result.exitCode = -1
          break
        var pfds: array[2, TPollfd]
        var nfds = 0
        if outOpen:
          pfds[nfds] = TPollfd(fd: outFd, events: POLLIN)
          inc nfds
        if errOpen:
          pfds[nfds] = TPollfd(fd: errFd, events: POLLIN)
          inc nfds
        if nfds > 0:
          let remMs = max(1, min(25, int((deadline - nowSec) * 1000.0)))
          let rc = poll(addr pfds[0], Tnfds(nfds), cint(remMs))
          if rc > 0:
            var idx = 0
            if outOpen:
              if (pfds[idx].revents and (POLLIN or POLLHUP or POLLERR)) != 0:
                if drainFd(outFd, result.stdoutText):
                  outOpen = false
              inc idx
            if errOpen:
              if (pfds[idx].revents and (POLLIN or POLLHUP or POLLERR)) != 0:
                if drainFd(errFd, result.stderrText):
                  errOpen = false
          elif rc == 0 and exited:
            if outOpen and drainFd(outFd, result.stdoutText):
              outOpen = false
            if errOpen and drainFd(errFd, result.stderrText):
              errOpen = false
        else:
          if not exited:
            sleep(5)
      if not result.timedOut and exited:
        discard p.waitForExit()
    else:
      result.exitCode = p.waitForExit()
      result.stdoutText = p.outputStream.readAll()
      result.stderrText = p.errorStream.readAll()
  finally:
    p.close()

proc evaluateExpectation*(kind: CheckKind; expect: Expectation; treeDir: string;
                          exitCode: int; stdoutText, stderrText: string): seq[string] =
  if not expect.hasAssertions():
    return @["expectation has no concrete assertions"]

  for needle in expect.stdoutContains:
    if needle.strip().len == 0:
      result.add("stdout_contains contains empty needle (whitespace-only forbidden)")
    elif needle notin stdoutText:
      result.add("stdout missing expected substring: " & needle)

  for needle in expect.stdoutAbsent:
    if needle.strip().len == 0:
      result.add("stdout_absent contains empty needle (whitespace-only forbidden)")
    elif needle in stdoutText:
      result.add("stdout contains forbidden substring: " & needle)

  for needle in expect.stderrContains:
    if needle.strip().len == 0:
      result.add("stderr_contains contains empty needle (whitespace-only forbidden)")
    elif needle notin stderrText:
      result.add("stderr missing expected substring: " & needle)

  for needle in expect.stderrAbsent:
    if needle.strip().len == 0:
      result.add("stderr_absent contains empty needle (whitespace-only forbidden)")
    elif needle in stderrText:
      result.add("stderr contains forbidden substring: " & needle)

  if expect.hasExitCode:
    if exitCode != expect.exitCode:
      result.add("exit_code mismatch: expected " & $expect.exitCode & ", got " & $exitCode)
  elif kind in {ckCommand, ckOracle}:
    if exitCode != 0:
      result.add("exit_code mismatch: expected 0, got " & $exitCode)

  for rel in expect.expectedArtifacts:
    let chk = isStrictlyInsideTree(rel, treeDir)
    if not chk.ok:
      result.add("expected_artifact invalid: " & chk.reason)
    elif not fileExists(chk.absPath):
      result.add("expected_artifact missing: " & rel)

  if kind in {ckCommand, ckOracle} and expect.customRule.strip().len > 0:
    let rule = expect.customRule.strip()
    if isCommandCase(rule):
      let parsed = parseCommandCase(rule)
      result.add(commandCaseOutputFailures(parsed, stdoutText, stderrText))
    elif rule.startsWith("stdout_exact:"):
      let expected = rule["stdout_exact:".len .. ^1].strip()
      if expected.len == 0:
        result.add("stdout_exact rule requires non-empty expectation")
      else:
        let got = stdoutText.replace("\r\n", "\n").strip()
        if got != expected:
          result.add("stdout_exact mismatch: expected=" & expected & " got=" & got)
    elif rule.startsWith("stdout_contains_ci:"):
      let expected = rule["stdout_contains_ci:".len .. ^1].strip()
      if expected.len == 0:
        result.add("stdout_contains_ci rule requires non-empty expectation")
      elif expected.toLowerAscii() notin stdoutText.toLowerAscii():
        result.add("stdout_contains_ci mismatch: expected=" & expected)
    else:
      result.add("unsupported custom_rule: " & rule)

const PythonHostAstProbe = """
import ast, json, sys, os, stat
kind, path, symbol, root = sys.argv[1:]
def project_imports():
    # Resolve Python source inside the candidate without importing it. Keep
    # this distinct from the existing absolute-stdlib-only rule.
    stdlib = getattr(sys, 'stdlib_module_names', None)
    if stdlib is None:
        raise ValueError('stdlib inventory unavailable')
    pending = [os.path.relpath(path,root)]
    seen = set()
    def exists(rel):
        cursor = root
        for part in rel.split(os.sep):
            if part in ('', '.', '..', '.git', '.nimfactory'):
                raise ValueError('invalid project path')
            cursor = os.path.join(cursor,part)
            if os.path.islink(cursor):
                raise ValueError('symlink in project import')
        return os.path.isfile(cursor)
    def local(parts, optional=False):
        if not parts or len(parts)>32 or not all(p.isidentifier() for p in parts):
            raise ValueError('invalid module')
        for i in range(len(parts)):
            name = os.path.join(*parts[:i+1])
            init = os.path.join(name,'__init__.py')
            if exists(init):
                pending.append(init)
            elif i+1 == len(parts) and exists(name+'.py'):
                pending.append(name+'.py')
            elif i == 0 and parts[0] in stdlib and not exists(name+'.py'):
                return
            elif optional:
                return
            else:
                raise ValueError('unresolved project import')
    total = 0
    while pending:
        rel = pending.pop()
        if rel in seen:
            continue
        seen.add(rel)
        if len(seen)>128 or not exists(rel):
            raise ValueError('module count or path')
        file = os.path.join(root,rel)
        if not stat.S_ISREG(os.lstat(file).st_mode):
            raise ValueError('invalid source')
        with open(file,'rb') as f:
            data=f.read(262145)
        total+=len(data)
        if len(data)>262144 or total>2097152:
            raise ValueError('project source limit')
        for node in ast.walk(ast.parse(data,filename='<candidate>')):
            if isinstance(node,ast.Call) and isinstance(node.func,ast.Name) and node.func.id in ('__import__','eval','exec'):
                raise ValueError('dynamic code')
            if not isinstance(node,(ast.Import,ast.ImportFrom)):
                continue
            if isinstance(node,ast.Import):
                names=[x.name.split('.') for x in node.names]
            else:
                parent = rel.split(os.sep)[:-1]
                if node.level>len(parent):
                    raise ValueError('relative import outside package')
                base=parent[:len(parent)-node.level+1] if node.level else []
                parts=base+(node.module.split('.') if node.module else [])
                names=[parts]
                for alias in node.names:
                    if alias.name!='*':
                        local(parts+[alias.name],optional=True)
            for parts in names:
                if parts[0]=='importlib':
                    raise ValueError('dynamic import facility')
                local(parts)
    return {'ok':True,'modules':len(seen),'scope':'static project imports'}
def inspect():
    if kind == 'python_project_imports':
        return project_imports()
    with open(path, 'rb') as f:
        source = f.read(262145)
    if len(source) > 262144:
        return {'ok': False, 'reason': 'source too large'}
    tree = ast.parse(source, filename='<candidate>')
    if kind == 'python_defines':
        found = any(isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)) and n.name == symbol
                    for n in tree.body)
        return {'ok': found, 'symbol': symbol, 'reason': '' if found else 'missing top-level function'}
    stdlib = getattr(sys, 'stdlib_module_names', None)
    if kind == 'python_stdlib_imports' and stdlib is None:
        return {'ok': False, 'reason': 'host Python lacks stdlib inventory'}
    network = {'socket', 'ssl', 'urllib', 'http', 'ftplib', 'smtplib', 'telnetlib',
               'xmlrpc', 'imaplib', 'poplib', 'requests', 'httpx', 'aiohttp',
               'urllib3', 'websocket', 'websockets'}
    imports, violations = set(), []
    for n in ast.walk(tree):
        names = []
        if isinstance(n, ast.Import):
            names = [a.name.split('.')[0] for a in n.names]
        elif isinstance(n, ast.ImportFrom):
            if n.level:
                violations.append('relative import not proven by this per-file rule')
            elif n.module:
                names = [n.module.split('.')[0]]
        for name in names:
            imports.add(name)
            if name == 'importlib':
                violations.append('dynamic import facility: ' + name)
            if kind == 'python_stdlib_imports' and name not in stdlib:
                violations.append('non-stdlib import: ' + name)
            if kind == 'python_no_network_imports' and name in network:
                violations.append('network import: ' + name)
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in ('__import__', 'eval', 'exec'):
            violations.append('dynamic code/import: ' + n.func.id)
    return {'ok': not violations, 'imports': sorted(imports), 'violations': violations,
            'scope': 'static imports only; not a runtime effect proof'}
try:
    result = inspect()
except (OSError, SyntaxError, UnicodeError, ValueError, RecursionError) as e:
    result = {'ok': False, 'reason': type(e).__name__}
print(json.dumps(result, ensure_ascii=True))
sys.exit(0 if result.get('ok') else 1)
"""

proc evaluateHostConstraint(rule, treeDir: string): tuple[ok: bool; detail: JsonNode; msg: string] =
  let parsed = parseHostConstraint(rule)
  if not parsed.ok: return (false, %*{"rule":rule,"reason":parsed.reason}, parsed.reason)
  let chk = isStrictlyInsideTree(parsed.path, treeDir)
  if not chk.ok or not fileExists(chk.absPath):
    return (false, %*{"rule":rule,"path":parsed.path,"reason":"source unavailable"},
      "host constraint source unavailable: " & parsed.path)
  # Use an isolated host interpreter, never a project executable or script.
  # -I -S ignores user/site/path injection; the AST is data, never executed.
  let python = "/usr/bin/python3"
  if not fileExists(python):
    return (false, %*{"rule":rule,"reason":"host python3 unavailable"}, "host python3 unavailable")
  let scratch = createTempDir("nf-host-ast-", "")
  defer: removeDir(scratch)
  let ran = runProcessCaptured(@[python, "-I", "-S", "-B", "-c", PythonHostAstProbe,
    parsed.kind, chk.absPath, parsed.symbol, absolutePath(treeDir)], scratch, 5000,
    stripDangerEnv = true, sanitizeTreeDir = treeDir, closeNetwork = true)
  var detail = %*{"rule":rule,"path":parsed.path,"scope":"host_static_ast"}
  try:
    let observed = parseJson(ran.stdoutText)
    if observed.kind != JObject: raise newException(ValueError, "invalid AST receipt")
    detail["ast"] = observed
    let ok = ran.spawnOk and not ran.timedOut and ran.exitCode == 0 and observed{"ok"}.getBool
    (ok, detail, if ok: "host AST constraint passed" else: "host AST constraint failed: " & $observed)
  except CatchableError:
    detail["reason"] = %"host AST execution unavailable or invalid receipt"
    (false, detail, detail["reason"].getStr)

proc evaluateStructuralRule(rule, treeDir: string): tuple[ok: bool; detail: JsonNode; msg: string] =
  let r = rule.strip()
  if isHostConstraint(r): return evaluateHostConstraint(r, treeDir)
  if r.startsWith("file_exists:"):
    let rel = r["file_exists:".len .. ^1].strip()
    let chk = isStrictlyInsideTree(rel, treeDir)
    if not chk.ok:
      return (false, %*{"rule": r, "reason": chk.reason}, chk.reason)
    let present = fileExists(chk.absPath)
    return (present, %*{"rule": r, "path": rel, "exists": present},
            if present: "file exists: " & rel else: "missing file: " & rel)

  if r.startsWith("non_empty_file:"):
    let rel = r["non_empty_file:".len .. ^1].strip()
    let chk = isStrictlyInsideTree(rel, treeDir)
    if not chk.ok:
      return (false, %*{"rule": r, "reason": chk.reason}, chk.reason)
    if not fileExists(chk.absPath):
      return (false, %*{"rule": r, "path": rel, "exists": false}, "missing file: " & rel)
    let body = readFile(chk.absPath)
    let nonEmpty = body.strip().len > 0
    return (nonEmpty, %*{"rule": r, "path": rel, "size": body.len},
            if nonEmpty: "non-empty file: " & rel else: "empty file: " & rel)

  if r.startsWith("non_comment_code:"):
    let rel = r["non_comment_code:".len .. ^1].strip()
    let chk = isStrictlyInsideTree(rel, treeDir)
    if not chk.ok:
      return (false, %*{"rule": r, "reason": chk.reason}, chk.reason)
    if not fileExists(chk.absPath):
      return (false, %*{"rule": r, "path": rel, "exists": false}, "missing file: " & rel)
    let ext = splitFile(chk.absPath).ext
    let stripped = stripCodeComments(readFile(chk.absPath), ext, stripStrings = false)
    let hasCode = stripped.strip().len > 0
    return (hasCode, %*{"rule": r, "path": rel, "code_chars": stripped.strip().len},
            if hasCode: "non-comment code present: " & rel
            else: "comment-only or empty source: " & rel)

  if r.startsWith("code_defines:"):
    let rest = r["code_defines:".len .. ^1]
    let sep = rest.find("::")
    if sep <= 0:
      return (false, %*{"rule": r, "reason": "malformed code_defines rule"},
              "malformed code_defines rule: " & r)
    let rel = rest[0 ..< sep].strip()
    let symsRaw = rest[sep + 2 .. ^1].strip()
    let chk = isStrictlyInsideTree(rel, treeDir)
    if not chk.ok:
      return (false, %*{"rule": r, "reason": chk.reason}, chk.reason)
    if not fileExists(chk.absPath):
      return (false, %*{"rule": r, "path": rel, "exists": false}, "missing file: " & rel)
    let ext = splitFile(chk.absPath).ext
    let stripped = stripCodeComments(readFile(chk.absPath), ext, stripStrings = true)
    var syms: seq[string] = @[]
    var missing: seq[string] = @[]
    for rawSym in symsRaw.split(','):
      let sym = rawSym.strip()
      if sym.len == 0: continue
      syms.add(sym)
      if not codeDefinesSymbol(stripped, ext, sym):
        missing.add(sym)
    if syms.len == 0:
      return (false, %*{"rule": r, "reason": "no symbols listed"}, "no symbols in code_defines")
    let ok = missing.len == 0
    return (ok, %*{"rule": r, "path": rel, "symbols": syms, "missing": missing},
            if ok: "all symbols defined in " & rel
            else: "missing definitions in " & rel & ": " & missing.join(", "))

  if r == "tree_manifest":
    let manifest = servedTreeManifest(treeDir)
    let count = manifest{"file_count"}.getInt(0)
    let ok = manifest{"hash"}.getStr("").len == 64 and count > 0
    return (ok, manifest,
            if ok: "tree manifest verified (" & $count & " files)"
            else: "empty or invalid tree manifest")

  (false, %*{"rule": r, "reason": "unknown_structural_rule"},
   "unknown structural rule (fail-closed): " & r)

proc nowMs(): int64 =
  int64(epochTime() * 1000.0)

type
  OracleCmdState = enum
    stWrapper
    stInterpreterOrTarget
    stTargetOnly
    stDataArgs

proc resolvedCmdPath(rawTok, effBase: string): string =
  if isAbsolute(rawTok): rawTok else: effBase / rawTok

proc validateAndNormalizeOracleCmd(cmd: seq[string];
                                   oraclePath, treeDir, checkId, baseDir: string): seq[string] =
  ## Enforce P1 oracle isolation via a strict 4-state structural DFA:
  ##   [env (SAFE_KEY=VALUE)*]* -> [AllowlistedNonShellInterpreter]? -> <oraclePath> -> [DataArgs]*
  ## Zero heuristic inline-code regexes or substring blacklists.
  if cmd.len == 0:
    raise newFactoryError(fecOracleBoundaryViolation,
      "oracle cmd must not be empty when invoking validator",
      phase = "checks", refs = @[checkId])

  let treeAbs = absolutePath(treeDir)
  let treeLex = stripTrailingSlash(normalizedPath(treeAbs))
  let treeCanon = canonicalPath(treeAbs)
  let effBase = if baseDir.len > 0: baseDir else: getCurrentDir()
  let canonOracle = canonicalPath(oraclePath)
  let absOracle = absolutePath(oraclePath)

  proc checkPathAgainstTree(rawPath: string): tuple[inside, exactRoot: bool; resolved: string] =
    let primary = if isAbsolute(rawPath): rawPath else: effBase / rawPath
    let primaryLex = stripTrailingSlash(normalizedPath(primary))
    let primaryCanon = canonicalPath(primary)
    var candidates = @[primary]
    if not isAbsolute(rawPath):
      candidates.add(treeDir / rawPath)
    for cand in candidates:
      let candLex = stripTrailingSlash(normalizedPath(cand))
      let candCanon = canonicalPath(cand)
      if isPathInsideOrEqual(candCanon, treeCanon) or
         isPathInsideOrEqual(candLex, treeCanon) or
         isPathInsideOrEqual(candCanon, treeLex) or
         isPathInsideOrEqual(candLex, treeLex):
        let exact = (
          rawPath != "." and rawPath != "./" and
          primaryCanon == treeCanon and primaryLex == treeLex
        )
        return (true, exact, candCanon)
    (false, false, "")

  proc assertExeOutsideTree(rawTok: string): string =
    if rawTok.contains('/') or rawTok.contains('\\'):
      let chk = checkPathAgainstTree(rawTok)
      if chk.inside:
        raise newFactoryError(fecOracleBoundaryViolation,
          "oracle executable inside candidate tree: " & rawTok & " (resolved=" & chk.resolved & ")",
          phase = "checks", refs = @[checkId, chk.resolved, treeCanon])
      let res = resolvedCmdPath(rawTok, effBase)
      assertOracleOutsideTree(res, treeDir, checkId, effBase)
      return absolutePath(res)
    else:
      if fileExists(treeDir / rawTok) or symlinkExists(treeDir / rawTok) or dirExists(treeDir / rawTok):
        raise newFactoryError(fecOracleBoundaryViolation,
          "oracle executable shadowed inside candidate tree: " & rawTok,
          phase = "checks", refs = @[checkId, rawTok, treeCanon])
      let fe = findExe(rawTok)
      if fe.len == 0:
        raise newFactoryError(fecOracleBoundaryViolation,
          "oracle executable not found on PATH: " & rawTok,
          phase = "checks", refs = @[checkId, rawTok, treeCanon])
      let chk = checkPathAgainstTree(fe)
      if chk.inside:
        raise newFactoryError(fecOracleBoundaryViolation,
          "oracle executable resolves inside candidate tree: " & fe,
          phase = "checks", refs = @[checkId, chk.resolved, treeCanon])
      assertOracleOutsideTree(fe, treeDir, checkId, effBase)
      return fe

  proc verifyAndNormalizeTarget(rawTok: string): string =
    if not (rawTok.contains('/') or rawTok.contains('\\')):
      if fileExists(treeDir / rawTok) or symlinkExists(treeDir / rawTok) or dirExists(treeDir / rawTok):
        raise newFactoryError(fecOracleBoundaryViolation,
          "oracle target shadowed inside candidate tree: " & rawTok,
          phase = "checks", refs = @[checkId, rawTok, treeCanon])
    assertOracleOutsideTree(rawTok, treeDir, checkId, effBase)
    let resolved = resolvedCmdPath(rawTok, effBase)
    let canonResolved = canonicalPath(resolved)
    if canonOracle.len == 0 or canonResolved != canonOracle:
      raise newFactoryError(fecOracleBoundaryViolation,
        "ckOracle cmd target must match validated oracle_ref (" & canonOracle &
        "), got: " & rawTok & " (resolved=" & canonResolved & ")",
        phase = "checks", refs = @[checkId, canonResolved, canonOracle])
    absOracle

  var state = stWrapper
  var seenEnv = false
  var idx = 0
  while idx < cmd.len:
    let raw = cmd[idx]
    let tok = raw.strip()

    case state
    of stWrapper:
      if tok.len == 0:
        raise newFactoryError(fecOracleBoundaryViolation,
          "empty token in ckOracle cmd before target",
          phase = "checks", refs = @[checkId, treeCanon])
      if extractFilename(tok).toLowerAscii() == "env":
        let normEnv = assertExeOutsideTree(tok)
        if extractFilename(canonicalPath(normEnv)).toLowerAscii() != "env":
          raise newFactoryError(fecOracleBoundaryViolation,
            "env wrapper resolves to non-env binary: " & canonicalPath(normEnv),
            phase = "checks", refs = @[checkId, canonicalPath(normEnv), treeCanon])
        result.add(normEnv)
        seenEnv = true
        inc idx
        continue
      var k, v: string
      if seenEnv and isValidEnvAssign(raw, k, v):
        if isDangerousOracleEnvKey(k):
          raise newFactoryError(fecOracleBoundaryViolation,
            "dangerous env var forbidden in ckOracle cmd: " & k,
            phase = "checks", refs = @[checkId, k, treeCanon])
        result.add(raw)
        inc idx
        continue
      state = stInterpreterOrTarget

    of stInterpreterOrTarget:
      if tok.len == 0:
        raise newFactoryError(fecOracleBoundaryViolation,
          "empty token in ckOracle cmd before target",
          phase = "checks", refs = @[checkId, treeCanon])
      if tok.startsWith("-"):
        raise newFactoryError(fecOracleBoundaryViolation,
          "flags forbidden before ckOracle target: " & tok,
          phase = "checks", refs = @[checkId, tok, treeCanon])
      if isAllowlistedOracleInterpreter(tok):
        let normInterp = assertExeOutsideTree(tok)
        let canonInterp = canonicalPath(normInterp)
        if not isAllowlistedOracleInterpreter(canonInterp):
          raise newFactoryError(fecOracleBoundaryViolation,
            "oracle interpreter resolves to non-allowlisted binary: " & canonInterp,
            phase = "checks", refs = @[checkId, canonInterp, treeCanon])
        result.add(normInterp)
        state = stTargetOnly
        inc idx
      else:
        result.add(verifyAndNormalizeTarget(tok))
        state = stDataArgs
        inc idx

    of stTargetOnly:
      if tok.len == 0:
        raise newFactoryError(fecOracleBoundaryViolation,
          "empty token in ckOracle cmd at target position",
          phase = "checks", refs = @[checkId, treeCanon])
      if tok.startsWith("-"):
        raise newFactoryError(fecOracleBoundaryViolation,
          "interpreter flags forbidden before ckOracle target: " & tok,
          phase = "checks", refs = @[checkId, tok, treeCanon])
      result.add(verifyAndNormalizeTarget(tok))
      state = stDataArgs
      inc idx

    of stDataArgs:
      if tok.startsWith("-"):
        let eqFlag = tok.find('=')
        if eqFlag > 0:
          let rhs = tok[eqFlag + 1 .. ^1].strip()
          if rhs.len > 0:
            let chk = checkPathAgainstTree(rhs)
            if chk.inside and not chk.exactRoot:
              raise newFactoryError(fecOracleBoundaryViolation,
                "oracle data flag path inside candidate tree: " & tok,
                phase = "checks", refs = @[checkId, chk.resolved, treeCanon])
        result.add(raw)
        inc idx
      elif tok.len > 0:
        let chk = checkPathAgainstTree(tok)
        if chk.inside and not chk.exactRoot:
          raise newFactoryError(fecOracleBoundaryViolation,
            "oracle data arg inside candidate modifiable tree: " & tok &
            " (resolved=" & chk.resolved & ", tree=" & treeCanon & ")",
            phase = "checks", refs = @[checkId, chk.resolved, treeCanon])
        result.add(raw)
        inc idx
      else:
        result.add(raw)
        inc idx

  if state != stDataArgs:
    raise newFactoryError(fecOracleBoundaryViolation,
      "ckOracle cmd did not reach validated oracle_ref target",
      phase = "checks", refs = @[checkId, canonOracle, treeCanon])

method readObservation*(r: LocalCheckRunner; id: ArtifactRef): string =
  if r.artifacts.isNil or ($id).strip().len == 0:
    return ""
  try:
    r.artifacts.read(id)
  except CatchableError:
    ""

proc commandCaseTargetError(parsed: CommandCase; treeDir: string): string =
  for rel in parsed.requiredFiles:
    let hit = isStrictlyInsideTree(rel, treeDir)
    if not hit.ok or pathSkipped(rel) or not fileExists(hit.absPath):
      return "command_case required local file unavailable: " & rel
  for rel in parsed.requiredDirs:
    let hit = isStrictlyInsideTree(rel, treeDir)
    if not hit.ok or pathSkipped(rel) or not dirExists(hit.absPath):
      return "command_case required local directory unavailable: " & rel
  if parsed.moduleAlternatives.len > 0:
    var found = false
    for rel in parsed.moduleAlternatives:
      let hit = isStrictlyInsideTree(rel, treeDir)
      if not hit.ok or pathSkipped(rel): return "command_case unsafe module target: " & rel
      if fileExists(hit.absPath): found = true
    if not found: return "command_case module not found in candidate tree"

proc privateInputsIntact(manifest: JsonNode; inputDir: string): bool =
  try:
    if not dirExists(inputDir) or symlinkExists(inputDir): return false
    var files: seq[JsonNode]
    for item in manifest{"fixture_files"}.getElems: files.add(item)
    if manifest{"stdin"}.kind == JObject: files.add(manifest["stdin"])
    for item in files:
      let path = item{"path"}.getStr
      if not fileExists(path) or symlinkExists(path) or
         not isPathInsideOrEqual(canonicalPath(path), canonicalPath(inputDir)):
        return false
      let bytes = readFile(path)
      if bytes.len != item{"bytes"}.getInt(-1) or
         caseCanonical.sha256Hex(bytes) != item{"sha256"}.getStr:
        return false
    return true
  except CatchableError:
    return false

proc writePrivateCaseInput(path, data: string) =
  writeFile(path,data)
  when defined(posix):
    setFilePermissions(path,{fpUserRead})

method runCheck*(r: LocalCheckRunner; spec: CheckSpec;
                 treeDir: string; treeId: TreeId): CheckResult =
  let effTreeId =
    if ($treeId).strip().len > 0: treeId
    else: treeIdForDir(treeDir)
  let ranAtMs = nowMs()
  result = CheckResult(
    schema: CheckResultSchema,
    checkId: spec.checkId,
    kind: spec.kind,
    status: csFailed,
    outcome: coFail,
    treeRef: effTreeId,
    observation: artifactRef(""),
    exitCode: -1,
    ranAt: ranAtMs,
    diagnostic: ""
  )

  if ($spec.checkId).strip().len == 0:
    let obs = %*{"kind": $spec.kind, "error": "check_id must be non-empty"}
    result.observation = r.artifacts.put($obs, "application/json", "check:invalid").id
    result.diagnostic = "check_id must be non-empty"
    return

  if not dirExists(treeDir):
    let obs = %*{"kind": $spec.kind, "check_id": $spec.checkId, "tree_dir": treeDir,
                 "error": "tree_dir does not exist"}
    result.observation = r.artifacts.put($obs, "application/json", "check:" & $spec.checkId).id
    result.diagnostic = "tree_dir does not exist: " & treeDir
    return

  case spec.kind
  of ckCommand:
    if spec.cmd.len == 0 or spec.cmd[0].strip().len == 0:
      let obs = %*{"kind": "command", "check_id": $spec.checkId, "error": "empty cmd"}
      result.observation = r.artifacts.put($obs, "application/json", "check:" & $spec.checkId).id
      result.diagnostic = "config:command check requires non-empty cmd"
      return
    let typed = isCommandCase(spec.expect.customRule) or isCommandCase($spec.checkId)
    var parsed: CommandCase
    if typed:
      parsed = parseCommandCase($spec.checkId)
      var err = parsed.reason
      if parsed.ok:
        if spec.cmd != parsed.spec.cmd or spec.expect.customRule != $spec.checkId or
           not spec.expect.hasExitCode or spec.expect.exitCode != parsed.spec.expect.exitCode or
           spec.timeoutMs != parsed.spec.timeoutMs:
          err = "command_case CheckSpec differs from admitted token"
        elif treeIdForDir(treeDir) != effTreeId:
          err = "command_case tree identity changed before execution"
        else:
          err = commandCaseTargetError(parsed, treeDir)
      if not parsed.ok or err.len > 0:
        result.status = csNotExecuted
        result.diagnostic = err
        result.observation = r.artifacts.put($(%*{"kind": "command",
          "check_id": $spec.checkId, "tree_id": $effTreeId, "spawn_ok": false,
          "error": err}), "application/json", "check:" & $spec.checkId).id
        return
    let cmdExpanded = expandCheckCmdTokens(spec.cmd, treeDir)
    var cmdEnv: seq[(string, string)] = @[]
    for pair in r.extraEnv:
      if not typed or not isDangerousOracleEnvKey(pair[0]): cmdEnv.add(pair)
    cmdEnv.add(("NF_CANDIDATE_TREE", absolutePath(treeDir)))
    cmdEnv.add(("NF_TREE_ID", $effTreeId))
    # Secrets are always dropped in runProcessCaptured. Do NOT enable
    # stripDangerEnv here — that oracle sanitizer breaks toolchain PATH/HOME
    # for go/node checks (E2E-T4-FA1-002 verify_failed regression).
    var cap: ProcessCaptureResult
    var buildObs: JsonNode = nil
    var executedCmd = cmdExpanded
    var binaryHash = ""
    var buildError = ""
    var buildDir = ""
    var inputDir = ""
    var inputManifest: JsonNode = nil
    var stdinPath = ""
    var inputsIntact = true
    defer:
      if inputDir.len > 0:
        try: removeDir(inputDir)
        except CatchableError: discard
      if buildDir.len > 0:
        try: removeDir(buildDir)
        except CatchableError: discard
    if typed and parsed.hasIndependentInputs:
      try:
        inputDir = createTempDir("nf-case-inputs-","")
        if isDirSegmentInsideTree(inputDir,treeDir):
          raise newException(IOError,"input directory must be outside candidate tree")
        when defined(posix):
          setFilePermissions(inputDir,{fpUserRead,fpUserWrite,fpUserExec})
        inputManifest = caseInputManifest(parsed,inputDir)
        for item in inputManifest["fixture_files"]:
          writePrivateCaseInput(item["path"].getStr,parsed.payload["fixture_inputs"][item["name"].getStr].getStr)
        if parsed.payload.hasKey("stdin_text"):
          stdinPath = inputManifest["stdin"]["path"].getStr
          writePrivateCaseInput(stdinPath,parsed.payload["stdin_text"].getStr)
        inputsIntact = privateInputsIntact(inputManifest,inputDir)
        if not inputsIntact:
          raise newException(IOError,"independent input preimage mismatch")
      except CatchableError as e:
        buildError = "command_case input preparation failed: " & e.msg
        inputsIntact = false
    if buildError.len > 0:
      cap = ProcessCaptureResult(exitCode: -1)
      executedCmd = @[]
    elif typed and parsed.compiler.len > 0:
      executedCmd = @[]
      cap = ProcessCaptureResult(exitCode: -1)
      try:
        let compiler = findExe(parsed.compiler)
        if compiler.len == 0 or not compiler.isAbsolute or isDirSegmentInsideTree(compiler, treeDir):
          raise newException(IOError, "trusted host compiler unavailable: " & parsed.compiler)
        buildDir = createTempDir("nf-case-build-", "")
        if isDirSegmentInsideTree(buildDir, treeDir):
          raise newException(IOError, "compiler output directory must be outside candidate tree")
        when defined(posix):
          setFilePermissions(buildDir, {fpUserRead, fpUserWrite, fpUserExec})
        let commands = compiledCaseCommands(parsed, compiler, buildDir)
        # No recipe-supplied compiler environment. Inherited environment is
        # sanitized by the existing runner, plus explicit offline Go settings.
        var compileEnv = @[("NF_CANDIDATE_TREE", absolutePath(treeDir)),
          ("NF_TREE_ID", $effTreeId), ("TMPDIR", buildDir), ("TEMP", buildDir), ("TMP", buildDir)]
        if parsed.compiler == "go":
          compileEnv.add(@[("GOENV","off"),("GOWORK","off"),("GOFLAGS",""),
            ("GO111MODULE","off"),("GOPROXY","off"),("GOSUMDB","off"),
            ("GOTOOLCHAIN","local"),("CGO_ENABLED","0"),("GOOS",""),("GOARCH",""),
            ("GOROOT",""),("GOEXPERIMENT",""),("GOCACHE",buildDir / "gocache"),
            ("GOPATH",buildDir / "gopath"),("GOMODCACHE",buildDir / "gomodcache"),
            ("GOTMPDIR",buildDir)])
        let built = runProcessCaptured(commands.build, treeDir, parsed.compileTimeoutMs,
          compileEnv, stripDangerEnv = true, sanitizeTreeDir = treeDir, closeNetwork = true)
        let builtTree = $treeIdForDir(treeDir)
        buildObs = %*{"cmd": commands.build, "spawn_ok": built.spawnOk,
          "timed_out": built.timedOut, "exit_code": built.exitCode,
          "stdout": built.stdoutText, "stderr": built.stderrText,
          "error": built.errorMsg, "tree_id_after": builtTree}
        if not built.spawnOk or built.timedOut or built.exitCode != 0:
          buildError = "command_case compilation failed or timed out"
        elif builtTree != $effTreeId:
          buildError = "command_case compilation changed candidate tree"
        elif not fileExists(commands.run[0]) or symlinkExists(commands.run[0]):
          buildError = "command_case compiler did not produce regular executable"
        elif parsed.hasIndependentInputs and not privateInputsIntact(inputManifest,inputDir):
          buildError = "command_case compilation changed independent inputs"
        else:
          binaryHash = caseCanonical.sha256Hex(readFile(commands.run[0]))
          executedCmd = materializedCaseArgv(parsed, commands.run, inputDir)
          cap = runProcessCaptured(executedCmd, treeDir, spec.timeoutMs,
            cmdEnv, stripDangerEnv = true, sanitizeTreeDir = treeDir, closeNetwork = true,
            stdinPath = stdinPath)
          if not fileExists(commands.run[0]) or symlinkExists(commands.run[0]) or
             caseCanonical.sha256Hex(readFile(commands.run[0])) != binaryHash:
            buildError = "command_case compiled executable changed during execution"
      except CatchableError as e:
        buildError = "command_case compilation unavailable: " & e.msg
    else:
      if typed: executedCmd = materializedCaseArgv(parsed,cmdExpanded,inputDir)
      cap = runProcessCaptured(
        executedCmd, treeDir,
        if spec.timeoutMs > 0: spec.timeoutMs else: r.defaultTimeoutMs,
        cmdEnv,
        stripDangerEnv = typed, sanitizeTreeDir = (if typed: treeDir else: ""),
        closeNetwork = true, stdinPath = stdinPath)
    if typed and parsed.hasIndependentInputs:
      inputsIntact = inputsIntact and privateInputsIntact(inputManifest,inputDir)
      if not inputsIntact:
        buildError = "command_case independent input integrity lost"
    result.exitCode = cap.exitCode
    var failures: seq[string] = @[]
    if buildError.len > 0:
      failures.add(buildError)
      result.status = csFailed
    elif not cap.spawnOk:
      failures.add("spawn failed: " & cap.errorMsg)
      result.status = csFailed
    elif cap.timedOut:
      failures.add("command timed out")
      result.status = csFailed
    else:
      result.status = csExecuted
      failures = evaluateExpectation(
        ckCommand, spec.expect, treeDir, cap.exitCode, cap.stdoutText, cap.stderrText)
    let afterTree = if typed: $treeIdForDir(treeDir) else: ""
    if typed and afterTree != $effTreeId:
      result.status = csFailed
      failures.add("command_case changed candidate tree during verification")
    result.outcome = if result.status == csExecuted and failures.len == 0: coPass else: coFail
    # For compiled cases the runtime may never have been dispatched. Its
    # empty ProcessCaptureResult must not turn a compiler error into spawn.
    if typed and (afterTree != $effTreeId or not inputsIntact or
                  "changed" in buildError or "integrity" in buildError):
      result.diagnostic = "integrity:" & failures.join("; ")
    elif typed and buildError.len > 0:
      if buildObs != nil and buildObs{"timed_out"}.getBool:
        result.diagnostic = "timeout: compilation exceeded timeout"
      elif buildObs != nil and buildObs{"spawn_ok"}.getBool and
           buildObs{"exit_code"}.getInt(-1) != 0:
        result.diagnostic = "compile:" & buildError
      else:
        result.diagnostic = "config:" & buildError
    else:
      result.diagnostic = classifyCheckDiagnostic(
        cap.spawnOk, cap.timedOut, cap.errorMsg, failures)
    let obs = %*{
      "kind": "command",
      "check_id": $spec.checkId,
      "tree_id": $effTreeId,
      "cmd": cmdExpanded,
      "working_dir": absolutePath(treeDir),
      "spawn_ok": cap.spawnOk,
      "timed_out": cap.timedOut,
      "exit_code": cap.exitCode,
      "stdout": cap.stdoutText,
      "stderr": cap.stderrText,
      "expect_failures": failures
    }
    if typed:
      obs["tree_id_after"] = %afterTree
      if parsed.hasIndependentInputs:
        obs["input_dir"] = %inputDir
        obs["inputs"] = if inputManifest.isNil: newJNull() else: inputManifest
        obs["inputs_intact"] = %inputsIntact
        obs["execution_cmd"] = %executedCmd
      if parsed.compiler.len > 0:
        obs["compile"] = if buildObs.isNil: newJNull() else: buildObs
        obs["execution_cmd"] = %executedCmd
        obs["binary_sha256"] = %binaryHash
    result.observation = r.artifacts.put($obs, "application/json", "check:" & $spec.checkId).id

  of ckStructural:
    let rule =
      if spec.structuralRule.strip().len > 0: spec.structuralRule.strip()
      else: spec.expect.customRule.strip()
    var expectFail = evaluateExpectation(ckStructural, spec.expect, treeDir, 0, "", "")
    var ruleRes = (ok: true, detail: newJObject(), msg: "")
    if rule.len > 0:
      ruleRes = evaluateStructuralRule(rule, treeDir)
      if not ruleRes.ok:
        expectFail.add(ruleRes.msg)
    elif spec.expect.expectedArtifacts.len == 0:
      expectFail.add("structural check missing rule or expected_artifacts")
    result.exitCode = if expectFail.len == 0: 0 else: 1
    result.status = if ruleRes.detail{"reason"}.getStr == "unknown_structural_rule": csFailed else: csExecuted
    result.outcome = if result.status == csExecuted and expectFail.len == 0: coPass else: coFail
    result.diagnostic = expectFail.join("; ")
    let obs = %*{
      "kind": "structural",
      "check_id": $spec.checkId,
      "tree_id": $effTreeId,
      "structural_rule": rule,
      "rule_detail": ruleRes.detail,
      "expect_failures": expectFail
    }
    result.observation = r.artifacts.put($obs, "application/json", "check:" & $spec.checkId).id

  of ckOracle:
    let rawOracle = $spec.oracleRef
    let trimmedOracle = rawOracle.strip()
    var tempDir = ""
    var oracleWorkDir = ""
    var oraclePath = ""
    try:
      if trimmedOracle.startsWith("art-"):
        if spec.cmd.len > 0:
          raise newFactoryError(fecOracleBoundaryViolation,
            "ckOracle with art- oracle_ref forbids custom cmd; leave cmd empty",
            phase = "checks", refs = @[$spec.checkId, rawOracle])
        let bytes = r.artifacts.read(spec.oracleRef)
        tempDir = createTempDir("nf-oracle-mat-", "")
        oraclePath = tempDir / "oracle_exec"
        writeFile(oraclePath, bytes)
        setFilePermissions(oraclePath, {fpUserRead, fpUserWrite, fpUserExec})
        assertOracleOutsideTree(oraclePath, treeDir, $spec.checkId, tempDir)
      else:
        assertOracleOutsideTree(rawOracle, treeDir, $spec.checkId, r.oracleBaseDir)
        let base = if r.oracleBaseDir.len > 0: r.oracleBaseDir else: getCurrentDir()
        oraclePath = absolutePath(
          if isAbsolute(trimmedOracle): trimmedOracle
          else: base / trimmedOracle
        )
        if isInterpreterOrWrapperExe(oraclePath) or
           isInterpreterOrWrapperExe(canonicalPath(oraclePath)):
          raise newFactoryError(fecOracleBoundaryViolation,
            "oracle_ref cannot target an interpreter, shell, or wrapper: " & trimmedOracle,
            phase = "checks", refs = @[$spec.checkId, canonicalPath(oraclePath)])

      ## Expand explicit tree tokens before validation (no silent argv inventing).
      let cmdExpanded = expandCheckCmdTokens(spec.cmd, treeDir)
      let cmdToRun =
        if cmdExpanded.len > 0:
          validateAndNormalizeOracleCmd(cmdExpanded, oraclePath, treeDir, $spec.checkId, r.oracleBaseDir)
        elif oraclePath.endsWith(".py"):
          let py = findExe("python3")
          if py.len == 0: @["python3", "-E", "-s", oraclePath]
          else: @[py, "-E", "-s", oraclePath]
        else:
          @[oraclePath]

      oracleWorkDir = createTempDir("nf-oracle-cwd-", "")
      setFilePermissions(oracleWorkDir, {fpUserRead, fpUserWrite, fpUserExec})
      assertOracleOutsideTree(oracleWorkDir, treeDir, $spec.checkId, oracleWorkDir)

      var oracleEnv: seq[(string, string)] = @[]
      for (k, v) in r.extraEnv:
        if not isDangerousOracleEnvKey(k):
          oracleEnv.add((k, v))
      oracleEnv.add(("NF_CANDIDATE_TREE", absolutePath(treeDir)))
      oracleEnv.add(("NF_TREE_ID", $effTreeId))
      let cap = runProcessCaptured(
        cmdToRun,
        oracleWorkDir,
        if spec.timeoutMs > 0: spec.timeoutMs else: r.defaultTimeoutMs,
        oracleEnv,
        stripDangerEnv = true,
        sanitizeTreeDir = treeDir
      )
      result.exitCode = cap.exitCode
      var failures: seq[string] = @[]
      if not cap.spawnOk:
        failures.add("oracle spawn failed: " & cap.errorMsg)
        result.status = csFailed
      elif cap.timedOut:
        failures.add("oracle timed out")
        result.status = csFailed
      else:
        result.status = csExecuted
        failures = evaluateExpectation(
          ckOracle, spec.expect, treeDir, cap.exitCode, cap.stdoutText, cap.stderrText)
      result.outcome = if result.status == csExecuted and failures.len == 0: coPass else: coFail
      result.diagnostic = classifyCheckDiagnostic(
        cap.spawnOk, cap.timedOut, cap.errorMsg, failures)
      let obs = %*{
        "kind": "oracle",
        "check_id": $spec.checkId,
        "tree_id": $effTreeId,
        "oracle_ref": rawOracle,
        "oracle_resolved": canonicalPath(oraclePath),
        "working_dir": oracleWorkDir,
        "cmd": cmdToRun,
        "spawn_ok": cap.spawnOk,
        "timed_out": cap.timedOut,
        "exit_code": cap.exitCode,
        "stdout": cap.stdoutText,
        "stderr": cap.stderrText,
        "expect_failures": failures
      }
      result.observation = r.artifacts.put($obs, "application/json", "check:" & $spec.checkId).id
    finally:
      if tempDir.len > 0 and dirExists(tempDir):
        try:
          removeDir(tempDir)
        except CatchableError:
          discard
      if oracleWorkDir.len > 0 and dirExists(oracleWorkDir):
        try:
          removeDir(oracleWorkDir)
        except CatchableError:
          discard
