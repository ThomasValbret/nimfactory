## Local deterministic OpenAI + Ollama mock HTTP server for offline E2E testing.

import std/[atomics, json, locks, monotimes, nativesockets, net, os, posix, strutils, tables, times, unicode, options]
import ./budget_guard

const
  ValidFaultModes* = @[
    "none",
    "http_401",
    "http_429",
    "http_500",
    "malformed_json",
    "empty_content",
    "drop_connection",
    "slow_timeout",
  ]

type
  MockResponse* = object
    content*: string
    promptTokens*: int
    completionTokens*: int
    cachedTokens*: int
    reasoningTokens*: int
    status*: int
    model*: Option[string]
    delayS*: float64
    rawBody*: Option[string]
    faultMode*: Option[string]

  RecordedLlmRequest* = object
    httpMethod*: string
    path*: string
    protocol*: string
    headers*: Table[string, string]
    bodyJson*: Option[JsonNode]
    bodyRaw*: string
    timestampMs*: int64

  # Pure C-heap shared structures (zero Nim GC types shared across threads)
  SharedStr = object
    data: ptr UncheckedArray[char]
    len: int

  SharedMockResponse = object
    content: SharedStr
    promptTokens: int
    completionTokens: int
    cachedTokens: int
    reasoningTokens: int
    status: int
    hasModel: bool
    model: SharedStr
    delayS: float64
    hasRawBody: bool
    rawBody: SharedStr
    hasFaultMode: bool
    faultMode: SharedStr

  SharedRoleEntry = object
    pattern: SharedStr
    resp: SharedMockResponse

  SharedHeader = object
    key: SharedStr
    val: SharedStr

  SharedRecordedReq = object
    httpMethod: SharedStr
    path: SharedStr
    protocol: SharedStr
    headers: ptr UncheckedArray[SharedHeader]
    headersLen: int
    bodyRaw: SharedStr
    timestampMs: int64

  SharedVec[T] = object
    items: ptr UncheckedArray[T]
    len: int
    cap: int

  MockSharedState = object
    lock: Lock
    stopFlag: bool
    queue: SharedVec[SharedMockResponse]
    roleMap: SharedVec[SharedRoleEntry]
    defaultResponse: SharedMockResponse
    faultMode: SharedStr
    slowDelayS: float64
    requests: SharedVec[SharedRecordedReq]
    startTime: MonoTime

  AcceptThreadArg = object
    listenFd: cint
    wakeupReadFd: cint
    shared: ptr MockSharedState

  WorkerArg = object
    clientFd: cint
    shared: ptr MockSharedState
    doneFlag: ptr Atomic[bool]

  MockLlmServer* = ref object
    host*: string
    port*: int
    shared: ptr MockSharedState
    listenSock: Socket
    wakeupReadFd: cint
    wakeupWriteFd: cint
    acceptThread: Thread[AcceptThreadArg]
    running: bool

# --- Shared C-heap helpers ---

proc toSharedStr(s: string): SharedStr {.gcsafe.} =
  if s.len == 0:
    return SharedStr(data: nil, len: 0)
  let p = cast[ptr UncheckedArray[char]](allocShared(s.len))
  copyMem(p, unsafeAddr s[0], s.len)
  SharedStr(data: p, len: s.len)

proc toNimStr(ss: SharedStr): string {.gcsafe.} =
  if ss.len <= 0 or ss.data == nil:
    return ""
  result = newString(ss.len)
  copyMem(addr result[0], ss.data, ss.len)

proc freeSharedStr(ss: var SharedStr) {.gcsafe.} =
  if ss.data != nil:
    deallocShared(ss.data)
    ss.data = nil
  ss.len = 0

proc toSharedResp(r: MockResponse): SharedMockResponse {.gcsafe.} =
  SharedMockResponse(
    content: toSharedStr(r.content),
    promptTokens: r.promptTokens,
    completionTokens: r.completionTokens,
    cachedTokens: r.cachedTokens,
    reasoningTokens: r.reasoningTokens,
    status: r.status,
    hasModel: r.model.isSome,
    model: if r.model.isSome: toSharedStr(r.model.get()) else: SharedStr(),
    delayS: r.delayS,
    hasRawBody: r.rawBody.isSome,
    rawBody: if r.rawBody.isSome: toSharedStr(r.rawBody.get()) else: SharedStr(),
    hasFaultMode: r.faultMode.isSome,
    faultMode: if r.faultMode.isSome: toSharedStr(r.faultMode.get()) else: SharedStr(),
  )

proc toNimResp(sr: SharedMockResponse): MockResponse {.gcsafe.} =
  MockResponse(
    content: toNimStr(sr.content),
    promptTokens: sr.promptTokens,
    completionTokens: sr.completionTokens,
    cachedTokens: sr.cachedTokens,
    reasoningTokens: sr.reasoningTokens,
    status: sr.status,
    model: if sr.hasModel: some(toNimStr(sr.model)) else: none(string),
    delayS: sr.delayS,
    rawBody: if sr.hasRawBody: some(toNimStr(sr.rawBody)) else: none(string),
    faultMode: if sr.hasFaultMode: some(toNimStr(sr.faultMode)) else: none(string),
  )

proc freeSharedResp(sr: var SharedMockResponse) {.gcsafe.} =
  freeSharedStr(sr.content)
  freeSharedStr(sr.model)
  freeSharedStr(sr.rawBody)
  freeSharedStr(sr.faultMode)

proc vecPush[T](v: var SharedVec[T]; item: T) {.gcsafe.} =
  if v.len >= v.cap:
    let newCap = if v.cap == 0: 8 else: v.cap * 2
    if v.items == nil:
      v.items = cast[ptr UncheckedArray[T]](allocShared0(newCap * sizeof(T)))
    else:
      v.items = cast[ptr UncheckedArray[T]](reallocShared0(v.items, v.cap * sizeof(T), newCap * sizeof(T)))
    v.cap = newCap
  v.items[v.len] = item
  inc v.len

proc vecPopFront[T](v: var SharedVec[T]): T {.gcsafe.} =
  result = v.items[0]
  for i in 1 ..< v.len:
    v.items[i - 1] = v.items[i]
  dec v.len

proc freeReq(r: var SharedRecordedReq) {.gcsafe.} =
  freeSharedStr(r.httpMethod)
  freeSharedStr(r.path)
  freeSharedStr(r.protocol)
  if r.headers != nil:
    for i in 0 ..< r.headersLen:
      freeSharedStr(r.headers[i].key)
      freeSharedStr(r.headers[i].val)
    deallocShared(r.headers)
    r.headers = nil
  r.headersLen = 0
  freeSharedStr(r.bodyRaw)

