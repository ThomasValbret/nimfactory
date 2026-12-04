## Resolve only a recorded, accepted target under the operator-selected trees directory.
import std/[os, strutils, json, unicode, algorithm]
from nimfactory/mission/apply import simpleHash
import nimfactory/project/tree_id
import nimfactory/artifacts/sha256
when defined(posix): import std/posix

proc acceptedRoot(treesRoot: string; step: JsonNode): string =
  ## Recorded identity wins over legacy step directories; confine it to the
  ## configured project trees directory.
  let id = step{"id"}.getStr
  let claimed = step{"accepted_tree_hash"}.getStr
  let recorded = step{"accepted_tree_ref"}.getStr
  if treesRoot.len == 0 or id.len == 0 or claimed.len == 0 or
     id in [".", ".."] or id.find({'/', '\\', ':', '\0'}) >= 0:
    return ""
  let root = if recorded.len > 0: normalizedPath(absolutePath(recorded))
             else: normalizedPath(absolutePath(treesRoot / id))
  try:
    let parent = expandFilename(treesRoot)
    if not dirExists(root) or parentDir(root) != parent or expandFilename(root) != root:
      return ""
    if extractFilename(root) != id and extractFilename(root) != "tree-" & claimed:
      return ""
    return root
  except OSError:
    return ""

proc readAcceptedSource*(treesRoot: string; step: JsonNode): JsonNode =
  if treesRoot.len == 0 or step{"accepted_tree_hash"}.getStr.len == 0:
    return nil
  let id = step{"id"}.getStr
  let target = step{"change","target_file"}.getStr
  let expected = step{"change","after_hash"}.getStr
  if id.len == 0 or id in [".", ".."] or id.find({'/', '\\', ':', '\0'}) >= 0 or
      expected.len == 0 or target.isAbsolute or target.find({'\\', ':', '\0'}) >= 0:
    return nil
  for component in target.split('/'):
    if component in ["", ".", ".."]: return nil
  let root = acceptedRoot(treesRoot, step)
  if root.len == 0: return nil
  let path = root / target
  const limit = 1024 * 1024
  try:
    if not fileExists(path) or expandFilename(path) != path or getFileSize(path) > limit:
      return nil
    let handle = open(path, fmRead)
    defer: handle.close()
    var body = newString(limit + 1)
    let size = handle.readBuffer(addr body[0], body.len)
    if size > limit: return nil
    body.setLen(size)
    if '\0' in body or validateUtf8(body) >= 0:
      return nil
    let matchesFileHash =
      simpleHash(body) == expected or
      simpleHash(target & ":" & body & "\n") == expected
    let matchesAcceptedTree =
      servedTreeManifest(root){"hash"}.getStr == step{"accepted_tree_hash"}.getStr
    if step{"accepted_tree_ref"}.getStr.len > 0 or step{"accepted_tree_hash"}.getStr.len == 64:
      if not matchesAcceptedTree: return nil
    elif not matchesFileHash and not matchesAcceptedTree:
      return nil
    return %*{"file":target, "text":body}
  except IOError, OSError:
    return nil

proc attachPreviewTreeIdentity*(snapshot: JsonNode; treesRoot: string) =
  ## At preview launch: recompute the served-tree manifest and compare to the
  ## accepted hash recorded by the engine (do not trust a launcher TREE_SHA).
  if snapshot.isNil or treesRoot.len == 0 or not dirExists(treesRoot):
    return
  for step in snapshot{"steps"}.getElems:
    let id = step{"id"}.getStr
    let claimed = step{"accepted_tree_hash"}.getStr
    if id.len == 0 or claimed.len == 0: continue
    let root = acceptedRoot(treesRoot, step)
    if root.len == 0: continue
    let served = servedTreeManifest(root)
    served["claimed_accepted_hash"] = %claimed
    served["matches_accepted"] = %(served{"hash"}.getStr == claimed)
    step["served_tree"] = served
    step["preview_tree_match"] = served["matches_accepted"]

proc readAcceptedSourceFromDirs*(dirs: openArray[string]; step: JsonNode): JsonNode =
  ## Search candidate tree directories cleanly using canonical expandFilename paths.
  for rawDir in dirs:
    if rawDir.len == 0 or not dirExists(rawDir):
      continue
    let normDir =
      try: expandFilename(rawDir)
      except OSError: rawDir
    let found = readAcceptedSource(normDir, step)
    if found != nil:
      return found
  nil

