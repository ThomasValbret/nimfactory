## Private opt-in diagnostic destination, not a second RunStore or ledger.
## A broker intent is NOT a transport receipt. The SDK owns exchange capture.
import std/[os, strutils, json, tempfiles]
import nimagent/runtime/journal as sdkJournal
import nimagent/runtime/trace as sdkTrace
import nimagent/utils/http_compat as sdkHttp
import ../../contracts/[ports, ids]

const PrivateTraceEnv* = "NIMFACTORY_PRIVATE_TRACE_DIR"
var captureActive {.threadvar.}: bool

proc privateTraceDir*(prefix: string): string =
  let root = getEnv(PrivateTraceEnv).strip()
  if root.len == 0: return ""
  if not root.isAbsolute or not dirExists(root) or symlinkExists(root):
    raise newException(IOError, "private trace root must be an existing absolute non-symlink directory")
  when defined(posix):
    if getFilePermissions(root) != {fpUserRead, fpUserWrite, fpUserExec}:
      raise newException(IOError, "private trace root must have permissions 0700")
  # tempfiles creates a unique directory. Never use an identifier supplied by
  # a model as a filename; IDs remain data in JSON.
  result = createTempDir(prefix, "", root)
  when defined(posix):
    setFilePermissions(result, {fpUserRead, fpUserWrite, fpUserExec})

proc writePrivate*(path, body: string) =
  # Parent is an operator-owned, private, per-attempt directory.
  writeFile(path, body)
  when defined(posix):
    setFilePermissions(path, {fpUserRead, fpUserWrite})

proc scrubActiveKey(body, key: string): string =
  ## Preserve exact body unless the active credential was echoed in it.
  ## This is not a general data-loss-prevention filter.
  result = body
  if key.len > 0:
    result = result.replace(key, "[REDACTED]")
    let escaped = $(%key)
    if escaped.len > 2:
      result = result.replace(escaped[1 ..< escaped.high], "[REDACTED]")

proc brokerIntent(req: BrokerRequest; provider, model: string): JsonNode =
  var messages = newJArray()
  for m in req.messages:
    var calls = newJArray()
    for c in m.toolCalls:
      calls.add(%*{"id": c.id, "name": c.name, "arguments": c.arguments})
    messages.add(%*{"role": m.role, "content": m.content,
      "tool_call_id": m.toolCallId, "tool_name": m.toolName,
      "tool_calls": calls, "finish_reason": m.finishReason})
  %*{"schema": "nimfactory.private-broker-intent/1.0",
    "kind": "broker_intent_not_transport_receipt",
    "factory_attempt_id": req.attemptId, "budget_scope": req.budgetScope,
    "trace_agent_id": req.traceAgentId, "provider": provider, "model": model,
    "system_prompt": req.systemPrompt, "user_prompt": req.userPrompt,
    "messages": messages,
    "tools_schema": (if req.toolsSchema.isNil: newJNull() else: req.toolsSchema),
    "direct_composition": (if req.directComposition.isNil: newJNull() else: req.directComposition),
    "options": {"max_tokens": req.binding.maxTokens,
      "binding_temperature": req.binding.temperature,
      "temperature": req.options.temperature, "force_json": req.options.forceJson,
      "timeout_ms": req.options.timeoutMs, "max_retries": req.options.maxRetries}}

type
  PrivateBrokerCapture* = ref object
    folder*: string
    store: sdkJournal.ExchangeCaptureStore
    captured, failed, redacted: int

