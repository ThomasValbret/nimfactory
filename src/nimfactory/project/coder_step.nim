## M9 Lot 2 — tooled coder domain helpers for projectStep.
## Pure project domain: no adapters / nimagent / sqlite / HTTP.
## Adapter binding of work* tools is injected via TooledAgentRunner.

import std/[os, osproc, strutils, sequtils, json, times, algorithm]
import nimfactory/contracts/[ports, ids, context, planning]
import nimfactory/mission/[apply, provider]
import ./types
import ./tree_id

const
  TooledCoderSystemPrompt* =
    "You are a Factory coder agent. Discover missing information with tools, " &
    "edit only authorized files, run approved checks when available, and correct " &
    "local failures yourself. Escalate perimeter, dependency, or criteria changes " &
    "to Factory via a revise_plan request. Prefer workSearch/workRead before edit. " &
    "Use exact revisions from workRead in workEdit. Do not emit ChangeSet JSON. " &
    "Partial-effect policy: if any mandated edit/create is refused (stale revision, " &
    "out of mandate, path escape), stop mutating further files; leave confirmed " &
    "effects as-is and report the refusal — Factory reconciles before relaunch."

type
  ## Adapter-supplied: bind work tools on the candidate and run the agent loop.
  TooledAgentRunner* = proc(
    agentBuilder: AgentBuilderPort;
    candidateRoot: string;
    scopeFiles: seq[string];
    needsCreate: bool;
    shellCriteria: seq[string];
    spec: AgentSpec;
    host: HostServices;
    prompt: string;
    systemOverride: string;
    resumeKind: string
  ): AgentResult {.closure.}

  TooledCoderRequest* = object
    ## Subset of ProjectRequest fields needed by the tooled coder (avoids cycle).
    projectId*: string
    cwd*: string
    route*: string
    worktree*: string
    artifactDir*: string
    maxSteps*: int
    agentBuilder*: AgentBuilderPort
    budgetLedger*: BudgetLedger
    artifactStore*: ArtifactStore
    objective*: string
    runAgent*: TooledAgentRunner ## injected from compose / adapters
    stepId*: string
    attemptId*: string
    priorCandidate*: JsonNode ## reopen durable candidate on reconcile

  CoderStepOutcome* = object
    ok*: bool
    invoked*: bool
    status*: string
    message*: string
    apply*: ApplyResult
    agent*: AgentResult
    provider*: ProviderCallResult
    readableDiff*: string
    scopeViolations*: seq[string]
    baseCommit*: string
    candidateRoot*: string
    privateBaseRoot*: string
    resumeKind*: string
    executionMode*: string
    effectStatus*: string ## confirmed | absent | indeterminate
    candidateIdentity*: JsonNode

proc stepWantsTooledCoder*(step: ProjectStep; mandate: JsonNode; coderMode: string): bool =
  let mode = coderMode.strip().toLowerAscii()
  if mode == "json_patch": return false
  if mode == "tooled": return true
  if not mandate.isNil and mandate.kind == JObject:
    let em = mandate{"execution_mode"}.getStr(
      mandate{"coder_mode"}.getStr("")).strip().toLowerAscii()
    if em == "tooled": return true
    if em == "json_patch": return false
  let role = step.assignedRole.strip().toLowerAscii()
  role in ["coder", "implementer_tooled", "agent", "tooled"]

proc collectScopeFiles*(step: ProjectStep; mandate: JsonNode): seq[string] =
  var seen: seq[string] = @[]
  proc addPath(p: string) =
    let n = p.strip().replace('\\', '/')
    if n.len == 0 or n in seen: return
    if n.startsWith("/") or n.contains(".."): return
    seen.add(n)
  if not mandate.isNil and mandate.kind == JObject:
    let fl = mandate{"files_likely"}
    if not fl.isNil and fl.kind == JArray:
      for it in fl: addPath(it.getStr)
    let ef = mandate{"expected_files"}
    if not ef.isNil and ef.kind == JArray:
      for it in ef: addPath(it.getStr)
  for c in step.criteria:
    let cl = c.strip()
    for prefix in ["file_exists:", "file_created:", "file:"]:
      if cl.toLowerAscii.startsWith(prefix):
        addPath(cl[prefix.len .. ^1])
  seen

proc collectShellCriteria*(criteria: seq[string]): seq[string] =
  result = @[]
  for c in criteria:
    let cl = c.strip()
    if cl.startsWith("shell:"):
      result.add(cl)

