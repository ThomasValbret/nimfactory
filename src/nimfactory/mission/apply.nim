## Parse model decision JSON and apply the patch inside an isolated worktree.
## Supports full-file `patched_content` (legacy / local) and Code Zero–style
## `edits: [{oldText, newText}, ...]` for bounded replacements in one target file.
## The entire edits list is validated before any target write. Malformed elements
## or a missing / non-string newText refuse the whole proposal. An explicit empty
## newText string is a valid deletion. Ambiguous anchors refuse without choosing
## an occurrence for the model.

import std/[os, json, strutils, tempfiles, algorithm, tables]
import ../contracts/[ids, errors, planning]
import ../project/tree_id

type
  TextEdit* = object
    oldText*: string             ## replace search text, or unique insert anchor
    newText*: string             ## replacement body, or text to insert
    op*: string                  ## replace | insert_before | insert_after |
                                 ## insert_line_before | insert_line_after
                                 ## (textual insert* preserved; line* = new line(s))

  FixDecision* = object
    targetFile*: string
    decision*: string
    patchedContent*: string      ## full-file body when present (legacy / local)
    edits*: seq[TextEdit]        ## preferred for API large-file repairs
    parseOk*: bool
    parseError*: string
    refuseCode*: string          ## parse-time refuse code when applicable
    rawExcerpt*: string
    mode*: string                ## "edits" | "patched_content" | ""
    exactProposalJson*: string   ## normalized proposal JSON for recovery echo

  ApplyResult* = object
    ok*: bool
    identicalToOriginal*: bool ## true when proposed body equals current file (no-op)
    worktree*: string
    targetFile*: string
    changedFiles*: seq[string]
    appliedTreeId*: string
    decision*: string
    message*: string
    beforeHash*: string
    afterHash*: string
    mode*: string
    editsApplied*: int
    editDetails*: seq[string]  ## short per-edit notes when applied / refused
    refuseCode*: string        ## empty_oldText | anchor_missing | anchor_ambiguous | …
    ambiguousEditIndex*: int   ## 1-based; 0 if N/A
    ambiguousMatchCount*: int
    ambiguousOldText*: string
    occurrenceContexts*: seq[string] ## lines around each match (ambiguous only)

proc extractBalancedObjectAt*(raw: string; start: int): tuple[ok: bool; stop: int; body: string] =
  ## First balanced `{...}` starting at or after `start`. Respects JSON strings.
  result.ok = false
  result.stop = -1
  if start < 0 or start >= raw.len:
    return
  var depth = 0
  var inStr = false
  var escape = false
  var begun = false
  for i in start ..< raw.len:
    let c = raw[i]
    if inStr:
      if escape:
        escape = false
      elif c == '\\':
        escape = true
      elif c == '"':
        inStr = false
      continue
    case c
    of '"':
      inStr = true
    of '{':
      if not begun:
        begun = true
        depth = 1
      else:
        inc depth
    of '}':
      if not begun: continue
      dec depth
      if depth == 0:
        return (true, i, raw[start .. i])
    else:
      discard

proc extractJsonObject*(raw: string): string =
  ## Tolerate fenced markdown; return the first balanced `{...}` object.
  ## Important: do not use rfind('}') — dual ```json fences would span both
  ## objects and fail parse with "EOF expected".
  var t = raw.strip()
  if t.startsWith("```"):
    let firstNl = t.find('\n')
    if firstNl >= 0:
      t = t[firstNl+1 .. ^1]
    # Close of the first fence only (not a later second fence).
    let fenceEnd = t.find("```")
    if fenceEnd >= 0:
      t = t[0 ..< fenceEnd].strip()
    elif t.endsWith("```"):
      t = t[0 ..< t.len-3].strip()
  let start = t.find('{')
  if start < 0:
    return t
  let bal = extractBalancedObjectAt(t, start)
  if bal.ok:
    return bal.body
  let stop = t.rfind('}')
  if stop > start:
    return t[start .. stop]
  t

proc extractAllBalancedObjects*(raw: string): seq[string] =
  ## All top-level balanced JSON objects in document order (fences ignored as text).
  result = @[]
  var i = 0
  while i < raw.len:
    let start = raw.find('{', i)
    if start < 0: break
    let bal = extractBalancedObjectAt(raw, start)
    if not bal.ok:
      break
    result.add(bal.body)
    i = bal.stop + 1

proc countFixProposals*(raw: string): tuple[count: int; targets: seq[string]] =
  ## Count proposal objects that carry a target_file, ops, or changes (multi-file replies).
  ## Unparseable objects that still mention target_file count: dual fences with a
  ## broken second JSON must not silently collapse to the first proposal.
  result.count = 0
  result.targets = @[]
  for body in extractAllBalancedObjects(raw):
    try:
      let node = parseJson(body)
      if node.kind != JObject: continue
      let tf = node{"target_file"}.getStr
      let hasOps = node.hasKey("ops") and node["ops"].kind == JArray and node["ops"].len > 0
      let hasChanges = node.hasKey("changes") and node["changes"].kind == JArray and node["changes"].len > 0
      if tf.len > 0:
        inc result.count
        result.targets.add(tf)
      elif hasOps or hasChanges:
        inc result.count
        result.targets.add("(changeset)")
    except CatchableError:
      if "\"target_file\"" in body or "\"ops\"" in body:
        inc result.count
        # Best-effort target extraction without full parse.
        let key = "\"target_file\""
        let k = body.find(key)
        var tf = "(unparseable)"
        if k >= 0:
          let colon = body.find(':', k + key.len)
          let q1 = if colon >= 0: body.find('"', colon + 1) else: -1
          let q2 = if q1 >= 0: body.find('"', q1 + 1) else: -1
          if q1 >= 0 and q2 > q1:
            tf = body[q1+1 ..< q2]
        result.targets.add(tf)

proc parseRevisePlan*(raw: string): tuple[hit: bool; decision: string] =
  ## Model may signal that the step requires a plan revision (prerequisite).
  try:
    let node = parseJson(extractJsonObject(raw))
    if node{"revise_plan"}.getBool(false) or node{"needs_plan_revision"}.getBool(false):
      return (true, node{"decision"}.getStr("revise_plan"))
  except CatchableError:
    discard
  (false, "")

proc countNonOverlap*(haystack, needle: string): int =
  if needle.len == 0:
    return 0
  var i = 0
  while true:
    let p = haystack.find(needle, i)
    if p < 0:
      break
    inc result
    i = p + max(needle.len, 1)

proc findNonOverlapPositions*(haystack, needle: string): seq[int] =
  result = @[]
  if needle.len == 0:
    return
  var i = 0
  while true:
    let p = haystack.find(needle, i)
    if p < 0:
      break
    result.add(p)
    i = p + max(needle.len, 1)

proc lineIndexAt*(content: string; bytePos: int): int =
  ## 1-based line number for a byte offset.
  result = 1
  var i = 0
  while i < bytePos and i < content.len:
    if content[i] == '\n':
      inc result
    inc i

