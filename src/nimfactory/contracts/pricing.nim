## Pure .keys content parsing, secret redaction, and integer micro-USD pricing.
## Pure contract module (std/* only — zero os, nimagent, nimgraph, SQLite, or HTTP).

import std/[strutils, tables, algorithm]

const
  MicroUsdPerUsd* = 1_000_000'i64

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

proc parseKeysContent*(raw: string): Table[string, string] =
  ## Parse KEY=VALUE lines (with optional `export `, quotes, `#` comments) and
  ## raw API key tokens (`AIza...`, `sk-ant-...`, `sk-...`) into an in-memory map.
  result = initTable[string, string]()
  let cleaned =
    if raw.startsWith("\xEF\xBB\xBF"): raw[3 .. ^1]
    else: raw
  for line in cleaned.splitLines():
    var stripped = stripInlineComment(line).strip()
    if stripped.len == 0:
      continue
    if stripped.startsWith("export") and stripped.len > "export".len and
       stripped["export".len] in {' ', '\t'}:
      stripped = stripped["export".len .. ^1].strip()
      if stripped.len == 0:
        continue
    let eqPos = stripped.find('=')
    if eqPos > 0:
      let varName = stripped[0 ..< eqPos].strip()
      let val = stripOuterQuotes(stripped[eqPos + 1 .. ^1].strip()).strip()
      if val.len == 0:
        continue
      case varName
      of "GEMINI_API_KEY":
        result["GEMINI_API_KEY"] = val
      of "GOOGLE_API_KEY":
        if not result.hasKey("GEMINI_API_KEY"):
          result["GEMINI_API_KEY"] = val
      of "OPENAI_API_KEY":
        result["OPENAI_API_KEY"] = val
      of "ANTHROPIC_API_KEY":
        result["ANTHROPIC_API_KEY"] = val
      else:
        discard
    else:
      let tok = stripOuterQuotes(stripped).strip()
      if (tok.startsWith("AIza") or tok.startsWith("AQ.")) and tok.len >= 16:
        if not result.hasKey("GEMINI_API_KEY"):
          result["GEMINI_API_KEY"] = tok
      elif tok.startsWith("sk-ant-") and tok.len >= 16:
        if not result.hasKey("ANTHROPIC_API_KEY"):
          result["ANTHROPIC_API_KEY"] = tok
      elif tok.startsWith("sk-") and tok.len >= 16:
        if not result.hasKey("OPENAI_API_KEY"):
          result["OPENAI_API_KEY"] = tok

proc isTokenChar(ch: char): bool {.inline.} =
  ch in {'A'..'Z', 'a'..'z', '0'..'9', '_', '-'}

proc redactPrefixedTokens(text, prefix: string; minTailLen: int): string =
  result = ""
  var i = 0
  while i < text.len:
    if i + prefix.len <= text.len and text[i ..< i + prefix.len] == prefix:
      var j = i + prefix.len
      while j < text.len and isTokenChar(text[j]):
        inc j
      if j - (i + prefix.len) >= minTailLen:
        result.add("[REDACTED]")
        i = j
        continue
    result.add(text[i])
    inc i

proc redactEnvAssignments(text: string): string =
  const keys = ["GEMINI_API_KEY", "GOOGLE_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY"]
  result = text
  for k in keys:
    var outText = ""
    var i = 0
    while i < result.len:
      if i + k.len < result.len and result[i ..< i + k.len] == k:
        let boundaryOk = (i == 0 or not isTokenChar(result[i - 1]))
        if boundaryOk:
          var j = i + k.len
          while j < result.len and result[j] in {' ', '\t'}:
            inc j
          if j < result.len and result[j] == '=':
            inc j
            while j < result.len and result[j] in {' ', '\t'}:
              inc j
            if j < result.len and result[j] in {'"', '\''}:
              let q = result[j]
              inc j
              while j < result.len and result[j] != q and result[j] notin {'\r', '\n'}:
                inc j
              if j < result.len and result[j] == q:
                inc j
            else:
              while j < result.len and result[j] notin {' ', '\t', '\r', '\n', ',', ';', ')'}:
                inc j
            outText.add(k & "=[REDACTED]")
            i = j
            continue
      outText.add(result[i])
      inc i
    result = outText

