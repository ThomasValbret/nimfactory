## Real-API double-lock, safe .keys loader, secret redaction, and <= 10.00 EUR budget guard.

import std/[algorithm, json, locks, math, options, os, posix, sets, strutils, sysrand, tables]
import ./types
import ./telemetry

const
  DefaultUsdToEur* = "0.95"
  MaxRealApiEurCents* = 1000'i64
  LedgerSchema* = "nimfactory.e2e-budget-ledger/0.1"

var
  LOCK_EX_C {.importc: "LOCK_EX", header: "<sys/file.h>".}: cint
  LOCK_UN_C {.importc: "LOCK_UN", header: "<sys/file.h>".}: cint

proc c_flock(fd: cint; operation: cint): cint {.importc: "flock", header: "<sys/file.h>".}

type
  BudgetExceededError* = object of CatchableError
  RealApiGateError* = object of CatchableError

  BudgetGuard* = ref object
    ledgerPath*: string
    lockPath*: string
    maxEurCents*: int64
    maxEurStr*: string
    rateNum*: int64
    rateDen*: int64
    usdToEurStr*: string
    lock: Lock

type
  SecretNodeObj = object
    data: ptr UncheckedArray[char]
    len: int
    next: ptr SecretNodeObj
  SecretNode = ptr SecretNodeObj

var
  secretsLock: Lock
  activeSecretsHead: SecretNode = nil

initLock(secretsLock)

proc registerSecret*(secret: string) {.gcsafe.} =
  if secret.len < 4:
    return
  withLock(secretsLock):
    var cur = activeSecretsHead
    while cur != nil:
      if cur.len == secret.len:
        var same = true
        for i in 0 ..< secret.len:
          if cur.data[i] != secret[i]:
            same = false
            break
        if same:
          return
      cur = cur.next
    let node = cast[SecretNode](allocShared0(sizeof(SecretNodeObj)))
    node.len = secret.len
    node.data = cast[ptr UncheckedArray[char]](allocShared(secret.len))
    copyMem(node.data, unsafeAddr secret[0], secret.len)
    node.next = activeSecretsHead
    activeSecretsHead = node

proc isTokenChar(ch: char): bool {.inline.} =
  ch in {'A'..'Z', 'a'..'z', '0'..'9', '_', '-'}

proc isSpaceChar(ch: char): bool {.inline.} =
  ch in {' ', '\t', '\r', '\n'}

proc redactSkTokens(s: string): string {.gcsafe.} =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if i + 3 < s.len and s[i] == 's' and s[i + 1] == 'k' and s[i + 2] == '-':
      var j = i + 3
      while j < s.len and isTokenChar(s[j]):
        inc j
      if j - (i + 3) >= 10:
        result.add("[REDACTED]")
        i = j
        continue
    result.add(s[i])
    inc i

proc redactAizaTokens(s: string): string {.gcsafe.} =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if i + 4 < s.len and s[i] == 'A' and s[i + 1] == 'I' and s[i + 2] == 'z' and s[i + 3] == 'a':
      var j = i + 4
      while j < s.len and isTokenChar(s[j]):
        inc j
      if j - (i + 4) >= 6:
        result.add("[REDACTED]")
        i = j
        continue
    result.add(s[i])
    inc i

proc redactAqTokens(s: string): string {.gcsafe.} =
  result = newStringOfCap(s.len)
  var i = 0
  while i < s.len:
    if i + 3 < s.len and s[i] == 'A' and s[i + 1] == 'Q' and s[i + 2] == '.':
      var j = i + 3
      while j < s.len and isTokenChar(s[j]):
        inc j
      if j - (i + 3) >= 12:
        result.add("[REDACTED]")
        i = j
        continue
    result.add(s[i])
    inc i

const
  RedactedMarker = "[REDACTED]"
  MaxRedactDepth = 64
  StopDelims = {'"', '\'', ',', ';', ')', '}', ']'}
  SecretKeyNames = ["x-goog-api-key", "OPENAI_API_KEY", "GEMINI_API_KEY", "ANTHROPIC_API_KEY"]

type
  DecodedString = object
    text: string
    rawStarts: seq[int]
    rawEnds: seq[int]

  RedactionEdit = object
    startPos: int
    endPos: int

proc isHorizSpace(ch: char): bool {.inline.} =
  ch in {' ', '\t'}

proc isAlphaNum(ch: char): bool {.inline.} =
  ch in {'A'..'Z', 'a'..'z', '0'..'9'}

proc hexVal(ch: char): int {.inline.} =
  case ch
  of '0'..'9': ord(ch) - ord('0')
  of 'a'..'f': ord(ch) - ord('a') + 10
  of 'A'..'F': ord(ch) - ord('A') + 10
  else: -1

proc losslessDecode(raw: string; singleQuotedOuter: bool = false): DecodedString =
  result.text = newStringOfCap(raw.len)
  result.rawStarts = newSeqOfCap[int](raw.len)
  result.rawEnds = newSeqOfCap[int](raw.len)
  var k = 0
  while k < raw.len:
    if raw[k] == '\\' and k + 1 < raw.len:
      let esc = raw[k + 1]
      var decodedCh = '\0'
      var step = 0
      case esc
      of '"':
        if not singleQuotedOuter:
          decodedCh = '"'
          step = 2
      of '\'':
        decodedCh = '\''
        step = 2
      of '\\':
        decodedCh = '\\'
        step = 2
      of '/':
        decodedCh = '/'
        step = 2
      of 't':
        decodedCh = '\t'
        step = 2
      of 'r':
        decodedCh = '\r'
        step = 2
      of 'n':
        decodedCh = '\n'
        step = 2
      of 'b':
        decodedCh = '\b'
        step = 2
      of 'f':
        decodedCh = '\f'
        step = 2
      of 'u':
        if k + 5 < raw.len:
          let h0 = hexVal(raw[k + 2])
          let h1 = hexVal(raw[k + 3])
          let h2 = hexVal(raw[k + 4])
          let h3 = hexVal(raw[k + 5])
          if h0 >= 0 and h1 >= 0 and h2 >= 0 and h3 >= 0:
            let cp = (h0 shl 12) or (h1 shl 8) or (h2 shl 4) or h3
            if cp >= 0x20 and cp <= 0x7E:
              decodedCh = char(cp)
              step = 6
      else:
        discard
      if step > 0:
        result.text.add(decodedCh)
        result.rawStarts.add(k)
        result.rawEnds.add(k + step)
        k += step
        continue
    result.text.add(raw[k])
    result.rawStarts.add(k)
    result.rawEnds.add(k + 1)
    inc k