proc contextAroundMatch*(content: string; pos, needleLen: int; radius = 3): string =
  ## A few lines around a match; does not pick or prefer an occurrence.
  let lines = content.split('\n')
  let lineNo = lineIndexAt(content, pos)  # 1-based
  let startLine = max(1, lineNo - radius)
  let endLine = min(lines.len, lineNo + radius)
  var parts: seq[string] = @[]
  parts.add("line " & $lineNo & " (bytes " & $pos & ".." & $(pos + needleLen - 1) & ")")
  for li in startLine .. endLine:
    let mark = if li == lineNo: ">>" else: "  "
    parts.add(mark & " " & $li & "| " & lines[li - 1])
  parts.join("\n")

proc requireEditStringField(
    item: JsonNode; names: openArray[string];
    missingCode, typeCode: string):
    tuple[ok: bool; value: string; err: string; code: string] =
  ## Require an explicit JSON string field (empty string allowed). Wrong type / absent → refuse.
  for name in names:
    if item.hasKey(name):
      let n = item[name]
      if n.kind != JString:
        return (false, "", "field `" & name & "` must be a JSON string", typeCode)
      return (true, n.getStr, "", "")
  (false, "", "missing required string field among " & names.join("/"), missingCode)

const
  SupportedEditOps = [
    "replace", "insert_before", "insert_after",
    "insert_line_before", "insert_line_after"
  ]

proc parseOneTextEdit(item: JsonNode): tuple[ok: bool; edit: TextEdit; err: string; code: string] =
  ## replace {oldText,newText}; textual insertBefore/After (legacy); or
  ## insertLineBefore/After (new line(s) around the line holding the anchor).
  if item.kind != JObject:
    return (false, TextEdit(), "malformed edits element (not a JSON object)", "malformed_edit")
  let newF = requireEditStringField(
    item, ["newText", "new_text", "replace", "text"], "newText_missing", "newText_type")
  if not newF.ok:
    return (false, TextEdit(), "edit newText: " & newF.err, newF.code)
  # Line insertion keys take precedence over textual ones when both appear.
  let hasLineBefore = item.hasKey("insertLineBefore") or item.hasKey("insert_line_before")
  let hasLineAfter = item.hasKey("insertLineAfter") or item.hasKey("insert_line_after")
  let hasBefore = item.hasKey("insertBefore") or item.hasKey("insert_before")
  let hasAfter = item.hasKey("insertAfter") or item.hasKey("insert_after")
  if hasLineBefore:
    let before = requireEditStringField(
      item, ["insertLineBefore", "insert_line_before"], "insert_missing", "insert_type")
    if not before.ok:
      return (false, TextEdit(), "edit insertLineBefore: " & before.err, before.code)
    if before.value.len == 0:
      return (false, TextEdit(), "insertLineBefore anchor is empty", "empty_or_missing_oldText")
    return (true, TextEdit(
      oldText: before.value.replace("\r\n", "\n"),
      newText: newF.value.replace("\r\n", "\n"),
      op: "insert_line_before"), "", "")
  if hasLineAfter:
    let after = requireEditStringField(
      item, ["insertLineAfter", "insert_line_after"], "insert_missing", "insert_type")
    if not after.ok:
      return (false, TextEdit(), "edit insertLineAfter: " & after.err, after.code)
    if after.value.len == 0:
      return (false, TextEdit(), "insertLineAfter anchor is empty", "empty_or_missing_oldText")
    return (true, TextEdit(
      oldText: after.value.replace("\r\n", "\n"),
      newText: newF.value.replace("\r\n", "\n"),
      op: "insert_line_after"), "", "")
  if hasBefore:
    let before = requireEditStringField(
      item, ["insertBefore", "insert_before"], "insert_missing", "insert_type")
    if not before.ok:
      return (false, TextEdit(), "edit insertBefore: " & before.err, before.code)
    if before.value.len == 0:
      return (false, TextEdit(), "insertBefore anchor is empty", "empty_or_missing_oldText")
    return (true, TextEdit(
      oldText: before.value.replace("\r\n", "\n"),
      newText: newF.value.replace("\r\n", "\n"),
      op: "insert_before"), "", "")
  if hasAfter:
    let after = requireEditStringField(
      item, ["insertAfter", "insert_after"], "insert_missing", "insert_type")
    if not after.ok:
      return (false, TextEdit(), "edit insertAfter: " & after.err, after.code)
    if after.value.len == 0:
      return (false, TextEdit(), "insertAfter anchor is empty", "empty_or_missing_oldText")
    return (true, TextEdit(
      oldText: after.value.replace("\r\n", "\n"),
      newText: newF.value.replace("\r\n", "\n"),
      op: "insert_after"), "", "")
  let oldF = requireEditStringField(
    item, ["oldText", "old_text", "search"], "oldText_missing", "oldText_type")
  if not oldF.ok:
    return (false, TextEdit(), "edit oldText: " & oldF.err, oldF.code)
  var op = item{"op"}.getStr
  if op.len == 0: op = "replace"
  if op notin SupportedEditOps:
    return (false, TextEdit(), "unsupported edit op: " & op, "malformed_edit")
  (true, TextEdit(
    oldText: oldF.value.replace("\r\n", "\n"),
    newText: newF.value.replace("\r\n", "\n"),
    op: op), "", "")

proc editToProposalJson(e: TextEdit): JsonNode =
  case e.op
  of "insert_before":
    %*{"insertBefore": e.oldText, "newText": e.newText}
  of "insert_after":
    %*{"insertAfter": e.oldText, "newText": e.newText}
  of "insert_line_before":
    %*{"insertLineBefore": e.oldText, "newText": e.newText}
  of "insert_line_after":
    %*{"insertLineAfter": e.oldText, "newText": e.newText}
  else:
    %*{"oldText": e.oldText, "newText": e.newText}

proc lineBoundsAround*(content: string; pos: int): tuple[lineStart, lineEnd: int] =
  ## Byte range of the line containing `pos` (lineEnd exclusive; may equal len).
  ## Language-agnostic: newline-delimited text only.
  var start = pos
  while start > 0 and content[start - 1] != '\n':
    dec start
  var stop = pos
  while stop < content.len and content[stop] != '\n':
    inc stop
  if stop < content.len and content[stop] == '\n':
    inc stop  # include trailing newline when present
  (start, stop)

proc looksLikeProcHeaderLine*(line: string): bool =
  ## True for a definition header whose body is on following indented lines.
  ## Language-agnostic heuristic for Nim/Python-like `proc foo =` / `def foo:`.
  let t = line.strip()
  if t.len == 0: return false
  let low = t.toLowerAscii
  let endsHeader = t.endsWith("=") or t.endsWith(":")
  if not endsHeader: return false
  low.startsWith("proc ") or low.startsWith("func ") or low.startsWith("method ") or
    low.startsWith("template ") or low.startsWith("macro ") or
    low.startsWith("iterator ") or low.startsWith("converter ") or
    low.startsWith("def ") or low.startsWith("class ") or
    low.startsWith("async def ")

proc insertPointAfterAnchoredLine*(content: string; anchorPos: int): int =
  ## For insert_line_after: if the anchor is a proc/def header, skip the indented
  ## body so a new sibling declaration is not glued into the existing one.
  let bounds = lineBoundsAround(content, anchorPos)
  var lineText = content[bounds.lineStart ..< bounds.lineEnd]
  if lineText.endsWith("\n"):
    lineText = lineText[0 ..< ^1]
  if not looksLikeProcHeaderLine(lineText):
    return bounds.lineEnd
  var i = bounds.lineEnd
  var lastBodyEnd = bounds.lineEnd
  while i < content.len:
    var ls = i
    var le = i
    while le < content.len and content[le] != '\n':
      inc le
    let raw = content[ls ..< le]
    let endWithNl = if le < content.len: le + 1 else: le
    if raw.len == 0:
      break
    if raw[0] in {' ', '\t'}:
      lastBodyEnd = endWithNl
      i = endWithNl
    else:
      break
  lastBodyEnd