proc startsWithIgnoreCaseAt(text: string; pos: int; target: string): bool =
  if pos + target.len > text.len:
    return false
  for k in 0 ..< target.len:
    if toLowerAscii(text[pos + k]) != toLowerAscii(target[k]):
      return false
  true

proc redactHeaderValue(text, headerName: string): string =
  result = ""
  var i = 0
  while i < text.len:
    if startsWithIgnoreCaseAt(text, i, headerName):
      let boundaryOk = (i == 0 or text[i - 1] in {' ', '\t', '\r', '\n', ',', ';', '{', '[', '(', '"', '\''})
      if boundaryOk:
        var j = i + headerName.len
        var keyQuote = '\0'
        if j < text.len and text[j] in {'"', '\''} and i > 0 and text[i - 1] == text[j]:
          keyQuote = text[j]
          inc j
        while j < text.len and text[j] in {' ', '\t'}:
          inc j
        if j < text.len and text[j] == ':':
          inc j
          while j < text.len and text[j] in {' ', '\t'}:
            inc j
          if j < text.len and text[j] in {'"', '\''}:
            let valQuote = text[j]
            inc j
            while j < text.len and text[j] != valQuote and text[j] notin {'\r', '\n'}:
              if text[j] == '\\' and j + 1 < text.len:
                j += 2
              else:
                inc j
            if j < text.len and text[j] == valQuote:
              inc j
            if keyQuote != '\0':
              result.add(headerName & keyQuote & ": " & valQuote & "[REDACTED]" & valQuote)
            else:
              result.add(headerName & ": " & valQuote & "[REDACTED]" & valQuote)
          else:
            while j < text.len and text[j] notin {' ', '\t', '\r', '\n', ',', ';', '"', '\'', '}', ']', ')'}:
              inc j
            if keyQuote != '\0':
              result.add(headerName & keyQuote & ": [REDACTED]")
            else:
              result.add(headerName & ": [REDACTED]")
          i = j
          continue
    result.add(text[i])
    inc i

proc redactBearer(text: string): string =
  result = ""
  var i = 0
  while i < text.len:
    if startsWithIgnoreCaseAt(text, i, "Bearer"):
      let boundaryOk = (i == 0 or text[i - 1] in {' ', '\t', ':', '"', '\''})
      var j = i + "Bearer".len
      if boundaryOk and j < text.len and text[j] in {' ', '\t'}:
        while j < text.len and text[j] in {' ', '\t'}:
          inc j
        var k = j
        while k < text.len and text[k] notin {' ', '\t', '\r', '\n', ',', ';', '"', '\'', '}'}:
          inc k
        if k > j:
          result.add("Bearer [REDACTED]")
          i = k
          continue
    result.add(text[i])
    inc i

proc redactSecrets*(text: string; extraSecrets: openArray[string] = []): string =
  ## Strip explicit secret strings and common API key / auth header patterns.
  if text.len == 0:
    return ""
  var sortedExtras: seq[string] = @[]
  for raw in extraSecrets:
    let s = raw.strip()
    if s.len >= 4 and s notin sortedExtras:
      sortedExtras.add(s)
  sortedExtras.sort(proc(a, b: string): int = cmp(b.len, a.len))

  result = text
  for sec in sortedExtras:
    result = result.replace(sec, "[REDACTED]")
  result = redactPrefixedTokens(result, "AIza", 10)
  result = redactPrefixedTokens(result, "AQ.", 12)
  result = redactPrefixedTokens(result, "sk-", 10)
  result = redactEnvAssignments(result)
  result = redactHeaderValue(result, "x-goog-api-key")
  result = redactHeaderValue(result, "x-api-key")
  result = redactBearer(result)

proc defaultGeminiBaseUrlForKey*(apiKey: string): string =
  discard apiKey
  "https://generativelanguage.googleapis.com/v1beta"

proc normalizeModelName(model: string): string =
  result = model.strip().toLowerAscii()
  if result.startsWith("models/"):
    result = result["models/".len .. ^1]

