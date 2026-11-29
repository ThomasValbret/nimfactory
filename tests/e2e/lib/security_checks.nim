## Security, key-isolation, read-only SDK, OSS license, and no-inject compliance audits.

import std/[algorithm, json, os, osproc, streams, strutils]

const
  OsiOpenSourceLicenses* = [
    "Apache-2.0",
    "MIT",
    "BSD-2-Clause",
    "BSD-3-Clause",
    "ISC",
    "MPL-2.0",
    "GPL-2.0-only",
    "GPL-3.0-only",
    "LGPL-2.1-only",
    "LGPL-3.0-only",
    "GPL-3.0-or-later",
    "LGPL-3.0-or-later",
    "Unlicense",
    "Zlib",
  ]

  ProprietaryMarkers* = [
    "proprietary",
    "commercial license",
    "all rights reserved",
    "non-free",
    "closed source",
  ]

type
  SecurityCheckResult* = object
    checkId*: string
    name*: string
    ok*: bool
    status*: string ## "PASS" | "FAIL" | "SKIP_UNAVAILABLE"
    findings*: seq[string]
    details*: JsonNode

proc toJson*(r: SecurityCheckResult): JsonNode =
  result = newJObject()
  result["check_id"] = %r.checkId
  result["details"] = if r.details.isNil: newJObject() else: r.details
  result["findings"] = %r.findings
  result["name"] = %r.name
  result["ok"] = %r.ok
  result["status"] = %r.status

proc runGit(repo: string; args: openArray[string]): tuple[output: string, exitCode: int] =
  let p = startProcess(
    "git",
    args = @["-C", repo] & @args,
    options = {poUsePath, poStdErrToStdOut},
  )
  let output = p.outputStream.readAll()
  let rc = p.waitForExit()
  p.close()
  (output, rc)

proc runGitStdoutOnly(repo: string; args: openArray[string]): tuple[output: string, exitCode: int] =
  let p = startProcess(
    "git",
    args = @["-C", repo] & @args,
    options = {poUsePath},
  )
  let output = p.outputStream.readAll()
  discard p.errorStream.readAll()
  let rc = p.waitForExit()
  p.close()
  (output, rc)

proc checkKeysSecurity*(repoRoot: string): SecurityCheckResult =
  ## Verify .keys is gitignored, untracked, and absent from git history (never reads .keys).
  var findings: seq[string] = @[]
  var details = newJObject()

  let gitignore = repoRoot / ".gitignore"
  if not fileExists(gitignore):
    findings.add("Missing .gitignore file")
  else:
    var hasKeysIgnore = false
    for line in readFile(gitignore).splitLines():
      let entry = line.strip()
      if entry in [".keys", "/.keys", ".keys/", "/.keys/"]:
        hasKeysIgnore = true
        break
    if not hasKeysIgnore:
      findings.add(".gitignore does not contain '.keys' entry")
    details["gitignore_has_keys"] = %hasKeysIgnore

  let isGit = dirExists(repoRoot / ".git") or fileExists(repoRoot / ".git")
  details["is_git_repo"] = %isGit
  if isGit:
    let lsRes = runGitStdoutOnly(repoRoot, ["ls-files", "--", ".keys", ".keys/"])
    var tracked: seq[string] = @[]
    for ln in lsRes.output.splitLines():
      if ln.strip().len > 0:
        tracked.add(ln)
    details["tracked_keys_files"] = %tracked
    if tracked.len > 0:
      findings.add(".keys is tracked by git: " & $tracked)

    let hasHead = runGit(repoRoot, ["rev-parse", "--verify", "HEAD"]).exitCode == 0
    if hasHead:
      let logRes = runGitStdoutOnly(repoRoot, ["log", "--all", "--full-history", "--oneline", "--", ".keys"])
      var historyHits: seq[string] = @[]
      for ln in logRes.output.splitLines():
        if ln.strip().len > 0:
          historyHits.add(ln)
      details["history_hits_count"] = %historyHits.len
      if historyHits.len > 0:
        findings.add(".keys appears in git history (" & $historyHits.len & " commits)")
    else:
      details["history_hits_count"] = %0

  let ok = findings.len == 0
  SecurityCheckResult(
    checkId: "SEC-KEYS-01",
    name: "keys_gitignore_untracked_history",
    ok: ok,
    status: if ok: "PASS" else: "FAIL",
    findings: findings,
    details: details,
  )