# --- Pure-Nim Case-Insensitive Regex Subset Matcher (no PCRE/re) ---

type
  ReNodeKind = enum
    rnEmpty, rnLit, rnAny, rnClass, rnAnchorStart, rnAnchorEnd,
    rnConcat, rnAlt, rnRepeat

  CharRange = tuple[lo, hi: char]

  ReNode = ref object
    kind: ReNodeKind
    litChar: char
    negated: bool
    ranges: seq[CharRange]
    shorthand: char ## 'd','D','w','W','s','S' or '\0'
    children: seq[ReNode]
    child: ReNode
    minRep: int
    maxRep: int ## -1 = unbounded

  ReParser = object
    pat: string
    pos: int

proc parseAlt(p: var ReParser): ReNode {.gcsafe.}

proc isReDigit(c: char): bool {.inline.} = c in {'0'..'9'}
proc isReWord(c: char): bool {.inline.} = c in {'a'..'z', 'A'..'Z', '0'..'9', '_'}
proc isReSpace(c: char): bool {.inline.} = c in {' ', '\t', '\r', '\n', '\f', '\v'}

proc parseClass(p: var ReParser): ReNode {.gcsafe.} =
  inc p.pos # skip '['
  var neg = false
  if p.pos < p.pat.len and p.pat[p.pos] == '^':
    neg = true
    inc p.pos
  var ranges: seq[CharRange] = @[]
  var first = true
  while p.pos < p.pat.len:
    let ch = p.pat[p.pos]
    if ch == ']' and not first:
      inc p.pos
      return ReNode(kind: rnClass, negated: neg, ranges: ranges)
    first = false
    var c1 = ch
    if ch == '\\':
      inc p.pos
      if p.pos >= p.pat.len:
        raise newException(ValueError, "Unclosed escape in char class")
      c1 = p.pat[p.pos]
    inc p.pos
    if p.pos + 1 < p.pat.len and p.pat[p.pos] == '-' and p.pat[p.pos + 1] != ']':
      inc p.pos
      var c2 = p.pat[p.pos]
      if c2 == '\\':
        inc p.pos
        if p.pos >= p.pat.len:
          raise newException(ValueError, "Unclosed escape in char range")
        c2 = p.pat[p.pos]
      inc p.pos
      ranges.add((toLowerAscii(c1), toLowerAscii(c2)))
    else:
      let lc = toLowerAscii(c1)
      ranges.add((lc, lc))
  raise newException(ValueError, "Unclosed '[' in regex")

proc parseAtom(p: var ReParser): ReNode {.gcsafe.} =
  if p.pos >= p.pat.len:
    return ReNode(kind: rnEmpty)
  let ch = p.pat[p.pos]
  case ch
  of '(':
    inc p.pos
    if p.pos + 1 < p.pat.len and p.pat[p.pos] == '?' and p.pat[p.pos + 1] == ':':
      p.pos += 2
    let inner = parseAlt(p)
    if p.pos >= p.pat.len or p.pat[p.pos] != ')':
      raise newException(ValueError, "Unclosed '(' in regex")
    inc p.pos
    return inner
  of '[':
    return parseClass(p)
  of '.':
    inc p.pos
    return ReNode(kind: rnAny)
  of '^':
    inc p.pos
    return ReNode(kind: rnAnchorStart)
  of '$':
    inc p.pos
    return ReNode(kind: rnAnchorEnd)
  of '\\':
    inc p.pos
    if p.pos >= p.pat.len:
      raise newException(ValueError, "Trailing backslash in regex")
    let esc = p.pat[p.pos]
    inc p.pos
    if esc in ['d', 'D', 'w', 'W', 's', 'S']:
      return ReNode(kind: rnClass, shorthand: esc)
    return ReNode(kind: rnLit, litChar: toLowerAscii(esc))
  of '*', '+', '?':
    raise newException(ValueError, "Nothing to repeat in regex")
  else:
    inc p.pos
    return ReNode(kind: rnLit, litChar: toLowerAscii(ch))

proc parseFactor(p: var ReParser): ReNode {.gcsafe.} =
  var node = parseAtom(p)
  if p.pos < p.pat.len and p.pat[p.pos] in {'*', '+', '?'}:
    let q = p.pat[p.pos]
    inc p.pos
    if p.pos < p.pat.len and p.pat[p.pos] == '?':
      inc p.pos
    if p.pos < p.pat.len and p.pat[p.pos] in {'*', '+', '?'}:
      raise newException(ValueError, "Multiple repeat in regex")
    let (mn, mx) =
      case q
      of '*': (0, -1)
      of '+': (1, -1)
      else: (0, 1)
    node = ReNode(kind: rnRepeat, child: node, minRep: mn, maxRep: mx)
  node

proc parseSeq(p: var ReParser): ReNode {.gcsafe.} =
  var items: seq[ReNode] = @[]
  while p.pos < p.pat.len and p.pat[p.pos] notin {'|', ')'}:
    items.add(parseFactor(p))
  if items.len == 0:
    return ReNode(kind: rnEmpty)
  if items.len == 1:
    return items[0]
  ReNode(kind: rnConcat, children: items)

proc parseAlt(p: var ReParser): ReNode {.gcsafe.} =
  var branches = @[parseSeq(p)]
  while p.pos < p.pat.len and p.pat[p.pos] == '|':
    inc p.pos
    branches.add(parseSeq(p))
  if branches.len == 1:
    return branches[0]
  ReNode(kind: rnAlt, children: branches)

proc compileSimpleRegex(pat: string): ReNode {.gcsafe.} =
  var p = ReParser(pat: pat, pos: 0)
  result = parseAlt(p)
  if p.pos != pat.len:
    raise newException(ValueError, "Unexpected trailing token in regex")

proc matchClass(node: ReNode; ch: char): bool {.gcsafe.} =
  if node.shorthand != '\0':
    return case node.shorthand
      of 'd': isReDigit(ch)
      of 'D': not isReDigit(ch)
      of 'w': isReWord(ch)
      of 'W': not isReWord(ch)
      of 's': isReSpace(ch)
      of 'S': not isReSpace(ch)
      else: false
  let lc = toLowerAscii(ch)
  var hit = false
  for (lo, hi) in node.ranges:
    if lc >= lo and lc <= hi:
      hit = true
      break
  if node.negated: not hit else: hit

proc matchSeq(nodes: seq[ReNode]; nIdx: int; text: string; idx: int): bool {.gcsafe.}