proc lookupModelRatesMicroUsdPerMillion(
    provider, model: string; promptTokens: int): tuple[
    known: bool; inRate: int64; outRate: int64; cacheRate: int64] =
  let p = provider.strip().toLowerAscii()
  let m = normalizeModelName(model)

  # Gemini models
  if m.startsWith("gemini-3.8-flash"):
    return (true, 750_000'i64, 3_750_000'i64, 75_000'i64)
  if m.startsWith("gemini-3-flash"):
    return (true, 500_000'i64, 3_000_000'i64, 50_000'i64)
  if m.startsWith("gemini-2.5-flash-lite"):
    return (true, 100_000'i64, 400_000'i64, 10_000'i64)
  if m.startsWith("gemini-2.5-flash"):
    return (true, 300_000'i64, 2_500_000'i64, 30_000'i64)
  if m.startsWith("gemini-2.5-pro"):
    if promptTokens > 200_000:
      return (true, 2_500_000'i64, 15_000_000'i64, 250_000'i64)
    return (true, 1_250_000'i64, 10_000_000'i64, 125_000'i64)
  if m.startsWith("gemini-2.0-flash-lite"):
    return (true, 75_000'i64, 300_000'i64, 18_750'i64)
  if m.startsWith("gemini-2.0-flash"):
    return (true, 100_000'i64, 400_000'i64, 25_000'i64)
  if m.startsWith("gemini-1.5-flash"):
    return (true, 75_000'i64, 300_000'i64, 18_750'i64)
  if m.startsWith("gemini-1.5-pro"):
    return (true, 1_250_000'i64, 5_000_000'i64, 312_500'i64)

  # OpenAI models
  if m.startsWith("gpt-4o-mini"):
    return (true, 150_000'i64, 600_000'i64, 75_000'i64)
  if m == "gpt-4o" or m.startsWith("gpt-4o-"):
    return (true, 2_500_000'i64, 10_000_000'i64, 1_250_000'i64)
  if m.startsWith("gpt-4.1-mini"):
    return (true, 400_000'i64, 1_600_000'i64, 100_000'i64)
  if m.startsWith("gpt-4.1-nano"):
    return (true, 100_000'i64, 400_000'i64, 25_000'i64)
  if m == "gpt-4.1" or m.startsWith("gpt-4.1-"):
    return (true, 2_000_000'i64, 8_000_000'i64, 500_000'i64)

  # Anthropic models
  if m.startsWith("claude-3-5-haiku"):
    return (true, 800_000'i64, 4_000_000'i64, 80_000'i64)
  if m.startsWith("claude-3-5-sonnet") or m.startsWith("claude-3-7-sonnet") or
     m.startsWith("claude-sonnet-4"):
    return (true, 3_000_000'i64, 15_000_000'i64, 300_000'i64)
  if m.startsWith("claude-opus-4"):
    return (true, 15_000_000'i64, 75_000_000'i64, 1_500_000'i64)

  discard p
  (false, 0'i64, 0'i64, 0'i64)

proc estimateCostMicroUsd*(
    provider, model: string;
    promptTokens, completionTokens: int;
    cachedTokens: int = 0
): tuple[known: bool; microUsd: int64; accountingKind: string] =
  ## Integer micro-USD cost estimation using ceiling division per 1M tokens.
  ## Local providers report 0; unlisted models return known=false, "unknown".
  let p = provider.strip().toLowerAscii()
  if p in ["ollama", "lmstudio", "llamacpp"]:
    return (true, 0'i64, "reported")

  let pt = max(0, promptTokens)
  let ct = max(0, completionTokens)
  let cached = min(pt, max(0, cachedTokens))
  let rates = lookupModelRatesMicroUsdPerMillion(p, model, pt)
  if not rates.known:
    return (false, 0'i64, "unknown")

  let nonCachedPrompt = int64(pt - cached)
  let raw = nonCachedPrompt * rates.inRate +
            int64(cached) * rates.cacheRate +
            int64(ct) * rates.outRate
  let microUsd =
    if raw == 0'i64: 0'i64
    else: (raw + 999_999'i64) div 1_000_000'i64
  (true, microUsd, "estimated")
