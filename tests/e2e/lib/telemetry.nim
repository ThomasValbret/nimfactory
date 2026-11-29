## Telemetry timing, integer micro-USD parsing, NDJSON extraction, and reporting.

import std/[json, math, monotimes, options, os, sets, strutils, times]
import ./types

type
  Stopwatch* = object
    started: bool
    stopped: bool
    startTime: MonoTime
    stopTime: MonoTime

proc initStopwatch*(): Stopwatch =
  Stopwatch(started: false, stopped: false)

proc start*(sw: var Stopwatch) =
  sw.startTime = getMonoTime()
  sw.started = true
  sw.stopped = false

proc elapsedMs*(sw: Stopwatch): int64 =
  if not sw.started:
    return 0'i64
  let endTime = if sw.stopped: sw.stopTime else: getMonoTime()
  let diffMs = inMilliseconds(endTime - sw.startTime)
  if diffMs < 0'i64: 0'i64 else: diffMs

proc stop*(sw: var Stopwatch): int64 =
  if not sw.started:
    raise newException(ValueError, "Stopwatch was not started")
  sw.stopTime = getMonoTime()
  sw.stopped = true
  sw.elapsedMs()

proc parseMicroUsd*(val: int64): int64 =
  if val < 0'i64:
    raise newException(ValueError, "Negative micro-USD is invalid: " & $val)
  val

proc parseMicroUsd*(val: int): int64 =
  parseMicroUsd(int64(val))

proc parseMicroUsd*(val: string): int64 =
  let s = val.strip()
  if not isDigitsOnly(s):
    raise newException(ValueError, "Invalid micro-USD integer string: " & val)
  try:
    result = parseBiggestInt(s)
  except ValueError:
    raise newException(ValueError, "Micro-USD integer out of int64 range: " & val)
  if result < 0'i64:
    raise newException(ValueError, "Negative micro-USD is invalid: " & val)

proc parseMicroUsd*(val: JsonNode): int64 =
  if val.isNil:
    raise newException(ValueError, "Unsupported micro-USD type: nil")
  case val.kind
  of JInt:
    return parseMicroUsd(val.getBiggestInt())
  of JString:
    return parseMicroUsd(val.getStr())
  of JBool:
    raise newException(ValueError, "Boolean is not valid micro-USD")
  of JFloat:
    raise newException(ValueError, "Float is not valid micro-USD")
  else:
    raise newException(ValueError, "Unsupported micro-USD JSON kind: " & $val.kind)

proc toNonnegInt(val: JsonNode): int64 =
  if val.isNil:
    return 0'i64
  case val.kind
  of JInt:
    let v = val.getBiggestInt()
    if v >= 0'i64: v else: 0'i64
  of JString:
    let s = val.getStr().strip()
    if isDigitsOnly(s):
      try:
        let v = parseBiggestInt(s)
        if v >= 0'i64: v else: 0'i64
      except ValueError:
        0'i64
    else:
      0'i64
  else:
    0'i64

proc mergeKind(current, incoming: string): string =
  proc rank(k: string): int =
    case k
    of "unknown": 3
    of "estimated": 2
    of "reported": 1
    else: 0
  if rank(incoming) > rank(current): incoming else: current

proc parseMicroUsdOrUnknown(rawVal: JsonNode): tuple[val: Option[int64], kind: string] =
  if not rawVal.isNil and rawVal.kind == JString:
    let lower = rawVal.getStr().strip().toLowerAscii()
    if lower in ["unknown", "none"]:
      return (none(int64), "unknown")
  try:
    return (some(parseMicroUsd(rawVal)), "reported")
  except ValueError:
    return (none(int64), "unknown")