proc normalizeLineInsertion*(text: string): string =
  ## Ensure inserted chunk is at least one line (leading/trailing newlines as needed).
  result = text.replace("\r\n", "\n")
  if result.len == 0:
    return "\n"
  if not result.endsWith("\n"):
    result.add('\n')

proc parseFixDecision*(raw: string): FixDecision =
  result.rawExcerpt = if raw.len > 400: raw[0 .. 399] else: raw
  try:
    let extracted = extractJsonObject(raw)
    let node = parseJson(extracted)
    result.targetFile = node{"target_file"}.getStr
    result.decision = node{"decision"}.getStr
    if node.hasKey("patched_content") and node["patched_content"].kind == JString:
      result.patchedContent = node["patched_content"].getStr
    let editsNode = node{"edits"}
    if editsNode != nil and editsNode.kind == JArray:
      for item in editsNode:
        let one = parseOneTextEdit(item)
        if not one.ok:
          result.parseOk = false
          result.refuseCode = one.code
          result.parseError = one.err
          return
        result.edits.add(one.edit)
    if result.targetFile.len == 0:
      result.parseOk = false
      result.parseError = "missing target_file"
      result.refuseCode = "missing_target"
    elif result.edits.len > 0:
      result.mode = "edits"
      result.parseOk = true
      # Exact proposal for recovery echo (model-owned fields only).
      var editsArr = newJArray()
      for e in result.edits:
        editsArr.add(editToProposalJson(e))
      result.exactProposalJson = $(%*{
        "target_file": result.targetFile,
        "decision": result.decision,
        "edits": editsArr
      })
    elif result.patchedContent.len > 0:
      result.mode = "patched_content"
      result.parseOk = true
      result.exactProposalJson = $(%*{
        "target_file": result.targetFile,
        "decision": result.decision,
        "patched_content": result.patchedContent
      })
    else:
      result.parseOk = false
      result.parseError = "missing edits or patched_content"
      result.refuseCode = "missing_patch"
  except CatchableError as e:
    result.parseOk = false
    result.parseError = e.msg
    result.refuseCode = "parse_error"

proc dirIsOccupied(path: string): bool =
  if fileExists(path):
    return true
  if not dirExists(path):
    return false
  for _ in walkDir(path):
    return true
  false

proc allocateWorktree*(requested: string; freshChild = false
                       ): tuple[ok: bool; path: string; message: string] =
  ## Runs own a fresh directory per attempt. Direct callers can request an exact path.
  if freshChild or requested.len == 0:
    try:
      if requested.len > 0:
        createDir(requested)
      let path = createTempDir("nf_mission_", "", requested)
      return (true, path, "allocated fresh worktree")
    except OSError as e:
      return (false, requested, "cannot allocate fresh worktree: " & e.msg)
  if fileExists(requested):
    return (false, requested, "worktree path is an existing file; refuse to overwrite: " & requested)
  if dirExists(requested):
    if dirIsOccupied(requested):
      return (false, requested,
        "worktree already occupied; refuse to delete or reuse: " & requested)
    return (true, requested, "using empty worktree directory")
  createDir(requested)
  (true, requested, "created worktree directory")

proc isSkippedCopyName(name: string): bool =
  name in SkipTreeNames or name in ["oracle", "node_modules"]

proc normalizeProposalInput*(node: JsonNode; defaultStepId = "step-1"): ChangeSetProposal =
  ## Leniently accepts canonical `nimfactory.changeset/0.2` (`create|replace|patch`)
  ## as well as mock/LLM `foCreate|foReplace|foPatch` even when `"schema"` is set,
  ## and a common Gemini shape `files: [{path, content}]`, without modifying pure
  ## `contracts/planning.nim`.
  if not node.isNil and node.kind == JObject:
    if node.hasKey("ops") and node["ops"].kind == JArray:
      var needsLenientOps = false
      for op in node["ops"]:
        if op.kind == JObject and op{"kind"}.getStr("") in ["foCreate", "foReplace", "foPatch"]:
          needsLenientOps = true
          break
      if needsLenientOps:
        var copyNode = node.copy()
        for i in 0 ..< copyNode["ops"].len:
          if copyNode["ops"][i].kind == JObject:
            case copyNode["ops"][i]{"kind"}.getStr("")
            of "foCreate": copyNode["ops"][i]["kind"] = %"create"
            of "foReplace": copyNode["ops"][i]["kind"] = %"replace"
            of "foPatch": copyNode["ops"][i]["kind"] = %"patch"
            else: discard
        return normalizeChangeSetProposal(copyNode, defaultStepId)
    # `{ "files": [ { "path": "...", "content": "..." } ] }` → create/replace ops.
    let filesNode = node{"files"}
    let hasCanonical =
      (node.hasKey("ops") and node["ops"].kind == JArray and node["ops"].len > 0) or
      (node.hasKey("changes") and node["changes"].kind == JArray and node["changes"].len > 0) or
      (node.hasKey("edits") and node["edits"].kind == JArray and node["edits"].len > 0) or
      node.hasKey("patched_content") or node.hasKey("target_file")
    if not hasCanonical and not filesNode.isNil and filesNode.kind == JArray and
       filesNode.len > 0:
      var ops = newJArray()
      for item in filesNode:
        if item.kind != JObject: continue
        let path = item{"path"}.getStr(item{"file"}.getStr("")).strip()
        if path.len == 0: continue
        if not item.hasKey("content") or item["content"].kind != JString: continue
        ops.add(%*{
          "kind": "replace",
          "path": path,
          "content": item["content"].getStr()
        })
      if ops.len > 0:
        var copyNode = newJObject()
        copyNode["schema"] = %ChangeSetProposalSchema
        copyNode["step_id"] = %node{"step_id"}.getStr(defaultStepId)
        copyNode["ops"] = ops
        copyNode["rationale"] = %node{"rationale"}.getStr(
          node{"decision"}.getStr("files[] proposal"))
        if node.hasKey("postconditions"):
          copyNode["postconditions"] = node["postconditions"].copy()
        return normalizeChangeSetProposal(copyNode, defaultStepId)
  normalizeChangeSetProposal(node, defaultStepId)

proc copyRepoToWorktree*(repoRoot, worktree: string) =
  ## Copy repo contents recursively into an already-prepared (empty) worktree.
  ## Skips SkipTreeNames, oracle, node_modules, and symlinks (no escaping links).
  if not dirExists(repoRoot):
    return
  for kind, path in walkDir(repoRoot):
    if kind in {pcLinkToDir, pcLinkToFile} or symlinkExists(path):
      continue
    let name = splitPath(path).tail
    if isSkippedCopyName(name):
      continue
    let dest = worktree / name
    if kind == pcDir:
      createDir(dest)
      copyRepoToWorktree(path, dest)
    elif kind == pcFile:
      copyFile(path, dest)

