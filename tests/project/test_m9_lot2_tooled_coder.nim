## M9 Lot 2 — tooled coder in projectStep (offline, simulated provider).
## Asserts the tooled path is invoked (even on failure) and structured BrokerRequest
## carries messages/tools rather than the Message-flatten bridge alone.

import std/[os, osproc, json, strutils, sequtils, tempfiles]
import nimagent
import nimfactory/contracts/[ports, ids, context]
import nimfactory/adapters/nimagent/[agent_builder, tooled_coder_runner]
import nimfactory/project/[pipeline, types, store, coder_step]
import nimfactory/runtime/journal/run_store

type
  ScriptedStructuredBroker = ref object of BrokerPort
    replies: seq[BrokerResponse]
    calls*: int
    sawMessages*: bool
    sawToolsSchema*: bool
    lastMessageCount*: int

  EditBroker = ref object of BrokerPort
    calls*: int
    sawMessages*: bool
    sawTools*: bool

proc toolCallReply(id, name, argsJson: string): BrokerResponse =
  BrokerResponse(
    ok: true, available: true, route: "api", model: "sim",
    providerKind: "openai", status: "ok",
    rawText: "",
    structured: true,
    finishReason: "tool_calls",
    toolCalls: @[BrokerToolCall(id: id, name: name, arguments: argsJson)],
    promptTokens: 20, completionTokens: 10, usageReported: true,
    costKnown: true, costMicroUsd: "5", accountingKind: "reported"
  )

proc textReply(text: string): BrokerResponse =
  BrokerResponse(
    ok: true, available: true, route: "api", model: "sim",
    providerKind: "openai", status: "ok",
    rawText: text, structured: true, finishReason: "stop",
    promptTokens: 25, completionTokens: 8, usageReported: true,
    costKnown: true, costMicroUsd: "4", accountingKind: "reported"
  )