proc convertEstimatedUsdToMicro(rawEst: JsonNode): tuple[val: Option[int64], errKind: string] =
  if rawEst.isNil or rawEst.kind notin {JInt, JFloat}:
    return (none(int64), "non-numeric")
  var est: float64
  if rawEst.kind == JInt:
    est = float64(rawEst.getBiggestInt())
  else:
    est = rawEst.getFloat()
  let cls = classify(est)
  if cls in {fcNan, fcInf, fcNegInf} or est < 0.0:
    return (none(int64), "invalid")
  let scaled = est * 1_000_000.0
  let sCls = classify(scaled)
  if sCls in {fcNan, fcInf, fcNegInf} or scaled > float64(high(int64) - 1024):
    return (none(int64), "overflow")
  let rounded = int64(math.round(scaled))
  if rounded < 0'i64:
    return (none(int64), "overflow")
  (some(rounded), "")

proc getFieldCase(obj: JsonNode; key: string): JsonNode =
  if obj.isNil or obj.kind != JObject or not obj.hasKey(key):
    return nil
  obj[key]

proc addUniqueNote(notes: var seq[string]; seen: var HashSet[string]; note: string) =
  if note.len > 0 and note notin seen:
    seen.incl(note)
    notes.add(note)

proc verifyUsageByRoleTotal*(
    roleUsage: JsonNode;
): tuple[ok: bool, present: bool, mismatches: seq[string]] =
  if roleUsage.isNil or roleUsage.kind != JObject or not roleUsage.hasKey("_total"):
    return (true, false, @[])
  let tot = roleUsage["_total"]
  if tot.isNil or tot.kind != JObject:
    return (false, true, @["_total is not a JSON object"])

  var roleCount = 0
  var sumCalls = 0'i64
  var sumPrompt = 0'i64
  var sumCompletion = 0'i64
  var sumCached = 0'i64
  var sumReasoning = 0'i64
  var sumRoleTotals = 0'i64
  var sumCostMicro = 0'i64
  var sumKind = "none"
  var hasUnknownCost = false
  var usedLegacyFloat = false
  var usedIntegerMicro = false

  for roleName, entry in roleUsage.pairs:
    if roleName == "_total":
      continue
    if entry.isNil or entry.kind != JObject:
      continue
    inc roleCount

    let callsNode = getFieldCase(entry, "calls")
    if not callsNode.isNil and callsNode.kind != JNull:
      sumCalls += toNonnegInt(callsNode)

    let pNode = if entry.hasKey("prompt_tokens"): entry["prompt_tokens"] else: getFieldCase(entry, "input_tokens")
    let cNode = if entry.hasKey("completion_tokens"): entry["completion_tokens"] else: getFieldCase(entry, "output_tokens")
    let rolePrompt = toNonnegInt(pNode)
    let roleCompletion = toNonnegInt(cNode)
    sumPrompt += rolePrompt
    sumCompletion += roleCompletion
    sumCached += toNonnegInt(getFieldCase(entry, "cached_tokens"))
    sumReasoning += toNonnegInt(getFieldCase(entry, "reasoning_tokens"))
    let tNode = getFieldCase(entry, "total_tokens")
    if not tNode.isNil and tNode.kind != JNull:
      sumRoleTotals += toNonnegInt(tNode)
    else:
      sumRoleTotals += rolePrompt + roleCompletion

    let roleKindNode = getFieldCase(entry, "accounting_kind")
    if not roleKindNode.isNil and roleKindNode.kind == JString:
      let rk = roleKindNode.getStr()
      if rk in AllowedAccountingKinds:
        sumKind = mergeKind(sumKind, rk)

    let roleMicro =
      if entry.hasKey("cost_microusd"): entry["cost_microusd"]
      elif entry.hasKey("cost_micro_usd"): entry["cost_micro_usd"]
      else: nil
    if not roleMicro.isNil and roleMicro.kind != JNull:
      usedIntegerMicro = true
      let parsed = parseMicroUsdOrUnknown(roleMicro)
      if parsed.val.isSome:
        sumCostMicro += parsed.val.get()
      else:
        hasUnknownCost = true
      sumKind = mergeKind(sumKind, parsed.kind)
    elif entry.hasKey("estimated_usd") and entry["estimated_usd"].kind != JNull:
      usedLegacyFloat = true
      let conv = convertEstimatedUsdToMicro(entry["estimated_usd"])
      if conv.val.isSome:
        sumCostMicro += conv.val.get()
        sumKind = mergeKind(sumKind, "estimated")
      else:
        hasUnknownCost = true
        sumKind = mergeKind(sumKind, "unknown")

  var mismatches: seq[string] = @[]

  proc checkIntField(fieldName: string; expected: int64) =
    let node = getFieldCase(tot, fieldName)
    if node.isNil or node.kind == JNull:
      return
    var okVal = false
    var actual = 0'i64
    case node.kind
    of JInt:
      actual = node.getBiggestInt()
      okVal = actual >= 0'i64
    of JString:
      let s = node.getStr().strip()
      if isDigitsOnly(s):
        try:
          actual = parseBiggestInt(s)
          okVal = actual >= 0'i64
        except ValueError:
          okVal = false
    else:
      okVal = false
    if not okVal:
      mismatches.add(fieldName & "=" & $node & " invalid (expected " & $expected & ")")
    elif actual != expected:
      mismatches.add(fieldName & "=" & $actual & " != roles=" & $expected)

  checkIntField("calls", sumCalls)
  if tot.hasKey("prompt_tokens") and tot["prompt_tokens"].kind != JNull:
    checkIntField("prompt_tokens", sumPrompt)
  elif tot.hasKey("input_tokens") and tot["input_tokens"].kind != JNull:
    checkIntField("input_tokens", sumPrompt)

  if tot.hasKey("completion_tokens") and tot["completion_tokens"].kind != JNull:
    checkIntField("completion_tokens", sumCompletion)
  elif tot.hasKey("output_tokens") and tot["output_tokens"].kind != JNull:
    checkIntField("output_tokens", sumCompletion)

  checkIntField("cached_tokens", sumCached)
  checkIntField("reasoning_tokens", sumReasoning)
  checkIntField("total_tokens", max(sumRoleTotals, sumPrompt + sumCompletion))

  let totMicro =
    if tot.hasKey("cost_microusd"): tot["cost_microusd"]
    elif tot.hasKey("cost_micro_usd"): tot["cost_micro_usd"]
    else: nil
  if not totMicro.isNil and totMicro.kind != JNull:
    let parsedTot = parseMicroUsdOrUnknown(totMicro)
    if hasUnknownCost or sumKind == "unknown":
      if parsedTot.kind != "unknown":
        mismatches.add("cost_microusd=" & $totMicro & " != unknown")
    else:
      if parsedTot.val.isNone or parsedTot.val.get() != sumCostMicro:
        mismatches.add("cost_microusd=" & $totMicro & " != roles=" & $sumCostMicro)
  elif tot.hasKey("estimated_usd") and tot["estimated_usd"].kind != JNull:
    let convTot = convertEstimatedUsdToMicro(tot["estimated_usd"])
    if convTot.val.isNone:
      if not hasUnknownCost:
        mismatches.add("estimated_usd invalid: " & convTot.errKind)
    else:
      let tol = if usedLegacyFloat and not usedIntegerMicro: max(1'i64, int64(roleCount)) else: 0'i64
      if abs(convTot.val.get() - sumCostMicro) > tol:
        mismatches.add("estimated_usd_micro=" & $convTot.val.get() & " != roles=" & $sumCostMicro)

  let totKindNode = getFieldCase(tot, "accounting_kind")
  if not totKindNode.isNil and totKindNode.kind == JString:
    let totKind = totKindNode.getStr("")
    if sumKind != "none" and totKind != sumKind:
      mismatches.add("accounting_kind=" & totKind & " != roles=" & sumKind)

  (mismatches.len == 0, true, mismatches)

proc extractTelemetryFromNdjson*(
    events: openArray[JsonNode];
    wallClockMs: int64 = 0;
): TelemetryRecord =
  var promptTokens = 0'i64
  var completionTokens = 0'i64
  var cachedTokens = 0'i64
  var reasoningTokens = 0'i64
  var explicitTotal = 0'i64
  var costMicro = 0'i64
  var kind = "none"
  var notesList: seq[string] = @[]
  var seenNotes = initHashSet[string]()

  for ev in events:
    if ev.isNil or ev.kind != JObject:
      continue

    let evKindNode = getFieldCase(ev, "accounting_kind")
    if not evKindNode.isNil and evKindNode.kind == JString:
      let evKind = evKindNode.getStr()
      if evKind in AllowedAccountingKinds:
        kind = mergeKind(kind, evKind)

    let costBlock = getFieldCase(ev, "cost")
    if not costBlock.isNil and costBlock.kind == JObject:
      let costKindNode = getFieldCase(costBlock, "accounting_kind")
      if not costKindNode.isNil and costKindNode.kind == JString:
        let ck = costKindNode.getStr()
        if ck in AllowedAccountingKinds:
          kind = mergeKind(kind, ck)

    let statusNode = getFieldCase(ev, "status")
    let verdictNode = getFieldCase(ev, "verdict")
    let statusVal = if not statusNode.isNil and statusNode.kind == JString: statusNode.getStr().toLowerAscii() else: ""
    let verdictVal = if not verdictNode.isNil and verdictNode.kind == JString: verdictNode.getStr().toLowerAscii() else: ""
    if statusVal == "unknown" or verdictVal == "unknown":
      kind = mergeKind(kind, "unknown")

    let roleUsage = getFieldCase(ev, "usage_by_role")
    var roleCount = 0
    var usedRoles = false
    if not roleUsage.isNil and roleUsage.kind == JObject and roleUsage.len > 0:
      for roleName, entry in roleUsage.pairs:
        if roleName == "_total":
          continue
        if entry.isNil or entry.kind != JObject:
          continue
        inc roleCount
        let roleKindNode = getFieldCase(entry, "accounting_kind")
        if not roleKindNode.isNil and roleKindNode.kind == JString:
          let rk = roleKindNode.getStr()
          if rk in AllowedAccountingKinds:
            kind = mergeKind(kind, rk)
        let pNode = if entry.hasKey("prompt_tokens"): entry["prompt_tokens"] else: getFieldCase(entry, "input_tokens")
        let cNode = if entry.hasKey("completion_tokens"): entry["completion_tokens"] else: getFieldCase(entry, "output_tokens")
        promptTokens += toNonnegInt(pNode)
        completionTokens += toNonnegInt(cNode)
        cachedTokens += toNonnegInt(getFieldCase(entry, "cached_tokens"))
        reasoningTokens += toNonnegInt(getFieldCase(entry, "reasoning_tokens"))
        explicitTotal += toNonnegInt(getFieldCase(entry, "total_tokens"))

        let roleMicro =
          if entry.hasKey("cost_microusd"): entry["cost_microusd"]
          elif entry.hasKey("cost_micro_usd"): entry["cost_micro_usd"]
          else: nil
        if not roleMicro.isNil and roleMicro.kind != JNull:
          let parsed = parseMicroUsdOrUnknown(roleMicro)
          if parsed.val.isSome:
            costMicro += parsed.val.get()
          kind = mergeKind(kind, parsed.kind)
        elif entry.hasKey("estimated_usd") and entry["estimated_usd"].kind != JNull:
          let conv = convertEstimatedUsdToMicro(entry["estimated_usd"])
          if conv.val.isSome:
            costMicro += conv.val.get()
            kind = mergeKind(kind, "estimated")
            addUniqueNote(notesList, seenNotes, "converted estimated_usd for role " & roleName)
          else:
            kind = mergeKind(kind, "unknown")
            addUniqueNote(notesList, seenNotes, conv.errKind & " estimated_usd for role " & roleName)
      usedRoles = (roleCount > 0)
      if roleCount > 0 and roleUsage.hasKey("_total"):
        let totCheck = verifyUsageByRoleTotal(roleUsage)
        if not totCheck.ok:
          addUniqueNote(notesList, seenNotes, "usage_by_role _total mismatch: " & totCheck.mismatches.join(", "))

    let rawUsage = getFieldCase(ev, "usage")
    let usageObj = if not rawUsage.isNil and rawUsage.kind == JObject: rawUsage else: ev
    if not usedRoles and not usageObj.isNil and usageObj.kind == JObject:
      let pNode = if usageObj.hasKey("prompt_tokens"): usageObj["prompt_tokens"] else: getFieldCase(usageObj, "input_tokens")
      let cNode = if usageObj.hasKey("completion_tokens"): usageObj["completion_tokens"] else: getFieldCase(usageObj, "output_tokens")
      promptTokens += toNonnegInt(pNode)
      completionTokens += toNonnegInt(cNode)
      cachedTokens += toNonnegInt(getFieldCase(usageObj, "cached_tokens"))
      reasoningTokens += toNonnegInt(getFieldCase(usageObj, "reasoning_tokens"))
      explicitTotal += toNonnegInt(getFieldCase(usageObj, "total_tokens"))

    if not usedRoles:
      let rawMicro =
        if ev.hasKey("cost_microusd"): ev["cost_microusd"]
        elif ev.hasKey("cost_micro_usd"): ev["cost_micro_usd"]
        elif ev.hasKey("provider_cost_microusd"): ev["provider_cost_microusd"]
        else: nil
      let hasTopLevelUsage =
        (not rawUsage.isNil and rawUsage.kind == JObject) or
        ev.hasKey("prompt_tokens") or ev.hasKey("input_tokens") or
        ev.hasKey("completion_tokens") or ev.hasKey("output_tokens") or
        ev.hasKey("total_tokens")
      let hasTopLevelCost =
        (not rawMicro.isNil and rawMicro.kind != JNull) or
        (not costBlock.isNil and costBlock.kind == JObject) or
        (ev.hasKey("estimated_usd") and ev["estimated_usd"].kind != JNull)

      if not rawMicro.isNil and rawMicro.kind != JNull:
        let parsed = parseMicroUsdOrUnknown(rawMicro)
        if parsed.val.isSome:
          costMicro += parsed.val.get()
        kind = mergeKind(kind, parsed.kind)
      else:
        var estUsd: JsonNode = nil
        var hasEstUsd = false
        if not costBlock.isNil and costBlock.kind == JObject:
          if costBlock.hasKey("cost_microusd") and costBlock["cost_microusd"].kind != JNull:
            let parsed = parseMicroUsdOrUnknown(costBlock["cost_microusd"])
            if parsed.val.isSome:
              costMicro += parsed.val.get()
            kind = mergeKind(kind, parsed.kind)
          elif costBlock.hasKey("cost_micro_usd") and costBlock["cost_micro_usd"].kind != JNull:
            let parsed = parseMicroUsdOrUnknown(costBlock["cost_micro_usd"])
            if parsed.val.isSome:
              costMicro += parsed.val.get()
            kind = mergeKind(kind, parsed.kind)
          elif costBlock.hasKey("estimated_usd") and costBlock["estimated_usd"].kind != JNull:
            estUsd = costBlock["estimated_usd"]
            hasEstUsd = true
        elif ev.hasKey("estimated_usd") and ev["estimated_usd"].kind != JNull:
          estUsd = ev["estimated_usd"]
          hasEstUsd = true

        if hasEstUsd:
          let conv = convertEstimatedUsdToMicro(estUsd)
          if conv.val.isSome:
            costMicro += conv.val.get()
            kind = mergeKind(kind, "estimated")
            addUniqueNote(notesList, seenNotes, "converted legacy float estimated_usd")
          else:
            kind = mergeKind(kind, "unknown")
            addUniqueNote(notesList, seenNotes, conv.errKind & " legacy estimated_usd")

      # Fallback: _total-only usage_by_role when top-level usage and/or cost is absent
      if roleCount == 0 and (not hasTopLevelUsage or not hasTopLevelCost) and
         not roleUsage.isNil and roleUsage.kind == JObject and roleUsage.hasKey("_total"):
        let totEntry = roleUsage["_total"]
        if not totEntry.isNil and totEntry.kind == JObject:
          if not hasTopLevelUsage:
            let pNode = if totEntry.hasKey("prompt_tokens"): totEntry["prompt_tokens"] else: getFieldCase(totEntry, "input_tokens")
            let cNode = if totEntry.hasKey("completion_tokens"): totEntry["completion_tokens"] else: getFieldCase(totEntry, "output_tokens")
            promptTokens += toNonnegInt(pNode)
            completionTokens += toNonnegInt(cNode)
            cachedTokens += toNonnegInt(getFieldCase(totEntry, "cached_tokens"))
            reasoningTokens += toNonnegInt(getFieldCase(totEntry, "reasoning_tokens"))
            explicitTotal += toNonnegInt(getFieldCase(totEntry, "total_tokens"))
          if not hasTopLevelCost:
            let totKindNode = getFieldCase(totEntry, "accounting_kind")
            if not totKindNode.isNil and totKindNode.kind == JString:
              let tk = totKindNode.getStr()
              if tk in AllowedAccountingKinds:
                kind = mergeKind(kind, tk)
            let totMicro =
              if totEntry.hasKey("cost_microusd"): totEntry["cost_microusd"]
              elif totEntry.hasKey("cost_micro_usd"): totEntry["cost_micro_usd"]
              else: nil
            if not totMicro.isNil and totMicro.kind != JNull:
              let parsed = parseMicroUsdOrUnknown(totMicro)
              if parsed.val.isSome:
                costMicro += parsed.val.get()
              kind = mergeKind(kind, parsed.kind)
            elif totEntry.hasKey("estimated_usd") and totEntry["estimated_usd"].kind != JNull:
              let conv = convertEstimatedUsdToMicro(totEntry["estimated_usd"])
              if conv.val.isSome:
                costMicro += conv.val.get()
                kind = mergeKind(kind, "estimated")
                addUniqueNote(notesList, seenNotes, "converted estimated_usd for role _total")
              else:
                kind = mergeKind(kind, "unknown")
                addUniqueNote(notesList, seenNotes, conv.errKind & " estimated_usd for role _total")

  let totalTokens = max(explicitTotal, promptTokens + completionTokens)
  initTelemetryRecord(
    wallClockMs = max(0'i64, wallClockMs),
    promptTokens = promptTokens,
    completionTokens = completionTokens,
    cachedTokens = cachedTokens,
    reasoningTokens = reasoningTokens,
    totalTokens = totalTokens,
    costMicroUsd = $costMicro,
    accountingKind = kind,
    notes = notesList.join("; "),
  )

proc aggregateTelemetry*(records: openArray[TelemetryRecord]): TelemetryRecord =
  var wallMs = 0'i64
  var prompt = 0'i64
  var completion = 0'i64
  var cached = 0'i64
  var reasoning = 0'i64
  var total = 0'i64
  var microUsd = 0'i64
  var kind = "none"
  var notes: seq[string] = @[]
  var seenNotes = initHashSet[string]()

  for rec in records:
    wallMs += max(0'i64, rec.wallClockMs)
    prompt += max(0'i64, rec.promptTokens)
    completion += max(0'i64, rec.completionTokens)
    cached += max(0'i64, rec.cachedTokens)
    reasoning += max(0'i64, rec.reasoningTokens)
    total += max(0'i64, rec.totalTokens)
    microUsd += parseMicroUsd(rec.costMicroUsd)
    kind = mergeKind(kind, rec.accountingKind)
    addUniqueNote(notes, seenNotes, rec.notes)

  initTelemetryRecord(
    wallClockMs = wallMs,
    promptTokens = prompt,
    completionTokens = completion,
    cachedTokens = cached,
    reasoningTokens = reasoning,
    totalTokens = max(total, prompt + completion),
    costMicroUsd = $microUsd,
    accountingKind = kind,
    notes = notes.join("; "),
  )

proc writeSummaryReport*(summary: SuiteSummary; outPath: string): string =
  let parent = parentDir(outPath)
  if parent.len > 0:
    createDir(parent)
  writeFile(outPath, toSortedJsonString(summary.toJson()))
  outPath