proc matchEndPositions(node: ReNode; text: string; idx: int): seq[int] {.gcsafe.} =
  ## Returns all end indices reached by matching `node` once starting at `idx`.
  case node.kind
  of rnEmpty:
    return @[idx]
  of rnLit:
    if idx < text.len and toLowerAscii(text[idx]) == node.litChar:
      return @[idx + 1]
    return @[]
  of rnAny:
    if idx < text.len and text[idx] != '\n':
      return @[idx + 1]
    return @[]
  of rnClass:
    if idx < text.len and matchClass(node, text[idx]):
      return @[idx + 1]
    return @[]
  of rnAnchorStart:
    if idx == 0:
      return @[idx]
    return @[]
  of rnAnchorEnd:
    if idx == text.len:
      return @[idx]
    return @[]
  of rnConcat:
    var curPositions = @[idx]
    for ch in node.children:
      var nextPositions: seq[int] = @[]
      for p in curPositions:
        for np in matchEndPositions(ch, text, p):
          if np notin nextPositions:
            nextPositions.add(np)
      curPositions = nextPositions
      if curPositions.len == 0:
        break
    return curPositions
  of rnAlt:
    var res: seq[int] = @[]
    for br in node.children:
      for np in matchEndPositions(br, text, idx):
        if np notin res:
          res.add(np)
    return res
  of rnRepeat:
    var res: seq[int] = @[]
    var frontier = @[idx]
    var count = 0
    if node.minRep == 0:
      res.add(idx)
    while frontier.len > 0 and (node.maxRep < 0 or count < node.maxRep):
      inc count
      var nextFrontier: seq[int] = @[]
      for p in frontier:
        for np in matchEndPositions(node.child, text, p):
          if np > p and np notin nextFrontier:
            nextFrontier.add(np)
      if count >= node.minRep:
        for np in nextFrontier:
          if np notin res:
            res.add(np)
      frontier = nextFrontier
    return res

proc matchRepeatSeq(
    node: ReNode;
    count: int;
    nodes: seq[ReNode];
    nextNIdx: int;
    text: string;
    idx: int;
): bool {.gcsafe.} =
  if node.maxRep < 0 or count < node.maxRep:
    let ends = matchEndPositions(node.child, text, idx)
    for np in ends:
      if np > idx:
        if matchRepeatSeq(node, count + 1, nodes, nextNIdx, text, np):
          return true
  if count >= node.minRep:
    return matchSeq(nodes, nextNIdx, text, idx)
  false

proc matchSeq(nodes: seq[ReNode]; nIdx: int; text: string; idx: int): bool {.gcsafe.} =
  if nIdx >= nodes.len:
    return true
  let cur = nodes[nIdx]
  case cur.kind
  of rnEmpty:
    return matchSeq(nodes, nIdx + 1, text, idx)
  of rnLit:
    return idx < text.len and toLowerAscii(text[idx]) == cur.litChar and matchSeq(nodes, nIdx + 1, text, idx + 1)
  of rnAny:
    return idx < text.len and text[idx] != '\n' and matchSeq(nodes, nIdx + 1, text, idx + 1)
  of rnClass:
    return idx < text.len and matchClass(cur, text[idx]) and matchSeq(nodes, nIdx + 1, text, idx + 1)
  of rnAnchorStart:
    return idx == 0 and matchSeq(nodes, nIdx + 1, text, idx)
  of rnAnchorEnd:
    return idx == text.len and matchSeq(nodes, nIdx + 1, text, idx)
  of rnConcat:
    let combined = cur.children & nodes[nIdx + 1 .. ^1]
    return matchSeq(combined, 0, text, idx)
  of rnAlt:
    for branch in cur.children:
      let combined = @[branch] & nodes[nIdx + 1 .. ^1]
      if matchSeq(combined, 0, text, idx):
        return true
    return false
  of rnRepeat:
    return matchRepeatSeq(cur, 0, nodes, nIdx + 1, text, idx)

proc regexSearchInsensitive*(pattern, text: string): bool {.gcsafe.} =
  let root = compileSimpleRegex(pattern)
  let seqNodes = @[root]
  for startIdx in 0 .. text.len:
    if matchSeq(seqNodes, 0, text, startIdx):
      return true
  false

# --- Public Constructors & Helpers ---

proc initMockResponse*(
    content: string;
    promptTokens: int = 120;
    completionTokens: int = 45;
    cachedTokens: int = 0;
    reasoningTokens: int = 0;
    status: int = 200;
    model: Option[string] = none(string);
    delayS: float64 = 0.0;
    rawBody: Option[string] = none(string);
    faultMode: Option[string] = none(string);
): MockResponse =
  MockResponse(
    content: content,
    promptTokens: promptTokens,
    completionTokens: completionTokens,
    cachedTokens: cachedTokens,
    reasoningTokens: reasoningTokens,
    status: status,
    model: model,
    delayS: delayS,
    rawBody: rawBody,
    faultMode: faultMode,
  )

proc defaultRoleResponses(): seq[(string, MockResponse)] {.gcsafe.} =
  let planJson = $(%*{
    "summary": "Deterministic offline E2E plan",
    "hypothesis": "Minimal verified multi-step build",
    "optional_question": "",
    "final_criteria": ["All checks pass"],
    "steps": [
      {
        "id": "step_1",
        "title": "Implement core module",
        "depends_on": [],
        "postconditions": ["Unit tests pass"],
      }
    ],
    "mandate_sketch": {
      "goal": "Complete step_1 cleanly",
      "constraints": ["Preserve existing tests"],
      "files_likely": ["src/main.py"],
    },
  })
  let reviseJson = $(%*{
    "summary": "Revised offline E2E plan",
    "hypothesis": "Refined build step",
    "optional_question": "",
    "change_notes": "Updated per refinement",
    "final_criteria": ["All checks pass"],
    "steps": [
      {
        "id": "step_1",
        "title": "Implement refined module",
        "depends_on": [],
        "postconditions": ["Unit tests pass"],
      }
    ],
    "mandate_sketch": {
      "goal": "Apply refinement",
      "constraints": ["Preserve existing tests"],
      "files_likely": ["src/main.py"],
    },
  })
  let implJson = $(%*{
    "target_file": "src/main.py",
    "decision": "Apply deterministic edit",
    "edits": [{"oldText": "pass", "newText": "return 0"}],
  })
  # Exclusive M11 §3.2 system-prompt prefixes first. Avoid bare tokens that
  # appear inside other roles (e.g. plan text contains "réalisation"; implement
  # text contains "révision" / "revise_plan"). Legacy short prompts last.
  @[
    ("Tu proposes un plan", initMockResponse(planJson, promptTokens = 140, completionTokens = 65)),
    ("Tu révises la version active", initMockResponse(reviseJson, promptTokens = 150, completionTokens = 70)),
    ("Réalise cette étape dans le mandat", initMockResponse(implJson, promptTokens = 180, completionTokens = 50)),
    ("refusée avant écriture", initMockResponse(implJson, promptTokens = 160, completionTokens = 45)),
    ("output_truncated", initMockResponse(implJson, promptTokens = 160, completionTokens = 45)),
    ("software_fix", initMockResponse(implJson, promptTokens = 160, completionTokens = 45)),
    # Legacy / self-test short prompts (must stay after exclusive prefixes).
    ("planificateur", initMockResponse(planJson, promptTokens = 140, completionTokens = 65)),
    ("réalisation", initMockResponse(implJson, promptTokens = 180, completionTokens = 50)),
    ("récupération", initMockResponse(implJson, promptTokens = 160, completionTokens = 45)),
    ("recovery", initMockResponse(implJson, promptTokens = 160, completionTokens = 45)),
  ]

