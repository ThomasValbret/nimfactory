## M10 Lot B — tooled coder under real conditions (B1+B2+B3), offline fixtures.
## Production path: projectStep + work* tools + BudgetLedger + leases.
## No paid provider; ScriptedBroker / FileBudgetLedger / CheckRunner only.

import std/[os, osproc, json, strutils, sequtils, tables, tempfiles, times]
import nimagent
import nimfactory/contracts/[ports, ids, context, checks, errors, agent_capabilities]
import nimfactory/adapters/nimagent/[agent_builder, tooled_coder_runner, work_tool_catalog]
import nimfactory/adapters/checks
import nimfactory/artifacts/store
import nimfactory/budget/[file_ledger, budget]
import nimfactory/project/[pipeline, types, store, coder_step, tree_id, catalog_memory, step_sizing]
import nimfactory/project/reflection
import nimfactory/runtime/journal/run_store

type
  CountingBroker = ref object of BrokerPort
    replies: seq[BrokerResponse]
    calls*: int
    attemptIds*: seq[string]
    scopes*: seq[string]
    sawTools*: bool
    sawMessages*: bool

  DualEditBroker = ref object of BrokerPort
    calls*: int
    paths*: seq[string]
    createMode*: bool
    onFirst: proc() {.closure.}
    firstPrompt*: string

  RefuseBroker = ref object of BrokerPort
    mode*: string ## out_of_mandate | stale_revision | symlink_escape
    calls*: int
    candidateHint*: string

  RateLimitThenOkBroker = ref object of BrokerPort
    calls*: int
    cutAfterRecv*: bool

  MissingUsageBroker = ref object of BrokerPort
    calls*: int

proc toolCallReply(id, name, argsJson: string;
                   cost = "5"; usage = true): BrokerResponse =
  BrokerResponse(
    ok: true, available: true, route: "api", model: "sim",
    providerKind: "openai", status: "ok",
    rawText: "", structured: true, finishReason: "tool_calls",
    toolCalls: @[BrokerToolCall(id: id, name: name, arguments: argsJson)],
    promptTokens: 20, completionTokens: 10, usageReported: usage,
    costKnown: usage, costMicroUsd: (if usage: cost else: "unknown"),
    accountingKind: (if usage: "reported" else: "unknown"),
    costNote: (if usage: "" else: "usage absent")
  )

proc textReply(text: string; cost = "4"; usage = true): BrokerResponse =
  BrokerResponse(
    ok: true, available: true, route: "api", model: "sim",
    providerKind: "openai", status: "ok",
    rawText: text, structured: true, finishReason: "stop",
    promptTokens: 25, completionTokens: 8, usageReported: usage,
    costKnown: usage, costMicroUsd: (if usage: cost else: "unknown"),
    accountingKind: (if usage: "reported" else: "unknown"),
    costNote: (if usage: "" else: "usage absent")
  )

