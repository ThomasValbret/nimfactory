## Language-agnostic, budget-bounded RepoMap builder and prompt renderer.
## Pure domain module: imports only std/*, contracts/*, artifacts/sha256, project/{recipe,tree_id}.

import std/[os, strutils, sequtils, algorithm, tables, options]
import ../contracts/[ids, context, planning, checks]
import ../artifacts/sha256
import ../project/[recipe, tree_id]

const
  MaxSymbolReadBytes* = 32_768'i64
  MaxSymbolsPerFile* = 20
  MaxSymbolLen* = 100
  DefaultRepoMapBudgetTokens* = 2000

  SkipRepoDirs = [
    "oracle", "node_modules", "dist", "target", "vendor",
    ".venv", "venv", ".mypy_cache", ".pytest_cache", ".ruff_cache",
    ".next", "coverage"
  ]

  DataExts = [
    ".txt", ".csv", ".tsv", ".log", ".dat", ".ndjson", ".jsonl", ".xml"
  ]

  BinaryExts = [
    ".o", ".a", ".so", ".dylib", ".dll", ".exe", ".pyc", ".pyo",
    ".class", ".jar", ".sqlite", ".sqlite3", ".db", ".zip", ".tar",
    ".gz", ".bz2", ".xz", ".png", ".jpg", ".jpeg", ".gif", ".webp",
    ".ico", ".pdf", ".bin", ".wasm"
  ]

  CodeLanguages = [
    "nim", "python", "c", "cpp", "go", "javascript", "typescript",
    "rust", "java", "kotlin", "sql", "shell"
  ]

proc isSkippedDirName*(name: string): bool =
  name in SkipTreeNames or name in SkipRepoDirs

proc hasSkippedSegment*(relPath: string): bool =
  let norm = relPath.replace('\\', '/')
  for seg in norm.split('/'):
    if seg.len > 0 and isSkippedDirName(seg):
      return true
  false

proc detectLanguage*(relPath: string): string =
  let ext = splitFile(relPath).ext.toLowerAscii
  case ext
  of ".nim", ".nims": "nim"
  of ".py": "python"
  of ".c", ".h": "c"
  of ".cpp", ".hpp", ".cc", ".cxx", ".hh": "cpp"
  of ".go": "go"
  of ".js", ".mjs", ".cjs", ".jsx": "javascript"
  of ".ts", ".tsx": "typescript"
  of ".rs": "rust"
  of ".java": "java"
  of ".kt": "kotlin"
  of ".sql": "sql"
  of ".sh", ".bash", ".zsh": "shell"
  of ".json": "json"
  of ".toml": "toml"
  of ".yaml", ".yml": "yaml"
  of ".md": "markdown"
  elif ext in DataExts: "data"
  elif ext in BinaryExts: "binary"
  else: "text"

proc isDataOrBinaryFile*(relPath: string): bool =
  let ext = splitFile(relPath).ext.toLowerAscii
  ext in DataExts or ext in BinaryExts

proc isCommentLine(trimmed, language: string): bool =
  if trimmed.len == 0:
    return true
  if trimmed.startsWith("#") or trimmed.startsWith("//") or
     trimmed.startsWith("/*") or trimmed.startsWith("*"):
    return true
  if language == "sql" and trimmed.startsWith("--"):
    return true
  if language == "python" and (trimmed.startsWith("\"\"\"") or trimmed.startsWith("'''")):
    return true
  false

proc cleanSymbol(raw: string): string =
  var s = raw.strip()
  while s.endsWith("{") or s.endsWith(":"):
    s = s[0 ..< ^1].strip()
  # Collapse internal runs of whitespace to single spaces.
  var outStr = newStringOfCap(min(s.len, MaxSymbolLen))
  var prevSpace = false
  for ch in s:
    if ch in {' ', '\t', '\r', '\n'}:
      if not prevSpace and outStr.len > 0:
        outStr.add(' ')
        prevSpace = true
    else:
      outStr.add(ch)
      prevSpace = false
  if outStr.len > MaxSymbolLen:
    outStr = outStr[0 ..< MaxSymbolLen].strip()
  # Never emit comment-prefixed strings as symbols.
  if outStr.startsWith("#") or outStr.startsWith("//") or outStr.startsWith("/*"):
    return ""
  outStr

proc addSymbol(syms: var seq[string]; raw: string) =
  if syms.len >= MaxSymbolsPerFile:
    return
  let s = cleanSymbol(raw)
  if s.len == 0:
    return
  if s notin syms:
    syms.add(s)