proc mayContainSecretPattern(raw: string): bool {.inline.} =
  for i in 0 ..< raw.len:
    let ch = raw[i]
    if ch in {'b', 'B', 'x', 'X', '_'}:
      return true
    if ch == '\\' and i + 1 < raw.len and raw[i + 1] == 'u':
      return true
  false

proc matchKeyAt(s: string; keyStart: int; keyEnd: var int): bool {.inline.} =
  for kn in SecretKeyNames:
    if keyStart + kn.len <= s.len and cmpIgnoreCase(s[keyStart ..< keyStart + kn.len], kn) == 0:
      keyEnd = keyStart + kn.len
      return true
  false

proc isExactSecretKeyName(candidate: string): bool {.inline.} =
  for kn in SecretKeyNames:
    if candidate.len == kn.len and cmpIgnoreCase(candidate, kn) == 0:
      return true
  false

proc matchSecretKeyAndSep(s: string; i: int; valStart: var int): bool =
  var after = 0
  var keyEnd = 0
  if s[i] in {'"', '\''}:
    let q = s[i]
    if matchKeyAt(s, i + 1, keyEnd) and keyEnd < s.len and s[keyEnd] == q:
      after = keyEnd + 1
    else:
      var k = i + 1
      let limit = min(s.len, i + 256)
      var closed = false
      var hasBackslash = false
      while k < limit and s[k] notin {'\r', '\n'}:
        if s[k] == '\\':
          hasBackslash = true
          if k + 1 < limit and s[k + 1] notin {'\r', '\n'}:
            k += 2
            continue
          break
        if s[k] == q:
          closed = true
          break
        inc k
      if not closed or not hasBackslash:
        return false
      let dec = losslessDecode(s[i + 1 ..< k], singleQuotedOuter = (q == '\''))
      if not isExactSecretKeyName(dec.text):
        return false
      after = k + 1
  elif s[i] == '\\' and i + 1 < s.len and s[i + 1] in {'"', '\''}:
    if matchKeyAt(s, i + 2, keyEnd) and keyEnd + 1 < s.len and s[keyEnd] == '\\' and s[keyEnd + 1] == s[i + 1]:
      after = keyEnd + 2
    else:
      let limit = min(s.len, i + 256)
      var eol = i
      while eol < limit and s[eol] notin {'\r', '\n'}:
        inc eol
      let dec = losslessDecode(s[i ..< eol])
      if dec.text.len < 2 or dec.text[0] notin {'"', '\''}:
        return false
      let q = dec.text[0]
      var scan = 1
      var closed = false
      while scan < dec.text.len and dec.text[scan] notin {'\r', '\n'}:
        if dec.text[scan] == '\\' and scan + 1 < dec.text.len:
          scan += 2
          continue
        if dec.text[scan] == q:
          closed = true
          break
        inc scan
      if not closed or not isExactSecretKeyName(dec.text[1 ..< scan]):
        return false
      after = i + dec.rawEnds[scan]
  else:
    if i > 0 and (isAlphaNum(s[i - 1]) or s[i - 1] == '_' or s[i - 1] == '-'):
      return false
    if not matchKeyAt(s, i, keyEnd):
      return false
    after = keyEnd

  while after < s.len and isHorizSpace(s[after]):
    inc after
  if after < s.len and s[after] in {':', '='}:
    inc after
  elif after + 5 < s.len and s[after] == '\\' and s[after + 1] == 'u' and
       s[after + 2] == '0' and s[after + 3] == '0' and s[after + 4] == '3' and
       s[after + 5] in {'a', 'A', 'd', 'D'}:
    after += 6
  else:
    return false
  while after < s.len and isHorizSpace(s[after]):
    inc after
  if after >= s.len or s[after] in {'\r', '\n'}:
    return false
  valStart = after
  true

proc scanSecretValue(s: string; j: int; depth: int): tuple[consumedEnd: int, hasEdit: bool, edit: RedactionEdit] =
  if s[j] in {'"', '\''}:
    let q = s[j]
    var scan = j + 1
    var closed = false
    while scan < s.len and s[scan] notin {'\r', '\n'}:
      if s[scan] == '\\' and scan + 1 < s.len:
        scan += 2
        continue
      if s[scan] == q:
        closed = true
        break
      inc scan
    let consumedEnd = if closed: scan + 1 else: scan
    if scan > j + 1 and s[j + 1 ..< scan] != RedactedMarker:
      return (consumedEnd, true, RedactionEdit(startPos: j + 1, endPos: scan))
    return (consumedEnd, false, RedactionEdit())

  if s[j] == '\\' and j + 1 < s.len and s[j + 1] in {'"', '\''} and depth < MaxRedactDepth:
    var eol = j
    while eol < s.len and s[eol] notin {'\r', '\n'}:
      inc eol
    let dec = losslessDecode(s[j ..< eol])
    if dec.text.len > 0 and dec.text[0] in {'"', '\''}:
      let q = dec.text[0]
      var scan = 1
      var closed = false
      while scan < dec.text.len and dec.text[scan] notin {'\r', '\n'}:
        if dec.text[scan] == '\\' and scan + 1 < dec.text.len:
          scan += 2
          continue
        if dec.text[scan] == q:
          closed = true
          break
        inc scan
      let consumedEnd =
        if closed: j + dec.rawEnds[scan]
        elif scan > 1: j + dec.rawEnds[scan - 1]
        else: j + dec.rawEnds[0]
      if scan > 1 and dec.text[1 ..< scan] != RedactedMarker:
        return (
          consumedEnd,
          true,
          RedactionEdit(startPos: j + dec.rawStarts[1], endPos: j + dec.rawEnds[scan - 1]),
        )
      return (consumedEnd, false, RedactionEdit())

  var k = j
  if k + RedactedMarker.len <= s.len and s[k ..< k + RedactedMarker.len] == RedactedMarker:
    let afterRed = k + RedactedMarker.len
    if afterRed == s.len or isSpaceChar(s[afterRed]) or s[afterRed] in StopDelims:
      return (afterRed, false, RedactionEdit())
    k = afterRed
  while k < s.len and not isSpaceChar(s[k]) and s[k] notin StopDelims:
    inc k
  if k > j:
    return (k, true, RedactionEdit(startPos: j, endPos: k))
  (j, false, RedactionEdit())

