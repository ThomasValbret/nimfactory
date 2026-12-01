## Targeted workspace exploration for planner v2.
## Uses bounded POSIX content search (NimAgent discovery contract: Nim symbol
## discovery stays in RepoMap; other languages get POSIX ERE grep/find over the
## workspace). Empty searches are recorded as negative dependency paths for the
## PreparationCache read-set.

import std/[os, osproc, strutils, sequtils, sets, options]
import ../contracts/[planning, ids]

type
  ExploreHit* = object
    path*: string
    line*: int
    snippet*: string

  ExploreQuery* = object
    pattern*: string
    pathGlob*: string
    label*: string              ## stable negative-path key when empty

  ExploreReport* = object
    queries*: seq[ExploreQuery]
    hits*: seq[ExploreHit]
    emptyLabels*: seq[string]   ## labels of queries that returned zero hits
    focusPaths*: seq[string]    ## unique paths from hits (for RepoMap focus)

const
  MaxExploreQueries* = 6
  MaxHitsPerQuery* = 12
  MaxSnippetLen* = 160
  MaxExploreMillis* = 2_000

proc sanitizePattern(raw: string): string =
  ## Keep patterns short and ERE-safe enough for a bounded grep.
  result = raw.strip()
  if result.len > 96:
    result = result[0 ..< 96]
  # Drop characters that break shell/ERE without escaping.
  var buf = newStringOfCap(result.len)
  for ch in result:
    if ch in {'a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', ' ', ':', '/', '\\'}:
      buf.add(ch)
  result = buf.strip()

proc queriesFromIntent*(intent: TaskIntent; maxQueries = MaxExploreQueries): seq[ExploreQuery] =
  ## Derive targeted search queries from goal/requirements/expected outputs.
  result = @[]
  var seen = initHashSet[string]()
  var pending: seq[tuple[pattern, label: string]] = @[]
  for tok in intent.goal.split(Whitespace):
    let t = tok.strip()
    if t.len >= 4:
      pending.add((t, "goal:" & t.toLowerAscii))
  for req in intent.requirements:
    for tok in req.text.split(Whitespace):
      let t = tok.strip()
      if t.len >= 4:
        pending.add((t, "req:" & ($req.id) & ":" & t.toLowerAscii))
  for eo in intent.expectedOutputs:
    let base = extractFilename(eo.path)
    if base.len >= 3:
      pending.add((base, "out:" & base.toLowerAscii))
  for item in pending:
    let p = sanitizePattern(item.pattern)
    if p.len < 3 or p in seen or result.len >= maxQueries:
      continue
    seen.incl(p)
    result.add(ExploreQuery(pattern: p, pathGlob: "", label: item.label))
  discard intent.exclusions # exclusions seed apply-time refuse, not searches

proc runBoundedGrep*(cwd, pattern: string; maxHits = MaxHitsPerQuery): seq[ExploreHit] =
  ## POSIX ERE grep over cwd (bounded). Returns empty seq on miss or tool failure.
  result = @[]
  if cwd.strip().len == 0 or not dirExists(cwd) or pattern.len == 0:
    return
  let rgBin =
    if findExe("rg").len > 0: "rg"
    elif findExe("grep").len > 0: "grep"
    else: ""
  if rgBin.len == 0:
    return
  var args: seq[string] = @[]
  if rgBin.endsWith("rg") or extractFilename(rgBin) == "rg":
    args = @["--line-number", "--no-heading", "--max-count", $maxHits,
             "--glob", "!vendor/**", "--glob", "!.git/**", "-e", pattern, cwd]
  else:
    args = @["-R", "-n", "-E", "-I",
             "--exclude-dir=.git", "--exclude-dir=vendor",
             "--exclude-dir=node_modules", pattern, cwd]
  try:
    let p = startProcess(rgBin, args = args, options = {poUsePath, poStdErrToStdOut})
    defer: p.close()
    var count = 0
    for line in p.lines:
      if count >= maxHits:
        break
      let parts = line.split({':'}, maxsplit = 2)
      if parts.len < 3:
        continue
      var rel = parts[0].strip().replace('\\', '/')
      if rel.startsWith(cwd):
        rel = relativePath(rel, cwd).replace('\\', '/')
      if rel.startsWith("./"):
        rel = rel[2 .. ^1]
      if rel.len == 0 or ".." in rel:
        continue
      var lineNo = 0
      try: lineNo = parseInt(parts[1])
      except ValueError: continue
      var snip = parts[2].strip()
      if snip.len > MaxSnippetLen:
        snip = snip[0 ..< MaxSnippetLen]
      result.add(ExploreHit(path: rel, line: lineNo, snippet: snip))
      inc count
    discard p.waitForExit()
  except CatchableError:
    discard

proc exploreWorkspace*(
    cwd: string;
    intent: TaskIntent;
    maxQueries = MaxExploreQueries): ExploreReport =
  ## Run targeted queries; collect hits and empty-search labels for the read-set.
  result = ExploreReport()
  result.queries = queriesFromIntent(intent, maxQueries = maxQueries)
  var pathSet = initHashSet[string]()
  for q in result.queries:
    let hits = runBoundedGrep(cwd, q.pattern)
    if hits.len == 0:
      # Negative dependency key: exploration miss recorded for PreparationCache.
      let neg = ".nimfactory/explore_miss/" & q.label
      if neg notin result.emptyLabels:
        result.emptyLabels.add(neg)
    else:
      for h in hits:
        result.hits.add(h)
        if h.path.len > 0 and h.path notin pathSet:
          pathSet.incl(h.path)
          result.focusPaths.add(h.path)

proc renderExplorePrompt*(report: ExploreReport; maxBytes = 2_400): string =
  if report.queries.len == 0:
    return "(explore: aucune requête)"
  var lines: seq[string] = @["Exploration ciblée:"]
  var total = lines[0].len
  for q in report.queries:
    let line = "- query `" & q.pattern & "` label=" & q.label
    if maxBytes > 0 and total + line.len + 1 > maxBytes:
      lines.add("... (explore budget)")
      break
    lines.add(line)
    total += line.len + 1
  if report.hits.len > 0:
    lines.add("Hits:")
    for h in report.hits[0 ..< min(report.hits.len, 16)]:
      let line = "  " & h.path & ":" & $h.line & " " & h.snippet
      if maxBytes > 0 and total + line.len + 1 > maxBytes:
        lines.add("... (explore budget)")
        break
      lines.add(line)
      total += line.len + 1
  if report.emptyLabels.len > 0:
    lines.add("Recherches vides (négatives): " & $report.emptyLabels.len)
  lines.join("\n")