proc startPrivateBrokerCapture*(req: BrokerRequest; provider, model, apiKey: string): PrivateBrokerCapture =
  if getEnv(PrivateTraceEnv).strip().len == 0: return nil
  # The pinned SDK hook is thread-local, not request-local. Never silently
  # replace the hook during a reentrant synchronous broker invocation.
  if captureActive:
    raise newException(IOError, "nested private broker capture is unsupported")
  let folder = privateTraceDir("broker-")
  let cap = PrivateBrokerCapture(folder: folder)
  writePrivate(folder / "intent.json", scrubActiveKey($brokerIntent(req, provider, model), apiKey) & "\n")
  writePrivate(folder / "exchanges.jsonl", "")
  cap.store = sdkJournal.newExchangeCaptureStore(folder / "exchanges.jsonl")
  sdkHttp.setProviderExchangeCapture(proc(attemptId, requestBody, responseBody: string,
      httpCode: int, outcome: sdkHttp.ExchangeCaptureOutcome) =
    if outcome == sdkHttp.ecoNotSent: return
    try:
      let request = scrubActiveKey(requestBody, apiKey)
      let response = scrubActiveKey(responseBody, apiKey)
      if request != requestBody or response != responseBody: inc cap.redacted
      cap.store.recordExchangeCapture(req.attemptId, attemptId, request, response,
        httpCode, sessionId = req.traceAgentId,
        outcome = (if outcome == sdkHttp.ecoUnknown: "unknown" else: "sent"))
      inc cap.captured
    except CatchableError:
      # The SDK hook also swallows exceptions. Record the missing capture
      # explicitly rather than allowing a false claim of complete traces.
      inc cap.failed
  )
  captureActive = true
  result = cap

proc finishPrivateBrokerCapture*(cap: PrivateBrokerCapture; response: BrokerResponse) =
  if cap.isNil: return
  sdkHttp.clearProviderExchangeCapture()
  captureActive = false
  let status =
    if cap.failed > 0: "incomplete"
    elif cap.captured == 0: "no_transport_observed"
    else: "captured"
  try:
    writePrivate(cap.folder / "completion.json", $(%*{
      "schema": "nimfactory.private-broker-completion/1.0",
      "capture_status": status, "captured_exchanges": cap.captured,
      "capture_errors": cap.failed, "redacted_exchanges": cap.redacted,
      "broker_ok": response.ok, "broker_status": response.status,
      "broker_code": response.code, "provider": response.providerKind,
      "model": response.model, "cost_known": response.costKnown,
      "cost_microusd": response.costMicroUsd, "accounting_kind": response.accountingKind,
      "prompt_tokens": response.promptTokens, "completion_tokens": response.completionTokens,
      "cached_tokens": response.cachedTokens, "reasoning_tokens": response.reasoningTokens,
      "usage_reported": response.usageReported, "finish_reason": response.finishReason,
      "tool_call_count": response.toolCalls.len}) & "\n")
  except CatchableError:
    stderr.writeLine("NimFactory: private broker completion could not be written")
  if cap.failed > 0:
    stderr.writeLine("NimFactory: private exchange capture incomplete")

proc attachPrivateAgentJournal*(journal: sdkJournal.ExecutionJournal; spec: AgentSpec): string =
  let folder = privateTraceDir("agent-")
  if folder.len == 0: return ""
  if journal.isNil: raise newException(IOError, "native journal unavailable")
  writePrivate(folder / "agent.json", $(%*{
    "schema": "nimfactory.private-agent-trace/1.0",
    "trace_agent_id": lastPathPart(folder), "instance_id": spec.instanceId,
    "role": $spec.roleId, "profile_id": spec.profileId, "profile_version": spec.profileVersion,
    "mandate_ref": $spec.mandate, "budget_scope": spec.budgetScope}) & "\n")
  let path = folder / "journal.jsonl"
  writePrivate(path, "")
  journal.addSink(sdkTrace.newJsonlSink(path, mode = sdkJournal.jsmBestEffort,
    exportMode = sdkJournal.demFull))
  folder

proc finishPrivateAgentJournal*(folder: string; res: AgentResult) =
  if folder.len == 0: return
  try:
    if not res.contextReceipt.isNil:
      writePrivate(folder / "context.json", $res.contextReceipt & "\n")
    if not res.capabilityReceipt.isNil:
      writePrivate(folder / "capabilities.json", $res.capabilityReceipt & "\n")
    writePrivate(folder / "completion.json", $(%*{
      "schema": "nimfactory.private-agent-completion/1.0",
      "broker_invocations": res.brokerSends, "tool_invocations": res.toolInvocations,
      "ok": res.ok, "status": res.status, "stop_reason": res.stopReason,
      "cost_known": res.costKnown, "cost_microusd": res.costMicroUsd,
      "journal_sink": "sdk_demFull_best_effort"}) & "\n")
  except CatchableError:
    stderr.writeLine("NimFactory: private native journal completion could not be written")