proc collectRedactionEdits(s: string; depth: int = 0): seq[RedactionEdit] {.gcsafe.} =
  result = @[]
  var i = 0
  while i < s.len:
    # 1. Bearer <value>
    if i + 6 < s.len and
       (i == 0 or (not isAlphaNum(s[i - 1]) and s[i - 1] != '_' and s[i - 1] != '-')) and
       cmpIgnoreCase(s[i ..< i + 6], "Bearer") == 0 and
       isHorizSpace(s[i + 6]):
      var j = i + 6
      while j < s.len and isHorizSpace(s[j]):
        inc j
      if j < s.len and s[j] notin {'\r', '\n'}:
        let (consumedEnd, hasEdit, ed) = scanSecretValue(s, j, depth)
        if hasEdit:
          result.add(ed)
        i = if consumedEnd > i: consumedEnd else: j + 1
        continue

    # 2. Header or env key assignment (quoted or unquoted): x-goog-api-key / *_API_KEY
    var valStart = 0
    if matchSecretKeyAndSep(s, i, valStart):
      if valStart + 6 < s.len and
         cmpIgnoreCase(s[valStart ..< valStart + 6], "Bearer") == 0 and
         isHorizSpace(s[valStart + 6]):
        var b = valStart + 6
        while b < s.len and isHorizSpace(s[b]):
          inc b
        if b < s.len and s[b] notin {'\r', '\n'}:
          i = valStart
          continue
      let (consumedEnd, hasEdit, ed) = scanSecretValue(s, valStart, depth)
      if hasEdit:
        result.add(ed)
      i = if consumedEnd > i: consumedEnd else: valStart + 1
      continue

    # 3. Outer quoted container string ("..." or non-apostrophe '...')
    if depth < MaxRedactDepth and
       (s[i] == '"' or
        (s[i] == '\'' and
         (i == 0 or
          (not isAlphaNum(s[i - 1]) and
           not (i >= RedactedMarker.len and s[i - RedactedMarker.len ..< i] == RedactedMarker))))):
      let q = s[i]
      var k = i + 1
      var closed = false
      while k < s.len and s[k] notin {'\r', '\n'}:
        if s[k] == '\\' and k + 1 < s.len:
          k += 2
          continue
        if s[k] == q:
          closed = true
          break
        inc k
      let rawStart = i + 1
      let rawEnd = k
      if rawEnd > rawStart and mayContainSecretPattern(s[rawStart ..< rawEnd]):
        let dec = losslessDecode(s[rawStart ..< rawEnd], singleQuotedOuter = (q == '\''))
        let innerEdits = collectRedactionEdits(dec.text, depth + 1)
        for ed in innerEdits:
          result.add(RedactionEdit(
            startPos: rawStart + dec.rawStarts[ed.startPos],
            endPos: rawStart + dec.rawEnds[ed.endPos - 1],
          ))
      i = if closed: k + 1 else: k
      continue

    inc i

proc redactStructuredTokens(s: string): string {.gcsafe.} =
  let edits = collectRedactionEdits(s, 0)
  if edits.len == 0:
    return s
  result = newStringOfCap(s.len)
  var cursor = 0
  for ed in edits:
    if ed.startPos > cursor:
      result.add(s[cursor ..< ed.startPos])
    result.add(RedactedMarker)
    cursor = ed.endPos
  if cursor < s.len:
    result.add(s[cursor ..< s.len])

proc redactRawScalars(s: string; sortedSecrets: seq[string]): string {.gcsafe.} =
  var outText = s
  for sec in sortedSecrets:
    outText = outText.replace(sec, "[REDACTED]")
  outText = redactSkTokens(outText)
  outText = redactAizaTokens(outText)
  outText = redactAqTokens(outText)
  outText = redactStructuredTokens(outText)
  outText

proc looksLikeJsonContainer(raw: string): bool {.inline.} =
  let t = raw.strip()
  t.len >= 2 and ((t[0] == '{' and t[^1] == '}') or (t[0] == '[' and t[^1] == ']'))

proc textHasRawSecret(s: string; sortedSecrets: seq[string]): bool {.gcsafe.} =
  for sec in sortedSecrets:
    if sec in s:
      return true
  if redactSkTokens(s) != s or redactAizaTokens(s) != s or redactAqTokens(s) != s:
    return true
  if collectRedactionEdits(s, 0).len > 0:
    return true
  false

proc jsonHasRemainingSecret(
    node: JsonNode;
    sortedSecrets: seq[string];
    underSecretKey: bool = false;
    depth: int = 0;
): bool {.gcsafe.} =
  if node.isNil:
    return false
  case node.kind
  of JNull:
    false
  of JBool, JInt, JFloat:
    underSecretKey
  of JString:
    let v = node.getStr()
    if underSecretKey and v != RedactedMarker and v.strip().len > 0:
      return true
    if textHasRawSecret(v, sortedSecrets):
      return true
    if depth < 16 and looksLikeJsonContainer(v):
      try:
        let inner = parseJson(v)
        if inner.kind in {JObject, JArray}:
          return jsonHasRemainingSecret(inner, sortedSecrets, underSecretKey, depth + 1)
      except CatchableError:
        discard
    false
  of JArray:
    for elem in node.elems:
      if jsonHasRemainingSecret(elem, sortedSecrets, underSecretKey, depth + 1):
        return true
    false
  of JObject:
    for k, v in node.pairs:
      if textHasRawSecret(k, sortedSecrets):
        return true
      let keyIsSecret = underSecretKey or isExactSecretKeyName(k)
      if jsonHasRemainingSecret(v, sortedSecrets, keyIsSecret, depth + 1):
        return true
    false

proc redactJsonNode(
    node: JsonNode;
    sortedSecrets: seq[string];
    underSecretKey: bool = false;
    depth: int = 0;
): JsonNode {.gcsafe.} =
  if node.isNil:
    return newJNull()
  case node.kind
  of JNull:
    return newJNull()
  of JBool, JInt, JFloat:
    return (if underSecretKey: %RedactedMarker else: copy(node))
  of JString:
    let v = node.getStr()
    if depth < 16 and looksLikeJsonContainer(v):
      try:
        let inner = parseJson(v)
        if inner.kind in {JObject, JArray}:
          return %($redactJsonNode(inner, sortedSecrets, underSecretKey, depth + 1))
      except CatchableError:
        discard
    if underSecretKey:
      let stripped = v.strip()
      if stripped.len == 0 or v == RedactedMarker:
        return %v
      if stripped.len >= 7 and cmpIgnoreCase(stripped[0 ..< 6], "Bearer") == 0 and isHorizSpace(stripped[6]):
        return %"Bearer [REDACTED]"
      return %RedactedMarker
    return %redactRawScalars(v, sortedSecrets)
  of JArray:
    result = newJArray()
    for elem in node.elems:
      result.add(redactJsonNode(elem, sortedSecrets, underSecretKey, depth + 1))
  of JObject:
    result = newJObject()
    for k, v in node.pairs:
      let safeKey = redactRawScalars(k, sortedSecrets)
      let keyIsSecret = underSecretKey or isExactSecretKeyName(k) or isExactSecretKeyName(safeKey)
      result[safeKey] = redactJsonNode(v, sortedSecrets, keyIsSecret, depth + 1)