proc isUnsafeCandidateRelPath*(relPath: string): bool =
  if '\0' in relPath:
    return true
  let trimmed = relPath.strip()
  if trimmed.len == 0 or trimmed != relPath:
    return true
  let norm = relPath.replace('\\', '/')
  if norm in ["", "."] or norm.startsWith("/") or norm.endsWith("/") or
     norm.endsWith("/.") or (norm.len >= 2 and norm[1] == ':'):
    return true
  for seg in norm.split('/'):
    if seg in ["", ".", ".."]:
      return true
  false

proc validateCandidateRelPath*(rootDir, relPath: string): tuple[ok: bool; normRel, absPath, err: string] =
  ## Strict path + symlink containment validation inside `rootDir`.
  let norm = relPath.replace('\\', '/')
  if isUnsafeCandidateRelPath(norm):
    return (false, norm, "", "unsafe relative path: " & relPath)
  let absRoot = absolutePath(rootDir)
  let rootNorm =
    if absRoot.endsWith($DirSep): absRoot
    else: absRoot & DirSep
  let absTarget = absolutePath(absRoot / norm)
  if not absTarget.startsWith(rootNorm):
    return (false, norm, absTarget, "path escapes root directory: " & relPath)
  var cur = absRoot
  let segs = norm.split('/')
  for i, seg in segs:
    cur = cur / seg
    if symlinkExists(cur):
      return (false, norm, absTarget, "symlink segment forbidden: " & relPath)
    if i == segs.high - 1 and dirExists(cur):
      try:
        let realParent = expandFilename(cur)
        let realRoot = expandFilename(absRoot)
        let realRootNorm =
          if realRoot.endsWith($DirSep): realRoot
          else: realRoot & DirSep
        if realParent != realRoot and not realParent.startsWith(realRootNorm):
          return (false, norm, absTarget, "canonical parent escapes root: " & relPath)
      except OSError:
        discard
  (true, norm, absTarget, "")

proc simpleHash*(s: string): string =
  var h: uint32 = 2166136261'u32
  for c in s:
    h = (h xor uint32(ord(c))) * 16777619'u32
  result = toHex(h)

proc applyEditsToContent*(
    original: string; edits: seq[TextEdit]
): tuple[
    ok: bool; content: string; message: string; details: seq[string]; applied: int;
    refuseCode: string; ambigIndex: int; ambigCount: int; ambigOld: string;
    contexts: seq[string]] =
  ## Validate every anchor against the evolving buffer, then apply. On any
  ## missing/ambiguous/empty oldText, refuse with zero mutations to `original`.
  ## insert_before / insert_after = textual (legacy). insert_line_* = new line(s).
  var updated = original.replace("\r\n", "\n")
  let baseline = updated
  var details: seq[string] = @[]
  var i = 0
  for ed in edits:
    inc i
    let op = if ed.op.len > 0: ed.op else: "replace"
    if ed.oldText.len == 0:
      return (false, original, "edit " & $i & ": empty oldText/anchor",
              @["edit_" & $i & ":empty_oldText"], 0,
              "empty_oldText", i, 0, "", @[])
    let positions = findNonOverlapPositions(updated, ed.oldText)
    let n = positions.len
    if n == 0:
      return (false, original, "edit " & $i & ": oldText anchor missing",
              @["edit_" & $i & ":anchor_missing"], 0,
              "anchor_missing", i, 0, ed.oldText, @[])
    if n > 1:
      var contexts: seq[string] = @[]
      var oi = 0
      for pos in positions:
        inc oi
        contexts.add("occurrence " & $oi & " of " & $n & ":\n" &
                     contextAroundMatch(updated, pos, ed.oldText.len))
      return (false, original,
              "edit " & $i & ": oldText anchor ambiguous (" & $n & " matches)",
              @["edit_" & $i & ":anchor_ambiguous:" & $n], 0,
              "anchor_ambiguous", i, n, ed.oldText, contexts)
    let pos = positions[0]
    case op
    of "insert_before":
      updated = updated[0 ..< pos] & ed.newText & updated[pos .. ^1]
      details.add("edit_" & $i & ":insert_before")
    of "insert_after":
      let at = pos + ed.oldText.len
      updated = updated[0 ..< at] & ed.newText & updated[at .. ^1]
      details.add("edit_" & $i & ":insert_after")
    of "insert_line_before":
      let bounds = lineBoundsAround(updated, pos)
      let chunk = normalizeLineInsertion(ed.newText)
      updated = updated[0 ..< bounds.lineStart] & chunk & updated[bounds.lineStart .. ^1]
      details.add("edit_" & $i & ":insert_line_before")
    of "insert_line_after":
      let at = max(pos + ed.oldText.len - 1, pos)
      let insertAt = insertPointAfterAnchoredLine(updated, at)
      let chunk = normalizeLineInsertion(ed.newText)
      updated = updated[0 ..< insertAt] & chunk & updated[insertAt .. ^1]
      details.add("edit_" & $i & ":insert_line_after")

    else:
      updated = updated[0 ..< pos] & ed.newText & updated[pos + ed.oldText.len .. ^1]
      details.add("edit_" & $i & ":applied")
  if updated == baseline:
    return (false, original, "edits identical to original (no effective change)", details, 0,
            "identical", 0, 0, "", @[])
  (true, updated, "applied edits", details, edits.len, "", 0, 0, "", @[])

proc pathMatchesExclusion*(path: string; exclusions: openArray[string]): bool =
  ## Exact path or directory-prefix match against TaskIntent exclusions.
  let p = path.strip().replace('\\', '/')
  if p.len == 0:
    return false
  for raw in exclusions:
    let ex = raw.strip().replace('\\', '/')
    if ex.len == 0:
      continue
    if p == ex or p.startsWith(ex & "/"):
      return true
  false