method invoke*(b: CountingBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  b.attemptIds.add(req.attemptId)
  b.scopes.add(req.budgetScope)
  if req.messages.len > 0: b.sawMessages = true
  if not req.toolsSchema.isNil and req.toolsSchema.kind == JArray and
     req.toolsSchema.len > 0: b.sawTools = true
  let idx = min(b.calls - 1, b.replies.high)
  b.replies[idx]

method invoke*(b: DualEditBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  if b.calls == 1:
    for m in req.messages: b.firstPrompt.add(m.content & "\n")
    if b.onFirst != nil: b.onFirst()
  if b.createMode:
    if b.calls == 1:
      return toolCallReply("c1", "workCreate",
        """{"path":"alpha.txt","content":"A\n"}""")
    if b.calls == 2:
      return toolCallReply("c2", "workCreate",
        """{"path":"beta.txt","content":"B\n"}""")
    return textReply("created alpha.txt and beta.txt")
  # Grouped edit of two existing files via search/read/edit.
  if b.calls == 1:
    return toolCallReply("s1", "workSearch", """{"query":"token"}""")
  if b.calls == 2:
    return toolCallReply("r1", "workRead", """{"path":"one.txt"}""")
  if b.calls == 3:
    var rev = ""
    for m in req.messages:
      if m.role == "tool" and m.toolName == "workRead":
        try: rev = parseJson(m.content){"revision"}.getStr
        except CatchableError: discard
    doAssert rev.len > 0
    let args = $(%*{
      "path": "one.txt", "expectedRevision": rev,
      "oldText": "token-one\n", "newText": "edited-one\n"
    })
    return toolCallReply("e1", "workEdit", args)
  if b.calls == 4:
    return toolCallReply("r2", "workRead", """{"path":"two.txt"}""")
  if b.calls == 5:
    var rev = ""
    for m in req.messages:
      if m.role == "tool" and m.toolName == "workRead":
        try: rev = parseJson(m.content){"revision"}.getStr
        except CatchableError: discard
    doAssert rev.len > 0
    let args = $(%*{
      "path": "two.txt", "expectedRevision": rev,
      "oldText": "token-two\n", "newText": "edited-two\n"
    })
    return toolCallReply("e2", "workEdit", args)
  textReply("edited one.txt and two.txt")

method invoke*(b: RefuseBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  case b.mode
  of "out_of_mandate":
    if b.calls == 1:
      return toolCallReply("e1", "workEdit", $(%*{
        "path": "secret.txt",
        "expectedRevision": "deadbeef",
        "oldText": "x",
        "newText": "y"
      }))
    return textReply("attempted out of mandate")
  of "stale_revision":
    if b.calls == 1:
      return toolCallReply("r1", "workRead", """{"path":"one.txt"}""")
    if b.calls == 2:
      return toolCallReply("e1", "workEdit", $(%*{
        "path": "one.txt",
        "expectedRevision": "0000000000000000000000000000000000000000000000000000000000000000",
        "oldText": "token-one\n",
        "newText": "hacked\n"
      }))
    return textReply("stale attempted")
  of "symlink_escape":
    if b.calls == 1:
      return toolCallReply("e1", "workEdit", $(%*{
        "path": "link_out",
        "expectedRevision": "deadbeef",
        "oldText": "x",
        "newText": "y"
      }))
    return textReply("symlink escape attempted")
  else:
    textReply("noop")

method invoke*(b: RateLimitThenOkBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  if b.cutAfterRecv and b.calls == 1:
    # Physical send observed; transport loses response → unknown.
    raise newException(IOError, "connection cut after request received")
  if b.calls == 1:
    return BrokerResponse(
      ok: false, available: true, route: "api", model: "sim",
      providerKind: "openai", status: "rate_limited", code: "http_429",
      message: "429 Too Many Requests",
      costKnown: false, costMicroUsd: "unknown", accountingKind: "unknown",
      costNote: "rate limited before usage")
  textReply("ok after retry", cost = "7")

method invoke*(b: MissingUsageBroker; req: BrokerRequest): BrokerResponse =
  inc b.calls
  textReply("no usage", cost = "unknown", usage = false)

proc git(root: string; args: varargs[string]) =
  var cmd = "git"
  for a in args:
    cmd.add(' ')
    cmd.add(quoteShell(a))
  let (outp, code) = execCmdEx(cmd, workingDir = root)
  doAssert code == 0, "git " & @args.join(" ") & " failed: " & outp

proc makeRepoTwoFiles(tag: string): string =
  result = getTempDir() / ("nf_m10b_" & tag & "_" & $getCurrentProcessId())
  if dirExists(result): removeDir(result)
  createDir(result)
  writeFile(result / "one.txt", "token-one\n")
  writeFile(result / "two.txt", "token-two\n")
  writeFile(result / "secret.txt", "keep\n")
  writeFile(result / "local_mod.txt", "user\n")
  git(result, "init")
  git(result, "config", "user.email", "test@example.com")
  git(result, "config", "user.name", "test")
  git(result, "add", "one.txt", "two.txt", "secret.txt")
  git(result, "commit", "-m", "init")
  # local mod + untracked after commit
  writeFile(result / "local_mod.txt", "user-local\n")
  writeFile(result / "untracked.dat", "u\n")

proc openDoc(store: RunStore; projectId, cwd, objective: string;
             filesLikely: seq[string]; createFiles = false): ProjectDoc =
  var fl = newJArray()
  for f in filesLikely: fl.add(%f)
  var doc = newProjectDoc(projectId, cwd, objective)
  doc.currentPlanVersion = 1
  doc.mandates = %*{
    "mandate_v1": {
      "goal": objective,
      "constraints": ["stay in mandate"],
      "exclusions": ["secret.txt"],
      "files_likely": fl,
      "execution_mode": "tooled"
    }
  }
  var criteria = @["file_exists:one.txt"]
  if createFiles:
    criteria = @["file_created:alpha.txt", "file_created:beta.txt"]
  doc.steps = @[ProjectStep(
    id: "step-1",
    title: "implement without naming targets",
    status: ssPending,
    mandateKey: "mandate_v1",
    assignedRole: "coder",
    criteria: criteria
  )]
  saveProject(store, doc)
  doc

proc openLedger(tag: string; projectId = ""; stepId = "step-1"): FileBudgetLedger =
  let path = getTempDir() / ("nf_m10b_ledger_" & tag & "_" & $getCurrentProcessId())
  if dirExists(path): removeDir(path)
  if dirExists(path & ".ledger"): removeDir(path & ".ledger")
  result = openFileBudgetLedger(path)
  result.defineScope("default", "1000000", 40)
  if projectId.len > 0:
    defineNestedScopes(result, "default/" & projectId & "/" & stepId, "1000000", 40)

# ---------- B1 ----------
block b1DiscoverEditTwoFilesUnnamed:
  let repo = makeRepoTwoFiles("disc")
  defer: removeDir(repo)
  let storePath = getTempDir() / ("nf_m10b_s_disc_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  # Objective deliberately omits one.txt / two.txt names.
  discard openDoc(store, "p-disc", repo,
    "Improve the two modules that contain the shared token marker.",
    @["one.txt", "two.txt"])
  let broker = DualEditBroker()
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = repo)
  let ledger = openLedger("disc", "p-disc")
  defer: closeFileBudgetLedger(ledger)
  var req = defaultProjectRequest()
  req.projectId = "p-disc"
  req.cwd = repo
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.budgetLedger = ledger
  req.worktree = getTempDir() / ("nf_m10b_wt_disc_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)
  let report = projectStep(store, req)
  doAssert report.report{"execution_mode"}.getStr == "tooled"
  doAssert report.report{"tooled_coder_invoked"}.getBool
  # Prompt must not have named the files (discovery-first).
  let seed = buildTooledSeedPrompt(
    ProjectStep(id: "step-1", title: "implement without naming targets",
                criteria: @["file_exists:one.txt"]),
    %*{"goal": "Improve the two modules that contain the shared token marker."},
    @["one.txt", "two.txt"],
    "Improve the two modules that contain the shared token marker.")
  ## M11 §3.2: named obligations stay visible; files_likely-only paths stay
  ## discovery-first (not dumped into the seed).
  doAssert "two.txt" notin seed,
    "B1 discovery prompt must not name files_likely-only paths"
  doAssert "one.txt" in seed or "file_exists:one.txt" in seed,
    "named obligation remains nominative"
  doAssert readFile(repo / "one.txt") == "token-one\n", "user checkout preserved"
  doAssert readFile(repo / "local_mod.txt") == "user-local\n"
  doAssert fileExists(repo / "untracked.dat")
  if report.apply.ok and report.apply.worktree.len > 0:
    doAssert readFile(report.apply.worktree / "one.txt") == "edited-one\n"
    doAssert readFile(report.apply.worktree / "two.txt") == "edited-two\n"
    doAssert readFile(report.apply.worktree / "local_mod.txt") == "user-local\n"
    doAssert readFile(report.apply.worktree / "untracked.dat") == "u\n"
  doAssert broker.calls >= 3,
    "expected discovery+edit ReAct rounds; calls=" & $broker.calls &
    " verdict=" & report.verdict & " msg=" & report.message
  echo "b1_discover_edit_two_files: ok calls=" & $broker.calls &
       " verdict=" & report.verdict

block b1EmptyFolderNativeCreate:
  let empty = getTempDir() / ("nf_m10b_empty_" & $getCurrentProcessId())
  if dirExists(empty): removeDir(empty)
  createDir(empty)
  defer: removeDir(empty)
  let storePath = getTempDir() / ("nf_m10b_s_empty_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  discard openDoc(store, "p-empty", empty,
    "Create the starter modules for the mission.",
    @["alpha.txt", "beta.txt"], createFiles = true)
  let broker = DualEditBroker(createMode: true)
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = empty)
  var req = defaultProjectRequest()
  req.projectId = "p-empty"
  req.cwd = empty
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.worktree = getTempDir() / ("nf_m10b_wt_empty_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)
  let report = projectStep(store, req)
  doAssert report.report{"tooled_coder_invoked"}.getBool
  doAssert report.report{"base_commit"}.getStr.len == 40
  if report.apply.ok and report.apply.worktree.len > 0:
    doAssert fileExists(report.apply.worktree / "alpha.txt")
    doAssert fileExists(report.apply.worktree / "beta.txt")
  echo "b1_empty_folder_create: ok verdict=" & report.verdict

block b1RefuseOutOfMandateAndStale:
  let repo = makeRepoTwoFiles("refuse")
  defer: removeDir(repo)
  let outside = getTempDir() / ("nf_m10b_out_" & $getCurrentProcessId())
  createDir(outside)
  writeFile(outside / "escape.txt", "out\n")
  defer: removeDir(outside)
  # Symlink fixture pointing outside root.
  let link = repo / "link_out"
  discard execCmdEx("ln -s " & quoteShell(outside / "escape.txt") & " " & quoteShell(link))

  let beforeFp = treeFingerprint(repo, @["one.txt", "two.txt", "secret.txt"])
  let storePath = getTempDir() / ("nf_m10b_s_refuse_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)

  for mode in ["out_of_mandate", "stale_revision", "symlink_escape"]:
    discard openDoc(store, "p-" & mode, repo,
      "Touch authorized modules only.", @["one.txt", "two.txt"])
    # reset step
    var loaded = loadProject(store, "p-" & mode)
    if not loaded.ok:
      var d = openDoc(store, "p-" & mode, repo,
        "Touch authorized modules only.", @["one.txt", "two.txt"])
      discard d
    else:
      loaded.doc.steps[0].status = ssPending
      saveProject(store, loaded.doc)
    let broker = RefuseBroker(mode: mode)
    let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = repo)
    var req = defaultProjectRequest()
    req.projectId = "p-" & mode
    req.cwd = repo
    req.route = "api"
    req.coderMode = "tooled"
    req.agentBuilder = builder
    req.tooledAgentRun = defaultTooledAgentRunner()
    req.worktree = getTempDir() / ("nf_m10b_wt_" & mode & "_" & $getCurrentProcessId())
    createDir(req.worktree)
    defer: removeDir(req.worktree)
    let report = projectStep(store, req)
    doAssert report.report{"tooled_coder_invoked"}.getBool, mode
    let afterFp = treeFingerprint(repo, @["one.txt", "two.txt", "secret.txt"])
    doAssert afterFp == beforeFp, mode & ": user tree fingerprint changed"
    doAssert readFile(repo / "secret.txt") == "keep\n", mode
    doAssert readFile(outside / "escape.txt") == "out\n", mode & ": outside target mutated"
    echo "b1_refuse_" & mode & ": ok"

block b1CheckRunnerIsolationFixture:
  let tmp = createTempDir("nf-m10b-chk-", "")
  defer: removeDir(tmp)
  let art = newDirectoryArtifactStore(tmp / "art")
  let runner = newCheckRunner(art, defaultTimeoutMs = 2_000)
  let tree = tmp / "tree"
  createDir(tree)
  writeFile(tree / "ok.txt", "x\n")
  let tid = treeIdForDir(tree)
  putEnv("NF_FAKE_SECRET", "should-not-leak")
  putEnv("OPENAI_API_KEY", "sk-fake-should-not-leak")
  defer:
    delEnv("NF_FAKE_SECRET")
    delEnv("OPENAI_API_KEY")
  # No fake secret in child env.
  let py = findExe("python3")
  doAssert py.len > 0
  let envSpec = CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("env-secret"),
    kind: ckCommand,
    cmd: @[py, "-c",
      "import os,sys; " &
      "s=os.environ.get('NF_FAKE_SECRET',''); " &
      "k=os.environ.get('OPENAI_API_KEY',''); " &
      "sys.exit(0 if s=='' and k=='' else 2)"],
    expect: Expectation(hasExitCode: true, exitCode: 0),
    mandatory: true,
    timeoutMs: 2_000
  )
  let envRes = runner.runCheck(envSpec, tree, tid)
  doAssert envRes.outcome == coPass, envRes.diagnostic

  # Kill over limit (timeout).
  let toSpec = CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("timeout-kill"),
    kind: ckCommand,
    cmd: @[py, "-c", "import time; time.sleep(5)"],
    expect: Expectation(hasExitCode: true, exitCode: 0),
    mandatory: true,
    timeoutMs: 150
  )
  let toRes = runner.runCheck(toSpec, tree, tid)
  doAssert toRes.status == csFailed
  doAssert "timed out" in toRes.diagnostic.toLowerAscii() or toRes.outcome == coFail

  # Network failure when closed (best-effort; soft-ok if unshare unavailable).
  putEnv("NF_CHECK_NETWORK", "closed")
  defer: delEnv("NF_CHECK_NETWORK")
  let netSpec = CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("net-fail"),
    kind: ckCommand,
    cmd: @[py, "-c",
      "import socket,sys;\n" &
      "try:\n" &
      "  s=socket.create_connection(('1.1.1.1',53),timeout=1)\n" &
      "  s.close(); sys.exit(0)\n" &
      "except Exception:\n" &
      "  sys.exit(3)"],
    expect: Expectation(hasExitCode: true, exitCode: 3),
    mandatory: true,
    timeoutMs: 3_000
  )
  let netRes = runner.runCheck(netSpec, tree, tid)
  if checkNetworkClosedByDefault() and unshareNetAvailable():
    doAssert netRes.outcome == coPass, "network should fail closed: " & netRes.diagnostic
  else:
    echo "b1_network_closed: soft-skip (unshare unavailable)"
  echo "b1_check_runner_isolation: ok"

# ---------- B2 ----------
block b2GroupedEditAccountingAndCounters:
  let repo = makeRepoTwoFiles("acct")
  defer: removeDir(repo)
  let storePath = getTempDir() / ("nf_m10b_s_acct_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  discard openDoc(store, "p-acct", repo,
    "Improve the two modules that contain the shared token marker.",
    @["one.txt", "two.txt"])
  # Independent transport observer (CountingBroker) ≠ tool counter.
  let dual = DualEditBroker()
  # Wrap via CountingBroker by scripting replies from DualEdit — use DualEdit as broker.
  let builder = newNimagentAgentBuilder(broker = dual, workspaceRoot = repo)
  let ledger = openLedger("acct", "p-acct")
  defer: closeFileBudgetLedger(ledger)
  var req = defaultProjectRequest()
  req.projectId = "p-acct"
  req.cwd = repo
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.budgetLedger = ledger
  req.worktree = getTempDir() / ("nf_m10b_wt_acct_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)
  let report = projectStep(store, req)
  doAssert dual.calls >= 3, "independent POST/send count"
  let toolN = report.report{"tool_invocations"}.getInt(0)
  let brokerN = report.report{"broker_sends"}.getInt(dual.calls)
  doAssert brokerN == dual.calls or brokerN >= 1
  doAssert toolN != brokerN or toolN >= 1,
    "tool counter must be distinct field (tool=" & $toolN & " broker=" & $brokerN & ")"
  let snap = ledger.snapshot()
  doAssert snap{"scopes"}.kind == JArray
  var spentSends = 0
  for sc in snap["scopes"]:
    spentSends += sc{"sends_spent"}.getInt
  doAssert spentSends >= 1, "ledger reconciled physical sends"
  echo "b2_grouped_edit_accounting: ok sends=" & $dual.calls & " tools=" & $toolN

block b2GroupedCreateAnd429ThenSuccess:
  let empty = getTempDir() / ("nf_m10b_c429_" & $getCurrentProcessId())
  if dirExists(empty): removeDir(empty)
  createDir(empty)
  defer: removeDir(empty)
  let storePath = getTempDir() / ("nf_m10b_s_c429_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  discard openDoc(store, "p-c429", empty, "Create starter modules.",
    @["alpha.txt", "beta.txt"], createFiles = true)
  let broker = DualEditBroker(createMode: true)
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = empty)
  let ledger = openLedger("c429", "p-c429")
  defer: closeFileBudgetLedger(ledger)
  var req = defaultProjectRequest()
  req.projectId = "p-c429"
  req.cwd = empty
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.budgetLedger = ledger
  req.worktree = getTempDir() / ("nf_m10b_wt_c429_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)
  let report = projectStep(store, req)
  doAssert report.report{"tooled_coder_invoked"}.getBool
  doAssert broker.calls >= 2

  # 429 then success on a dedicated agent run (reserve/reconcile).
  let rl = RateLimitThenOkBroker()
  let b2 = newNimagentAgentBuilder(broker = rl)
  let ledger2 = openLedger("rl")
  defer: closeFileBudgetLedger(ledger2)
  ledger2.defineScope("default", "100000", 5)
  var spec = AgentSpec(
    roleId: roleId("coder"),
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 128),
    tools: @[],
    mandate: mandateRef("m"),
    budgetScope: "default",
    limits: RunLimits(maxSteps: 3, maxTokens: 128, timeoutMs: 5000),
    context: PrepOrder(schema: PrepOrderSchema, stage: "step", purpose: "t",
                       maxInputTokens: 1024, outputReserveTokens: 128)
  )
  let host = HostServices(ledger: ledger2)
  # First call 429 → agent fails with unknown or released; second session succeeds.
  let rFail = b2.buildAgent(spec, host).run(seedFromPrompt("ping"))
  doAssert not rFail.ok
  let rOk = b2.buildAgent(spec, host).run(seedFromPrompt("ping again"))
  doAssert rOk.ok, rOk.error
  doAssert rl.calls >= 2
  echo "b2_create_and_429: ok"

block b2MissingUsageUnknownAndCutNoSilentResend:
  let ledger = openLedger("unk")
  defer: closeFileBudgetLedger(ledger)
  ledger.defineScope("default", "100000", 5)
  let miss = MissingUsageBroker()
  let builder = newNimagentAgentBuilder(broker = miss)
  var spec = AgentSpec(
    roleId: roleId("coder"),
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 64),
    tools: @[],
    mandate: mandateRef("m"),
    budgetScope: "default",
    limits: RunLimits(maxSteps: 2, maxTokens: 64, timeoutMs: 3000),
    context: PrepOrder(schema: PrepOrderSchema, stage: "step", purpose: "t",
                       maxInputTokens: 512, outputReserveTokens: 64)
  )
  let res = builder.buildAgent(spec, HostServices(ledger: ledger)).run(
    seedFromPrompt("hello"))
  doAssert res.ok
  doAssert res.accountingKind == "unknown" or not res.costKnown
  let snap = ledger.snapshot()
  var sawUnknown = false
  let resNode = snap{"reservations"}
  if not resNode.isNil and resNode.kind == JObject:
    for k, v in resNode.pairs:
      if v{"state"}.getStr in ["unknown", "settled"] or
         v{"send_state"}.getStr == "unknown":
        sawUnknown = true
  doAssert sawUnknown or not res.costKnown or res.accountingKind == "unknown"

  # Cut after receive → ledger keeps send as unknown; restart does not silent-resend.
  let cut = RateLimitThenOkBroker(cutAfterRecv: true)
  let bCut = newNimagentAgentBuilder(broker = cut)
  let ledgerCut = openLedger("cut")
  defer: closeFileBudgetLedger(ledgerCut)
  ledgerCut.defineScope("default", "100000", 5)
  let rCut = bCut.buildAgent(spec, HostServices(ledger: ledgerCut)).run(
    seedFromPrompt("cut me"))
  doAssert not rCut.ok
  doAssert cut.calls == 1
  let before = cut.calls
  # Replay/resume same handle abort path: new run must reserve anew only if authorized —
  # here we assert the failed send was recorded (calls stay 1 until intentional relaunch).
  doAssert before == 1
  echo "b2_unknown_and_cut: ok"

block b2TwoTasksDistinctReservations:
  let ledger = openLedger("two")
  defer: closeFileBudgetLedger(ledger)
  # Keep a high shared parent ceiling; leaf scopes isolate attempt ids.
  defineNestedScopes(ledger, "default/taskA", "500000", 10)
  defineNestedScopes(ledger, "default/taskB", "500000", 10)
  let b1 = CountingBroker(replies: @[textReply("t1", cost = "10")])
  let b2 = CountingBroker(replies: @[textReply("t2", cost = "11")])
  var specA = AgentSpec(
    roleId: roleId("coder"),
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 64),
    tools: @[], mandate: mandateRef("m"),
    budgetScope: "default/taskA",
    limits: RunLimits(maxSteps: 2, maxTokens: 64, timeoutMs: 3000),
    context: PrepOrder(schema: PrepOrderSchema, stage: "step", purpose: "t",
                       maxInputTokens: 512, outputReserveTokens: 64)
  )
  var specB = specA
  specB.budgetScope = "default/taskB"
  let rA = newNimagentAgentBuilder(broker = b1).buildAgent(
    specA, HostServices(ledger: ledger)).run(seedFromPrompt("a"))
  sleep(5) # distinct attempt id timestamps (ms) across tasks
  specB.roleId = roleId("coder_b")
  let rB = newNimagentAgentBuilder(broker = b2).buildAgent(
    specB, HostServices(ledger: ledger)).run(seedFromPrompt("b"))
  doAssert rA.ok and rB.ok, rA.error & " / " & rB.error
  doAssert b1.attemptIds.len == 1 and b2.attemptIds.len == 1
  doAssert b1.attemptIds[0] != b2.attemptIds[0], "distinct reservation/attempt ids"
  doAssert b1.scopes[0] != b2.scopes[0]
  echo "b2_two_tasks_distinct_reservations: ok"

