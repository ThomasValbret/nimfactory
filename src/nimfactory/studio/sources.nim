## Resolve only a recorded, accepted target under the operator-selected trees directory.
import std/[os, strutils, json, unicode]
from nimfactory/mission/apply import simpleHash
import nimfactory/project/tree_id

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