proc applyDecision*(repoRoot, worktreeRoot: string; dec: FixDecision;
                    freshChild = false;
                    exclusions: openArray[string] = @[]): ApplyResult =
  result.targetFile = dec.targetFile
  result.decision = dec.decision
  result.mode = dec.mode
  if not dec.parseOk:
    result.ok = false
    result.refuseCode = dec.refuseCode
    result.message = "parse failed: " & dec.parseError
    return
  if dec.targetFile.contains("..") or isAbsolute(dec.targetFile):
    result.ok = false
    result.refuseCode = "unsafe_target"
    result.message = "refusing unsafe target_file: " & dec.targetFile
    return
  if pathMatchesExclusion(dec.targetFile, exclusions):
    result.ok = false
    result.refuseCode = "excluded_path"
    result.message = "refusing excluded target_file: " & dec.targetFile
    return
  let alloc = allocateWorktree(worktreeRoot, freshChild)
  result.worktree = alloc.path
  if not alloc.ok:
    result.ok = false
    result.refuseCode = "worktree_refused"
    result.message = alloc.message
    return
  try:
    copyRepoToWorktree(repoRoot, alloc.path)
  except CatchableError as e:
    result.ok = false
    result.refuseCode = "copy_failed"
    result.message = "copy to worktree failed: " & e.msg
    return
  let dest = alloc.path / dec.targetFile
  var createdTarget = false
  if not fileExists(dest):
    # Bootstrap: create missing file when a full body is provided.
    if dec.patchedContent.len == 0:
      result.ok = false
      result.refuseCode = "target_missing"
      result.message = "target not present in worktree: " & dec.targetFile
      return
    let parent = parentDir(dest)
    if parent.len > 0:
      createDir(parent)
    writeFile(dest, "")
    createdTarget = true
  let beforeRaw = readFile(dest)
  let before = beforeRaw.replace("\r\n", "\n")
  result.beforeHash = simpleHash(before)

  if not createdTarget and
      (dec.mode == "edits" or (dec.edits.len > 0 and dec.patchedContent.len == 0)):
    result.mode = "edits"
    let applied = applyEditsToContent(before, dec.edits)
    result.editDetails = applied.details
    result.editsApplied = applied.applied
    result.refuseCode = applied.refuseCode
    result.ambiguousEditIndex = applied.ambigIndex
    result.ambiguousMatchCount = applied.ambigCount
    result.ambiguousOldText = applied.ambigOld
    result.occurrenceContexts = applied.contexts
    if not applied.ok:
      result.ok = false
      result.identicalToOriginal = applied.refuseCode == "identical"
      result.message = applied.message
      result.afterHash = result.beforeHash
      return
    result.afterHash = simpleHash(applied.content)
    writeFile(dest, applied.content)
    result.ok = true
    result.identicalToOriginal = false
    result.message = applied.message
    result.changedFiles = @[dec.targetFile]
    result.appliedTreeId = $treeIdForDir(alloc.path)
    return

  result.mode = "patched_content"
  let patched = dec.patchedContent.replace("\r\n", "\n")
  result.afterHash = simpleHash(patched)
  if before == patched:
    result.ok = false
    result.identicalToOriginal = true
    result.refuseCode = "identical"
    result.message = "patched_content identical to original (no effective change)"
    return
  writeFile(dest, patched)
  result.ok = true
  result.identicalToOriginal = false
  result.message = "applied"
  result.editsApplied = 0
  result.changedFiles = @[dec.targetFile]
  result.appliedTreeId = $treeIdForDir(alloc.path)

proc applyChangeSet*(
    repoRoot, worktreeRoot: string;
    proposal: ChangeSetProposal;
    decision = "";
    freshChild = false;
    expectedBase = treeId("");
    exclusions: openArray[string] = @[]): ApplyResult =
  ## Atomically stage and validate all FileOps of a ChangeSetProposal in memory
  ## before allocating/copying/writing any candidate worktree on disk.
  result.decision = if decision.len > 0: decision else: proposal.rationale
  result.mode = "changeset"
  result.changedFiles = @[]
  if proposal.ops.len == 0:
    result.ok = false
    result.refuseCode = "missing_patch"
    result.message = "changeset proposal contains zero file ops"
    return

  var normalizedPaths: seq[string] = @[]
  for idx, op in proposal.ops:
    let vp = validateCandidateRelPath(repoRoot, op.path)
    if not vp.ok:
      result.ok = false
      result.targetFile = op.path
      result.refuseCode = "unsafe_target"
      result.message = "op[" & $idx & "]: " & vp.err
      return
    if pathMatchesExclusion(vp.normRel, exclusions):
      result.ok = false
      result.targetFile = vp.normRel
      result.refuseCode = "excluded_path"
      result.message = "op[" & $idx & "] touches excluded path: " & vp.normRel
      return
    if ($expectedBase).len > 0 and ($op.base).len > 0 and $op.base != $expectedBase:
      result.ok = false
      result.targetFile = vp.normRel
      result.refuseCode = "stale_base"
      result.message = "op[" & $idx & "] stale base tree: got " & $op.base &
        " expected " & $expectedBase
      return
    normalizedPaths.add(vp.normRel)

  result.targetFile = normalizedPaths[0]

  var staged = initTable[string, string]()
  var originals = initTable[string, tuple[existed: bool; body: string]]()
  var opOrder: seq[string] = @[]
  var details: seq[string] = @[]
  var totalEdits = 0

  proc loadOriginal(rel: string): tuple[existed: bool; body: string] =
    if rel in originals:
      return originals[rel]
    let absPath = repoRoot / rel
    if fileExists(absPath):
      let body = readFile(absPath).replace("\r\n", "\n")
      originals[rel] = (true, body)
      return (true, body)
    originals[rel] = (false, "")
    (false, "")

  for idx, op in proposal.ops:
    let rel = normalizedPaths[idx]
    if rel notin opOrder:
      opOrder.add(rel)
    case op.kind
    of foCreate:
      let curOpt =
        if rel in staged: (true, staged[rel])
        else: loadOriginal(rel)
      if curOpt[0] and curOpt[1].len > 0:
        result.ok = false
        result.targetFile = rel
        result.refuseCode = "target_exists"
        result.message = "op[" & $idx & "] foCreate refused; non-empty target exists: " & rel
        return
      let body = op.content.replace("\r\n", "\n")
      staged[rel] = body
      details.add("op_" & $(idx + 1) & ":create:" & rel)
      inc totalEdits
    of foReplace:
      discard loadOriginal(rel)
      let body = op.content.replace("\r\n", "\n")
      staged[rel] = body
      details.add("op_" & $(idx + 1) & ":replace:" & rel)
      inc totalEdits
    of foPatch:
      var curBody = ""
      if rel in staged:
        curBody = staged[rel]
      else:
        let orig = loadOriginal(rel)
        if not orig.existed:
          result.ok = false
          result.targetFile = rel
          result.refuseCode = "target_missing"
          result.message = "op[" & $idx & "] foPatch target missing: " & rel
          return
        curBody = orig.body
      let applied = applyEditsToContent(
        curBody,
        @[TextEdit(oldText: op.search, newText: op.replace, op: op.anchorOp)]
      )
      if not applied.ok:
        if applied.refuseCode == "identical":
          staged[rel] = curBody
          details.add("op_" & $(idx + 1) & ":patch_noop:" & rel)
        else:
          result.ok = false
          result.targetFile = rel
          result.refuseCode = applied.refuseCode
          result.message = "op[" & $idx & "] (" & rel & "): " & applied.message
          result.editDetails = details & applied.details
          result.ambiguousEditIndex = applied.ambigIndex
          result.ambiguousMatchCount = applied.ambigCount
          result.ambiguousOldText = applied.ambigOld
          result.occurrenceContexts = applied.contexts
          return
      else:
        staged[rel] = applied.content
        details.add("op_" & $(idx + 1) & ":patch:" & rel)
        inc totalEdits

  var changed: seq[string] = @[]
  var beforeBuf = ""
  var afterBuf = ""
  for rel in opOrder:
    let orig = loadOriginal(rel)
    let afterBody = staged[rel]
    if not orig.existed or orig.body != afterBody:
      changed.add(rel)
    beforeBuf.add(rel & ":" & orig.body & "\n")
    afterBuf.add(rel & ":" & afterBody & "\n")

  if changed.len == 0:
    result.ok = false
    result.identicalToOriginal = true
    result.refuseCode = "identical"
    result.message = "changeset produced no effective change across any file"
    result.editDetails = details
    result.beforeHash = simpleHash(beforeBuf)
    result.afterHash = result.beforeHash
    return

  let alloc = allocateWorktree(worktreeRoot, freshChild)
  result.worktree = alloc.path
  if not alloc.ok:
    result.ok = false
    result.refuseCode = "worktree_refused"
    result.message = alloc.message
    return
  try:
    copyRepoToWorktree(repoRoot, alloc.path)
  except CatchableError as e:
    result.ok = false
    result.refuseCode = "copy_failed"
    result.message = "copy to worktree failed: " & e.msg
    return

  # Verify destination containment in candidate worktree before writing any file.
  for rel in opOrder:
    let vpWt = validateCandidateRelPath(alloc.path, rel)
    if not vpWt.ok:
      result.ok = false
      result.targetFile = rel
      result.refuseCode = "unsafe_target"
      result.message = vpWt.err
      return

  for rel in opOrder:
    let dest = alloc.path / rel
    let parent = parentDir(dest)
    if parent.len > 0:
      createDir(parent)
    writeFile(dest, staged[rel])

  result.ok = true
  result.identicalToOriginal = false
  result.targetFile = changed[0]
  result.changedFiles = changed
  result.editsApplied = totalEdits
  result.editDetails = details
  result.beforeHash = simpleHash(beforeBuf)
  result.afterHash = simpleHash(afterBuf)
  result.appliedTreeId = $treeIdForDir(alloc.path)
  result.message = "applied changeset (" & $changed.len & " file(s))"