proc newMockLlmServer*(): MockLlmServer =
  let shared = cast[ptr MockSharedState](allocShared0(sizeof(MockSharedState)))
  initLock(shared.lock)
  shared.stopFlag = false
  shared.faultMode = toSharedStr("none")
  shared.slowDelayS = 5.0
  shared.startTime = getMonoTime()
  shared.defaultResponse = toSharedResp(
    initMockResponse(
      content = $(%*{"ok": true, "decision": "default mock response"}),
      promptTokens = 64,
      completionTokens = 24,
    )
  )
  for (pat, resp) in defaultRoleResponses():
    vecPush(shared.roleMap, SharedRoleEntry(pattern: toSharedStr(pat), resp: toSharedResp(resp)))

  MockLlmServer(
    host: "127.0.0.1",
    port: 0,
    shared: shared,
    wakeupReadFd: -1,
    wakeupWriteFd: -1,
    running: false,
  )

proc baseUrl*(s: MockLlmServer): string =
  "http://" & s.host & ":" & $s.port

proc openaiBaseUrl*(s: MockLlmServer): string =
  "http://" & s.host & ":" & $s.port & "/v1"

proc ollamaHost*(s: MockLlmServer): string =
  "http://" & s.host & ":" & $s.port

proc envOverrides*(s: MockLlmServer): Table[string, string] =
  result = initTable[string, string]()
  result["OPENAI_API_KEY"] = "sk-mock-e2e-000000000000"
  result["OPENAI_BASE_URL"] = s.openaiBaseUrl
  result["OPENAI_API_BASE"] = s.openaiBaseUrl
  result["OLLAMA_HOST"] = s.ollamaHost
  result["NIMFACTORY_PROVIDER"] = "openai"
  result["GEMINI_API_KEY"] = ""
  result["NIMFACTORY_DISABLE_KEYS_FILE"] = "1"

proc enqueue*(s: MockLlmServer; response: MockResponse) =
  withLock(s.shared.lock):
    vecPush(s.shared.queue, toSharedResp(response))

proc enqueueMany*(s: MockLlmServer; responses: openArray[MockResponse]) =
  withLock(s.shared.lock):
    for r in responses:
      vecPush(s.shared.queue, toSharedResp(r))

proc clearRoleMap*(s: MockLlmServer) =
  withLock(s.shared.lock):
    for i in 0 ..< s.shared.roleMap.len:
      freeSharedStr(s.shared.roleMap.items[i].pattern)
      freeSharedResp(s.shared.roleMap.items[i].resp)
    s.shared.roleMap.len = 0

proc setRoleRule*(
    s: MockLlmServer;
    pattern: string;
    response: MockResponse;
    prepend: bool = true;
) =
  withLock(s.shared.lock):
    for i in 0 ..< s.shared.roleMap.len:
      if toNimStr(s.shared.roleMap.items[i].pattern) == pattern:
        freeSharedResp(s.shared.roleMap.items[i].resp)
        s.shared.roleMap.items[i].resp = toSharedResp(response)
        return
    let entry = SharedRoleEntry(pattern: toSharedStr(pattern), resp: toSharedResp(response))
    if prepend and s.shared.roleMap.len > 0:
      vecPush(s.shared.roleMap, SharedRoleEntry())
      var idx = s.shared.roleMap.len - 1
      while idx > 0:
        s.shared.roleMap.items[idx] = s.shared.roleMap.items[idx - 1]
        dec idx
      s.shared.roleMap.items[0] = entry
    else:
      vecPush(s.shared.roleMap, entry)

proc enqueueFile*(s: MockLlmServer; path: string; promptTokens: int = 140; completionTokens: int = 65) =
  s.enqueue(initMockResponse(
    content = readFile(path),
    promptTokens = promptTokens,
    completionTokens = completionTokens,
  ))

proc setRoleRuleFile*(
    s: MockLlmServer;
    pattern, path: string;
    promptTokens: int = 140;
    completionTokens: int = 65;
    prepend: bool = true;
) =
  s.setRoleRule(
    pattern,
    initMockResponse(
      content = readFile(path),
      promptTokens = promptTokens,
      completionTokens = completionTokens,
    ),
    prepend = prepend,
  )

proc tokenizeForMatch(text: string): seq[string] =
  for tok in text.toLowerAscii().split({' ', '_', '-', '.', '/', ':', ',', '(', ')'}):
    if tok.len >= 2 and tok notin ["step", "json", "plan", "dans", "pour", "avec", "des", "les", "une", "qui"]:
      result.add(tok)

proc scoreStepMatch(stepId, stepTitle, fileName, rawBody: string): int =
  let baseName = splitFile(fileName).name.toLowerAscii()
  if baseName == "empty_plan" or baseName.startsWith("bad_") or
     baseName.startsWith("step_recovery_") or baseName.startsWith("step_repair_") or
     baseName.startsWith("step_comment_") or baseName.startsWith("step_ambiguous_") or
     baseName.startsWith("step_multi_"):
    return -1000
  let sid = stepId.toLowerAscii()
  if baseName == "step_" & sid or baseName == sid:
    return 1000
  if sid.len > 0 and sid in baseName:
    result += 200
  let stepToks = tokenizeForMatch(stepId & " " & stepTitle)
  let nameToks = tokenizeForMatch(baseName)
  for st in stepToks:
    if st in nameToks:
      result += 25
  try:
    let j = parseJson(rawBody)
    let tf = j{"target_file"}.getStr("").toLowerAscii()
    if tf.len > 0:
      for tok in tokenizeForMatch(tf):
        if tok in stepToks:
          result += 30
  except CatchableError:
    discard