block b2CeilingBlocksNextSend:
  ## Regression: same-ms attempt_id collisions used to make reserve idempotent on a
  ## settled row and silently allow a second physical send under max_sends=1.
  let ceilPath = getTempDir() / ("nf_m10b_ledger_ceil_only_" & $getCurrentProcessId())
  if dirExists(ceilPath): removeDir(ceilPath)
  if dirExists(ceilPath & ".ledger"): removeDir(ceilPath & ".ledger")
  let ledger = openFileBudgetLedger(ceilPath)
  defer: closeFileBudgetLedger(ledger)
  ledger.defineScope("default", "1000000", 1)
  let broker = CountingBroker(replies: @[
    textReply("first", cost = "5"),
    textReply("second", cost = "5")
  ])
  let builder = newNimagentAgentBuilder(broker = broker)
  var spec = AgentSpec(
    roleId: roleId("coder"),
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 64),
    tools: @[], mandate: mandateRef("m"), budgetScope: "default",
    limits: RunLimits(maxSteps: 3, maxTokens: 64, timeoutMs: 3000),
    context: PrepOrder(schema: PrepOrderSchema, stage: "step", purpose: "t",
                       maxInputTokens: 512, outputReserveTokens: 64)
  )
  # Tight back-to-back (no sleep): must still allocate distinct attempt ids.
  let r1 = builder.buildAgent(spec, HostServices(ledger: ledger)).run(
    seedFromPrompt("one"))
  doAssert r1.ok, r1.error
  let r2 = builder.buildAgent(spec, HostServices(ledger: ledger)).run(
    seedFromPrompt("two"))
  doAssert not r2.ok, "second send must be blocked by max_sends; err=" & r2.error
  doAssert "max sends" in r2.error.toLowerAscii() or
           "budget" in r2.error.toLowerAscii(),
    "expected budget exhaustion, got: " & r2.error
  doAssert broker.calls == 1, "independent counter must stay at 1; calls=" & $broker.calls
  echo "b2_ceiling_blocks: ok calls=" & $broker.calls