proc extractSymbolsFromText*(text, language: string): seq[string] =
  result = @[]
  var inBlockComment = false
  for rawLine in text.splitLines():
    if result.len >= MaxSymbolsPerFile:
      break
    let t = rawLine.strip()
    if t.len == 0:
      continue
    if inBlockComment:
      if "*/" in t:
        inBlockComment = false
      continue
    if t.startsWith("/*"):
      if "*/" notin t:
        inBlockComment = true
      continue
    if isCommentLine(t, language):
      continue
    let low = t.toLowerAscii
    case language
    of "nim":
      for kw in ["proc ", "func ", "method ", "template ", "macro ", "iterator ", "converter "]:
        if low.startsWith(kw):
          let eqIdx = t.find(" =")
          let sig = if eqIdx > 0: t[0 ..< eqIdx] else: t
          addSymbol(result, sig)
          break
      if t.startsWith("type ") or (rawLine.len >= 2 and rawLine[0] == ' ' and "* =" in t):
        let eqIdx = t.find(" =")
        if eqIdx > 0:
          addSymbol(result, t[0 ..< eqIdx])
    of "python":
      if low.startsWith("def ") or low.startsWith("async def ") or low.startsWith("class "):
        addSymbol(result, t)
    of "go":
      if low.startsWith("func ") or low.startsWith("type "):
        addSymbol(result, t)
    of "c", "cpp":
      if low.startsWith("struct ") or low.startsWith("enum ") or
         low.startsWith("typedef ") or low.startsWith("class ") or
         low.startsWith("namespace "):
        addSymbol(result, t)
      elif '(' in t and not t.endsWith(";") and
           not low.startsWith("if") and not low.startsWith("for") and
           not low.startsWith("while") and not low.startsWith("switch") and
           not low.startsWith("else") and not low.startsWith("return"):
        addSymbol(result, t)
    of "javascript", "typescript":
      if low.startsWith("function ") or low.startsWith("async function ") or
         low.startsWith("export function ") or low.startsWith("export async function ") or
         low.startsWith("class ") or low.startsWith("export class ") or
         low.startsWith("interface ") or low.startsWith("export interface ") or
         low.startsWith("type ") or low.startsWith("export type ") or
         low.startsWith("export const ") or low.startsWith("export default "):
        addSymbol(result, t)
      elif (low.startsWith("const ") or low.startsWith("let ")) and ("=>" in t or "function(" in t):
        addSymbol(result, t)
    of "rust":
      if low.startsWith("pub fn ") or low.startsWith("fn ") or
         low.startsWith("pub async fn ") or low.startsWith("async fn ") or
         low.startsWith("pub struct ") or low.startsWith("struct ") or
         low.startsWith("pub enum ") or low.startsWith("enum ") or
         low.startsWith("pub trait ") or low.startsWith("trait ") or
         low.startsWith("impl "):
        addSymbol(result, t)
    of "sql":
      if low.startsWith("create table") or low.startsWith("create view") or
         low.startsWith("create index"):
        addSymbol(result, t)
    of "shell":
      if low.startsWith("function ") or ("()" in t and t.endsWith("{")):
        addSymbol(result, t)
    of "json", "toml", "yaml":
      if rawLine.len > 0 and rawLine[0] notin {' ', '\t'}:
        if language == "json" and t.startsWith("\"") and "\":" in t:
          let q2 = t.find('"', 1)
          if q2 > 1 and result.len < 10:
            addSymbol(result, t[1 ..< q2])
        elif (language == "toml" or language == "yaml") and (':' in t or '=' in t or t.startsWith("[")):
          if result.len < 10:
            addSymbol(result, t)
    else:
      for kw in ["fn ", "func ", "def ", "class ", "struct ", "interface ", "module ", "pub fn "]:
        if low.startsWith(kw):
          addSymbol(result, t)
          break

proc extractSymbols*(absPath, language: string; byteSize: int64): seq[string] =
  ## Safely extract symbols ONLY for small non-data, non-binary files.
  if byteSize <= 0 or byteSize > MaxSymbolReadBytes:
    return @[]
  if language in ["data", "binary"] or isDataOrBinaryFile(absPath):
    return @[]
  try:
    let text = readFile(absPath)
    extractSymbolsFromText(text, language)
  except CatchableError:
    @[]