proc redactSecrets*(text: string; extraSecrets: openArray[string] = []): string {.gcsafe.} =
  if text.len == 0:
    return text
  var merged = initHashSet[string]()
  withLock(secretsLock):
    var cur = activeSecretsHead
    while cur != nil:
      if cur.len >= 4:
        var s = newString(cur.len)
        copyMem(addr s[0], cur.data, cur.len)
        merged.incl(s)
      cur = cur.next
  for s in extraSecrets:
    if s.len >= 4:
      merged.incl(s)

  var sortedSecrets: seq[string] = @[]
  for s in merged:
    sortedSecrets.add(s)
  sortedSecrets.sort(proc(a, b: string): int = cmp(b.len, a.len))

  let fastRedacted = redactRawScalars(text, sortedSecrets)
  if looksLikeJsonContainer(text):
    try:
      let origNode = parseJson(text)
      if origNode.kind in {JObject, JArray}:
        var fastOk = false
        try:
          let fastNode = parseJson(fastRedacted)
          if fastNode.kind == origNode.kind and not jsonHasRemainingSecret(fastNode, sortedSecrets):
            fastOk = true
        except CatchableError:
          fastOk = false
        if fastOk:
          return fastRedacted
        return $redactJsonNode(origNode, sortedSecrets)
    except CatchableError:
      discard
  fastRedacted

proc isRealApiAllowed*(cliRealApi: bool; env: Table[string, string]): tuple[allowed: bool, reason: string] =
  if cliRealApi and env.getOrDefault("NIMFACTORY_E2E_REAL_API", "") == "1":
    return (true, "enabled")
  (false, "SKIP_REAL_API_DISABLED")

proc isRealApiAllowed*(cliRealApi: bool): tuple[allowed: bool, reason: string] =
  if cliRealApi and getEnv("NIMFACTORY_E2E_REAL_API", "") == "1":
    return (true, "enabled")
  (false, "SKIP_REAL_API_DISABLED")

proc findKeyFile*(repoRoot: string): Option[string] =
  let candidates = @[
    repoRoot / ".keys" / "api_provider_key",
    repoRoot / ".keys",
    "/opt/nimFactory/.keys/api_provider_key",
    "/opt/nimFactory/.keys",
    "/opt/.keys/api_provider_key",
    "/opt/.keys",
  ]
  for path in candidates:
    try:
      if fileExists(path):
        return some(path)
    except OSError:
      continue
  none(string)

proc stripOuterQuotes(s: string): string =
  if s.len >= 2 and ((s[0] == '"' and s[^1] == '"') or (s[0] == '\'' and s[^1] == '\'')):
    return s[1 ..< s.len - 1]
  s

proc stripInlineComment(s: string): string =
  var inSingle = false
  var inDouble = false
  var i = 0
  while i < s.len:
    let ch = s[i]
    if inSingle:
      if ch == '\'':
        inSingle = false
    elif inDouble:
      if ch == '\\' and i + 1 < s.len:
        i += 2
        continue
      elif ch == '"':
        inDouble = false
    else:
      if ch == '\'':
        inSingle = true
      elif ch == '"':
        inDouble = true
      elif ch == '#':
        return s[0 ..< i]
    inc i
  s

type
  KeyFileEntries* = object
    geminiKey*: string
    openaiKey*: string
    rawKey*: string

  ModelPricingEntry* = tuple[prefix: string, inputMicroUsdPer1k: int64, outputMicroUsdPer1k: int64]

const
  ModelPricingTable*: array[11, ModelPricingEntry] = [
    (prefix: "gemini-3.8-flash", inputMicroUsdPer1k: 750'i64, outputMicroUsdPer1k: 3750'i64),
    (prefix: "gemini-3-flash", inputMicroUsdPer1k: 500'i64, outputMicroUsdPer1k: 3000'i64),
    (prefix: "gemini-2.5-flash-lite", inputMicroUsdPer1k: 100'i64, outputMicroUsdPer1k: 400'i64),
    (prefix: "gemini-2.5-flash", inputMicroUsdPer1k: 300'i64, outputMicroUsdPer1k: 2500'i64),
    (prefix: "gemini-2.5-pro", inputMicroUsdPer1k: 1250'i64, outputMicroUsdPer1k: 10000'i64),
    (prefix: "gemini-2.0-flash-lite", inputMicroUsdPer1k: 75'i64, outputMicroUsdPer1k: 300'i64),
    (prefix: "gemini-2.0-flash", inputMicroUsdPer1k: 100'i64, outputMicroUsdPer1k: 400'i64),
    (prefix: "gemini-1.5-flash", inputMicroUsdPer1k: 75'i64, outputMicroUsdPer1k: 300'i64),
    (prefix: "gemini-1.5-pro", inputMicroUsdPer1k: 1250'i64, outputMicroUsdPer1k: 5000'i64),
    (prefix: "gpt-4o-mini", inputMicroUsdPer1k: 150'i64, outputMicroUsdPer1k: 600'i64),
    (prefix: "gpt-4o", inputMicroUsdPer1k: 2500'i64, outputMicroUsdPer1k: 10000'i64),
  ]