proc decisionToJson*(d: FixDecision): JsonNode =
  var edits = newJArray()
  for e in d.edits:
    var node = editToProposalJson(e)
    node["old_len"] = %e.oldText.len
    node["new_len"] = %e.newText.len
    node["op"] = %(if e.op.len > 0: e.op else: "replace")
    edits.add(node)
  %*{
    "parse_ok": d.parseOk,
    "parse_error": d.parseError,
    "refuse_code": d.refuseCode,
    "target_file": d.targetFile,
    "decision": d.decision,
    "mode": d.mode,
    "patched_len": d.patchedContent.len,
    "edits": edits,
    "edits_count": d.edits.len,
    "exact_proposal_json": d.exactProposalJson,
    "raw_excerpt": d.rawExcerpt
  }

proc applyToJson*(a: ApplyResult): JsonNode =
  var details = newJArray()
  for d in a.editDetails:
    details.add(%*d)
  var contexts = newJArray()
  for c in a.occurrenceContexts:
    contexts.add(%*c)
  var chFiles = newJArray()
  for f in a.changedFiles:
    chFiles.add(%*f)
  %*{
    "ok": a.ok,
    "identical_to_original": a.identicalToOriginal,
    "worktree": a.worktree,
    "target_file": a.targetFile,
    "changed_files": chFiles,
    "applied_tree_id": a.appliedTreeId,
    "decision": a.decision,
    "message": a.message,
    "before_hash": a.beforeHash,
    "after_hash": a.afterHash,
    "mode": a.mode,
    "edits_applied": a.editsApplied,
    "edit_details": details,
    "refuse_code": a.refuseCode,
    "ambiguous_edit_index": a.ambiguousEditIndex,
    "ambiguous_match_count": a.ambiguousMatchCount,
    "ambiguous_old_text": a.ambiguousOldText,
    "occurrence_contexts": contexts
  }

proc parseCannotFix*(raw: string): tuple[hit: bool; decision: string] =
  ## Recovery may conclude it cannot propose a correction.
  try:
    let node = parseJson(extractJsonObject(raw))
    if node{"cannot_fix"}.getBool(false):
      return (true, node{"decision"}.getStr("cannot_fix"))
  except CatchableError:
    discard
  (false, "")

proc buildAmbiguousFinding*(
    a: ApplyResult; exactProposal: string): string =
  ## Product knowledge at refusal: match count + contexts + intact file. No compile diagnosis.
  var parts: seq[string] = @[]
  parts.add("Apply refused with refuse_code=anchor_ambiguous.")
  parts.add("Edit " & $a.ambiguousEditIndex & " oldText matched " &
            $a.ambiguousMatchCount & " times. The file is unchanged.")
  parts.add("The product does not choose an occurrence for you.")
  parts.add("oldText:")
  parts.add("```")
  parts.add(a.ambiguousOldText)
  parts.add("```")
  for c in a.occurrenceContexts:
    parts.add(c)
  parts.add("Your exact first proposal:")
  parts.add("```json")
  parts.add(exactProposal)
  parts.add("```")
  parts.join("\n")

proc buildMultiProposalFinding*(targets: seq[string]; exactProposal: string): string =
  ## Multi-file / multi-JSON reply: refused before any worktree write.
  var parts: seq[string] = @[]
  parts.add("Apply refused with refuse_code=multi_proposal.")
  parts.add("Response contained " & $targets.len &
            " distinct proposals. No file was written.")
  parts.add("Reformulate as ONE ChangeSetProposal (ops may touch multiple " &
            "files) or signal revise_plan if a prerequisite requires it.")
  parts.add("Targets observed: " & targets.join(", "))
  parts.add("Your exact first proposal payload:")
  parts.add("```json")
  parts.add(exactProposal)
  parts.add("```")
  parts.join("\n")

proc exactProposalPayload*(raw: string): string =
  ## Prefer normalized multi/single proposal JSON for recovery echo.
  let multi = countFixProposals(raw)
  if multi.count > 1:
    var arr = newJArray()
    for body in extractAllBalancedObjects(raw):
      try:
        let node = parseJson(body)
        if node{"target_file"}.getStr.len > 0 or
           (node.hasKey("ops") and node["ops"].kind == JArray and node["ops"].len > 0) or
           (node.hasKey("changes") and node["changes"].kind == JArray and node["changes"].len > 0):
          arr.add(node)
      except CatchableError:
        discard
    return pretty(arr)
  try:
    let extracted = extractJsonObject(raw)
    let node = parseJson(extracted)
    if node.kind == JObject and
       ((node.hasKey("ops") and node["ops"].kind == JArray and node["ops"].len > 0) or
        (node.hasKey("changes") and node["changes"].kind == JArray and node["changes"].len > 0)):
      let cs = normalizeProposalInput(node)
      return pretty(changeSetProposalToJson(cs))
  except CatchableError:
    discard
  let dec = parseFixDecision(raw)
  if dec.exactProposalJson.len > 0:
    return dec.exactProposalJson
  extractJsonObject(raw)

type
  EditDiagnosis* = object
    targetFile*: string          ## declared target_file of the proposal
    foundInFile*: string         ## actual file holding the anchor (may differ)
    editIndex*: int
    oldText*: string
    matchCount*: int
    contexts*: seq[string]
    parseOk*: bool
    note*: string

  ProposalDiagnosis* = object
    rawFaithful*: string          ## single unmodified copy of model reply
    proposalCount*: int
    targets*: seq[string]
    edits*: seq[EditDiagnosis]
    malformedBlocks*: int
    needsRefuse*: bool            ## multi, missing, or ambiguous — no write
    refuseCode*: string
    finding*: string

proc editFieldFromNode(item: JsonNode; names: openArray[string]): string =
  for n in names:
    if item.hasKey(n) and item[n].kind == JString:
      return item[n].getStr.replace("\r\n", "\n")
  ""