proc configureInjectDir*(s: MockLlmServer; injectDir: string) =
  ## Load plan & step JSON fixtures from `injectDir` into `MockLlmServer` role_map
  ## without modifying fixture payloads or calling external APIs.
  if not dirExists(injectDir):
    return
  s.clearRoleMap()

  var planFiles: seq[string] = @[]
  var stepFiles: seq[string] = @[]
  var defaultPlan = ""
  var defaultRevise = ""
  for kind, path in walkDir(injectDir):
    if kind != pcFile or not path.endsWith(".json"):
      continue
    let fname = extractFilename(path)
    if fname.startsWith("plan_"):
      planFiles.add(path)
      if fname == "plan_v1.json" or (fname == "plan_neg.json" and defaultPlan.len == 0):
        defaultPlan = path
      elif fname == "plan_v2.json" or (fname.startsWith("plan_revise_") and defaultRevise.len == 0):
        defaultRevise = path
    elif not fname.startsWith("archive_"):
      stepFiles.add(path)
  if defaultPlan.len == 0 and planFiles.len > 0:
    defaultPlan = planFiles[0]

  if stepFiles.len > 1:
    for pf in planFiles:
      try:
        let pj = parseJson(readFile(pf))
        for st in pj.getOrDefault("steps").getElems():
          let sid = st{"id"}.getStr("")
          let stitle = st{"title"}.getStr("")
          if stitle.len == 0:
            continue
          var bestFile = ""
          var bestScore = -1
          for sf in stepFiles:
            let sc = scoreStepMatch(sid, stitle, extractFilename(sf), readFile(sf))
            if sc > bestScore:
              bestScore = sc
              bestFile = sf
          if bestFile.len > 0 and bestScore > 0:
            s.setRoleRuleFile("Étape: " & stitle, bestFile, prepend = false)
      except CatchableError:
        discard

  if defaultRevise.len > 0:
    s.setRoleRuleFile("Tu révises la version active du plan", defaultRevise, prepend = false)
  if defaultPlan.len > 0:
    s.setRoleRuleFile("Tu proposes un plan pour une mission logicielle NimFactory", defaultPlan, prepend = false)

  if stepFiles.len == 1:
    s.setRoleRuleFile("Réalise cette étape dans le mandat", stepFiles[0], prepend = false)
  elif stepFiles.len > 1:
    var fallbackStep = ""
    for pref in ["step_hello.json", "step_export.json", "step_mark_returned.json", "step_helpers.json"]:
      if fileExists(injectDir / pref):
        fallbackStep = injectDir / pref
        break
    if fallbackStep.len == 0:
      fallbackStep = stepFiles[0]
    s.setRoleRuleFile("Réalise cette étape dans le mandat", fallbackStep, prepend = false)

proc setRoleMap*(s: MockLlmServer; mapping: Table[string, MockResponse]) =
  withLock(s.shared.lock):
    for i in 0 ..< s.shared.roleMap.len:
      freeSharedStr(s.shared.roleMap.items[i].pattern)
      freeSharedResp(s.shared.roleMap.items[i].resp)
    s.shared.roleMap.len = 0
    for pat, resp in mapping.pairs:
      vecPush(s.shared.roleMap, SharedRoleEntry(pattern: toSharedStr(pat), resp: toSharedResp(resp)))

proc setRoleMap*(s: MockLlmServer; mapping: Table[string, string]) =
  var m = initTable[string, MockResponse]()
  for k, v in mapping.pairs:
    m[k] = initMockResponse(v)
  s.setRoleMap(m)

proc setFaultMode*(s: MockLlmServer; faultMode: string) =
  if faultMode notin ValidFaultModes:
    raise newException(ValueError, "Unsupported fault_mode: " & faultMode)
  withLock(s.shared.lock):
    freeSharedStr(s.shared.faultMode)
    s.shared.faultMode = toSharedStr(faultMode)

proc setSlowDelay*(s: MockLlmServer; delayS: float64) =
  withLock(s.shared.lock):
    s.shared.slowDelayS = max(0.0, delayS)

proc requests*(s: MockLlmServer): seq[RecordedLlmRequest] =
  result = @[]
  withLock(s.shared.lock):
    for i in 0 ..< s.shared.requests.len:
      let r = s.shared.requests.items[i]
      var hdrs = initTable[string, string]()
      for hIdx in 0 ..< r.headersLen:
        hdrs[toNimStr(r.headers[hIdx].key)] = toNimStr(r.headers[hIdx].val)
      let bodyRaw = toNimStr(r.bodyRaw)
      var bodyJson = none(JsonNode)
      if bodyRaw.strip().len > 0:
        try:
          let parsed = parseJson(bodyRaw)
          if parsed.kind == JObject:
            bodyJson = some(parsed)
        except CatchableError:
          discard
      result.add(
        RecordedLlmRequest(
          httpMethod: toNimStr(r.httpMethod),
          path: toNimStr(r.path),
          protocol: toNimStr(r.protocol),
          headers: hdrs,
          bodyJson: bodyJson,
          bodyRaw: bodyRaw,
          timestampMs: r.timestampMs,
        )
      )

proc callCount*(s: MockLlmServer): int =
  withLock(s.shared.lock):
    result = s.shared.requests.len

proc reset*(s: MockLlmServer) =
  withLock(s.shared.lock):
    for i in 0 ..< s.shared.queue.len:
      freeSharedResp(s.shared.queue.items[i])
    s.shared.queue.len = 0

    for i in 0 ..< s.shared.requests.len:
      freeReq(s.shared.requests.items[i])
    s.shared.requests.len = 0

    freeSharedStr(s.shared.faultMode)
    s.shared.faultMode = toSharedStr("none")

    for i in 0 ..< s.shared.roleMap.len:
      freeSharedStr(s.shared.roleMap.items[i].pattern)
      freeSharedResp(s.shared.roleMap.items[i].resp)
    s.shared.roleMap.len = 0
    for (pat, resp) in defaultRoleResponses():
      vecPush(s.shared.roleMap, SharedRoleEntry(pattern: toSharedStr(pat), resp: toSharedResp(resp)))

# --- HTTP Handling inside Worker Threads ---

