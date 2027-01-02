## Process evidence v1. stdout/stderr are arbitrary bytes, never control data.
import std/[json, options, strutils]
export options

type
  Cause* = enum indeterminate, regular, signalled, expired, infrastructure
  Layer* = enum unobserved, direct, bubblewrap
  Observation* = object
    cause*: Cause
    layer*: Layer
    code*, rawStatus*, signal*, sandboxStatus*: Option[int]
    deadlineMs*, durationMs*: int64
    timedOut*, forced*, cleaned*: bool
    output*, errors*, detail*: string
    stdoutBytes*, stderrBytes*: Option[int]

const MaxCapture* = 256 * 1024

proc complete*(o: Observation): bool =
  o.cleaned and o.stdoutBytes == some(o.output.len) and o.stderrBytes == some(o.errors.len)

proc accepts*(o: Observation; expected: int): bool =
  o.cause == regular and o.detail.len == 0 and not o.timedOut and not o.forced and o.complete and
    (if o.layer == bubblewrap: expected in 0..127 else: expected in 0..255) and
    o.layer != unobserved and o.code == some(expected) and o.rawStatus == some(expected shl 8) and
    (if o.layer == bubblewrap: o.sandboxStatus == o.code else: o.sandboxStatus.isNone) and o.signal.isNone and o.deadlineMs > 0

proc uncertain*(o: Observation): bool =
  o.cause in {infrastructure, indeterminate} or not o.cleaned

proc describe*(o: Observation): string =
  result = $o.layer & " " & $o.cause
  if o.code.isSome: result.add " exit=" & $o.code.get
  if o.signal.isSome: result.add " signal=" & $o.signal.get
  if not o.complete: result.add " collecte incomplète"
  if o.detail.len > 0: result.add " " & o.detail

proc stream(size: Option[int]; captured: int): JsonNode =
  if size.isNone: return newJNull()
  %*{"bytes":size.get, "captured":captured, "truncated":size.get > captured}

proc evidence*(o: Observation): JsonNode =
  %*{"version":1,"layer": $o.layer,"cause": $o.cause,"exit":o.code,"rawStatus":o.rawStatus,
     "signal":o.signal,"sandboxStatus":o.sandboxStatus,"deadlineMs":o.deadlineMs,
     "durationMs":o.durationMs,"expired":o.timedOut,"forced":o.forced,"cleaned":o.cleaned,
     "stdout":stream(o.stdoutBytes,o.output.len),"stderr":stream(o.stderrBytes,o.errors.len),
     "detail":o.detail}

proc provesExit*(j: JsonNode; layer: Layer; expected: int): bool =
  ## Decode fail-closed, including absent fields, nulls and conflicting statuses.
  if j == nil or j.kind != JObject or layer == unobserved or expected notin 0..125: return false
  for key in ["stdout","stderr"]:
    let s = j.getOrDefault(key)
    if s == nil or s.kind != JObject: return false
    let size = s.getOrDefault("bytes").getInt(-1)
    if size notin 0..MaxCapture or s.getOrDefault("captured") != %size or
        s.getOrDefault("truncated") != %false: return false
  j.getOrDefault("version") == %1 and j.getOrDefault("layer") == %($layer) and
    j.getOrDefault("cause") == %"regular" and j.getOrDefault("exit") == %expected and
    j.getOrDefault("rawStatus") == %(expected shl 8) and j.getOrDefault("signal") == newJNull() and
    j.getOrDefault("sandboxStatus") == (if layer == bubblewrap: %expected else: newJNull()) and
    j.getOrDefault("deadlineMs").getInt(-1) > 0 and j.getOrDefault("durationMs").getInt(-1) >= 0 and
    j.getOrDefault("expired") == %false and j.getOrDefault("forced") == %false and
    j.getOrDefault("cleaned") == %true and j.getOrDefault("detail") == %""

proc excerpt*(bytes: string; size: int): string =
  ## Keep JSON valid even for NULs, malformed UTF-8 and a split multi-byte character.
  for i in 0..<min(size,bytes.len):
    let c = bytes[i]
    if c in {' '..'~','\n','\t','\r'}: result.add c
    else: result.add "\\x" & toHex(ord(c),2)