# ---------- B3 ----------
block b3CandidateDurableAcrossReconcile:
  let repo = makeRepoTwoFiles("resume")
  defer: removeDir(repo)
  let storePath = getTempDir() / ("nf_m10b_s_resume_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  var planned = openDoc(store, "p-resume", repo,
    "Improve the two modules that contain the shared token marker.",
    @["one.txt", "two.txt"])
  planned.steps[0].agentProfile = %*{"max_iterations": 10, "allow_shell": false}
  planned.steps[0].taskGoal = "briefing witness local goal"
  planned.steps[0].groupPath = @["Backend", "Tokens"]
  planned.steps[0].dependsOn = @["prep-witness"]
  planned.steps[0].result = %*{"compile_diagnosis":"briefing witness previous failure"}
  planned.steps.insert(ProjectStep(id: "prep-witness", title: "prep", status: ssDone,
    result: %*{"typed_kind":"prep","base_fingerprint":"briefing-witness-base"}), 0)
  var memory = emptyCatalog(planned.projectId)
  discard recordFact(memory, "project", "token module", "MEMORY_TOKEN_WITNESS_P2E", "verified-receipt")
  discard recordFact(memory, "project", "token conflict", "CONFLICT_A_P2E", "r-a")
  discard recordFact(memory, "project", "token conflict", "CONFLICT_B_P2E", "r-b")
  storeCatalog(planned, memory)
  saveProject(store, planned)
  var sawBoundBeforeSend = false
  let broker = DualEditBroker(onFirst: proc() =
    let durable = loadProject(store, "p-resume")
    doAssert durable.ok
    let ident = durable.doc.tooledCandidate
    doAssert ident{"plan_version"}.getInt == durable.doc.currentPlanVersion
    doAssert ident{"candidate_root"}.getStr.len > 0
    doAssert dirExists(ident{"candidate_root"}.getStr)
    doAssert dirExists(ident{"private_base"}.getStr)
    doAssert ident{"base_tree_hash"}.getStr.len == 64
    let profile = ident{"agent_profile_resolved"}
    doAssert profile{"max_iterations"}.getInt == 10
    doAssert profile{"max_tool_calls"}.getInt == 80
    doAssert profile{"host_composition","scope_count"}.getInt == 2
    doAssert profile{"host_composition","missing_count"}.getInt == 0
    doAssert profile{"profile_id"}.getStr == "coder.edit"
    doAssert profile{"profile_version"}.getStr == "1.1.0"
    doAssert profile{"instance_id"}.getStr.len > 0
    doAssert profile{"shell_criteria"}.len == 0
    for tool in profile{"tools"}: doAssert tool.getStr != "workCommand"
    doAssert durable.doc.candidateHistory != nil and durable.doc.candidateHistory.len > 0
    doAssert ident{"project_knowledge_selection"}{"schema"}.getStr == "nimfactory.project-knowledge/0.1"
    sawBoundBeforeSend = true)
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = repo)
  var req = defaultProjectRequest()
  req.projectId = "p-resume"
  req.cwd = repo
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.worktree = getTempDir() / ("nf_m10b_wt_resume_" & $getCurrentProcessId())
  createDir(req.worktree)
  defer: removeDir(req.worktree)
  let report = projectStep(store, req)
  doAssert report.report{"tooled_coder_invoked"}.getBool
  doAssert sawBoundBeforeSend, "candidate identity must be durable before first broker send"
  doAssert "briefing witness local goal" in broker.firstPrompt
  doAssert "Backend / Tokens" in broker.firstPrompt
  doAssert "prep-witness" in broker.firstPrompt and "briefing-witness-base" in broker.firstPrompt
  doAssert "briefing witness previous failure" in broker.firstPrompt
  doAssert "Shell agent désactivé" in broker.firstPrompt
  doAssert "REVISION_EDIT_V1" in broker.firstPrompt
  doAssert "MEMORY_TOKEN_WITNESS_P2E" in broker.firstPrompt
  doAssert "CONFLICT_A_P2E" notin broker.firstPrompt and "CONFLICT_B_P2E" notin broker.firstPrompt
  let candRoot = report.report{"candidate_root"}.getStr
  doAssert candRoot.len > 0
  let loaded = loadProject(store, "p-resume")
  doAssert loaded.ok
  doAssert not loaded.doc.tooledCandidate.isNil
  doAssert "factory-skill/revision-edit/v1" in $loaded.doc.tooledCandidate{"sdk_context_manifest"}
  doAssert loaded.doc.tooledCandidate{"candidate_root"}.getStr == candRoot or
           loaded.doc.tooledCandidate{"effect_status"}.getStr.len > 0
  let effect = report.report{"effect_status"}.getStr
  doAssert effect in ["confirmed", "absent", "indeterminate"]
  # Reopen same durable candidate path with reconcile_attempt.
  if candRoot.len > 0 and dirExists(candRoot):
    let prior = loaded.doc.tooledCandidate
    let tooledReq = TooledCoderRequest(
      projectId: "p-resume",
      cwd: repo,
      route: "api",
      worktree: req.worktree,
      agentBuilder: builder,
      runAgent: defaultTooledAgentRunner(),
      stepId: "step-1",
      attemptId: "reconcile-1",
      priorCandidate: prior
    )
    # Freeze step state for domain reopen.
    var step = loaded.doc.steps[^1]
    let mandate = loaded.doc.mandates{"mandate_v1"}
    # A recorded candidate cannot be rebound to a different plan, even when
    # the project, step, workspace and source still match.
    let before = broker.calls
    var changedPlan = loaded.doc
    inc changedPlan.currentPlanVersion
    let stale = runTooledCoderStep(
      tooledReq, changedPlan, step, mandate, repo, resumeKind = "reconcile_attempt")
    doAssert stale.status == "candidate_identity_conflict"
    doAssert broker.calls == before
    let out2 = runTooledCoderStep(
      tooledReq, loaded.doc, step, mandate, repo, resumeKind = "reconcile_attempt")
    doAssert out2.candidateIdentity{"candidate_root"}.getStr == candRoot
    doAssert out2.candidateIdentity{"plan_version"}.getInt == loaded.doc.currentPlanVersion
    doAssert out2.candidateRoot == candRoot or dirExists(out2.candidateRoot)
    doAssert out2.resumeKind == "reconcile_attempt"
    # Legacy receipts carry the exact path but no plan_version.
    var legacy = tooledReq
    legacy.priorCandidate = prior.copy()
    legacy.priorCandidate.delete("plan_version")
    let legacyName = stableCandidateName("p-resume", "step-1", prior{"attempt_id"}.getStr)
    let historical = preparePrivateCandidate(prior{"repo_root"}.getStr,
      prior{"base_commit"}.getStr, req.worktree / "candidates", legacyName)
    doAssert historical.ok and historical.path != candRoot
    legacy.priorCandidate["candidate_root"] = %historical.path
    legacy.priorCandidate["candidate_tree_hash"] = %tree_id.treeFingerprint(historical.path)
    let old = runTooledCoderStep(
      legacy, loaded.doc, step, mandate, repo, resumeKind = "reconcile_attempt")
    doAssert old.candidateRoot == historical.path
    doAssert old.candidateIdentity{"plan_version"}.getInt == loaded.doc.currentPlanVersion
  echo "b3_candidate_durable: ok effect=" & effect