proc parseKeyFileEntries*(keyPath: string): KeyFileEntries =
  let raw = readFile(keyPath)
  for line in raw.splitLines():
    var stripped = stripInlineComment(line).strip()
    if stripped.len == 0:
      continue
    if stripped.startsWith("export") and stripped.len > "export".len and stripped["export".len] in {' ', '\t'}:
      stripped = stripped["export".len .. ^1].strip()
      if stripped.len == 0:
        continue
    let eqPos = stripped.find('=')
    if eqPos > 0:
      let varName = stripped[0 ..< eqPos].strip()
      let val = stripOuterQuotes(stripped[eqPos + 1 .. ^1].strip()).strip()
      if varName == "GEMINI_API_KEY" and val.len > 0 and result.geminiKey.len == 0:
        result.geminiKey = val
      elif varName == "OPENAI_API_KEY" and val.len > 0 and result.openaiKey.len == 0:
        result.openaiKey = val
    else:
      let val = stripOuterQuotes(stripped).strip()
      if val.len > 0:
        if val.startsWith("AIza") or val.startsWith("AQ."):
          if result.geminiKey.len == 0:
            result.geminiKey = val
        elif val.startsWith("sk-"):
          if result.openaiKey.len == 0:
            result.openaiKey = val
        elif result.rawKey.len == 0:
          result.rawKey = val

proc loadApiKeysSafely*(
    repoRoot: string;
    env: var Table[string, string];
): tuple[ok: bool, source: string] =
  let envGemini = env.getOrDefault("GEMINI_API_KEY", "").strip()
  let procGemini = getEnv("GEMINI_API_KEY", "").strip()
  let resolvedGemini = if envGemini.len > 0: envGemini else: procGemini

  let envOpenai = env.getOrDefault("OPENAI_API_KEY", "").strip()
  let procOpenai = getEnv("OPENAI_API_KEY", "").strip()
  let resolvedOpenai = if envOpenai.len > 0: envOpenai else: procOpenai

  if resolvedGemini.len > 0:
    env["GEMINI_API_KEY"] = resolvedGemini
    registerSecret(resolvedGemini)
  if resolvedOpenai.len > 0:
    env["OPENAI_API_KEY"] = resolvedOpenai
    registerSecret(resolvedOpenai)
  if resolvedGemini.len > 0:
    return (true, "env:GEMINI_API_KEY")
  if resolvedOpenai.len > 0:
    return (true, "env:OPENAI_API_KEY")

  let keyPathOpt = findKeyFile(repoRoot)
  if keyPathOpt.isNone:
    return (false, "missing_key_file")

  let keyPath = keyPathOpt.get()
  var entries: KeyFileEntries
  try:
    entries = parseKeyFileEntries(keyPath)
  except CatchableError:
    return (false, "unreadable_key_file:IOError")

  if entries.geminiKey.len > 0:
    env["GEMINI_API_KEY"] = entries.geminiKey
    registerSecret(entries.geminiKey)
  if entries.openaiKey.len > 0:
    env["OPENAI_API_KEY"] = entries.openaiKey
    registerSecret(entries.openaiKey)
  if entries.geminiKey.len == 0 and entries.openaiKey.len == 0 and entries.rawKey.len > 0:
    let providerHint = env.getOrDefault("NIMFACTORY_PROVIDER", getEnv("NIMFACTORY_PROVIDER", "")).strip().toLowerAscii()
    if providerHint == "openai":
      env["OPENAI_API_KEY"] = entries.rawKey
    else:
      env["GEMINI_API_KEY"] = entries.rawKey
    registerSecret(entries.rawKey)

  if not env.hasKey("GEMINI_API_KEY") and not env.hasKey("OPENAI_API_KEY"):
    return (false, "empty_key_file:" & keyPath)

  (true, "file:" & keyPath)

proc loadApiKeysSafely*(repoRoot: string): tuple[ok: bool, source: string] =
  var env = initTable[string, string]()
  result = loadApiKeysSafely(repoRoot, env)
  if result.ok:
    if env.hasKey("GEMINI_API_KEY"):
      putEnv("GEMINI_API_KEY", env["GEMINI_API_KEY"])
    if env.hasKey("OPENAI_API_KEY"):
      putEnv("OPENAI_API_KEY", env["OPENAI_API_KEY"])

proc loadOpenaiKeySafely*(
    repoRoot: string;
    env: var Table[string, string];
): tuple[ok: bool, source: string] =
  let existing = env.getOrDefault("OPENAI_API_KEY", "").strip()
  if existing.len > 0:
    registerSecret(existing)
    return (true, "env:OPENAI_API_KEY")

  let keyPathOpt = findKeyFile(repoRoot)
  if keyPathOpt.isNone:
    let procExisting = getEnv("OPENAI_API_KEY", "").strip()
    if procExisting.len > 0:
      env["OPENAI_API_KEY"] = procExisting
      registerSecret(procExisting)
      return (true, "env:OPENAI_API_KEY")
    return (false, "missing_key_file")

  let keyPath = keyPathOpt.get()
  var entries: KeyFileEntries
  try:
    entries = parseKeyFileEntries(keyPath)
  except CatchableError:
    return (false, "unreadable_key_file:IOError")

  let keyValue = if entries.openaiKey.len > 0: entries.openaiKey else: entries.rawKey
  if keyValue.len == 0 or keyValue.startsWith("AIza") or keyValue.startsWith("AQ."):
    return (false, "empty_key_file:" & keyPath)

  env["OPENAI_API_KEY"] = keyValue
  registerSecret(keyValue)
  (true, "file:" & keyPath)

proc loadOpenaiKeySafely*(repoRoot: string): tuple[ok: bool, source: string] =
  var env = initTable[string, string]()
  let procExisting = getEnv("OPENAI_API_KEY", "").strip()
  if procExisting.len > 0:
    env["OPENAI_API_KEY"] = procExisting
  result = loadOpenaiKeySafely(repoRoot, env)
  if result.ok and env.hasKey("OPENAI_API_KEY"):
    putEnv("OPENAI_API_KEY", env["OPENAI_API_KEY"])

proc normalizeModelId*(model: string): string =
  result = model.strip().toLowerAscii()
  if result.startsWith("models/"):
    result = result["models/".len .. ^1]