proc parseSourceRevision(repoRoot: string): seq[(string, string)] =
  let revFile = repoRoot / "SOURCE_REVISION"
  if not fileExists(revFile):
    return @[]
  for line in readFile(revFile).splitLines():
    let stripped = line.strip()
    if stripped.len == 0 or stripped.startsWith("#"):
      continue
    if '=' in stripped:
      let parts = stripped.split("=", maxsplit = 1)
      result.add((parts[0].strip(), parts[1].strip()))
    elif ':' in stripped:
      let parts = stripped.split(":", maxsplit = 1)
      result.add((parts[0].strip(), parts[1].strip()))

proc checkSdkReadonly*(repoRoot: string; sdkDirs: seq[string] = @[]): SecurityCheckResult =
  ## Verify NimAgentLibrary and nimgraph are unmodified when present.
  let candidates =
    if sdkDirs.len > 0:
      sdkDirs
    else:
      @[
        repoRoot / "vendor" / "NimAgentLibrary",
        repoRoot / "vendor" / "nimgraph",
        "/opt/NimAgentLibrary",
        "/opt/nimgraph",
      ]

  let pins = parseSourceRevision(repoRoot)
  var findings: seq[string] = @[]
  var inspected = newJArray()

  for sdkPath in candidates:
    if not dirExists(sdkPath) and not fileExists(sdkPath):
      continue
    var entry = newJObject()
    entry["path"] = %sdkPath
    if dirExists(sdkPath / ".git") or fileExists(sdkPath / ".git"):
      let statusRes = runGitStdoutOnly(sdkPath, ["status", "--porcelain"])
      var dirtyLines: seq[string] = @[]
      for ln in statusRes.output.splitLines():
        if ln.strip().len > 0:
          dirtyLines.add(ln)
      let headRes = runGitStdoutOnly(sdkPath, ["rev-parse", "HEAD"])
      let headSha = if headRes.exitCode == 0: headRes.output.strip() else: ""
      entry["git_dirty"] = %(dirtyLines.len > 0)
      entry["head_sha"] = %headSha
      if dirtyLines.len > 0:
        findings.add("Read-only SDK " & sdkPath & " has uncommitted modifications")
      let sdkName = extractFilename(sdkPath)
      for (keyName, expectedSha) in pins:
        if sdkName.toLowerAscii() in keyName.toLowerAscii() and headSha.len > 0 and expectedSha.len > 0:
          if not headSha.startsWith(expectedSha) and not expectedSha.startsWith(headSha):
            findings.add("SDK " & sdkName & " HEAD " & headSha & " != pinned " & expectedSha)
    else:
      entry["git_repo"] = %false
    inspected.add(entry)

  var details = newJObject()
  details["inspected"] = inspected
  var pinsObj = newJObject()
  for (k, v) in pins:
    pinsObj[k] = %v
  details["source_revision_pins"] = pinsObj
  if inspected.len == 0:
    details["note"] = %"not_present_in_sandbox"

  let ok = findings.len == 0
  SecurityCheckResult(
    checkId: "SEC-SDK-02",
    name: "sdk_readonly_unmodified",
    ok: ok,
    status: if ok: "PASS" else: "FAIL",
    findings: findings,
    details: details,
  )

proc extractNimbleQuotedDirective(line: string; keyword: string): tuple[matched: bool, value: string] =
  let s = line.strip(leading = true, trailing = false)
  if not s.startsWith(keyword):
    return (false, "")
  var i = keyword.len
  if i >= s.len or s[i] notin {' ', '\t', '='}:
    return (false, "")
  while i < s.len and s[i] in {' ', '\t'}:
    inc i
  if keyword == "license":
    if i >= s.len or s[i] != '=':
      return (false, "")
    inc i
    while i < s.len and s[i] in {' ', '\t'}:
      inc i
  else:
    if i == keyword.len:
      return (false, "")
  if i >= s.len or s[i] != '"':
    return (false, "")
  inc i
  let startIdx = i
  while i < s.len and s[i] != '"':
    inc i
  if i >= s.len:
    return (false, "")
  (true, s[startIdx ..< i])