method invoke*(b: ScriptedStructuredBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  if req.messages.len > 0:
    b.sawMessages = true
    b.lastMessageCount = req.messages.len
  if not req.toolsSchema.isNil and req.toolsSchema.kind == JArray and req.toolsSchema.len > 0:
    b.sawToolsSchema = true
  let idx = min(b.calls - 1, b.replies.high)
  b.replies[idx]

method invoke*(b: EditBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  if req.messages.len > 0: b.sawMessages = true
  if not req.toolsSchema.isNil: b.sawTools = true
  if b.calls == 1:
    return toolCallReply("r1", "workRead", """{"path":"note.txt"}""")
  if b.calls == 2:
    var revision = ""
    for m in req.messages:
      if m.role == "tool" and m.toolName == "workRead":
        try:
          revision = parseJson(m.content){"revision"}.getStr
        except CatchableError:
          discard
    doAssert revision.len > 0, "workRead must return revision for workEdit"
    let args = $(%*{
      "path": "note.txt",
      "expectedRevision": revision,
      "oldText": "alpha\n",
      "newText": "beta\n"
    })
    return toolCallReply("e1", "workEdit", args)
  textReply("edited note.txt")

proc git(root: string; args: varargs[string]) =
  var cmd = "git"
  for a in args:
    cmd.add(' ')
    cmd.add(quoteShell(a))
  let (outp, code) = execCmdEx(cmd, workingDir = root)
  doAssert code == 0, "git " & @args.join(" ") & " failed: " & outp

proc makeRepo(tag: string): string =
  result = getTempDir() / ("nf_m9l2_" & tag & "_" & $getCurrentProcessId())
  if dirExists(result): removeDir(result)
  createDir(result)
  writeFile(result / "note.txt", "alpha\n")
  git(result, "init")
  git(result, "config", "user.email", "test@example.com")
  git(result, "config", "user.name", "test")
  git(result, "add", "note.txt")
  git(result, "commit", "-m", "init")

proc openDoc(store: RunStore; projectId, cwd, objective: string): ProjectDoc =
  var doc = newProjectDoc(projectId, cwd, objective)
  doc.currentPlanVersion = 1
  doc.mandates = %*{
    "mandate_v1": {
      "goal": objective,
      "constraints": [],
      "exclusions": [],
      "files_likely": ["note.txt"],
      "execution_mode": "tooled"
    }
  }
  doc.steps = @[ProjectStep(
    id: "step-1",
    title: "edit note",
    status: ssPending,
    mandateKey: "mandate_v1",
    assignedRole: "coder",
    criteria: @["file_exists:note.txt"]
  )]
  saveProject(store, doc)
  doc

block structuredBrokerCarriesMessages:
  var execCount = 0
  let broker = ScriptedStructuredBroker(replies: @[
    toolCallReply("c1", "write_note",
      """{"command_id":"cmd-1","note":"beta"}"""),
    textReply("done")
  ])
  let builder = newNimagentAgentBuilder(broker = broker)
  builder.registerTool(Tool(
    name: "write_note",
    description: "write",
    schema: %*{"type": "object", "properties": {
      "command_id": {"type": "string"}, "note": {"type": "string"}},
      "required": ["command_id", "note"]},
    securityLevel: secAlways,
    permissions: defaultWritePermissions(),
    action: proc(args: JsonNode): Future[string] {.async.} =
      inc execCount
      return "ok"
  ))
  let host = HostServices(
    confirm: proc(req: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(approved: true, commandId: req.commandId, reason: "ok")
  )
  let spec = AgentSpec(
    roleId: roleId("coder"),
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 256),
    tools: @[toolRef("write_note")],
    mandate: mandateRef("m1"),
    budgetScope: "default",
    limits: RunLimits(maxSteps: 4, maxTokens: 256, timeoutMs: 5000),
    context: PrepOrder(schema: PrepOrderSchema, stage: "step", purpose: "t",
                       maxInputTokens: 2048, outputReserveTokens: 256)
  )
  let handle = builder.buildAgent(spec, host)
  let res = handle.run(seedFromPrompt("write a note"))
  doAssert res.ok, res.error
  doAssert broker.calls >= 2
  doAssert broker.sawMessages, "structured messages required on BrokerRequest"
  doAssert broker.sawToolsSchema, "native toolsSchema required on BrokerRequest"
  doAssert execCount == 1
  echo "structured_broker_messages: ok"

block tooledCoderInvokedEvenOnFailure:
  let repo = makeRepo("fail")
  defer: removeDir(repo)
  let storePath = getTempDir() / ("nf_m9l2_store_fail_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
    elif dirExists(storePath): removeDir(storePath)

  discard openDoc(store, "p-fail", repo, "edit note.txt")

  let broker = ScriptedStructuredBroker(replies: @[
    BrokerResponse(
      ok: false, available: false, route: "api", model: "sim",
      providerKind: "openai", status: "unavailable", code: "provider_unavailable",
      message: "simulated outage",
      costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
      costNote: "unknown")
  ])
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = repo)
  var req = defaultProjectRequest()
  req.projectId = "p-fail"
  req.cwd = repo
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.worktree = getTempDir() / ("nf_m9l2_wt_fail_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)

  let report = projectStep(store, req)
  doAssert report.report{"execution_mode"}.getStr("") == "tooled" or
           report.report{"tooled_coder_invoked"}.getBool(false),
    "tooled path must be entered; report=" & $report.report
  echo "tooled_invoked_on_failure: ok verdict=" & report.verdict

block tooledCoderEditsPrivateCandidate:
  let repo = makeRepo("ok")
  defer: removeDir(repo)
  let storePath = getTempDir() / ("nf_m9l2_store_ok_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
    elif dirExists(storePath): removeDir(storePath)
  discard openDoc(store, "p-ok", repo, "replace alpha with beta in note.txt")

  let ebroker = EditBroker()
  let builder = newNimagentAgentBuilder(broker = ebroker, workspaceRoot = repo)
  var req = defaultProjectRequest()
  req.projectId = "p-ok"
  req.cwd = repo
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.worktree = getTempDir() / ("nf_m9l2_wt_ok_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)

  let report = projectStep(store, req)
  doAssert report.report{"execution_mode"}.getStr("") == "tooled",
    "expected tooled execution_mode, got " & $report.report
  doAssert report.report{"tooled_coder_invoked"}.getBool(false),
    "tooled_coder_invoked missing: " & $report.report
  doAssert ebroker.calls >= 2,
    "ReAct requires >=2 broker sends; got " & $ebroker.calls &
    " verdict=" & report.verdict & " msg=" & report.message &
    " refuse=" & report.apply.refuseCode & " report=" & $report.report
  doAssert ebroker.sawMessages
  doAssert ebroker.sawTools
  doAssert readFile(repo / "note.txt") == "alpha\n", "user checkout must be preserved"
  if report.apply.ok and report.apply.worktree.len > 0 and
     fileExists(report.apply.worktree / "note.txt"):
    doAssert readFile(report.apply.worktree / "note.txt") == "beta\n",
      "candidate should contain edit"
  echo "tooled_private_candidate: ok verdict=" & report.verdict &
       " changed=" & $report.apply.changedFiles

block jsonPatchComparatorStillDefault:
  doAssert not stepWantsTooledCoder(
    ProjectStep(id: "s", assignedRole: "implementer"),
    %*{"goal": "x"}, "json_patch")
  doAssert stepWantsTooledCoder(
    ProjectStep(id: "s", assignedRole: "coder"),
    %*{"goal": "x"}, "")
  doAssert stepWantsTooledCoder(
    ProjectStep(id: "s"),
    %*{"execution_mode": "tooled"}, "")
  echo "json_patch_comparator_default: ok"

echo "M9_LOT2_TOOLED_CODER_OK"