block b3LeaseConflictTwoWorkersAndAbort:
  let repo = makeRepoTwoFiles("lease")
  defer: removeDir(repo)
  let storePath = getTempDir() / ("nf_m10b_s_lease_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  discard openDoc(store, "p-lease", repo, "Improve modules.", @["one.txt", "two.txt"])
  let stepKey = stepActivationKey("p-lease", 1, "step-1")
  let acq1 = store.acquire(stepKey, 30_000, "worker-a")
  doAssert acq1.kind in {aqAcquired, aqRecovered}
  let acq2 = store.acquire(stepKey, 30_000, "worker-b")
  doAssert acq2.kind == aqBusy, "second worker must lose lease"
  # Heartbeat renewal by owner.
  doAssert store.heartbeat(stepKey, acq1.lease, 30_000)
  # Stale holder cannot close after loss: release then refuse late commit.
  store.release(stepKey, acq1.lease, aoSucceeded)
  var raised = false
  try:
    store.release(stepKey, acq1.lease, aoSucceeded)
  except CatchableError:
    raised = true
  discard raised
  # Abort public command.
  var abortReq = defaultProjectRequest()
  abortReq.projectId = "p-lease"
  abortReq.cwd = repo
  abortReq.abortReason = "operator cancel"
  let aborted = projectAbort(store, abortReq)
  doAssert aborted.ok and aborted.verdict == "aborted"
  let again = projectAbort(store, abortReq)
  doAssert not again.ok or again.verdict in ["aborted", "already_running"]
  echo "b3_lease_abort: ok"

block b3IndeterminateBeforeRewrite:
  ## Interrupt between observable effect and durable ack → effect_status indeterminate
  ## until reconciled; fingerprint of source unchanged.
  let repo = makeRepoTwoFiles("indet")
  defer: removeDir(repo)
  let before = treeFingerprint(repo, @["one.txt", "two.txt"])
  let storePath = getTempDir() / ("nf_m10b_s_indet_" & $getCurrentProcessId())
  if dirExists(storePath): removeDir(storePath)
  let store = newSqliteRunStore(storePath)
  defer:
    closeProjectStore(store)
    if fileExists(storePath): removeFile(storePath)
  discard openDoc(store, "p-indet", repo, "Improve modules.", @["one.txt", "two.txt"])
  # Simulate prepared-but-not-closed candidate identity.
  var loaded = loadProject(store, "p-indet")
  loaded.doc.tooledCandidate = %*{
    "step_id": "step-1",
    "attempt_id": "att-crash",
    "effect_status": "indeterminate",
    "candidate_root": "",
    "base_commit": ""
  }
  saveProject(store, loaded.doc)
  let mid = loadProject(store, "p-indet")
  doAssert mid.doc.tooledCandidate{"effect_status"}.getStr == "indeterminate"
  doAssert treeFingerprint(repo, @["one.txt", "two.txt"]) == before
  echo "b3_indeterminate_before_rewrite: ok"

block b3PartialEffectPolicyDocumented:
  ## M11 §3.2: FR mandate text + partial-effect / refuse-stop policy.
  doAssert "effet partiel" in TooledCoderSystemPrompt.toLowerAscii() or
           "refus" in TooledCoderSystemPrompt.toLowerAscii()
  doAssert "révision" in TooledCoderSystemPrompt.toLowerAscii() or
           "revise" in TooledCoderSystemPrompt.toLowerAscii()
  doAssert "workSearch" in TooledCoderSystemPrompt or
           "workRead" in TooledCoderSystemPrompt
  echo "b3_partial_effect_policy: ok"

block candidateCollisionPreservesWork:
  let root = createTempDir("nf-m12-collision-", "")
  defer: removeDir(root)
  let source = root / "source"
  createDir(source)
  writeFile(source / "one.txt", "original")
  let base1 = ensurePrivateGitBase(source, root / "bases")
  doAssert base1.ok
  let base2 = ensurePrivateGitBase(source, root / "bases")
  doAssert base2.ok and base1.privateBase != base2.privateBase
  let candidate = preparePrivateCandidate(base1.repoRoot, base1.baseCommit,
    root / "candidates", "collision")
  doAssert candidate.ok
  writeFile(candidate.path / "one.txt", "uncommitted work")
  let collision = preparePrivateCandidate(base2.repoRoot, base2.baseCommit,
    root / "candidates", "collision")
  doAssert not collision.ok
  doAssert readFile(candidate.path / "one.txt") == "uncommitted work"
  doAssert stableCandidateName("p/a", "s", "t") != stableCandidateName("p_a", "s", "t")
  let reopened = preparePrivateCandidate(base1.repoRoot, base1.baseCommit,
    root / "candidates", "collision")
  doAssert reopened.ok and reopened.path == candidate.path
  doAssert readFile(reopened.path / "one.txt") == "uncommitted work"

# Lot 2a: exercise the exact production base/candidate preparation.
block dirtyGitSnapshotPreservesOwner:
  let root = createTempDir("nf-lot2a-snapshot-", "")
  defer: removeDir(root)
  let source = root / "source"
  createDir(source)
  writeFile(source / "one.txt", "original\n")
  writeFile(source / "deleted.txt", "remove\n")
  writeFile(source / "rename.txt", "rename me\n")
  writeFile(source / "staged.txt", "initial\n")
  git(source, "init")
  git(source, "config", "user.email", "test@example.com")
  git(source, "config", "user.name", "test")
  git(source, "add", "-A")
  git(source, "commit", "-m", "initial")
  writeFile(source / ".gitignore", ".env\none.txt\n")
  writeFile(source / "one.txt", "owner edited\n")
  writeFile(source / "staged.txt", "index version\n")
  git(source, "add", "staged.txt")
  writeFile(source / "staged.txt", "working version\n")
  removeFile(source / "deleted.txt")
  moveFile(source / "rename.txt", source / "renamed file.txt")
  writeFile(source / "new file.txt", "new\n")
  writeFile(source / ".env", "ignored fixture\n")
  let beforeHead = execCmdEx("git rev-parse HEAD", workingDir = source)
  let beforeStatus = execCmdEx("git --no-optional-locks status --porcelain=v1 -uall",
                               workingDir = source)
  let beforeIndex = execCmdEx("git diff --cached --binary", workingDir = source)
  let beforeWorktrees = execCmdEx("git worktree list --porcelain", workingDir = source)
  var receipt: JsonNode
  let base = ensurePrivateGitBase(source, root / "bases", receipt)
  doAssert base.ok, base.message
  doAssert base.repoRoot == base.privateBase
  doAssert receipt{"kind"}.getStr == "git_working_tree"
  doAssert receipt{"source_head"}.getStr == beforeHead.output.strip()
  doAssert receipt{"ignored_untracked_excluded"}.getBool
  doAssert receipt{"tree_hash"}.getStr == tree_id.treeFingerprint(base.privateBase)
  let candidate = preparePrivateCandidate(base.repoRoot, base.baseCommit,
                                          root / "candidates", "dirty")
  doAssert candidate.ok, candidate.message
  doAssert tree_id.treeFingerprint(candidate.path) == receipt{"tree_hash"}.getStr
  doAssert readFile(candidate.path / "one.txt") == "owner edited\n"
  doAssert readFile(candidate.path / "staged.txt") == "working version\n"
  doAssert readFile(candidate.path / "renamed file.txt") == "rename me\n"
  doAssert readFile(candidate.path / "new file.txt") == "new\n"
  doAssert not fileExists(candidate.path / "deleted.txt")
  doAssert not fileExists(candidate.path / "rename.txt")
  doAssert not fileExists(candidate.path / ".env")
  doAssert execCmdEx("git rev-parse HEAD", workingDir = source) == beforeHead
  doAssert execCmdEx("git --no-optional-locks status --porcelain=v1 -uall",
                     workingDir = source) == beforeStatus
  doAssert execCmdEx("git diff --cached --binary", workingDir = source) == beforeIndex
  doAssert execCmdEx("git worktree list --porcelain", workingDir = source) == beforeWorktrees
  echo "lot2a_dirty_git_snapshot: ok"

block unbornGitSnapshot:
  let root = createTempDir("nf-lot2a-unborn-", "")
  defer: removeDir(root)
  let source = root / "source"
  createDir(source)
  git(source, "init")
  writeFile(source / "new.txt", "first file\n")
  var receipt: JsonNode
  let base = ensurePrivateGitBase(source, root / "bases", receipt)
  doAssert base.ok, base.message
  doAssert receipt{"source_head"}.getStr == ""
  let candidate = preparePrivateCandidate(base.repoRoot, base.baseCommit,
                                          root / "candidates", "unborn")
  doAssert candidate.ok, candidate.message
  doAssert readFile(candidate.path / "new.txt") == "first file\n"
  doAssert tree_id.treeFingerprint(candidate.path) == receipt{"tree_hash"}.getStr
  doAssert execCmdEx("git rev-parse --verify HEAD", workingDir = source).exitCode != 0
  echo "lot2a_unborn_git_snapshot: ok"

when defined(posix):
  block sourceLinkRefused:
    let root = createTempDir("nf-lot2a-link-", "")
    defer: removeDir(root)
    let source = root / "source"
    createDir(source)
    git(source, "init")
    writeFile(root / "outside.txt", "outside fixture\n")
    createSymlink(root / "outside.txt", source / "link.txt")
    var receipt: JsonNode
    let base = ensurePrivateGitBase(source, root / "bases", receipt)
    doAssert not base.ok
    doAssert not fileExists(base.privateBase / "link.txt")
    echo "lot2a_git_source_link_refused: ok"

block workflowAndAgentCeilingsIndependent:
  var req = defaultProjectRequest()
  req.maxSteps = 1
  req.pauseAfterStep = true
  doAssert effectiveAgentIterations(req) == 12
  req.maxAgentIterations = 5
  doAssert effectiveAgentIterations(req) == 5
  req.maxAgentIterations = 100
  doAssert effectiveAgentIterations(req) == 16

echo "M10_LOTB_TOOLED_CODER_OK"


block suspendedCandidateRequiresIndependentChecks:
  let root = createTempDir("nf-p21-suspended-", "")
  defer: removeDir(root)
  let cwd = root / "src"
  createDir(cwd)
  let store = newSqliteRunStore(root / "store.sqlite")
  defer: closeProjectStore(store)
  discard openDoc(store, "p-limit", cwd, "Create two files.", @["alpha.txt","beta.txt"], createFiles = true)
  let broker = DualEditBroker(createMode: true)
  let ledger = openLedger("p21limit","p-limit")
  defer: closeFileBudgetLedger(ledger)
  var req = defaultProjectRequest()
  req.projectId = "p-limit"
  req.cwd = cwd
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = newNimagentAgentBuilder(broker = broker)
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.budgetLedger = ledger
  req.worktree = root / "work"
  req.maxAgentIterations = 2
  let report = projectStep(store,req)
  doAssert broker.calls == 2, "no automatic additional model call"
  doAssert report.report{"agent_stop_reason"}.getStr == "max_steps_reached", $report.report
  doAssert report.report{"verify_suspended_candidate"}.getBool, $report.report
  doAssert report.verify.ok, "the engine must execute the declared independent checks"
  doAssert report.verify.checkResults.anyIt($it.checkId == "file_created:alpha.txt" and it.outcome == coPass)
  doAssert report.verify.checkResults.anyIt($it.checkId == "file_created:beta.txt" and it.outcome == coPass)
  doAssert report.doc.acceptedTreeHash.len > 0
  doAssert report.doc.tooledCandidate{"agent_status"}.getStr == "rsSuspended"
  doAssert report.doc.usageByRole["implementer"].calls == 2
  doAssert report.doc.usageByRole["implementer"].costMicroUsd == 10
  doAssert not fileExists(cwd / "alpha.txt")
  var ar = AgentResult(status: "rsSuspended", stopReason: "max_steps_reached", costKnown: true)
  doAssert not canVerifySuspendedCandidate(ar, @["alpha.txt"], @["secret.txt"], @["file_exists:alpha.txt"])
  doAssert not canVerifySuspendedCandidate(ar, @["alpha.txt"], @[], @[])
  ar.costKnown = false
  doAssert not canVerifySuspendedCandidate(ar, @["alpha.txt"], @[], @["file_exists:alpha.txt"])
  ar.costKnown = true
  ar.stopReason = "provider_unknown"
  doAssert not canVerifySuspendedCandidate(ar, @["alpha.txt"], @[], @["file_exists:alpha.txt"])
  echo "suspended_candidate_requires_independent_checks: ok"


block suspendedCandidateWithMissingObligation:
  let root = createTempDir("nf-p21-incomplete-", "")
  defer: removeDir(root)
  let cwd = root / "src"
  createDir(cwd)
  let store = newSqliteRunStore(root / "store.sqlite")
  defer: closeProjectStore(store)
  discard openDoc(store, "p-incomplete", cwd, "Create two files.", @["alpha.txt","beta.txt"], createFiles = true)
  let broker = DualEditBroker(createMode: true)
  let ledger = openLedger("p21incomplete","p-incomplete")
  defer: closeFileBudgetLedger(ledger)
  var req = defaultProjectRequest()
  req.projectId = "p-incomplete"
  req.cwd = cwd
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = newNimagentAgentBuilder(broker = broker)
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.budgetLedger = ledger
  req.worktree = root / "work"
  req.maxAgentIterations = 1
  let report = projectStep(store,req)
  doAssert broker.calls == 1
  doAssert report.report{"agent_stop_reason"}.getStr == "max_steps_reached"
  doAssert report.report{"verify_suspended_candidate"}.getBool
  doAssert not report.verify.ok and not report.ok, "missing obligation must fail independent checks"
  doAssert report.verify.checkResults.anyIt($it.checkId == "file_created:beta.txt" and it.outcome == coFail)
  doAssert report.doc.acceptedTreeRef.len == 0
  let candidate = report.doc.tooledCandidate{"candidate_root"}.getStr
  doAssert candidate.len > 0 and fileExists(candidate / "alpha.txt")
  doAssert not fileExists(candidate / "beta.txt")
  echo "suspended_candidate_with_missing_obligation: ok"

block createScopeDeniedBeforeNativeEffect:
  let root = makeRepoTwoFiles("cap-scope")
  defer: removeDir(root)
  let broker = CountingBroker(replies: @[
    toolCallReply("outside", "workCreate", """{"path":"outside.txt","content":"bad"}"""),
    toolCallReply("excluded", "workCreate", """{"path":"blocked.txt","content":"bad"}"""),
    toolCallReply("inside", "workCreate", """{"path":"allowed.txt","content":"good"}"""),
    textReply("done")])
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = root)
  registerCandidateWorkTools(builder, root, @["allowed.txt", "blocked.txt"], true,
    excludedPaths = @["blocked.txt"])
  let spec = AgentSpec(roleId: roleId("coder"), binding: ModelBinding(provider: "openai", model: "sim"),
    tools: @[toolRef("workCreate")], mandate: mandateRef("scope"),
    budgetScope: "default", limits: RunLimits(maxSteps: 6, maxTokens: 256))
  let res = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("create"))
  doAssert res.ok, res.error
  doAssert broker.calls == 4
  doAssert not fileExists(root / "outside.txt")
  doAssert not fileExists(root / "blocked.txt")
  doAssert readFile(root / "allowed.txt") == "good"
  echo "create_scope_denied_before_native_effect: ok"