proc tryEstimateModelMicroUsd*(model: string; promptTokens, completionTokens: int64): Option[int64] =
  if promptTokens < 0'i64 or completionTokens < 0'i64:
    raise newException(ValueError, "Token counts must be non-negative")
  let norm = normalizeModelId(model)
  if norm.len == 0:
    return none(int64)
  var matchedIdx = -1
  for idx, entry in ModelPricingTable:
    if norm == entry.prefix:
      matchedIdx = idx
      break
  if matchedIdx < 0:
    for idx, entry in ModelPricingTable:
      if norm.startsWith(entry.prefix):
        matchedIdx = idx
        break
  if matchedIdx < 0:
    return none(int64)
  let entry = ModelPricingTable[matchedIdx]
  let totalScaled = promptTokens * entry.inputMicroUsdPer1k + completionTokens * entry.outputMicroUsdPer1k
  some((totalScaled + 999'i64) div 1000'i64)

proc estimateModelMicroUsd*(model: string; promptTokens, completionTokens: int64): int64 =
  let est = tryEstimateModelMicroUsd(model, promptTokens, completionTokens)
  if est.isNone:
    raise newException(ValueError, "Unknown model pricing: " & model)
  est.get()

proc estimateGeminiMicroUsd*(promptTokens, completionTokens: int64; model: string = "gemini-2.5-flash"): int64 =
  estimateModelMicroUsd(model, promptTokens, completionTokens)

proc estimateGpt4oMiniMicroUsd*(promptTokens, completionTokens: int64): int64 =
  if promptTokens < 0'i64 or completionTokens < 0'i64:
    raise newException(ValueError, "Token counts must be non-negative")
  (promptTokens * 15'i64 + completionTokens * 60'i64 + 99'i64) div 100'i64

proc gcdInt64(a, b: int64): int64 =
  var x = abs(a)
  var y = abs(b)
  while y != 0'i64:
    let t = x mod y
    x = y
    y = t
  if x == 0'i64: 1'i64 else: x

proc parsePositiveDecimalRational(
    rawInput: string;
    name: string;
): tuple[num: int64, den: int64, text: string] =
  var s = rawInput.strip()
  if s.len == 0:
    raise newException(ValueError, "Invalid " & name & ": empty string")
  let lower = s.toLowerAscii()
  if lower in ["nan", "+nan", "-nan", "inf", "+inf", "-inf", "infinity", "+infinity", "-infinity"]:
    raise newException(ValueError, name & " must be finite, got: " & rawInput)
  if s[0] == '-':
    raise newException(ValueError, name & " must be > 0, got: " & rawInput)
  if s[0] == '+':
    s = s[1 .. ^1]
  if s.len == 0:
    raise newException(ValueError, "Invalid " & name & ": " & rawInput)

  # Split optional exponent
  var mantissa = s
  var expVal = 0
  let ePos = s.find({'e', 'E'})
  if ePos >= 0:
    mantissa = s[0 ..< ePos]
    let expPart = s[ePos + 1 .. ^1]
    if expPart.len == 0:
      raise newException(ValueError, "Invalid " & name & ": " & rawInput)
    try:
      expVal = parseInt(expPart)
    except ValueError:
      raise newException(ValueError, "Invalid " & name & ": " & rawInput)

  let dotPos = mantissa.find('.')
  var intPart = mantissa
  var fracPart = ""
  if dotPos >= 0:
    if mantissa.find('.', dotPos + 1) >= 0:
      raise newException(ValueError, "Invalid " & name & ": " & rawInput)
    intPart = mantissa[0 ..< dotPos]
    fracPart = mantissa[dotPos + 1 .. ^1]

  if intPart.len == 0 and fracPart.len == 0:
    raise newException(ValueError, "Invalid " & name & ": " & rawInput)
  for ch in intPart:
    if ch notin {'0'..'9'}:
      raise newException(ValueError, "Invalid " & name & ": " & rawInput)
  for ch in fracPart:
    if ch notin {'0'..'9'}:
      raise newException(ValueError, "Invalid " & name & ": " & rawInput)

  var digits = intPart & fracPart
  var scale = fracPart.len - expVal

  # Strip leading zeros
  var firstNonZero = 0
  while firstNonZero < digits.len and digits[firstNonZero] == '0':
    inc firstNonZero
  if firstNonZero == digits.len:
    raise newException(ValueError, name & " must be > 0, got: " & rawInput)
  digits = digits[firstNonZero .. ^1]

  # Strip trailing zeros to keep num/den compact
  while digits.len > 1 and digits[^1] == '0' and scale > 0:
    digits.setLen(digits.len - 1)
    dec scale

  if scale < -12 or scale > 15:
    raise newException(ValueError, name & " out of supported decimal precision: " & rawInput)

  var num = 0'i64
  try:
    num = parseBiggestInt(digits)
  except ValueError:
    raise newException(ValueError, name & " out of range: " & rawInput)

  var den = 1'i64
  if scale > 0:
    for _ in 0 ..< scale:
      if num > high(int64) div 10'i64 and den > high(int64) div 10'i64:
        raise newException(ValueError, name & " denominator overflow: " & rawInput)
      if den > high(int64) div 10'i64:
        raise newException(ValueError, name & " denominator overflow: " & rawInput)
      den *= 10'i64
  elif scale < 0:
    for _ in 0 ..< (-scale):
      if num > high(int64) div 10'i64:
        raise newException(ValueError, name & " numerator overflow: " & rawInput)
      num *= 10'i64

  if num <= 0'i64:
    raise newException(ValueError, name & " must be > 0, got: " & rawInput)

  let g = gcdInt64(num, den)
  num = num div g
  den = den div g
  (num, den, s)

proc parseFinitePositiveFloat(val: float64; name: string): tuple[num: int64, den: int64, text: string] =
  let cls = classify(val)
  if cls in {fcNan, fcInf, fcNegInf}:
    raise newException(ValueError, name & " must be finite, got: " & $val)
  if val <= 0.0:
    raise newException(ValueError, name & " must be > 0, got: " & $val)
  # Format cleanly with 9 decimal digits to avoid binary float artifacts while staying exact for typical rates/caps
  let text = formatFloat(val, ffDecimal, 9).strip(leading = false, trailing = true, chars = {'0'}).strip(leading = false, trailing = true, chars = {'.'})
  let normalized = if text.len == 0: "0" else: text
  parsePositiveDecimalRational(normalized, name)

proc resolveUsdToEur(explicitRate: Option[float64]): tuple[num: int64, den: int64, text: string] =
  if explicitRate.isSome:
    return parseFinitePositiveFloat(explicitRate.get(), "usd_to_eur")
  var raw = getEnv("NIMFACTORY_E2E_USD_TO_EUR", "").strip()
  if raw.len == 0:
    raw = getEnv("NIMFACTORY_E2E_USD_TO_EUR_RATE", "").strip()
  if raw.len == 0:
    raw = DefaultUsdToEur
  parsePositiveDecimalRational(raw, "usd_to_eur")

proc mulDivRoundHalfUp(a, b, den: int64): int64 =
  ## Overflow-safe computation of round_half_up((a * b) / den) for non-negative int64.
  if a == 0'i64 or b == 0'i64:
    return 0'i64
  if a <= high(int64) div max(1'i64, b):
    return (a * b + (den div 2'i64)) div den
  let q = a div den
  let r = a mod den
  let prodR =
    if r <= high(int64) div max(1'i64, b):
      (r * b + (den div 2'i64)) div den
    else:
      int64(float64(r) * float64(b) / float64(den) + 0.5)
  q * b + prodR

proc exceedsCap(microUsd, rateNum, maxEurCents, rateDen: int64): bool =
  ## Exact check: microUsd * rateNum > maxEurCents * 10_000 * rateDen
  let rhsBase = maxEurCents * 10_000'i64
  if microUsd <= high(int64) div max(1'i64, rateNum) and rhsBase <= high(int64) div max(1'i64, rateDen):
    return microUsd * rateNum > rhsBase * rateDen
  let lhsFloat = float64(microUsd) * float64(rateNum)
  let rhsFloat = float64(rhsBase) * float64(rateDen)
  lhsFloat > rhsFloat

proc formatMicroEur(microEur: int64): string =
  let whole = microEur div 1_000_000'i64
  let frac = microEur mod 1_000_000'i64
  $whole & "." & align($frac, 6, '0')

proc formatEurCents(cents: int64): string =
  let whole = cents div 100'i64
  let frac = cents mod 100'i64
  $whole & "." & align($frac, 2, '0')

proc initBudgetGuard*(
    ledgerPath: string;
    maxEur: float64 = 10.0;
    usdToEur: Option[float64] = none(float64);
): BudgetGuard =
  let parsedMax = parseFinitePositiveFloat(maxEur, "max_eur")
  # Verify raw_max <= 10.00 BEFORE rounding (e.g. 10.001 or 10.01 must fail)
  if parsedMax.num > 10'i64 * parsedMax.den:
    raise newException(ValueError, "max_eur cannot exceed 10.00 EUR")
  # Quantize half-up to cents
  let maxCents = mulDivRoundHalfUp(parsedMax.num, 100'i64, parsedMax.den)
  if maxCents <= 0'i64:
    raise newException(ValueError, "max_eur must be > 0")
  if maxCents > MaxRealApiEurCents:
    raise newException(ValueError, "max_eur cannot exceed 10.00 EUR")

  let rate = resolveUsdToEur(usdToEur)
  result = BudgetGuard(
    ledgerPath: ledgerPath,
    lockPath: ledgerPath & ".lock",
    maxEurCents: maxCents,
    maxEurStr: formatEurCents(maxCents),
    rateNum: rate.num,
    rateDen: rate.den,
    usdToEurStr: rate.text,
  )
  initLock(result.lock)

proc initBudgetGuard*(
    ledgerPath: string;
    maxEur: float64;
    usdToEur: float64;
): BudgetGuard =
  initBudgetGuard(ledgerPath, maxEur, some(usdToEur))

proc randomHex(nChars: int): string =
  let bytesNeeded = (nChars + 1) div 2
  let bytes = urandom(bytesNeeded)
  result = newStringOfCap(nChars)
  for b in bytes:
    result.add(toHex(b, 2).toLowerAscii())
  if result.len > nChars:
    result.setLen(nChars)

proc defaultLedger(g: BudgetGuard): JsonNode =
  result = newJObject()
  result["schema"] = %LedgerSchema
  result["max_eur"] = %g.maxEurStr
  result["usd_to_eur"] = %g.usdToEurStr
  result["spent_micro_usd"] = %"0"
  result["reserved_micro_usd"] = %"0"
  result["unknown_micro_usd"] = %"0"
  result["reservations"] = newJObject()
  result["entries"] = newJArray()

template withFileLock(g: BudgetGuard; body: untyped) =
  withLock(g.lock):
    let parent = parentDir(g.ledgerPath)
    if parent.len > 0:
      createDir(parent)
    let fd = posix.open(g.lockPath.cstring, O_CREAT or O_RDWR, 0o644)
    if fd < 0:
      raise newException(IOError, "Failed to open budget lock file: " & g.lockPath)
    try:
      if c_flock(fd, LOCK_EX_C) != 0:
        raise newException(IOError, "Failed to acquire flock on: " & g.lockPath)
      try:
        body
      finally:
        discard c_flock(fd, LOCK_UN_C)
    finally:
      discard posix.close(fd)

proc readLedgerUnlocked(g: BudgetGuard): JsonNode =
  if not fileExists(g.ledgerPath):
    return g.defaultLedger()
  let raw = readFile(g.ledgerPath)
  if raw.strip().len == 0:
    return g.defaultLedger()
  let data = parseJson(raw)
  if data.kind != JObject or data.getOrDefault("schema").getStr("") != LedgerSchema:
    raise newException(ValueError, "Corrupt or unsupported budget ledger: " & g.ledgerPath)
  data

proc writeLedgerUnlocked(g: BudgetGuard; data: JsonNode) =
  let parent = parentDir(g.ledgerPath)
  let baseName = extractFilename(g.ledgerPath)
  let tmpPath =
    if parent.len > 0:
      parent / ("." & baseName & "." & $getCurrentProcessId() & ".tmp")
    else:
      "." & baseName & "." & $getCurrentProcessId() & ".tmp"
  writeFile(tmpPath, toSortedJsonString(data))
  moveFile(tmpPath, g.ledgerPath)

proc committedMicroUsd(data: JsonNode): int64 =
  parseMicroUsd(data["spent_micro_usd"]) +
    parseMicroUsd(data["reserved_micro_usd"]) +
    parseMicroUsd(data["unknown_micro_usd"])

proc status*(g: BudgetGuard): JsonNode =
  g.withFileLock:
    let data = g.readLedgerUnlocked()
    let spent = parseMicroUsd(data["spent_micro_usd"])
    let reserved = parseMicroUsd(data["reserved_micro_usd"])
    let unknown = parseMicroUsd(data["unknown_micro_usd"])
    let committed = spent + reserved + unknown
    let committedMicroEur = mulDivRoundHalfUp(committed, g.rateNum, g.rateDen)
    let maxMicroEur = g.maxEurCents * 10_000'i64
    let remainingMicroEur = max(0'i64, maxMicroEur - committedMicroEur)
    result = newJObject()
    result["committed_eur"] = %formatMicroEur(committedMicroEur)
    result["committed_micro_usd"] = %($committed)
    result["max_eur"] = %g.maxEurStr
    result["remaining_eur"] = %formatMicroEur(remainingMicroEur)
    result["reserved_micro_usd"] = %($reserved)
    result["spent_micro_usd"] = %($spent)
    result["unknown_micro_usd"] = %($unknown)
    result["usd_to_eur"] = %g.usdToEurStr

proc isExhausted*(g: BudgetGuard): bool =
  let st = g.status()
  st["remaining_eur"].getStr("0.000000") == "0.000000"

proc reserve*(g: BudgetGuard; runId: string; estMicroUsd: int64; note: string = ""): string =
  let est = parseMicroUsd(estMicroUsd)
  g.withFileLock:
    var data = g.readLedgerUnlocked()
    let committed = committedMicroUsd(data)
    let projected = committed + est
    if exceedsCap(projected, g.rateNum, g.maxEurCents, g.rateDen):
      let projMicroEur = mulDivRoundHalfUp(projected, g.rateNum, g.rateDen)
      raise newException(
        BudgetExceededError,
        "Real-API budget cap exceeded: projected " & formatMicroEur(projMicroEur) &
          " EUR > " & g.maxEurStr & " EUR (committed_micro_usd=" & $committed &
          ", requested_micro_usd=" & $est & ")",
      )
    let resId = "res_" & randomHex(12)
    let newReserved = parseMicroUsd(data["reserved_micro_usd"]) + est
    data["reserved_micro_usd"] = %($newReserved)

    var resObj = newJObject()
    resObj["note"] = %note
    resObj["reserved_micro_usd"] = %($est)
    resObj["run_id"] = %runId
    resObj["status"] = %"reserved"
    data["reservations"][resId] = resObj

    var entryObj = newJObject()
    entryObj["action"] = %"reserve"
    entryObj["micro_usd"] = %($est)
    entryObj["note"] = %note
    entryObj["reservation_id"] = %resId
    entryObj["run_id"] = %runId
    data["entries"].add(entryObj)

    g.writeLedgerUnlocked(data)
    return resId

proc settle*(
    g: BudgetGuard;
    reservationId: string;
    promptTokens: int64 = 0;
    completionTokens: int64 = 0;
    actualMicroUsd: Option[int64] = none(int64);
    model: string = "";
): JsonNode =
  let cleanModel = model.strip()
  let cost =
    if actualMicroUsd.isSome:
      parseMicroUsd(actualMicroUsd.get())
    elif cleanModel.len > 0:
      estimateModelMicroUsd(cleanModel, promptTokens, completionTokens)
    else:
      estimateGpt4oMiniMicroUsd(promptTokens, completionTokens)
  g.withFileLock:
    var data = g.readLedgerUnlocked()
    if not data["reservations"].hasKey(reservationId):
      raise newException(KeyError, "Active reservation not found: " & reservationId)
    var res = data["reservations"][reservationId]
    if res.kind != JObject or res.getOrDefault("status").getStr("") != "reserved":
      raise newException(KeyError, "Active reservation not found: " & reservationId)

    let origReserved = parseMicroUsd(res["reserved_micro_usd"])
    let curReserved = parseMicroUsd(data["reserved_micro_usd"])
    let curSpent = parseMicroUsd(data["spent_micro_usd"])
    data["reserved_micro_usd"] = %($(max(0'i64, curReserved - origReserved)))
    data["spent_micro_usd"] = %($(curSpent + cost))
    res["status"] = %"settled"
    res["actual_micro_usd"] = %($cost)
    if cleanModel.len > 0:
      res["model"] = %cleanModel
    data["reservations"][reservationId] = res

    var entryObj = newJObject()
    entryObj["action"] = %"settle"
    entryObj["completion_tokens"] = %completionTokens
    entryObj["micro_usd"] = %($cost)
    if cleanModel.len > 0:
      entryObj["model"] = %cleanModel
    entryObj["prompt_tokens"] = %promptTokens
    entryObj["reservation_id"] = %reservationId
    entryObj["run_id"] = res["run_id"]
    data["entries"].add(entryObj)

    g.writeLedgerUnlocked(data)
    return copy(res)

proc markUnknown*(g: BudgetGuard; reservationId: string; reason: string): JsonNode =
  g.withFileLock:
    var data = g.readLedgerUnlocked()
    if not data["reservations"].hasKey(reservationId):
      raise newException(KeyError, "Active reservation not found: " & reservationId)
    var res = data["reservations"][reservationId]
    if res.kind != JObject or res.getOrDefault("status").getStr("") != "reserved":
      raise newException(KeyError, "Active reservation not found: " & reservationId)

    let origReserved = parseMicroUsd(res["reserved_micro_usd"])
    let curReserved = parseMicroUsd(data["reserved_micro_usd"])
    let curUnknown = parseMicroUsd(data["unknown_micro_usd"])
    data["reserved_micro_usd"] = %($(max(0'i64, curReserved - origReserved)))
    data["unknown_micro_usd"] = %($(curUnknown + origReserved))
    res["status"] = %"unknown"
    res["reason"] = %reason
    data["reservations"][reservationId] = res

    var entryObj = newJObject()
    entryObj["action"] = %"unknown"
    entryObj["micro_usd"] = %($origReserved)
    entryObj["reason"] = %reason
    entryObj["reservation_id"] = %reservationId
    entryObj["run_id"] = res["run_id"]
    data["entries"].add(entryObj)

    g.writeLedgerUnlocked(data)
    return copy(res)

proc releaseBeforeSend*(
    g: BudgetGuard;
    reservationId: string;
    reason: string = "pre_send_cancel";
): JsonNode =
  g.withFileLock:
    var data = g.readLedgerUnlocked()
    if not data["reservations"].hasKey(reservationId):
      raise newException(KeyError, "Active reservation not found: " & reservationId)
    var res = data["reservations"][reservationId]
    if res.kind != JObject or res.getOrDefault("status").getStr("") != "reserved":
      raise newException(KeyError, "Active reservation not found: " & reservationId)

    let origReserved = parseMicroUsd(res["reserved_micro_usd"])
    let curReserved = parseMicroUsd(data["reserved_micro_usd"])
    data["reserved_micro_usd"] = %($(max(0'i64, curReserved - origReserved)))
    res["status"] = %"released"
    res["reason"] = %reason
    data["reservations"][reservationId] = res

    var entryObj = newJObject()
    entryObj["action"] = %"release"
    entryObj["micro_usd"] = %($origReserved)
    entryObj["reason"] = %reason
    entryObj["reservation_id"] = %reservationId
    entryObj["run_id"] = res["run_id"]
    data["entries"].add(entryObj)

    g.writeLedgerUnlocked(data)
    return copy(res)