proc extractPromptText(bodyJson: Option[JsonNode]; bodyRaw: string): string {.gcsafe.} =
  if bodyJson.isNone or bodyJson.get().kind != JObject:
    return bodyRaw
  let obj = bodyJson.get()
  var parts: seq[string] = @[]
  if obj.hasKey("messages") and obj["messages"].kind == JArray:
    for msg in obj["messages"].elems:
      if msg.kind == JObject and msg.hasKey("content"):
        let c = msg["content"]
        if c.kind == JString:
          parts.add(c.getStr())
        elif c.kind == JArray:
          for item in c.elems:
            if item.kind == JObject and item.hasKey("text") and item["text"].kind == JString:
              parts.add(item["text"].getStr())
  for key in ["prompt", "input", "instructions", "system"]:
    if obj.hasKey(key) and obj[key].kind == JString:
      parts.add(obj[key].getStr())
  if parts.len > 0: parts.join("\n") else: bodyRaw

proc sanitizeHeaders(headers: seq[(string, string)]): seq[(string, string)] {.gcsafe.} =
  result = @[]
  for (k, v) in headers:
    let kl = k.toLowerAscii()
    if kl in ["authorization", "x-api-key", "api-key", "x-goog-api-key"]:
      result.add((k, "[REDACTED]"))
    else:
      result.add((k, redactSecrets(v)))