proc walkWorkspaceFiles*(cwd: string): seq[tuple[relPath, absPath: string; byteSize: int64]] =
  result = @[]
  if cwd.strip().len == 0 or not dirExists(cwd):
    return
  let rootAbs = absolutePath(cwd)
  var stack = @[rootAbs]
  while stack.len > 0:
    let dirPath = stack.pop()
    var subDirs: seq[string] = @[]
    var files: seq[tuple[relPath, absPath: string; byteSize: int64]] = @[]
    try:
      for kind, path in walkDir(dirPath):
        if kind in {pcLinkToDir, pcLinkToFile} or symlinkExists(path):
          continue
        let name = extractFilename(path)
        if name.len == 0:
          continue
        let rel = relativePath(path, rootAbs).replace('\\', '/')
        if isUnsafeRelativePath(rel) or hasSkippedSegment(rel):
          continue
        if kind == pcDir:
          if not isSkippedDirName(name):
            subDirs.add(path)
        elif kind == pcFile:
          let sz =
            try: getFileSize(path)
            except OSError: 0'i64
          files.add((rel, path, sz))
    except OSError:
      continue
    files.sort(proc(a, b: tuple[relPath, absPath: string; byteSize: int64]): int = cmp(a.relPath, b.relPath))
    for f in files:
      result.add(f)
    subDirs.sort(system.cmp)
    for idx in countdown(subDirs.high, 0):
      stack.add(subDirs[idx])

proc tokenizeKeywords(text: string): seq[string] =
  result = @[]
  var cur = ""
  for ch in text.toLowerAscii:
    if ch in {'a'..'z', '0'..'9', '_'}:
      cur.add(ch)
    else:
      if cur.len >= 3 and cur notin result:
        result.add(cur)
      cur = ""
  if cur.len >= 3 and cur notin result:
    result.add(cur)

proc recipeReferencedPaths(r: ProjectRecipe): seq[string] =
  result = @[]
  for f in r.detect.files:
    let norm = f.strip().replace('\\', '/')
    if norm.len > 0 and norm notin result:
      result.add(norm)
  for tok in r.build & r.run:
    if ('/' in tok or '.' in tok) and not tok.startsWith("-") and not tok.startsWith("http"):
      let norm = tok.strip().replace('\\', '/')
      if norm notin result:
        result.add(norm)
  for chk in r.checks:
    if chk.kind == ckCommand:
      for tok in chk.cmd:
        if ('/' in tok or '.' in tok) and not tok.startsWith("-") and not tok.startsWith("http"):
          let norm = tok.strip().replace('\\', '/')
          if norm notin result:
            result.add(norm)
    for art in chk.expect.expectedArtifacts:
      let norm = art.strip().replace('\\', '/')
      if norm.len > 0 and norm notin result:
        result.add(norm)

proc estimateEntryTokens(e: RepoMapEntry): int =
  var chars = e.path.len + e.language.len + 24
  for s in e.symbols:
    chars += s.len + 2
  max(1, (chars + 3) div 4)