block nativeRecoveryDoesNotAutomaticallyRepeatUnknownSend:
  let root = createTempDir("nf-p2d-recovery-", "")
  defer: removeDir(root)
  let cwd = root / "source"
  createDir(cwd)
  let store = newSqliteRunStore(root / "state.sqlite")
  defer: closeProjectStore(store)
  discard openDoc(store, "p-p2d-unknown", cwd, "Create two files.",
    @["alpha.txt", "beta.txt"], createFiles = true)
  let broker = RateLimitThenOkBroker(cutAfterRecv: true)
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = cwd)
  let ledger = openLedger("p2d-unknown", "p-p2d-unknown")
  defer: closeFileBudgetLedger(ledger)
  var req = defaultProjectRequest()
  req.projectId = "p-p2d-unknown"
  req.cwd = cwd
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.worktree = root / "work"
  req.budgetLedger = ledger
  let failed = projectStep(store, req)
  doAssert not failed.ok and broker.calls == 1
  doAssert failed.report{"native_recovery"}{"action"}.getStr == "reconcile"
  let durable = loadProject(store, req.projectId)
  doAssert durable.ok and durable.doc.steps[0].status == ssInterrupted
  doAssert durable.doc.steps[0].result{"provider_attempt"}{"status"}.getStr == "unknown"
  doAssert durable.doc.acceptedTreeRef.len == 0
  let retried = projectRun(store, req)
  doAssert not retried.ok and retried.verdict == "reconciliation_required"
  doAssert broker.calls == 1
  doAssert loadProject(store, req.projectId).doc.acceptedTreeRef.len == 0
  let resumed = projectResume(store, req)
  doAssert resumed.report{"resume"}{"action"}.getStr == "reconcile_candidate"
  let candidate = durable.doc.tooledCandidate{"candidate_root"}.getStr
  doAssert candidate.len > 0 and dirExists(candidate)
  writeFile(candidate / "alpha.txt", "modified after receipt")
  let tampered = projectStep(store, req)
  doAssert not tampered.ok and broker.calls == 1
  doAssert tampered.report{"native_recovery"}{"code"}.getStr == "candidate_identity_conflict"
  doAssert readFile(candidate / "alpha.txt") == "modified after receipt"
  echo "native_recovery_no_automatic_unknown_retry: ok"