proc collectExclusions(mandate: JsonNode; extra: seq[string]): seq[string] =
  result = @[]
  for p in extra:
    if p.strip().len > 0: result.add(p.strip())
  if mandate.isNil or mandate.kind != JObject: return
  let ex = mandate{"exclusions"}
  if not ex.isNil and ex.kind == JArray:
    for it in ex:
      let p = it.getStr.strip()
      if p.len > 0 and p notin result: result.add(p)

proc gitCapture(root: string; args: openArray[string]): tuple[exitCode: int; output: string] =
  var cmd = "git"
  for a in args:
    cmd.add(' ')
    cmd.add(quoteShell(a))
  let (outp, code) = execCmdEx(cmd, workingDir = root)
  (code, outp)

proc isGitRepo(root: string): bool =
  dirExists(root) and
    gitCapture(root, ["rev-parse", "--is-inside-work-tree"]).exitCode == 0

proc resolveFullSha(root, rev: string): string =
  let r = gitCapture(root, ["rev-parse", "--verify", rev & "^{commit}"])
  if r.exitCode != 0: return ""
  r.output.strip().toLowerAscii()

proc ensurePrivateGitBase*(
    sourceRoot, scratchParent: string
): tuple[ok: bool; repoRoot, baseCommit, privateBase, message: string] =
  ## Existing repo → identified base (user checkout preserved).
  ## Empty / non-git folder → private local base.
  let src = absolutePath(sourceRoot)
  if isGitRepo(src):
    let head = resolveFullSha(src, "HEAD")
    if head.len == 0:
      return (false, "", "", "", "cannot resolve HEAD in source repository")
    return (true, src, head, "", "existing repository base")
  createDir(scratchParent)
  let privateBase = scratchParent / ("private_base_" & $getCurrentProcessId())
  if dirExists(privateBase): removeDir(privateBase)
  createDir(privateBase)
  if dirExists(src):
    copyRepoToWorktree(src, privateBase)
  discard gitCapture(privateBase, ["init"])
  discard gitCapture(privateBase, ["config", "user.email", "nimfactory@local"])
  discard gitCapture(privateBase, ["config", "user.name", "nimfactory"])
  discard gitCapture(privateBase, ["add", "-A"])
  let commit = gitCapture(privateBase, ["commit", "--allow-empty", "-m", "nf-private-base"])
  if commit.exitCode != 0:
    return (false, "", "", privateBase,
            "failed to create private base commit: " & commit.output.strip())
  let head = resolveFullSha(privateBase, "HEAD")
  if head.len == 0:
    return (false, "", "", privateBase, "private base HEAD unresolved")
  (true, privateBase, head, privateBase, "private local base created")

proc stableCandidateName*(projectId, stepId, attemptId: string): string =
  ## Deterministic candidate folder name for resume/reconcile (no PID).
  var parts: seq[string] = @[]
  for raw in [projectId, stepId, attemptId]:
    var clean = ""
    for ch in raw.strip():
      if ch in {'a'..'z', 'A'..'Z', '0'..'9', '-', '_'}:
        clean.add(ch)
      else:
        clean.add('_')
    if clean.len == 0: clean = "x"
    if clean.len > 48: clean = clean[0 .. 47]
    parts.add(clean)
  "candidate_" & parts.join("_")

proc preparePrivateCandidate*(
    repoRoot, baseCommit, parentDir: string;
    stableName = ""
): tuple[ok: bool; path, message: string] =
  createDir(parentDir)
  let wt =
    if stableName.strip().len > 0: parentDir / stableName.strip()
    else:
      parentDir / ("candidate_" & $getCurrentProcessId() & "_" &
                   ($epochTime()).replace(".", ""))
  if dirExists(wt):
    # Reopen path for reconcile: keep existing tree if HEAD matches base.
    let head = resolveFullSha(wt, "HEAD")
    if head.len > 0 and head == baseCommit.toLowerAscii():
      return (true, wt, "reopened durable candidate")
    discard gitCapture(repoRoot, ["worktree", "remove", "--force", "--", wt])
    try: removeDir(wt) except CatchableError: discard
  let add = gitCapture(repoRoot, ["worktree", "add", "--detach", "--", wt, baseCommit])
  if add.exitCode != 0:
    return (false, "", "git worktree add failed: " & add.output.strip())
  (true, wt, "private candidate ready")