proc checkOssLicense*(repoRoot: string): SecurityCheckResult =
  ## Verify open-source license compliance on manifests and LICENSE files.
  var findings: seq[string] = @[]
  var docNotes: seq[string] = @[]
  var details = newJObject()

  var nimbleFiles: seq[string] = @[]
  for kind, path in walkDir(repoRoot):
    if kind in {pcFile, pcLinkToFile} and extractFilename(path).endsWith(".nimble"):
      nimbleFiles.add(path)
  nimbleFiles.sort()

  if nimbleFiles.len == 0:
    findings.add("No .nimble manifest found in repository root")

  for nf in nimbleFiles:
    let nfName = extractFilename(nf)
    let text = readFile(nf)
    var foundLicenses: seq[string] = @[]
    for line in text.splitLines():
      let lic = extractNimbleQuotedDirective(line, "license")
      if lic.matched:
        foundLicenses.add(lic.value.strip())
      let req = extractNimbleQuotedDirective(line, "requires")
      if req.matched:
        let reqVal = req.value.toLowerAscii()
        for marker in ProprietaryMarkers:
          if marker in reqVal:
            findings.add(nfName & ": proprietary dependency marker in requires '" & reqVal & "'")
    if foundLicenses.len == 0:
      findings.add(nfName & ": missing license declaration")
    else:
      details["nimble_license"] = %foundLicenses[0]
      if foundLicenses.len > 1:
        details["nimble_licenses"] = %foundLicenses
      for lic in foundLicenses:
        if lic notin OsiOpenSourceLicenses:
          findings.add(nfName & ": non-OSI or unrecognized license '" & lic & "'")

  var licFiles: seq[string] = @[]
  for kind, path in walkDir(repoRoot):
    if kind in {pcFile, pcLinkToFile} and extractFilename(path).startsWith("LICENSE"):
      licFiles.add(path)
  licFiles.sort()
  for licFile in licFiles:
    let contentLower = readFile(licFile).toLowerAscii()
    for marker in ProprietaryMarkers:
      if marker in contentLower:
        findings.add(extractFilename(licFile) & ": contains proprietary marker '" & marker & "'")

  let workingDoc = repoRoot / "docs" / "WORKING_DOCUMENT.md"
  if fileExists(workingDoc):
    let wdText = readFile(workingDoc)
    if "10.1" in wdText and "Proprietary" in wdText:
      docNotes.add(
        "docs/WORKING_DOCUMENT.md §10.1 discusses a pending proprietary license question; " &
          "nimfactory.nimble remains Apache-2.0 and ORIGINAL_REQUEST.md R3 requires 100% OSS."
      )

  details["doc_notes"] = %docNotes
  let ok = findings.len == 0
  SecurityCheckResult(
    checkId: "SEC-OSS-03",
    name: "oss_license_compliance",
    ok: ok,
    status: if ok: "PASS" else: "FAIL",
    findings: findings,
    details: details,
  )

proc matchesSkipTreeNamesDecl(line: string): bool =
  ## Exact match for: ^\s*(?:const|let|var)?\s*SkipTreeNames\*?\s*=\s*\[\s*(?:"[^";]*"(?:\s*,\s*"[^";]*")*)?\s*\]\s*$
  var i = 0
  let n = line.len
  while i < n and line[i] in {' ', '\t'}:
    inc i
  for kw in ["const", "let", "var"]:
    if i + kw.len <= n and line[i ..< i + kw.len] == kw and
       (i + kw.len == n or line[i + kw.len] in {' ', '\t'}):
      i += kw.len
      while i < n and line[i] in {' ', '\t'}:
        inc i
      break
  const ident = "SkipTreeNames"
  if i + ident.len > n or line[i ..< i + ident.len] != ident:
    return false
  i += ident.len
  if i < n and line[i] == '*':
    inc i
  while i < n and line[i] in {' ', '\t'}:
    inc i
  if i >= n or line[i] != '=':
    return false
  inc i
  while i < n and line[i] in {' ', '\t'}:
    inc i
  if i >= n or line[i] != '[':
    return false
  inc i
  while i < n and line[i] in {' ', '\t'}:
    inc i
  if i < n and line[i] == '"':
    while true:
      inc i # skip opening "
      while i < n and line[i] != '"':
        if line[i] == ';':
          return false
        inc i
      if i >= n:
        return false
      inc i # skip closing "
      while i < n and line[i] in {' ', '\t'}:
        inc i
      if i < n and line[i] == ',':
        inc i
        while i < n and line[i] in {' ', '\t'}:
          inc i
        if i >= n or line[i] != '"':
          return false
      else:
        break
  if i >= n or line[i] != ']':
    return false
  inc i
  while i < n and line[i] in {' ', '\t', '\r'}:
    inc i
  i == n