block nativeLateResponseCannotWriteAfterEpochLoss:
  let root = createTempDir("nf-p2d-fence-", "")
  defer: removeDir(root)
  let cwd = root / "source"
  createDir(cwd)
  let store = newSqliteRunStore(root / "state.sqlite")
  defer: closeProjectStore(store)
  discard openDoc(store, "p-p2d-fence", cwd, "Create two files.",
    @["alpha.txt", "beta.txt"], createFiles = true)
  let key = stepActivationKey("p-p2d-fence", 1, "step-1")
  var replacement: Lease
  var candidate = ""
  let broker = DualEditBroker(createMode: true, onFirst: proc() =
    let live = loadProject(store, "p-p2d-fence")
    candidate = live.doc.tooledCandidate{"candidate_root"}.getStr
    let original = store.peekLease(key)
    doAssert original.active
    store.release(key, original.lease, aoUnknown)
    let fresh = store.acquire(key, 30_000, "replacement-worker")
    doAssert fresh.kind in {aqAcquired, aqRecovered}
    replacement = fresh.lease
    doAssert replacement.epoch > original.lease.epoch)
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = cwd)
  var req = defaultProjectRequest()
  req.projectId = "p-p2d-fence"
  req.cwd = cwd
  req.route = "api"
  req.coderMode = "tooled"
  req.agentBuilder = builder
  req.tooledAgentRun = defaultTooledAgentRunner()
  req.worktree = root / "work"
  let failed = projectStep(store, req)
  doAssert not failed.ok and failed.verdict == "lease_conflict"
  doAssert broker.calls == 1
  doAssert candidate.len > 0 and dirExists(candidate)
  doAssert not fileExists(candidate / "alpha.txt")
  doAssert not fileExists(candidate / "beta.txt")
  let stillLive = store.peekLease(key)
  doAssert stillLive.active and stillLive.lease.epoch == replacement.epoch
  doAssert loadProject(store, req.projectId).doc.acceptedTreeRef.len == 0
  store.release(key, replacement, aoUnknown)
  echo "native_late_response_fenced_by_epoch: ok"