proc treeFingerprint*(root: string; files: seq[string]): string =
  ## Stable SHA-256 over relative path + contents (mandate refusal oracle).
  var parts: seq[string] = @[]
  for f in files.sorted():
    let p = root / f
    let body = if fileExists(p): readFile(p) else: ""
    parts.add(f & "\n" & body)
  simpleHash(parts.join("\n--\n"))

proc changedPathsAgainstBase(candidateRoot, baseCommit: string): seq[string] =
  result = @[]
  let st = gitCapture(candidateRoot, ["status", "--porcelain", "-uall"])
  if st.exitCode == 0:
    for line in st.output.splitLines():
      if line.len < 4: continue
      var path = line[3 .. ^1].strip()
      if path.startsWith("\"") and path.endsWith("\""):
        path = path[1 .. ^2]
      let arrow = path.find(" -> ")
      if arrow >= 0: path = path[arrow + 4 .. ^1]
      if path.len > 0 and path notin result: result.add(path)
  let diffNames = gitCapture(candidateRoot, ["diff", "--name-only", baseCommit])
  if diffNames.exitCode == 0:
    for line in diffNames.output.splitLines():
      let p = line.strip()
      if p.len > 0 and p notin result: result.add(p)

proc pathInScope(path: string; allowed, exclusions: seq[string]): bool =
  let rel = path.strip().replace('\\', '/')
  for ex in exclusions:
    let e = ex.strip().replace('\\', '/')
    if e.len == 0: continue
    if rel == e or rel.startsWith(e & "/"): return false
  if allowed.len == 0: return true
  for a in allowed:
    let p = a.strip().replace('\\', '/')
    if rel == p or rel.startsWith(p & "/"): return true
  false

proc buildReadableTreeDiff(baseRoot, candidateRoot: string; files: seq[string]): string =
  var parts: seq[string] = @[]
  for f in files:
    let src = baseRoot / f
    let dst = candidateRoot / f
    let before = if fileExists(src): readFile(src) else: ""
    let after = if fileExists(dst): readFile(dst) else: ""
    parts.add("--- a/" & f & "\n+++ b/" & f & "\n@@\n")
    for line in before.splitLines(): parts.add("-" & line & "\n")
    for line in after.splitLines(): parts.add("+" & line & "\n")
  parts.join("")

proc buildTooledSeedPrompt*(
    step: ProjectStep; mandate: JsonNode; scopeFiles: seq[string];
    objective: string
): string =
  ## Discovery-first: do not name authorized file paths in the prompt.
  ## Scope is enforced by work* tools (modifiableFiles); agent must workSearch/workRead.
  discard scopeFiles
  var lines: seq[string] = @[]
  lines.add("Step: " & step.id & " — " & step.title)
  if objective.len > 0:
    lines.add("Objective:\n" & objective.strip())
  if not mandate.isNil and mandate.kind == JObject:
    let goal = mandate{"goal"}.getStr
    if goal.len > 0: lines.add("Mandate goal:\n" & goal)
    let constraints = mandate{"constraints"}
    if not constraints.isNil and constraints.kind == JArray and constraints.len > 0:
      lines.add("Constraints:")
      for c in constraints: lines.add("- " & c.getStr)
  lines.add("Authorized paths are enforced by tools — discover with workSearch/workRead; " &
            "do not invent paths outside the mandate.")
  if step.criteria.len > 0:
    var hasFilePost = false
    var other: seq[string] = @[]
    for c in step.criteria:
      let cl = c.strip().toLowerAscii()
      if cl.startsWith("file_exists:") or cl.startsWith("file_created:") or
         cl.startsWith("file:"):
        hasFilePost = true
      else:
        other.add(c.strip())
    lines.add("Local checks / postconditions:")
    if hasFilePost:
      lines.add("- named file postconditions are attached (discover paths via tools)")
    for c in other: lines.add("- " & c)
  lines.add("Return a short factual summary of edits and check outcomes when done.")
  lines.join("\n")