proc isWordChar(ch: char): bool {.inline.} =
  ch in {'a'..'z', 'A'..'Z', '0'..'9', '_'}

proc matchesInjectRef(line: string): bool =
  ## Pure-Nim equivalent of:
  ## (?:route\s*=\s*"inject"|--route\s+inject|step_[a-zA-Z0-9_]+\.json|\binjectDir\b|\binjectPath\b)
  let n = line.len
  for i in 0 ..< n:
    # 1. route\s*=\s*"inject"
    if i + 5 <= n and line[i ..< i + 5] == "route":
      var j = i + 5
      while j < n and line[j] in {' ', '\t'}:
        inc j
      if j < n and line[j] == '=':
        inc j
        while j < n and line[j] in {' ', '\t'}:
          inc j
        if j + 8 <= n and line[j ..< j + 8] == "\"inject\"":
          return true
    # 2. --route\s+inject
    if i + 7 <= n and line[i ..< i + 7] == "--route":
      var j = i + 7
      if j < n and line[j] in {' ', '\t'}:
        while j < n and line[j] in {' ', '\t'}:
          inc j
        if j + 6 <= n and line[j ..< j + 6] == "inject":
          return true
    # 3. step_[a-zA-Z0-9_]+\.json
    if i + 5 < n and line[i ..< i + 5] == "step_":
      var j = i + 5
      var bodyLen = 0
      while j < n and isWordChar(line[j]):
        inc j
        inc bodyLen
      if bodyLen > 0 and j + 5 <= n and line[j ..< j + 5] == ".json":
        return true
    # 4. \binjectDir\b or \binjectPath\b
    for sym in ["injectDir", "injectPath"]:
      if i + sym.len <= n and line[i ..< i + sym.len] == sym:
        let prevOk = (i == 0) or (not isWordChar(line[i - 1]))
        let nextOk = (i + sym.len == n) or (not isWordChar(line[i + sym.len]))
        if prevOk and nextOk:
          return true
  false

proc toUnixPath(p: string): string =
  p.replace('\\', '/')

proc checkNoInjectInProduction*(
    repoRoot: string;
    scanSourceRefs: bool = true;
): SecurityCheckResult =
  ## Verify zero inject/ files in src/ and (optionally) flag legacy inject routing refs.
  let srcDir = repoRoot / "src"
  var findings: seq[string] = @[]
  var fsInjectHits: seq[string] = @[]
  var sourceRefHits: seq[string] = @[]

  if dirExists(srcDir):
    var allPaths: seq[string] = @[]
    for path in walkDirRec(srcDir, yieldFilter = {pcFile, pcLinkToFile, pcDir, pcLinkToDir}):
      allPaths.add(path)
    allPaths.sort()

    var nimFiles: seq[string] = @[]
    for path in allPaths:
      let rel = toUnixPath(relativePath(path, repoRoot))
      let parts = rel.split('/')
      if "inject" in parts:
        fsInjectHits.add(rel)
        findings.add("Forbidden inject path in src/: " & rel)
      if scanSourceRefs and rel.endsWith(".nim") and fileExists(path):
        nimFiles.add(path)

    if scanSourceRefs:
      nimFiles.sort()
      for nimFile in nimFiles:
        let rel = toUnixPath(relativePath(nimFile, repoRoot))
        let lines = readFile(nimFile).splitLines()
        for idx, line in lines:
          let lineno = idx + 1
          if rel.endsWith("project/tree_id.nim") and matchesSkipTreeNamesDecl(line):
            continue
          if matchesInjectRef(line):
            let hit = rel & ":" & $lineno
            sourceRefHits.add(hit)
            findings.add("Legacy inject production reference at " & hit)

  var details = newJObject()
  details["fs_inject_hits"] = %fsInjectHits
  details["scan_source_refs"] = %scanSourceRefs
  details["source_ref_hits"] = %sourceRefHits

  let ok = findings.len == 0
  SecurityCheckResult(
    checkId: "SEC-INJECT-04",
    name: "no_inject_in_production",
    ok: ok,
    status: if ok: "PASS" else: "FAIL",
    findings: findings,
    details: details,
  )

proc runAllSecurityChecks*(
    repoRoot: string;
    scanSourceRefs: bool = true;
): seq[SecurityCheckResult] =
  @[
    checkKeysSecurity(repoRoot),
    checkSdkReadonly(repoRoot),
    checkOssLicense(repoRoot),
    checkNoInjectInProduction(repoRoot, scanSourceRefs = scanSourceRefs),
  ]