proc recordRequest(
    shared: ptr MockSharedState;
    httpMethod, path, protocol: string;
    headers: seq[(string, string)];
    bodyRaw: string;
) {.gcsafe.} =
  let ts = max(0'i64, inMilliseconds(getMonoTime() - shared.startTime))
  var hdrPtr: ptr UncheckedArray[SharedHeader] = nil
  if headers.len > 0:
    hdrPtr = cast[ptr UncheckedArray[SharedHeader]](allocShared0(headers.len * sizeof(SharedHeader)))
    for i, (k, v) in headers:
      hdrPtr[i] = SharedHeader(key: toSharedStr(k), val: toSharedStr(v))
  let rec = SharedRecordedReq(
    httpMethod: toSharedStr(httpMethod),
    path: toSharedStr(path),
    protocol: toSharedStr(protocol),
    headers: hdrPtr,
    headersLen: headers.len,
    bodyRaw: toSharedStr(bodyRaw),
    timestampMs: ts,
  )
  withLock(shared.lock):
    vecPush(shared.requests, rec)

proc selectResponse(
    shared: ptr MockSharedState;
    bodyJson: Option[JsonNode];
    bodyRaw: string;
): tuple[resp: MockResponse, fault: string, slowDelay: float64] {.gcsafe.} =
  var fault: string
  var slowDelay: float64
  var roleEntries: seq[tuple[pattern: string, resp: MockResponse]] = @[]
  var defaultResp: MockResponse

  withLock(shared.lock):
    fault = toNimStr(shared.faultMode)
    slowDelay = shared.slowDelayS
    if shared.queue.len > 0:
      var sr = vecPopFront(shared.queue)
      let resp = toNimResp(sr)
      freeSharedResp(sr)
      if resp.faultMode.isSome:
        fault = resp.faultMode.get()
      return (resp, fault, slowDelay)

    roleEntries = newSeqOfCap[(string, MockResponse)](shared.roleMap.len)
    for i in 0 ..< shared.roleMap.len:
      roleEntries.add((toNimStr(shared.roleMap.items[i].pattern), toNimResp(shared.roleMap.items[i].resp)))
    defaultResp = toNimResp(shared.defaultResponse)

  let promptText = extractPromptText(bodyJson, bodyRaw)
  let promptLower = unicode.toLower(promptText)
  # Matching priority:
  # 1) Exclusive plan/revise/recovery/truncation system prefixes (so revise is
  #    not stolen by embedded "Étape: …" / "réalisation" from prior context).
  # 2) Step-title rules ("Étape: …") — more specific than the generic implement
  #    fallback "Réalise cette étape dans le mandat".
  # 3) Longest remaining match (implement fallback, legacy keywords).
  const ExclusiveRoleAnchors = [
    "tu proposes un plan",
    "tu révises la version active",
    "refusée avant écriture",
    "output_truncated",
    "la sortie précédente a été interrompue",
  ]
  var matchedFlags = newSeq[bool](roleEntries.len)
  for i, (pat, _) in roleEntries:
    var matched = unicode.toLower(pat) in promptLower
    if not matched:
      try:
        matched = regexSearchInsensitive(pat, promptText)
      except ValueError:
        matched = false
    matchedFlags[i] = matched

  var bestIdx = -1
  var bestLen = -1
  for i, (pat, _) in roleEntries:
    if not matchedFlags[i]:
      continue
    let pl = unicode.toLower(pat)
    var exclusive = false
    for anchor in ExclusiveRoleAnchors:
      if anchor in pl:
        exclusive = true
        break
    if exclusive and pat.len > bestLen:
      bestLen = pat.len
      bestIdx = i
  if bestIdx < 0:
    bestLen = -1
    for i, (pat, _) in roleEntries:
      if matchedFlags[i] and unicode.toLower(pat).startsWith("étape:") and pat.len > bestLen:
        bestLen = pat.len
        bestIdx = i
  if bestIdx < 0:
    bestLen = -1
    for i, (pat, _) in roleEntries:
      if matchedFlags[i] and pat.len > bestLen:
        bestLen = pat.len
        bestIdx = i
  if bestIdx >= 0:
    let resp = roleEntries[bestIdx].resp
    if resp.faultMode.isSome:
      fault = resp.faultMode.get()
    return (resp, fault, slowDelay)

  (defaultResp, fault, slowDelay)

proc reasonPhrase(code: int): string {.gcsafe.} =
  case code
  of 200: "OK"
  of 400: "Bad Request"
  of 401: "Unauthorized"
  of 404: "Not Found"
  of 429: "Too Many Requests"
  of 500: "Internal Server Error"
  else: "OK"

proc sendHttpBytes(fd: cint; status: int; ctype: string; body: string) {.gcsafe.} =
  let resp =
    "HTTP/1.1 " & $status & " " & reasonPhrase(status) & "\r\n" &
    "Content-Type: " & ctype & "\r\n" &
    "Content-Length: " & $body.len & "\r\n" &
    "Connection: close\r\n\r\n" &
    body
  var sent = 0
  while sent < resp.len:
    let n = posix.send(SocketHandle(fd), unsafeAddr resp[sent], resp.len - sent, MSG_NOSIGNAL)
    if n <= 0:
      break
    sent += n

proc sendHttpJson(fd: cint; status: int; node: JsonNode) {.gcsafe.} =
  sendHttpBytes(fd, status, "application/json", $node)

proc recvFdLine(fd: cint): string {.gcsafe.} =
  result = ""
  var ch: char
  while true:
    let n = posix.recv(SocketHandle(fd), addr ch, 1, 0)
    if n <= 0:
      break
    result.add(ch)
    if ch == '\n':
      break
    if result.len > 65536:
      break

proc recvFdExact(fd: cint; total: int): string {.gcsafe.} =
  result = newString(total)
  var got = 0
  while got < total:
    let n = posix.recv(SocketHandle(fd), addr result[got], total - got, 0)
    if n <= 0:
      result.setLen(got)
      break
    got += n

proc recvFdChunked(fd: cint): string {.gcsafe.} =
  result = ""
  while true:
    let szLine = recvFdLine(fd).strip()
    if szLine.len == 0:
      break
    let semi = szLine.find(';')
    let hexStr = if semi >= 0: szLine[0 ..< semi].strip() else: szLine
    var sz = 0
    try:
      sz = fromHex[int](hexStr)
    except ValueError:
      break
    if sz <= 0:
      discard recvFdLine(fd)
      break
    result.add(recvFdExact(fd, sz))
    discard recvFdLine(fd)

proc handleClientThread(arg: WorkerArg) {.thread, gcsafe.} =
  let fd = arg.clientFd
  try:
    let reqLine = recvFdLine(fd).strip(leading = false, trailing = true, chars = {'\r', '\n'})
    if reqLine.len == 0:
      return
    let reqParts = reqLine.split(' ')
    if reqParts.len < 2:
      return
    let httpMethod = reqParts[0].toUpperAscii()
    let rawTarget = reqParts[1]
    let qPos = rawTarget.find('?')
    let path = if qPos >= 0: rawTarget[0 ..< qPos] else: rawTarget

    var rawHeaders: seq[(string, string)] = @[]
    var contentLength = 0
    var isChunked = false
    while true:
      let hLine = recvFdLine(fd)
      if hLine.len == 0 or hLine == "\r\n" or hLine == "\n":
        break
      let stripped = hLine.strip(leading = false, trailing = true, chars = {'\r', '\n'})
      let colon = stripped.find(':')
      if colon > 0:
        let hk = stripped[0 ..< colon].strip()
        let hv = stripped[colon + 1 .. ^1].strip()
        rawHeaders.add((hk, hv))
        let hkl = hk.toLowerAscii()
        if hkl == "content-length":
          try:
            contentLength = max(0, parseInt(hv))
          except ValueError:
            contentLength = 0
        elif hkl == "transfer-encoding" and "chunked" in hv.toLowerAscii():
          isChunked = true

    let headers = sanitizeHeaders(rawHeaders)

    if httpMethod == "GET":
      if path in ["/v1/models", "/models"]:
        recordRequest(arg.shared, "GET", path, "openai", headers, "")
        sendHttpJson(
          fd,
          200,
          %*{
            "object": "list",
            "data": [{"id": "gpt-4o-mini", "object": "model", "owned_by": "mock"}],
          },
        )
        return
      if path == "/api/tags":
        recordRequest(arg.shared, "GET", path, "ollama", headers, "")
        sendHttpJson(
          fd,
          200,
          %*{
            "models": [{"name": "qwen2.5-coder:7b", "model": "qwen2.5-coder:7b"}],
          },
        )
        return
      if path == "/api/version":
        recordRequest(arg.shared, "GET", path, "ollama", headers, "")
        sendHttpJson(fd, 200, %*{"version": "0.5.0-mock"})
        return
      sendHttpJson(fd, 404, %*{"error": {"message": "Unknown GET path: " & path}})
      return

    let bodyRaw =
      if isChunked: recvFdChunked(fd)
      elif contentLength > 0: recvFdExact(fd, contentLength)
      else: ""
    var bodyJson = none(JsonNode)
    if bodyRaw.strip().len > 0:
      try:
        let parsed = parseJson(bodyRaw)
        if parsed.kind == JObject:
          bodyJson = some(parsed)
      except CatchableError:
        discard

    if httpMethod != "POST":
      sendHttpJson(fd, 404, %*{"error": {"message": "Unsupported method: " & httpMethod}})
      return

    var protocol = "unknown"
    if path in ["/v1/chat/completions", "/chat/completions", "/v1/responses"]:
      protocol = "openai"
    elif path in ["/api/chat", "/api/generate"]:
      protocol = "ollama"
    else:
      recordRequest(arg.shared, "POST", path, "unknown", headers, bodyRaw)
      sendHttpJson(fd, 404, %*{"error": {"message": "Unknown POST path: " & path}})
      return

    recordRequest(arg.shared, "POST", path, protocol, headers, bodyRaw)
    let (resp, fault, slowDelay) = selectResponse(arg.shared, bodyJson, bodyRaw)

    if resp.delayS > 0.0:
      sleep(int(resp.delayS * 1000.0))

    if fault == "drop_connection":
      discard posix.shutdown(SocketHandle(fd), SHUT_RDWR)
      return
    if fault == "slow_timeout":
      sleep(int(slowDelay * 1000.0))
    elif fault == "http_401":
      sendHttpJson(fd, 401, %*{"error": {"message": "Unauthorized mock error", "type": "auth_error"}})
      return
    elif fault == "http_429":
      sendHttpJson(fd, 429, %*{"error": {"message": "Rate limit exceeded (mock)", "type": "rate_limit_error"}})
      return
    elif fault == "http_500":
      sendHttpJson(fd, 500, %*{"error": {"message": "Internal server error (mock)", "type": "server_error"}})
      return
    elif fault == "malformed_json":
      sendHttpBytes(fd, 200, "application/json", "{malformed_json")
      return

    if resp.rawBody.isSome:
      sendHttpBytes(fd, resp.status, "application/json", resp.rawBody.get())
      return

    let content = if fault == "empty_content": "" else: resp.content
    var reqModel = ""
    if bodyJson.isSome and bodyJson.get().hasKey("model") and bodyJson.get()["model"].kind == JString:
      reqModel = bodyJson.get()["model"].getStr()

    if path in ["/v1/chat/completions", "/chat/completions"]:
      let modelName =
        if resp.model.isSome: resp.model.get()
        elif reqModel.len > 0: reqModel
        else: "gpt-4o-mini"
      sendHttpJson(
        fd,
        resp.status,
        %*{
          "id": "chatcmpl-mock-e2e",
          "object": "chat.completion",
          "model": modelName,
          "choices": [
            {
              "index": 0,
              "message": {"role": "assistant", "content": content},
              "finish_reason": "stop",
            }
          ],
          "usage": {
            "prompt_tokens": resp.promptTokens,
            "completion_tokens": resp.completionTokens,
            "total_tokens": resp.promptTokens + resp.completionTokens,
            "prompt_tokens_details": {"cached_tokens": resp.cachedTokens},
            "completion_tokens_details": {"reasoning_tokens": resp.reasoningTokens},
          },
        },
      )
      return

    if path == "/v1/responses":
      let modelName =
        if resp.model.isSome: resp.model.get()
        elif reqModel.len > 0: reqModel
        else: "gpt-4o-mini"
      sendHttpJson(
        fd,
        resp.status,
        %*{
          "id": "resp-mock-e2e",
          "object": "response",
          "model": modelName,
          "output_text": content,
          "output": [
            {
              "type": "message",
              "role": "assistant",
              "content": [{"type": "output_text", "text": content}],
            }
          ],
          "usage": {
            "input_tokens": resp.promptTokens,
            "output_tokens": resp.completionTokens,
            "total_tokens": resp.promptTokens + resp.completionTokens,
          },
        },
      )
      return

    if path == "/api/chat":
      let modelName =
        if resp.model.isSome: resp.model.get()
        elif reqModel.len > 0: reqModel
        else: "qwen2.5-coder:7b"
      sendHttpJson(
        fd,
        resp.status,
        %*{
          "model": modelName,
          "message": {"role": "assistant", "content": content},
          "done": true,
          "prompt_eval_count": resp.promptTokens,
          "eval_count": resp.completionTokens,
        },
      )
      return

    if path == "/api/generate":
      let modelName =
        if resp.model.isSome: resp.model.get()
        elif reqModel.len > 0: reqModel
        else: "qwen2.5-coder:7b"
      sendHttpJson(
        fd,
        resp.status,
        %*{
          "model": modelName,
          "response": content,
          "done": true,
          "prompt_eval_count": resp.promptTokens,
          "eval_count": resp.completionTokens,
        },
      )
      return
  finally:
    discard posix.close(fd)
    arg.doneFlag[].store(true, moRelease)

proc acceptLoopThread(arg: AcceptThreadArg) {.thread, gcsafe.} =
  type
    TrackedWorker = object
      thr: ptr Thread[WorkerArg]
      doneFlag: ptr Atomic[bool]

  var workers: seq[TrackedWorker] = @[]

  proc reapFinished(ws: var seq[TrackedWorker]; waitAll: bool) =
    var remaining: seq[TrackedWorker] = @[]
    for w in ws:
      if waitAll or w.doneFlag[].load(moAcquire):
        joinThread(w.thr[])
        deallocShared(w.thr)
        deallocShared(w.doneFlag)
      else:
        remaining.add(w)
    ws = remaining

  while true:
    reapFinished(workers, waitAll = false)
    var shouldStop = false
    withLock(arg.shared.lock):
      shouldStop = arg.shared.stopFlag
    if shouldStop:
      break

    var fds: array[2, TPollfd]
    fds[0] = TPollfd(fd: arg.listenFd, events: POLLIN, revents: 0)
    fds[1] = TPollfd(fd: arg.wakeupReadFd, events: POLLIN, revents: 0)
    let pRes = posix.poll(addr fds[0], 2, 100)
    if pRes < 0:
      if errno == EINTR:
        continue
      break
    if (fds[1].revents and POLLIN) != 0:
      break
    if (fds[0].revents and POLLIN) != 0:
      var clientAddr: SockAddr
      var addrLen: SockLen = SockLen(sizeof(clientAddr))
      let clientFd = posix.accept(SocketHandle(arg.listenFd), addr clientAddr, addr addrLen)
      if int(clientFd) >= 0:
        let donePtr = cast[ptr Atomic[bool]](allocShared0(sizeof(Atomic[bool])))
        donePtr[].store(false, moRelaxed)
        let thrPtr = cast[ptr Thread[WorkerArg]](allocShared0(sizeof(Thread[WorkerArg])))
        createThread(
          thrPtr[],
          handleClientThread,
          WorkerArg(clientFd: cint(clientFd), shared: arg.shared, doneFlag: donePtr),
        )
        workers.add(TrackedWorker(thr: thrPtr, doneFlag: donePtr))

  reapFinished(workers, waitAll = true)

proc start*(s: MockLlmServer): MockLlmServer =
  if s.running:
    return s
  var pipeFds: array[2, cint]
  if posix.pipe(pipeFds) != 0:
    raise newException(IOError, "Failed to create MockLlmServer wakeup pipe")
  s.wakeupReadFd = pipeFds[0]
  s.wakeupWriteFd = pipeFds[1]

  s.listenSock = newSocket()
  s.listenSock.setSockOpt(OptReuseAddr, true)
  s.listenSock.bindAddr(Port(0), s.host)
  s.listenSock.listen()
  let (_, boundPort) = s.listenSock.getLocalAddr()
  s.port = int(boundPort)

  withLock(s.shared.lock):
    s.shared.stopFlag = false

  s.running = true
  createThread(
    s.acceptThread,
    acceptLoopThread,
    AcceptThreadArg(
      listenFd: cint(s.listenSock.getFd()),
      wakeupReadFd: s.wakeupReadFd,
      shared: s.shared,
    ),
  )
  s

proc stop*(s: MockLlmServer) =
  if not s.running:
    return
  withLock(s.shared.lock):
    s.shared.stopFlag = true
  if s.wakeupWriteFd >= 0:
    var b: char = 'x'
    discard posix.write(s.wakeupWriteFd, addr b, 1)
  joinThread(s.acceptThread)
  if not s.listenSock.isNil:
    s.listenSock.close()
    s.listenSock = nil
  if s.wakeupReadFd >= 0:
    discard posix.close(s.wakeupReadFd)
    s.wakeupReadFd = -1
  if s.wakeupWriteFd >= 0:
    discard posix.close(s.wakeupWriteFd)
    s.wakeupWriteFd = -1
  s.running = false

proc destroy*(s: MockLlmServer) =
  s.stop()
  if s.shared != nil:
    withLock(s.shared.lock):
      for i in 0 ..< s.shared.queue.len:
        freeSharedResp(s.shared.queue.items[i])
      if s.shared.queue.items != nil:
        deallocShared(s.shared.queue.items)
      for i in 0 ..< s.shared.roleMap.len:
        freeSharedStr(s.shared.roleMap.items[i].pattern)
        freeSharedResp(s.shared.roleMap.items[i].resp)
      if s.shared.roleMap.items != nil:
        deallocShared(s.shared.roleMap.items)
      freeSharedResp(s.shared.defaultResponse)
      freeSharedStr(s.shared.faultMode)
      for i in 0 ..< s.shared.requests.len:
        freeReq(s.shared.requests.items[i])
      if s.shared.requests.items != nil:
        deallocShared(s.shared.requests.items)
    deinitLock(s.shared.lock)
    deallocShared(s.shared)
    s.shared = nil