proc agentResultToProvider*(ar: AgentResult; binding: ModelBinding; route: string): ProviderCallResult =
  ProviderCallResult(
    ok: ar.ok,
    available: ar.status notin ["broker_not_configured", "provider_unavailable"],
    route: route,
    model: binding.model,
    providerKind: binding.provider,
    rawText: ar.rawText,
    status: ar.status,
    code: (if ar.ok: "" else: ar.status),
    message: ar.error,
    promptTokens: ar.promptTokens,
    completionTokens: ar.completionTokens,
    usageReported: ar.promptTokens > 0 or ar.completionTokens > 0,
    costKnown: false,
    costMicroUsd: "unknown",
    accountingKind: "unknown",
    costNote: "tooled coder; cost settled per BrokerPort send"
  )

proc runTooledCoderStep*(
    req: TooledCoderRequest;
    doc: ProjectDoc;
    step: ProjectStep;
    mandate: JsonNode;
    sourceRoot: string;
    resumeKind = ""
): CoderStepOutcome =
  result.executionMode = "tooled"
  result.resumeKind = resumeKind
  result.invoked = true
  if req.agentBuilder.isNil:
    result.ok = false
    result.status = "agent_builder_missing"
    result.message = "tooled coder requires AgentBuilderPort"
    return
  if req.runAgent.isNil:
    result.ok = false
    result.status = "tooled_runner_missing"
    result.message = "tooled coder requires injected TooledAgentRunner"
    return

  let scopeFiles = collectScopeFiles(step, mandate)
  var exclusions = collectExclusions(mandate, @[])
  if hasObjectiveContract(doc.objectiveContract):
    for p in doc.objectiveContract.excludedPaths:
      if p notin exclusions: exclusions.add(p)

  let scratchParent =
    if req.worktree.len > 0: req.worktree
    elif req.artifactDir.len > 0: req.artifactDir / "coder_scratch"
    else: getTempDir() / ("nf_coder_" & doc.projectId)
  createDir(scratchParent)

  let basePrep = ensurePrivateGitBase(sourceRoot, scratchParent / "bases")
  if not basePrep.ok:
    result.ok = false
    result.status = "candidate_base_failed"
    result.message = basePrep.message
    return
  result.privateBaseRoot = basePrep.privateBase
  result.baseCommit = basePrep.baseCommit

  let attemptKey =
    if req.attemptId.strip().len > 0: req.attemptId.strip()
    elif resumeKind.len > 0: resumeKind
    else: "att-live"
  let stepKey =
    if req.stepId.strip().len > 0: req.stepId.strip()
    else: step.id
  var reopenPath = ""
  if not req.priorCandidate.isNil and req.priorCandidate.kind == JObject:
    reopenPath = req.priorCandidate{"candidate_root"}.getStr("")
  let stable =
    if reopenPath.len > 0 and dirExists(reopenPath): extractFilename(reopenPath)
    else: stableCandidateName(doc.projectId, stepKey, attemptKey)
  let cand = preparePrivateCandidate(
    basePrep.repoRoot, basePrep.baseCommit, scratchParent / "candidates",
    stableName = stable)
  if not cand.ok:
    result.ok = false
    result.status = "candidate_prepare_failed"
    result.message = cand.message
    result.effectStatus = "absent"
    return
  result.candidateRoot = cand.path
  result.candidateIdentity = %*{
    "project_id": doc.projectId,
    "step_id": stepKey,
    "attempt_id": attemptKey,
    "base_commit": basePrep.baseCommit,
    "candidate_root": cand.path,
    "private_base": basePrep.privateBase,
    "source_root": absolutePath(sourceRoot),
    "resume_kind": resumeKind
  }
  result.effectStatus = "indeterminate"

  let roleName =
    if step.assignedRole.strip().len > 0: step.assignedRole.strip()
    else: "coder"
  let roleBind = resolveRoleBinding(roleName)
  let binding = withEffectiveOutputBudget(roleBind.binding, "implementer")

  var needsCreate = false
  for f in scopeFiles:
    if not fileExists(cand.path / f):
      needsCreate = true
      break

  var toolRefs: seq[ToolRef] = @[
    toolRef("workSearch"), toolRef("workRead"), toolRef("workEdit")
  ]
  let shellCriteria = collectShellCriteria(step.criteria)
  if shellCriteria.len > 0:
    toolRefs.add(toolRef("workCommand"))
  if needsCreate:
    toolRefs.add(toolRef("workCreate"))

  ## Per-step leaf under project scope. Callers that inject a FileBudgetLedger
  ## must defineNestedScopes(leaf) before reserve (B2).
  let budgetScope = "default/" & doc.projectId & "/" & stepKey
  let spec = AgentSpec(
    roleId: roleId(roleName),
    binding: binding,
    tools: toolRefs,
    mandate: mandateRef(step.mandateKey),
    budgetScope: budgetScope,
    limits: RunLimits(
      maxSteps: (if req.maxSteps > 0: min(req.maxSteps, 16) else: 12),
      maxTokens: binding.maxTokens,
      timeoutMs: 120_000
    ),
    context: PrepOrder(
      schema: PrepOrderSchema,
      stage: "step",
      purpose: "tooled_coder",
      maxInputTokens: 8192,
      outputReserveTokens: 1024
    )
  )
  let host = HostServices(
    confirm: proc(creq: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(
        approved: true, commandId: creq.commandId, reason: "tooled_coder_auto"),
    ledger: req.budgetLedger,
    artifacts: req.artifactStore
  )
  let objective =
    if req.objective.len > 0: req.objective else: doc.objective
  let prompt = buildTooledSeedPrompt(step, mandate, scopeFiles, objective)

  var agentRes: AgentResult
  try:
    agentRes = req.runAgent(
      req.agentBuilder, cand.path, scopeFiles, needsCreate, shellCriteria,
      spec, host, prompt, TooledCoderSystemPrompt, resumeKind)
  except CatchableError as e:
    result.ok = false
    result.status = "tool_bind_failed"
    result.message = e.msg
    result.effectStatus = "indeterminate"
    result.apply = ApplyResult(
      ok: false, refuseCode: "tool_bind_failed", message: e.msg,
      mode: "tooled_candidate")
    return

  result.agent = agentRes
  result.provider = agentResultToProvider(agentRes, binding, req.route)
  if agentRes.accountingKind.len > 0:
    result.provider.accountingKind = agentRes.accountingKind
    result.provider.costKnown = agentRes.costKnown
    if agentRes.costMicroUsd.len > 0:
      result.provider.costMicroUsd = agentRes.costMicroUsd

  let changed = changedPathsAgainstBase(cand.path, basePrep.baseCommit)
  var violations: seq[string] = @[]
  for f in changed:
    if not pathInScope(f, scopeFiles, exclusions):
      violations.add(f)
  result.scopeViolations = violations

  let baseTreeRoot =
    if basePrep.privateBase.len > 0: basePrep.privateBase else: sourceRoot
  result.readableDiff = buildReadableTreeDiff(baseTreeRoot, cand.path, changed)

  var beforeBuf = ""
  var afterBuf = ""
  for f in changed.sorted():
    let src = baseTreeRoot / f
    let dst = cand.path / f
    if fileExists(src): beforeBuf.add(readFile(src))
    if fileExists(dst): afterBuf.add(readFile(dst))

  let refuse =
    if violations.len > 0: "scope_violation"
    elif not agentRes.ok: agentRes.status
    else: ""
  result.apply = ApplyResult(
    ok: agentRes.ok and violations.len == 0,
    identicalToOriginal: changed.len == 0,
    worktree: cand.path,
    targetFile: (if changed.len > 0: changed[0] else: ""),
    changedFiles: changed,
    appliedTreeId: $treeId("tree-sha256-" & simpleHash(afterBuf)),
    decision: agentRes.rawText,
    message:
      if violations.len > 0: "scope violation: " & violations.join(", ")
      elif not agentRes.ok: agentRes.error
      elif changed.len == 0: "tooled coder produced no file changes"
      else: "tooled coder candidate ready (" & $changed.len & " file(s))",
    beforeHash: simpleHash(beforeBuf),
    afterHash: simpleHash(afterBuf),
    mode: "tooled_candidate",
    editsApplied: changed.len,
    editDetails: changed,
    refuseCode: refuse,
    ambiguousEditIndex: 0
  )
  result.ok = result.apply.ok
  result.status =
    if not agentRes.ok: agentRes.status
    elif violations.len > 0: "scope_violation"
    elif changed.len == 0: "noop"
    else: "completed"
  result.message = result.apply.message
  result.effectStatus =
    if changed.len > 0: "confirmed"
    elif result.status == "noop": "absent"
    elif not agentRes.ok: "indeterminate"
    else: "absent"
  result.candidateIdentity{"effect_status"} = %result.effectStatus
  result.candidateIdentity{"changed_files"} = %changed
  result.agent.changedFiles = changed
  result.agent.candidateTree = cand.path
  result.agent.executionMode = "tooled"
  result.agent.resumeKind = resumeKind