proc listSourceRelPaths(sourceRoot: string): seq[string] =
  ## Language-agnostic text sources across workspace (skips SkipTreeNames, oracle,
  ## node_modules, symlinks, and files > 64KB).
  result = @[]
  if sourceRoot.len == 0 or not dirExists(sourceRoot):
    return
  let rootAbs = absolutePath(sourceRoot)
  var stack = @[rootAbs]
  while stack.len > 0:
    let dirPath = stack.pop()
    try:
      for kind, path in walkDir(dirPath):
        if kind in {pcLinkToDir, pcLinkToFile} or symlinkExists(path):
          continue
        let name = splitPath(path).tail
        if isSkippedCopyName(name):
          continue
        if kind == pcDir:
          stack.add(path)
        elif kind == pcFile:
          let sz =
            try: getFileSize(path)
            except OSError: 0'i64
          if sz > 65_536:
            continue
          let rel = relativePath(path, rootAbs).replace('\\', '/')
          if not isUnsafeCandidateRelPath(rel):
            result.add(rel)
    except OSError:
      continue
  result.sort(system.cmp)

proc findAnchorAcrossTree*(
    sourceRoot, anchor, skipRel: string): seq[tuple[rel: string; count: int]] =
  ## Locate an anchor in other tree files when missing from the declared target.
  result = @[]
  if anchor.len == 0: return
  for rel in listSourceRelPaths(sourceRoot):
    if rel == skipRel: continue
    let absPath = sourceRoot / rel
    let body = readFile(absPath).replace("\r\n", "\n")
    let n = findNonOverlapPositions(body, anchor).len
    if n > 0:
      result.add((rel, n))

proc diagnoseEditItem(
    item: JsonNode; tf, content: string; fileExists: bool; ei: int;
    sourceRoot = ""): EditDiagnosis =
  result = EditDiagnosis(
    targetFile: tf, foundInFile: tf, editIndex: ei, parseOk: item.kind == JObject)
  if item.kind != JObject:
    result.note = "malformed_edit_element"
    return
  let one = parseOneTextEdit(item)
  if not one.ok:
    result.note =
      if one.code in ["empty_or_missing_oldText", "oldText_missing"]:
        "empty_or_missing_oldText"
      else: one.code
    return
  result.oldText = one.edit.oldText
  if result.oldText.len == 0:
    result.note = "empty_or_missing_oldText"
    return
  if not fileExists:
    result.note = "target_missing"
    result.matchCount = 0
    # Still search the tree so the model learns the real file.
    if sourceRoot.len > 0:
      let hits = findAnchorAcrossTree(sourceRoot, result.oldText, tf)
      if hits.len == 1:
        result.foundInFile = hits[0].rel
        result.matchCount = hits[0].count
        result.note = "anchor_wrong_file"
        result.contexts.add("anchor found in " & hits[0].rel &
                            " (declared target_file was " & tf & ")")
      elif hits.len > 1:
        result.note = "anchor_wrong_file"
        for h in hits:
          result.contexts.add("also in " & h.rel & " (" & $h.count & " match(es))")
    return
  let positions = findNonOverlapPositions(content, result.oldText)
  result.matchCount = positions.len
  if positions.len > 1:
    var oi = 0
    for pos in positions:
      inc oi
      result.contexts.add(
        "occurrence " & $oi & " of " & $positions.len & ":\n" &
        contextAroundMatch(content, pos, result.oldText.len))
    result.note = "anchor_ambiguous"
  elif positions.len == 0:
    result.note = "anchor_missing"
    result.foundInFile = ""
    if sourceRoot.len > 0:
      let hits = findAnchorAcrossTree(sourceRoot, result.oldText, tf)
      if hits.len >= 1:
        result.note = "anchor_wrong_file"
        result.foundInFile = hits[0].rel
        result.matchCount = hits[0].count
        result.contexts.add(
          "anchor NOT in declared target_file=" & tf &
          "; found in " & hits[0].rel & " (" & $hits[0].count & " match(es))")
        for h in hits[1 .. ^1]:
          result.contexts.add("also in " & h.rel & " (" & $h.count & " match(es))")
  else:
    result.foundInFile = tf
    let op = if one.edit.op.len > 0: one.edit.op else: "replace"
    result.note =
      case op
      of "insert_before": "insert_before_unique"
      of "insert_after": "insert_after_unique"
      of "insert_line_before": "insert_line_before_unique"
      of "insert_line_after": "insert_line_after_unique"
      else: "anchor_unique"

proc syntheticEditJsonForOp(op: FileOp): JsonNode =
  case op.anchorOp
  of "insert_before": %*{"insertBefore": op.search, "newText": op.replace}
  of "insert_after": %*{"insertAfter": op.search, "newText": op.replace}
  of "insert_line_before": %*{"insertLineBefore": op.search, "newText": op.replace}
  of "insert_line_after": %*{"insertLineAfter": op.search, "newText": op.replace}
  else: %*{"oldText": op.search, "newText": op.replace}