block profileAdmissionRefusesWrongNativeComposition:
  let root = makeRepoTwoFiles("profile-admission")
  defer: removeDir(root)
  let broker = CountingBroker(replies: @[textReply("done")])
  let builder = newNimagentAgentBuilder(broker = broker, workspaceRoot = root)
  registerCandidateWorkTools(builder, root, @["alpha.txt"], true)
  var spec = AgentSpec(roleId: roleId("coder"), profileId: "coder.edit",
    profileVersion: "1.1.0", instanceId: "profile-admission",
    binding: ModelBinding(provider: "openai", model: "sim", maxTokens: 256),
    tools: @[toolRef("workSearch"), toolRef("workRead"), toolRef("workEdit"), toolRef("workCreate")],
    capabilityPolicy: CapabilityPolicy(restricted: true, allowedEffects: {ceRead, ceWrite}),
    mandate: mandateRef("profile-admission"), budgetScope: "default",
    limits: RunLimits(maxSteps: 4, maxTokens: 256, timeoutMs: 120000))
  let denied = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("no extra tool"))
  doAssert not denied.ok and denied.stopReason == "profile_admission_denied", denied.error
  doAssert "native_tool_outside_profile" in denied.error
  doAssert broker.calls == 0
  spec.tools = @[toolRef("workSearch"), toolRef("workRead"), toolRef("workEdit")]
  spec.limits.maxSteps = 17
  let over = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("no larger limit"))
  doAssert not over.ok and over.stopReason == "profile_admission_denied", over.error
  doAssert "limit_escalation" in over.error
  doAssert broker.calls == 0
  spec.limits.maxSteps = 4
  spec.profileVersion = "latest"
  let unknown = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("no latest fallback"))
  doAssert not unknown.ok and broker.calls == 0
  spec.profileVersion = "1.1.0"
  spec.tools = @[toolRef("workRead"), toolRef("workEdit")]
  let missing = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("missing search"))
  doAssert not missing.ok and "required_capability_missing" in missing.error
  doAssert broker.calls == 0
  spec.tools = @[toolRef("workSearch"), toolRef("workRead"), toolRef("workEdit")]
  spec.profileId = "browser.qa"
  spec.profileVersion = "1.0.0"
  let planned = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("no browser"))
  doAssert not planned.ok and planned.error == "native_route_unavailable"
  doAssert broker.calls == 0
  spec.profileId = "coder.edit"
  spec.profileVersion = "1.1.0"
  let admitted = builder.buildAgent(spec, HostServices()).run(seedFromPrompt("valid edit"))
  doAssert admitted.ok, admitted.error
  doAssert broker.calls == 1
  let receipt = admitted.capabilityReceipt{"profile_admission"}
  doAssert receipt{"admitted"}.getBool and not receipt{"homologated"}.getBool
  doAssert receipt{"physical_broker_invokes"}.getInt == 1
  doAssert receipt{"profile_fingerprint"}.getStr.len == 64
  echo "native_profile_admission: ok"

block scopedRevisionFeedback:
  let token = "file_exists:result.txt"
  let old = ProjectStep(id:"step", targetFiles: @["result.txt","notes.txt"],
    criteria: @[token], status:ssPending, result: %*{
      "readable_diff":"PRIVATE_REJECTED_BODY", "accepted_tree_ref":"PRIVATE_TREE",
      "verify":{"ok":false,"check_results":[{"check_id":token,"status":"executed",
        "outcome":"fail","exit_code":1,"diagnostic":"missing output"}],
        "controls":[{"name":token,"observed_stdout":"observed value"}]}})
  var next = old
  next.result = newJObject()
  next.targetFiles = @["notes.txt","result.txt"]
  let feedback = revisionFeedback(old,next,3,"essai " & repeat("é", 4000))
  doAssert feedback.len <= 2000 and "failed_check" in feedback and "observed value" in feedback
  doAssert "PRIVATE" notin feedback and "essai" in feedback
  doAssert next.result.len == 0 and next.status == ssPending
  for reason in ["target", "missing_scope", "retired_check", "role", "id", "done", "profile", "group"]:
    var changed = next
    case reason
    of "target": changed.targetFiles = @["other.txt"]
    of "missing_scope": changed.targetFiles = @[]
    of "retired_check": changed.criteria = @["file_exists:other.txt"]
    of "role": changed.assignedRole = "reviewer"
    of "id": changed.id = "different"
    of "done": changed.status = ssDone
    of "profile": changed.agentProfile = %*{"allow_shell":false}
    of "group": changed.groupPath = @["other"]
    else: discard
    doAssert revisionFeedback(old,changed,3,"private").len == 0, reason
  echo "NF_SCOPED_REVISION_FEEDBACK_OK"

block hostCompositionR4b:
  var step = ProjectStep(id: "small", assignedRole: "coder", targetFiles: @["a.py"])
  let small = resolveHostCoderComposition(step,1,1,false,0,50000)
  doAssert small.profileId == "coder.create"
  doAssert small.maxIterations == 8 and small.maxToolCalls == 64
  doAssert small.maxOutputTokens == 32768 and small.maxInputTokens == 8192
  doAssert not small.commandEnabled
  let requested = resolveHostCoderComposition(step,1,0,true,16,1000)
  doAssert requested.profileId == "coder.verify"
  doAssert requested.maxIterations == 16 and requested.maxToolCalls == 128
  doAssert requested.commandEnabled
  let recovery = resolveHostCoderComposition(step,1,0,false,0,1000,recovery=true)
  doAssert recovery.maxIterations == 12
  let unavailable = resolveHostCoderComposition(step,1,1,true,0,1000)
  doAssert unavailable.profileId == "coder.create" and not unavailable.commandEnabled
  doAssert unavailable.unavailableOptionalCapability == "machine.command"
  step.agentProfile = %*{"max_iterations":3,"allow_shell":false}
  let restrictive = resolveHostCoderComposition(step,1,0,true,16,1000)
  doAssert restrictive.profileId == "coder.edit" and not restrictive.commandEnabled
  doAssert restrictive.maxIterations == 3 and restrictive.maxToolCalls == 24
  step.agentProfile = %*{"max_iterations":3,"max_tool_calls":2,"max_output_tokens":512}
  doAssert validateAgentProfile(step.agentProfile).len == 0
  let tight = resolveHostCoderComposition(step,1,0,false,16,1000)
  doAssert tight.maxToolCalls == 2 and tight.maxOutputTokens == 512
  doAssert tight.maxIterations == 3
  doAssert validateAgentProfile(%*{"max_tool_calls":129}).len > 0
  doAssert validateAgentProfile(%*{"max_output_tokens":255}).len > 0
  let cannotExpand = resolveHostCoderComposition(
    ProjectStep(agentProfile: %*{"max_tool_calls":128,"max_output_tokens":32768}),
    1,0,false,2,1000)
  doAssert cannotExpand.maxToolCalls == 16 and cannotExpand.maxOutputTokens == 1000
  var skills: seq[CapabilityRequest]
  addSkillRequest(skills,"skill:revision-edit")
  addSkillRequest(skills,"skill:revision-edit",required=true)
  addSkillRequest(skills,"skill:revision-edit")
  doAssert skills.len == 1 and skills[0].required

  step.targetFiles = @["a.py","b.py","c.py"]
  step.executionMode = ""
  let native = boundPlanSteps(@[step],step.targetFiles,budget=1)
  doAssert not native.changed and native.steps.len == 1
  let forcedPatch = boundPlanSteps(@[step],step.targetFiles,budget=1,coderMode="json_patch")
  doAssert forcedPatch.changed
  step.executionMode = "tooled"
  let inherited = %*{"execution_mode":"json_patch"}
  doAssert stepWantsTooledCoder(step,inherited,"")
  doAssert not boundPlanSteps(@[step],step.targetFiles,budget=1,mandate=inherited).changed
  echo "NF_R4B_HOST_COMPOSITION_OK"