proc buildRepoMap*(
    cwd: string;
    budgetTokens = DefaultRepoMapBudgetTokens;
    intent: Option[TaskIntent] = none(TaskIntent);
    recipe: Option[ProjectRecipe] = none(ProjectRecipe);
    focusPaths: openArray[string] = @[];
    keywords: openArray[string] = @[]): RepoMap =
  let effBudget = max(1, budgetTokens)
  let tid = treeIdForDir(cwd)
  let rootRefStr =
    if ($tid).strip().len > 0: $tid
    else: "tree-sha256-" & sha256Hex("nimfactory.tree-manifest/0.2\n")

  result = RepoMap(
    schema: RepoMapSchema,
    rootRef: snapshotRef(rootRefStr),
    budgetTokens: effBudget,
    usedTokens: 0,
    truncated: false,
    entries: @[]
  )

  let discovered = walkWorkspaceFiles(cwd)
  if discovered.len == 0:
    validateRepoMap(result)
    return

  var focusSet = initTable[string, bool]()
  for p in focusPaths:
    let norm = p.strip().replace('\\', '/')
    if norm.len > 0:
      focusSet[norm] = true
  var sourceRefSet = initTable[string, bool]()
  var kwList: seq[string] = @[]
  for kw in keywords:
    for tok in tokenizeKeywords(kw):
      if tok notin kwList:
        kwList.add(tok)

  if intent.isSome:
    let ti = intent.get()
    for eo in ti.expectedOutputs:
      let norm = eo.path.strip().replace('\\', '/')
      if norm.len > 0:
        focusSet[norm] = true
    for sr in ti.sourceRefs:
      let norm = ($sr).strip().replace('\\', '/')
      if norm.len > 0:
        sourceRefSet[norm] = true
    for tok in tokenizeKeywords(ti.goal):
      if tok notin kwList:
        kwList.add(tok)
    for req in ti.requirements:
      for tok in tokenizeKeywords(req.text):
        if tok notin kwList:
          kwList.add(tok)

  var detectSet = initTable[string, bool]()
  var recipeRefSet = initTable[string, bool]()
  var effectiveRecipe = recipe
  if effectiveRecipe.isNone and cwd.strip().len > 0 and dirExists(cwd):
    let loaded = tryLoadProjectRecipe(cwd)
    if loaded.found:
      effectiveRecipe = some(loaded.recipe)
  if effectiveRecipe.isSome:
    let rec = effectiveRecipe.get()
    for df in rec.detect.files:
      let norm = df.strip().replace('\\', '/')
      if norm.len > 0:
        detectSet[norm] = true
    for rp in recipeReferencedPaths(rec):
      recipeRefSet[rp] = true

  var scored: seq[RepoMapEntry] = @[]
  var sawOversized = false
  for item in discovered:
    let rel = item.relPath
    let lang = detectLanguage(rel)
    let isOversized = item.byteSize > MaxSymbolReadBytes
    if isOversized:
      sawOversized = true
    let syms = extractSymbols(item.absPath, lang, item.byteSize)

    var score = 1.0
    if isOversized or lang in ["data", "binary"]:
      score = 0.25
    else:
      if rel in focusSet or extractFilename(rel) in focusSet:
        score += 100.0
      if rel in sourceRefSet or extractFilename(rel) in sourceRefSet:
        score += 90.0
      if rel in detectSet:
        score += 60.0
      elif rel in recipeRefSet:
        score += 50.0
      if extractFilename(rel) in ["AGENTS.md", "recipe.json", "RECIPE.md"]:
        score += 40.0
      elif extractFilename(rel).toLowerAscii in ["go.mod", "cargo.toml", "package.json", "pyproject.toml", "makefile"]:
        score += 20.0
      if lang in CodeLanguages:
        score += 25.0
      elif lang in ["json", "toml", "yaml", "markdown"]:
        score += 15.0
      if "test" in rel.toLowerAscii:
        score += 20.0
      if kwList.len > 0:
        let lowPath = rel.toLowerAscii
        let lowSyms = syms.join(" ").toLowerAscii
        var kwBonus = 0.0
        for kw in kwList:
          if kw in lowPath or kw in lowSyms:
            kwBonus += 10.0
            if kwBonus >= 40.0:
              break
        score += kwBonus

    var entry = RepoMapEntry(
      path: rel,
      language: lang,
      symbols: syms,
      byteSize: item.byteSize,
      estTokens: 0,
      score: score
    )
    entry.estTokens = estimateEntryTokens(entry)
    scored.add(entry)

  scored.sort(proc(a, b: RepoMapEntry): int =
    if a.score > b.score: return -1
    if a.score < b.score: return 1
    cmp(a.path, b.path)
  )

  var omittedAny = false
  for entry in scored:
    if result.usedTokens + entry.estTokens <= result.budgetTokens:
      result.entries.add(entry)
      result.usedTokens += entry.estTokens
    else:
      omittedAny = true

  result.truncated = omittedAny or sawOversized
  validateRepoMap(result)

proc renderRepoMapPrompt*(m: RepoMap; maxBytes = 8_000): string =
  if m.entries.len == 0:
    return "(repo_map vide)"
  var lines: seq[string] = @[
    "RepoMap (root=" & $m.rootRef & ", tokens=" & $m.usedTokens & "/" & $m.budgetTokens &
      (if m.truncated: ", truncated=true" else: "") & "):"
  ]
  var totalLen = lines[0].len
  for e in m.entries:
    var line = "- " & e.path & " [" & e.language & ", " & $e.byteSize & "B]"
    if e.symbols.len > 0:
      let maxPreview = min(e.symbols.len, 8)
      line.add(" :: " & e.symbols[0 ..< maxPreview].join("; "))
      if e.symbols.len > maxPreview:
        line.add(" (+more)")
    if maxBytes > 0 and totalLen + line.len + 1 > maxBytes:
      lines.add("... (repo_map budget reached)")
      break
    lines.add(line)
    totalLen += line.len + 1
  lines.join("\n")