proc diagnoseRawAgainstTree*(sourceRoot, raw: string): ProposalDiagnosis =
  ## Read-only: one faithful raw copy + per-edit oldText counts in current tree.
  ## Supports multi-file ChangeSetProposal (`ops`/`changes`/`files`) and legacy
  ## single-file (`target_file` + `edits`/`patched_content`).
  ## Never writes. Malformed / unreadable JSON is kept in rawFaithful and refused
  ## so a bounded recovery turn can reformulate.
  result.rawFaithful = raw
  result.edits = @[]
  result.targets = @[]
  for body in extractAllBalancedObjects(raw):
    try:
      let node = parseJson(body)
      if node.kind != JObject: continue
      let tf = node{"target_file"}.getStr
      let hasOps = node.hasKey("ops") and node["ops"].kind == JArray and node["ops"].len > 0
      let hasChanges = node.hasKey("changes") and node["changes"].kind == JArray and node["changes"].len > 0
      let hasFiles = node.hasKey("files") and node["files"].kind == JArray and node["files"].len > 0
      if tf.len == 0 and not hasOps and not hasChanges and not hasFiles: continue
      inc result.proposalCount
      if hasOps or hasChanges or hasFiles:
        try:
          let cs = normalizeProposalInput(node)
          var staged = initTable[string, string]()
          for oi, op in cs.ops:
            if op.path notin result.targets:
              result.targets.add(op.path)
            let vp = validateCandidateRelPath(sourceRoot, op.path)
            if not vp.ok:
              result.edits.add(EditDiagnosis(
                targetFile: op.path, foundInFile: op.path, editIndex: oi + 1,
                parseOk: true, note: "unsafe_target", matchCount: 0,
                contexts: @[vp.err]))
              continue
            case op.kind
            of foCreate:
              let existsNonEmpty =
                if op.path in staged: staged[op.path].len > 0
                else: fileExists(vp.absPath) and readFile(vp.absPath).len > 0
              if existsNonEmpty:
                result.edits.add(EditDiagnosis(
                  targetFile: op.path, foundInFile: op.path, editIndex: oi + 1,
                  parseOk: true, note: "target_exists", matchCount: 1))
              else:
                staged[op.path] = op.content.replace("\r\n", "\n")
                result.edits.add(EditDiagnosis(
                  targetFile: op.path, foundInFile: op.path, editIndex: oi + 1,
                  parseOk: true, note: "create_file", matchCount: 1))
            of foReplace:
              staged[op.path] = op.content.replace("\r\n", "\n")
              let note =
                if fileExists(vp.absPath): "patched_content_mode"
                else: "create_file"
              result.edits.add(EditDiagnosis(
                targetFile: op.path, foundInFile: op.path, editIndex: oi + 1,
                parseOk: true, note: note, matchCount: 1))
            of foPatch:
              var hasContent = false
              var curContent = ""
              if op.path in staged:
                hasContent = true
                curContent = staged[op.path]
              elif fileExists(vp.absPath):
                hasContent = true
                curContent = readFile(vp.absPath).replace("\r\n", "\n")
              let edDiag = diagnoseEditItem(
                syntheticEditJsonForOp(op), op.path, curContent, hasContent,
                oi + 1, sourceRoot)
              result.edits.add(edDiag)
              if edDiag.note in ["anchor_unique", "insert_before_unique",
                                 "insert_after_unique", "insert_line_before_unique",
                                 "insert_line_after_unique"]:
                let applied = applyEditsToContent(
                  curContent,
                  @[TextEdit(oldText: op.search, newText: op.replace, op: op.anchorOp)])
                if applied.ok:
                  staged[op.path] = applied.content
        except CatchableError as ce:
          let errTarget = if tf.len > 0: tf else: "(changeset)"
          result.targets.add(errTarget)
          let noteStr =
            if ".." in ce.msg or "unsafe" in ce.msg: "unsafe_target"
            else: "malformed_json_block"
          result.edits.add(EditDiagnosis(
            targetFile: errTarget, editIndex: 0, parseOk: false,
            note: noteStr, matchCount: -1, contexts: @[ce.msg]))
      else:
        result.targets.add(tf)
        let absPath = sourceRoot / tf
        let fileExists = fileExists(absPath)
        let content =
          if fileExists: readFile(absPath).replace("\r\n", "\n")
          else: ""
        let editsNode = node{"edits"}
        if editsNode != nil and editsNode.kind == JArray and editsNode.len > 0:
          var ei = 0
          for item in editsNode:
            inc ei
            result.edits.add(
              diagnoseEditItem(item, tf, content, fileExists, ei, sourceRoot))
        elif node.hasKey("patched_content"):
          # Create vs edit: missing target + non-empty body ⇒ create_file (not refuse).
          # edits on a missing file remain target_missing; only patched_content creates.
          let body = node{"patched_content"}.getStr
          var note = "target_missing"
          var matches = 0
          if fileExists:
            note = "patched_content_mode"
            matches = 1
          elif body.len > 0:
            note = "create_file"
            matches = 1
          var ed = EditDiagnosis(
            targetFile: tf, foundInFile: tf, editIndex: 1, parseOk: true,
            note: note, matchCount: matches)
          result.edits.add(ed)
        else:
          var ed = EditDiagnosis(
            targetFile: tf, foundInFile: tf, editIndex: 0, parseOk: true,
            note: "missing_edits")
          result.edits.add(ed)
    except CatchableError:
      if "\"target_file\"" in body or "\"ops\"" in body:
        inc result.proposalCount
        inc result.malformedBlocks
        let key = "\"target_file\""
        let k = body.find(key)
        var tf = "(unparseable)"
        if k >= 0:
          let colon = body.find(':', k + key.len)
          let q1 = if colon >= 0: body.find('"', colon + 1) else: -1
          let q2 = if q1 >= 0: body.find('"', q1 + 1) else: -1
          if q1 >= 0 and q2 > q1:
            tf = body[q1+1 ..< q2]
        result.targets.add(tf)
        result.edits.add(EditDiagnosis(
          targetFile: tf, editIndex: 0, parseOk: false,
          note: "malformed_json_block", matchCount: -1))

  # Unreadable reply (e.g. Nim """ inside JSON): no balanced object extracted.
  if result.proposalCount == 0:
    let stripped = raw.strip()
    if stripped.len > 0 and ("target_file" in stripped or "\"ops\"" in stripped or
                             '{' in stripped or stripped.startsWith("```")):
      result.needsRefuse = true
      result.refuseCode = "parse_error"
      result.malformedBlocks = 1
      result.edits.add(EditDiagnosis(
        targetFile: "(unparseable)", editIndex: 0, parseOk: false,
        note: "malformed_json_block", matchCount: -1))

  # Classify refuse without writing.
  if result.proposalCount > 1:
    result.needsRefuse = true
    result.refuseCode = "multi_proposal"
  else:
    for ed in result.edits:
      # create_file / patched_content_mode are valid apply paths — never refuse.
      if ed.note in ["anchor_ambiguous", "anchor_missing", "anchor_wrong_file",
                     "target_missing", "target_exists", "unsafe_target",
                     "empty_or_missing_oldText", "malformed_edit_element",
                     "missing_edits", "malformed_json_block"]:
        result.needsRefuse = true
        if ed.note == "anchor_ambiguous":
          result.refuseCode = "anchor_ambiguous"
        elif ed.note == "unsafe_target":
          if result.refuseCode.len == 0: result.refuseCode = "unsafe_target"
        elif ed.note == "anchor_wrong_file":
          if result.refuseCode.len == 0: result.refuseCode = "anchor_wrong_file"
        elif ed.note == "malformed_json_block":
          if result.refuseCode.len == 0: result.refuseCode = "parse_error"
        elif result.refuseCode.len == 0:
          result.refuseCode = ed.note
  if result.refuseCode.len == 0 and result.needsRefuse:
    result.refuseCode = "apply_refused"

  var parts: seq[string] = @[]
  parts.add("Read-only diagnosis (no file was written).")
  parts.add("Proposal count: " & $result.proposalCount &
            " (malformed blocks: " & $result.malformedBlocks & ").")
  if result.refuseCode == "parse_error":
    parts.add("JSON illisible ou non extractible. Reformule en JSON strict, " &
              "ou utilise insertBefore/insertAfter sur une ancre unique " &
              "vérifiée dans l'arbre courant (pas de \"\"\" hors chaîne JSON).")
  if result.refuseCode == "anchor_wrong_file":
    parts.add("Une ou plusieurs ancres appartiennent à un autre fichier que " &
              "target_file. Reformule: " &
              "soit une proposition ChangeSetProposal / target_file pour le fichier où l'ancre a été trouvée, " &
              "soit revise_plan pour revoir le découpage.")
  if result.targets.len > 0:
    parts.add("Targets: " & result.targets.join(", "))
  if result.proposalCount > 1:
    parts.add("Multiple top-level JSON proposals are forbidden; reformulate as ONE " &
              "ChangeSetProposal JSON object (ops/changes) or signal revise_plan.")
  for ed in result.edits:
    var line = "Edit " & $ed.editIndex & " declared_target=" & ed.targetFile &
               ": note=" & ed.note & " match_count=" & $ed.matchCount
    if ed.foundInFile.len > 0 and ed.foundInFile != ed.targetFile:
      line.add(" found_in_file=" & ed.foundInFile)
    elif ed.foundInFile.len > 0:
      line.add(" found_in_file=" & ed.foundInFile)
    parts.add(line)
    if ed.oldText.len > 0:
      parts.add("oldText/anchor:")
      parts.add("```")
      parts.add(ed.oldText)
      parts.add("```")
    for c in ed.contexts:
      parts.add(c)
  parts.add("Faithful raw response (single copy, including any malformed block):")
  parts.add("```")
  parts.add(raw)
  parts.add("```")
  result.finding = parts.join("\n")