proc attachPreviewTreeIdentityFromDirs*(snapshot: JsonNode; dirs: openArray[string]) =
  for rawDir in dirs:
    if rawDir.len > 0 and dirExists(rawDir):
      let normDir =
        try: expandFilename(rawDir)
        except OSError: rawDir
      attachPreviewTreeIdentity(snapshot, normDir)


const
  IdeMaxFiles* = 600
  IdeMaxFileBytes* = 256 * 1024
  IdeMaxTreeBytes = 32 * 1024 * 1024
  IdeMaxScan = 3000

proc ideSafePath*(rel: string): bool =
  if rel.len == 0 or rel.isAbsolute or rel.find({'\\', ':', '\0'}) >= 0 or pathSkipped(rel):
    return false
  for component in rel.split('/'):
    if component in ["", ".", ".."] or component.startsWith(".env") or
       component in [".ssh", ".gnupg", ".aws", ".netrc", ".npmrc", ".pypirc"] or
       component.toLowerAscii.endsWith(".pem") or component.toLowerAscii.endsWith(".key"):
      return false
  true

proc ideRoot(snapshot: JsonNode; zone: string): string =
  ## The request never supplies a filesystem root. Only the persisted project
  ## projection can select one; no arbitrary absolute path endpoint.
  let raw = case zone
    of "source": snapshot{"workspace","source"}.getStr
    of "candidate": snapshot{"workspace","candidate_ref"}.getStr
    else: ""
  if raw.len == 0 or not dirExists(raw): return ""
  try:
    let canonical = normalizedPath(absolutePath(raw))
    if expandFilename(raw) != canonical: return ""
    if zone == "candidate":
      let source = snapshot{"workspace","source"}.getStr
      if source.len > 0 and canonical == normalizedPath(absolutePath(source)): return ""
    canonical
  except CatchableError: ""

proc ideRegularFile(path: string): bool =
  when defined(posix):
    var info: Stat
    if lstat(path.cstring, info) != 0: return false
    S_ISREG(info.st_mode)
  else:
    fileExists(path) and not symlinkExists(path)

proc boundedIdeFingerprint(root: string): string =
  ## Same content manifest as tree_id, but enforce limits before reading.
  ## Include hidden files in identity even when they are not served.
  var files: seq[string] = @[]
  var scanned = 0
  var bytes = 0'i64
  proc walk(dir: string; depth: int): bool =
    if depth > 24: return false
    for kind, path in walkDir(dir):
      inc scanned
      if scanned > IdeMaxScan: return false
      let rel = relativePath(path, root).replace('\\', '/')
      if pathSkipped(rel): continue
      case kind
      of pcDir:
        if not walk(path, depth + 1): return false
      of pcFile:
        if not ideRegularFile(path): return false
        bytes += getFileSize(path)
        if bytes > IdeMaxTreeBytes: return false
        files.add(rel)
      else: return false
    true
  if not walk(root, 0): return ""
  files.sort()
  var manifest = "nimfactory.tree-manifest/0.2\n"
  for rel in files:
    let path = root / rel
    if not ideRegularFile(path) or expandFilename(path) != path: return ""
    let size = getFileSize(path)
    if size < 0 or size > IdeMaxTreeBytes: return ""
    let handle = open(path, fmRead)
    var data = newString(int(size) + 1)
    try:
      let count = handle.readBuffer(addr data[0], data.len)
      if count != int(size): return ""
      data.setLen(count)
    finally: handle.close()
    manifest.add(rel & "\t" & $data.len & "\t" & sha256Hex(data) & "\n")
  sha256Hex(manifest)

proc scanIde(root: string; dir: string; files: var seq[string]; scanned: var int;
             bytes: var int64; complete: var bool; depth = 0) =
  if depth > 24:
    complete = false
    return
  for kind, path in walkDir(dir):
    inc scanned
    if scanned > IdeMaxScan or files.len >= IdeMaxFiles:
      complete = false
      return
    let rel = relativePath(path, root).replace('\\', '/')
    if not ideSafePath(rel): continue
    case kind
    of pcDir: scanIde(root, path, files, scanned, bytes, complete, depth + 1)
    of pcFile:
      if not ideRegularFile(path): continue
      bytes += getFileSize(path)
      files.add(rel)
    else: discard # no links, even links within the root
    if not complete: return

proc ideFiles*(snapshot: JsonNode; zone: string): JsonNode =
  let root = ideRoot(snapshot, zone)
  if root.len == 0: return nil
  var files: seq[string] = @[]
  var scanned = 0
  var bytes = 0'i64
  var complete = true
  try:
    scanIde(root, root, files, scanned, bytes, complete)
    files.sort()
    var entries = newJArray()
    for rel in files:
      let size = getFileSize(root / rel)
      entries.add(%*{"path": rel, "bytes": size, "readable": size <= IdeMaxFileBytes})
    let claimed = snapshot{"workspace","candidate_hash"}.getStr
    # Candidate integrity is checked on opening and again by the edit command.
    return %*{"project_id": snapshot{"project_id"}.getStr, "zone": zone,
      "files": entries, "truncated": not complete, "tree_hash": (if zone == "candidate": claimed else: ""),
      "plan_version": snapshot{"current_plan_version"}.getInt}
  except CatchableError: return nil

proc readIdeFile*(snapshot: JsonNode; zone, rel, expectedHash: string): JsonNode =
  if not ideSafePath(rel): return nil
  let root = ideRoot(snapshot, zone)
  if root.len == 0: return nil
  let path = root / rel
  try:
    if not ideRegularFile(path) or expandFilename(path) != path or getFileSize(path) > IdeMaxFileBytes:
      return nil
    let claimed = snapshot{"workspace","candidate_hash"}.getStr
    if zone == "candidate":
      if expectedHash.len != 64 or claimed != expectedHash: return nil
      # Bound the integrity check. Do not silently downgrade to an editable
      # unverified candidate when the tree is too large for this interface.
      if boundedIdeFingerprint(root) != claimed: return nil
    let handle = open(path, fmRead)
    defer: handle.close()
    var body = newString(IdeMaxFileBytes + 1)
    let size = handle.readBuffer(addr body[0], body.len)
    if size > IdeMaxFileBytes: return nil
    body.setLen(size)
    if '\0' in body or validateUtf8(body) >= 0: return nil
    if zone == "candidate" and boundedIdeFingerprint(root) != claimed: return nil
    return %*{"project_id": snapshot{"project_id"}.getStr,
      "zone": zone, "path": rel, "text": body,
      "tree_hash": (if zone == "candidate": claimed else: ""),
      "candidate_ref": (if zone == "candidate": root else: ""),
      "plan_version": snapshot{"current_plan_version"}.getInt}
  except CatchableError: return nil


proc searchIdeFiles*(snapshot: JsonNode; zone, query, expectedHash: string): JsonNode =
  ## Literal case-insensitive search; no regex execution or arbitrary roots.
  ## Bounded bytes/results; candidate identity checked before and after scan.
  let needle = strutils.strip(query).toLowerAscii
  if needle.len == 0 or needle.len > 200 or needle.find({'\n', '\r', '\0'}) >= 0: return nil
  let root = ideRoot(snapshot, zone)
  if root.len == 0: return nil
  try:
    let claimed = snapshot{"workspace","candidate_hash"}.getStr
    if zone == "candidate" and (expectedHash.len != 64 or expectedHash != claimed or
       boundedIdeFingerprint(root) != claimed): return nil
    let listed = ideFiles(snapshot, zone)
    if listed.isNil: return nil
    var matches = newJArray()
    var bytes = 0'i64
    var truncated = listed{"truncated"}.getBool
    for item in listed{"files"}:
      let rel = item{"path"}.getStr
      let path = root / rel
      if not ideSafePath(rel) or not item{"readable"}.getBool or
         not ideRegularFile(path) or expandFilename(path) != path: continue
      let size = getFileSize(path)
      if size > IdeMaxFileBytes: continue
      if bytes + size > 2 * 1024 * 1024:
        truncated = true
        break
      let handle = open(path, fmRead)
      var body = newString(int(size) + 1)
      var count: int
      try: count = handle.readBuffer(addr body[0], body.len)
      finally: handle.close()
      if count != int(size):
        truncated = true
        continue
      body.setLen(count)
      bytes += count
      if '\0' in body or validateUtf8(body) >= 0: continue
      var lineNo = 0
      for line in body.splitLines():
        inc lineNo
        if needle in line.toLowerAscii:
          # Preserve valid UTF-8 in the response: avoid cutting byte sequences.
          let excerpt = if line.len <= 400: line else: "[ligne longue]"
          matches.add(%*{"path":rel,"line":lineNo,"text":excerpt})
          if matches.len >= 100:
            truncated = true
            break
      if matches.len >= 100: break
    if zone == "candidate" and boundedIdeFingerprint(root) != claimed: return nil
    return %*{"project_id":snapshot{"project_id"}.getStr,"zone":zone,
      "tree_hash":(if zone == "candidate": claimed else: ""),
      "matches":matches,"truncated":truncated,"scanned_bytes":bytes}
  except CatchableError: return nil
