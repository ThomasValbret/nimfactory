## M9 Lot 2 — tooled coder domain helpers for projectStep.
## Pure project domain: no adapters / nimagent / sqlite / HTTP.
## Adapter binding of work* tools is injected via TooledAgentRunner.

import std/[os, osproc, strutils, sequtils, json, times, algorithm, tempfiles, streams, sets]
import nimfactory/contracts/[ports, ids, context, planning, agent_capabilities]
import nimfactory/agents/profile_catalog
import nimfactory/mission/[apply, provider]
import nimfactory/budget/budget
import ./types
import ./tree_id
import ./plan_context
import ./reflection
import ./recipe
import ./agent_knowledge
import ../artifacts/sha256

const
  ## M11 §3.2 — tooled coder system prompt (FR mandate + native tool contract).
  TooledCoderSystemPrompt* = """
Tu réalises le nœud de code présenté. Le mandat décrit les exigences, la base,
les zones où tu peux lire ou écrire et les vérifications disponibles.
Cherche d'abord les éléments inconnus utiles avec les outils de lecture. Les
fichiers explicitement requis dans le briefing font partie du résultat attendu.
Respecte les consignes applicables à la zone et cite la révision lue lors
d'une édition. Crée ou modifie au moyen des outils attribués. Vérifie les
modifications ensemble quand elles réalisent la même tâche.
Exécute les contrôles locaux approuvés qui apportent une information utile.
Indique les contrôles lancés et leurs résultats observés, puis les contrôles
qui restent à faire.
En cas de refus d'outil ou d'effet partiel incertain, arrête les écritures
concernées et indique le chemin, la cause et le dernier effet confirmé. Si le
problème exige un nouveau mandat ou une autre exigence, demande une révision
motivée.
Rends un résumé factuel et les références disponibles. Les outils réalisent
les changements et le moteur décide de la validation finale.
Prefer workSearch/workRead before edit. Use exact revisions from workRead in
workEdit. Do not emit ChangeSet JSON in tooled mode.
""".strip()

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
    budgetSeries*: int
    artifactStore*: ArtifactStore
    objective*: string
    runAgent*: TooledAgentRunner ## injected from compose / adapters
    stepId*: string
    attemptId*: string
    priorCandidate*: JsonNode ## reopen durable candidate on reconcile
    persistPrepared*: proc(identity: JsonNode) {.closure.} ## durable before first tool/model effect
    effectGuard*: proc(phase: string): string {.closure.}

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
  stepUsesNativeCoder(step, mandate, coderMode)

proc collectScopeFiles*(step: ProjectStep; mandate: JsonNode): seq[string] =
  var seen: seq[string] = @[]
  proc addPath(p: string) =
    let n = p.strip().replace('\\', '/')
    if n.len == 0 or n in seen: return
    if n.startsWith("/") or n.contains(".."): return
    seen.add(n)
  if step.targetFiles.len > 0:
    for p in step.targetFiles: addPath(p)
    return seen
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
  if not dirExists(root): return false
  let top = gitCapture(root, ["rev-parse", "--show-toplevel"])
  top.exitCode == 0 and
    normalizedPath(top.output.strip()) == normalizedPath(absolutePath(root))

proc resolveFullSha(root, rev: string): string =
  let r = gitCapture(root, ["rev-parse", "--verify", rev & "^{commit}"])
  if r.exitCode != 0: return ""
  r.output.strip().toLowerAscii()

proc gitListedPaths(root: string; args: seq[string]): seq[string] =
  ## Git's NUL-delimited paths are not shell words or porcelain display names.
  let process = startProcess("git", workingDir = root,
    args = @["--no-optional-locks"] & args,
    options = {poUsePath, poStdErrToStdOut})
  defer: process.close()
  let raw = process.outputStream.readAll()
  if process.waitForExit() != 0:
    raise newException(IOError, "cannot enumerate source Git paths: " & raw)
  let fields = raw.split('\0')
  if fields[^1].len != 0:
    raise newException(IOError, "invalid NUL-delimited Git path listing")
  var seen = initHashSet[string]()
  for i in 0 ..< fields.len - 1:
    if fields[i].len == 0:
      raise newException(IOError, "empty Git path in snapshot selection")
    if fields[i] notin seen:
      seen.incl(fields[i])
      result.add(fields[i])
  result.sort()

proc currentGitFiles(root: string): seq[string] =
  let deleted = toHashSet(gitListedPaths(root, @["ls-files", "-z", "--deleted"]))
  for rel in gitListedPaths(root, @["ls-files", "-z", "--cached", "--others",
                                   "--exclude-standard"]):
    if rel in deleted: continue
    let parts = rel.split('/')
    if pathSkipped(rel) or "oracle" in parts or "node_modules" in parts:
      continue
    if '\\' in rel or '\n' in rel or '\r' in rel or '\t' in rel:
      raise newException(IOError, "unsupported Git snapshot path: " & rel)
    let target = validateCandidateRelPath(root, rel)
    if not target.ok:
      raise newException(IOError, target.err)
    let info = getFileInfo(target.absPath, followSymlink = false)
    if info.kind != pcFile or info.isSpecial:
      raise newException(IOError, "Git snapshot requires regular files: " & rel)
    result.add(rel)

proc sourceStatus(root: string): string =
  let r = gitCapture(root, ["--no-optional-locks", "status", "--porcelain=v1", "-uall"])
  if r.exitCode != 0:
    raise newException(IOError, "cannot inspect source Git state: " & r.output)
  r.output

proc captureCurrentGitFiles(root, privateBase: string): JsonNode =
  ## No checkout/reset/stash or writes in the owner's Git repository.
  let head = resolveFullSha(root, "HEAD")
  let status = sourceStatus(root)
  let files = currentGitFiles(root)
  for rel in files:
    let target = validateCandidateRelPath(root, rel)
    if not target.ok:
      raise newException(IOError, target.err)
    let source = target.absPath
    let dest = privateBase / rel
    let info = getFileInfo(source, followSymlink = false)
    if info.kind != pcFile or info.isSpecial:
      raise newException(IOError, "Git snapshot requires regular files: " & rel)
    createDir(parentDir(dest))
    copyFile(source, dest)
    setFilePermissions(dest, getFilePermissions(source))
  # Re-enumerate the source and verify the bytes copied. Any observed drift
  # must stop before an agent is admitted. This is not a filesystem-wide lock.
  if currentGitFiles(root) != files or resolveFullSha(root, "HEAD") != head or
     sourceStatus(root) != status:
    raise newException(IOError, "source Git workspace changed during snapshot")
  for rel in files:
    let source = root / rel
    let dest = privateBase / rel
    let target = validateCandidateRelPath(root, rel)
    if not target.ok:
      raise newException(IOError, target.err)
    let info = getFileInfo(source, followSymlink = false)
    if info.kind != pcFile or info.isSpecial or
       sha256Hex(readFile(source)) != sha256Hex(readFile(dest)) or
       getFilePermissions(source) != getFilePermissions(dest):
      raise newException(IOError, "source file changed during snapshot: " & rel)
  var excluded = newJArray()
  for name in SkipTreeNames: excluded.add(%name)
  for name in ["oracle", "node_modules"]: excluded.add(%name)
  %*{"kind": "git_working_tree", "source_head": head,
     "source_git_status": status, "included_files": files,
     "excluded_segments": excluded, "ignored_untracked_excluded": true,
     "tree_hash": tree_id.treeFingerprint(privateBase)}

proc ensurePrivateGitBase*(
    sourceRoot, scratchParent: string; sourceSnapshot: var JsonNode
): tuple[ok: bool; repoRoot, baseCommit, privateBase, message: string] =
  ## Every fresh attempt owns its base. Never erase a previous base by PID.
  let src = normalizedPath(absolutePath(sourceRoot))
  let scratch = normalizedPath(absolutePath(scratchParent))
  sourceSnapshot = nil
  if not dirExists(src) or symlinkExists(src):
    return (false, "", "", "", "snapshot requires an existing non-symlink source directory")
  if scratch == src or scratch.startsWith(src & $DirSep):
    return (false, "", "", "", "snapshot scratch must be outside source")
  createDir(scratch)
  let privateBase = createTempDir("private_base_", "", scratch)
  let gitSource = isGitRepo(src)
  try:
    if gitSource:
      sourceSnapshot = captureCurrentGitFiles(src, privateBase)
    else:
      copyRepoToWorktree(src, privateBase)
  except CatchableError as e:
    return (false, "", "", privateBase, "cannot capture source snapshot: " & e.msg)
  # Commit the private snapshot in its own repository. The original HEAD is
  # provenance, not the base commit of the captured working-tree bytes.
  for args in [@["init", "--template="], @["config", "user.email", "nimfactory@local"],
               @["config", "user.name", "nimfactory"], @["config", "core.autocrlf", "false"],
               @["config", "commit.gpgsign", "false"]]:
    let r = gitCapture(privateBase, args)
    if r.exitCode != 0:
      return (false, "", "", privateBase, "failed to prepare private base: " & r.output)
  # Git sources already underwent explicit ignored-untracked filtering.
  # Force-add preserves tracked files that now match a copied ignore rule.
  let addArgs = if gitSource: @["add", "-f", "-A"] else: @["add", "-A"]
  let added = gitCapture(privateBase, addArgs)
  if added.exitCode != 0:
    return (false, "", "", privateBase, "failed to stage private base: " & added.output)
  let commit = gitCapture(privateBase,
    ["commit", "--no-gpg-sign", "--allow-empty", "-m", "nf-private-base"])
  if commit.exitCode != 0:
    return (false, "", "", privateBase,
            "failed to create private base commit: " & commit.output.strip())
  let head = resolveFullSha(privateBase, "HEAD")
  if head.len == 0:
    return (false, "", "", privateBase, "private base HEAD unresolved")
  if gitSource and tree_id.treeFingerprint(privateBase) != sourceSnapshot{"tree_hash"}.getStr:
    return (false, "", "", privateBase, "private Git base changed captured bytes")
  (true, privateBase, head, privateBase, "private local base created")

proc ensurePrivateGitBase*(
    sourceRoot, scratchParent: string
): tuple[ok: bool; repoRoot, baseCommit, privateBase, message: string] =
  var sourceSnapshot: JsonNode
  ensurePrivateGitBase(sourceRoot, scratchParent, sourceSnapshot)

proc stableCandidateName*(projectId, stepId, attemptId: string; planVersion = 0): string =
  ## A lease's epoch restarts at att-1 for each plan version. Keep the
  ## three-argument identity for callers handling pre-versioned candidates.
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
  var identity = %*[projectId, stepId, attemptId]
  if planVersion > 0: identity.add(%planVersion)
  "candidate_" & parts.join("_") & "_" & sha256Hex($identity)[0 .. 15]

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
    let owner = gitCapture(wt, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
    let expected = gitCapture(repoRoot, ["rev-parse", "--path-format=absolute", "--git-common-dir"])
    if head.len > 0 and head == baseCommit.toLowerAscii() and
       owner.exitCode == 0 and expected.exitCode == 0 and
       normalizedPath(owner.output.strip()) == normalizedPath(expected.output.strip()):
      return (true, wt, "reopened durable candidate")
    return (false, wt, "existing candidate identity mismatch; preserved for reconciliation")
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
    objective: string;
    agentsMd = "";
    baseRef = "";
    candidateRef = "";
    exclusions: seq[string] = @[];
    checkTasks: seq[string] = @[];
    dependencyProofs: seq[string] = @[];
    failureDiag = "";
    stepCeiling = 0
): string =
  ## M11 §3.2: sections tâche / obligations / exclusions / base / consignes /
  ## vérifications / preuves / échec. Named obligations stay visible even when
  ## absent from repo map; write scope still enforced by work* tools.
  var lines: seq[string] = @[]
  lines.add("## Tâche")
  lines.add("Step: " & step.id & " — " & step.title)
  if objective.len > 0:
    lines.add("Objective:\n" & objective.strip())
  if not mandate.isNil and mandate.kind == JObject:
    let goal = mandate{"goal"}.getStr
    if goal.len > 0: lines.add("Mandate goal:\n" & goal)
    if step.taskGoal.len > 0: lines.add("Task goal: " & step.taskGoal)
    if step.groupPath.len > 0: lines.add("Subplan: " & step.groupPath.join(" / "))

  if step.agentProfile != nil and not step.agentProfile{"allow_shell"}.getBool(true):
    lines.add("Shell agent désactivé pour ce mandat; les contrôles du moteur restent obligatoires.")
  lines.add("## Obligations")
  var namedObl: seq[string] = @[]
  for c in step.criteria:
    let cl = c.strip()
    if cl.len > 0: namedObl.add(cl)
  if not mandate.isNil and mandate.kind == JObject:
    let ef = mandate{"expected_files"}
    if not ef.isNil and ef.kind == JArray:
      for it in ef:
        let p = it.getStr.strip()
        if p.len > 0 and ("file_exists:" & p) notin namedObl:
          namedObl.add("file_exists:" & p)
  if namedObl.len == 0:
    lines.add("(none explicit)")
  else:
    for o in namedObl: lines.add("- " & o)
  ## Only list paths that are true obligations (criteria / expected_files),
  ## not the broader files_likely scope used for tool allowlists (discovery-first).
  var requiredPaths: seq[string] = @[]
  for o in namedObl:
    for prefix in ["file_exists:", "file_created:", "file:"]:
      if o.toLowerAscii.startsWith(prefix):
        let p = o[prefix.len .. ^1].strip()
        if p.len > 0 and p notin requiredPaths: requiredPaths.add(p)
  if not mandate.isNil and mandate.kind == JObject:
    let ef = mandate{"expected_files"}
    if not ef.isNil and ef.kind == JArray:
      for it in ef:
        let p = it.getStr.strip()
        if p.len > 0 and p notin requiredPaths: requiredPaths.add(p)
  if step.targetFiles.len > 0:
    lines.add("Périmètre explicite autorisé (pas une obligation de création):")
    for f in scopeFiles: lines.add("- " & f)
  if requiredPaths.len > 0:
    lines.add("Fichiers explicitement requis (résultat attendu):")
    for f in requiredPaths: lines.add("- " & f)

  lines.add("## Exclusions")
  var excl = exclusions
  if not mandate.isNil and mandate.kind == JObject:
    let ex = mandate{"exclusions"}
    if not ex.isNil and ex.kind == JArray:
      for it in ex:
        let p = it.getStr.strip()
        if p.len > 0 and p notin excl: excl.add(p)
  if excl.len == 0: lines.add("(none)")
  else:
    for p in excl: lines.add("- " & p)

  lines.add("## Base / candidat")
  if baseRef.len > 0: lines.add("base: " & baseRef)
  if candidateRef.len > 0: lines.add("candidate: " & candidateRef)
  if baseRef.len == 0 and candidateRef.len == 0:
    lines.add("base/candidate: enforced by tools (discover with workSearch/workRead)")
  if stepCeiling > 0:
    lines.add("step_ceiling / max inferences: " & $stepCeiling)

  lines.add("## Consignes applicables")
  if agentsMd.strip().len > 0:
    let excerpt = agentsMd.strip()
    let cap = min(excerpt.len, 6000)
    lines.add(excerpt[0 ..< cap])
    if excerpt.len > cap: lines.add("…(tronqué; référence AGENTS.md complète en dépôt)")
  else:
    lines.add("(aucune AGENTS.md sélectionnée — respecter le mandat)")

  lines.add("## Tâches de vérification")
  var checks = checkTasks
  if not mandate.isNil and mandate.kind == JObject:
    let constraints = mandate{"constraints"}
    if not constraints.isNil and constraints.kind == JArray:
      for c in constraints:
        let s = c.getStr.strip()
        if s.len > 0 and s notin checks: checks.add(s)
  for c in step.criteria:
    let cl = c.strip().toLowerAscii()
    if not (cl.startsWith("file_exists:") or cl.startsWith("file_created:") or
            cl.startsWith("file:")):
      if c.strip() notin checks: checks.add(c.strip())
  if checks.len == 0: lines.add("(aucune tâche de vérification déclarée)")
  else:
    for c in checks: lines.add("- " & c)

  lines.add("## Preuves de dépendance")
  if dependencyProofs.len == 0: lines.add("(aucune)")
  else:
    for p in dependencyProofs: lines.add("- " & p)

  lines.add("## Échec éventuel / reprise")
  if failureDiag.strip().len > 0:
    lines.add(failureDiag.strip())
  else:
    lines.add("(aucune)")

  lines.add("Authorized write paths are enforced by tools — do not invent paths outside the mandate.")
  lines.add("Return a short factual summary of edits and check outcomes when done.")
  lines.join("\n")

proc dependencyBriefing*(doc: ProjectDoc; step: ProjectStep): seq[string] =
  ## Direct dependencies only, compact references and observed statuses.
  for id in step.dependsOn:
    for dep in doc.steps:
      if dep.id != id: continue
      let tree = dep.result{"accepted_tree_ref"}.getStr
      let hash = dep.result{"accepted_tree_hash"}.getStr
      var state = "not_verified"
      if dep.status == ssDone and tree.len > 0 and hash.len > 0 and dirExists(tree):
        try:
          state = if tree_id.treeFingerprint(tree) == hash: "historical_tree_matches" else: "stale"
        except CatchableError: state = "unavailable"
      elif dep.status == ssDone and dep.result{"typed_kind"}.getStr == "prep":
        state = "prep_observation"
      var line = id & " status=" & $dep.status & " evidence=" & state
      if hash.len > 0: line.add(" tree_hash=" & hash)
      if dep.result{"base_fingerprint"}.getStr.len > 0:
        line.add(" base_fingerprint=" & dep.result{"base_fingerprint"}.getStr)
      for check in dep.result{"verify","check_results"}.getElems:
        let summary = " " & check{"check_id"}.getStr & ":" & check{"status"}.getStr & "/" & check{"outcome"}.getStr
        if line.len + summary.len <= 700: line.add(summary)
      result.add(line)
      break

proc coderCheckBriefing*(root: string; step: ProjectStep): seq[string] =
  result = step.criteria
  let loaded = tryLoadProjectRecipe(root)
  if loaded.found:
    for check in recipeCheckSpecs(loaded.recipe, step.criteria, includeImplicitBuildRun = true):
      let id = $check.checkId
      if id in step.criteria:
        var line = "recipe check " & id
        if check.cmd.len > 0: line.add(" argv=" & $(%check.cmd))
        result.add(line)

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

proc canVerifySuspendedCandidate*(agent: AgentResult; changed, violations, criteria: seq[string]): bool =
  ## A limit is a scheduling outcome, not a proof failure. Admit only an
  ## observed delta with explicit checks after a known SDK iteration stop.
  ## Never promote a provider/transport/policy error or a scope violation.
  not agent.ok and agent.status == "rsSuspended" and
    agent.stopReason == "max_steps_reached" and agent.costKnown and
    changed.len > 0 and violations.len == 0 and criteria.len > 0

proc tooledEffectStatus*(agent: AgentResult; changed: seq[string];
    verifySuspended: bool; status: string): string =
  ## A delta after timeout/lost authority cannot establish the outcome of
  ## all effects, especially an already launched approved command.
  if not agent.ok and not verifySuspended and agent.brokerSends > 0 and
      (not agent.costKnown or agent.stopReason in
        ["lease_conflict", "aborted", "stale_plan_version", "effect_guard_unavailable", "profile_timeout"]):
    "indeterminate"
  elif changed.len > 0: "confirmed"
  elif status == "noop" or agent.brokerSends == 0: "absent"
  elif not agent.ok: "indeterminate"
  else: "absent"

proc restrictedAgentIterations*(step: ProjectStep; requested: int): int =
  let ceiling = if requested > 0: min(requested, 16) else: 12
  let local = step.agentProfile{"max_iterations"}.getInt(ceiling)
  min(ceiling, max(1, local))

proc restrictedShellCriteria*(step: ProjectStep): seq[string] =
  if not step.agentProfile{"allow_shell"}.getBool(true): return @[]
  collectShellCriteria(step.criteria)

type HostCoderComposition* = object
  profileId*, profileVersion*, reason*, unavailableOptionalCapability*: string
  maxIterations*, maxToolCalls*, maxInputTokens*, maxOutputTokens*: int
  timeoutMs*: int64
  scopeCount*, missingCount*: int
  needsCreate*, commandEnabled*: bool

proc resolveHostCoderComposition*(step: ProjectStep; scopeCount, missingCount: int;
                                  hasApprovedCommands: bool; requestedIterations,
                                  requestedOutput: int; recovery = false): HostCoderComposition =
  ## Host measures the actual candidate, never accepts a model's cost estimate.
  ## Default savings only on an explicit single-file fresh mandate; uncertain
  ## scopes and recovery retain the established ceiling. Operator ceilings win.
  if scopeCount < 0 or missingCount < 0 or missingCount > scopeCount:
    raise newException(ValueError, "invalid observed file counts")
  result.scopeCount = scopeCount
  result.missingCount = missingCount
  result.needsCreate = missingCount > 0
  let wantsCommand = hasApprovedCommands and step.agentProfile{"allow_shell"}.getBool(true)
  let chosen = chooseCoderProfileV1(result.needsCreate, wantsCommand)
  result.profileId = chosen.profileId
  result.profileVersion = chosen.version
  result.unavailableOptionalCapability = chosen.unavailableOptionalCapability
  result.commandEnabled = wantsCommand and not result.needsCreate
  let entry = lookupBuiltinAgentProfileV1(result.profileId, result.profileVersion)
  if not entry.found or entry.entry.state != "route_candidate":
    raise newException(ValueError, "host-selected coder profile unavailable")
  let ceiling = entry.entry.profile.limits
  var iterations = restrictedAgentIterations(step, requestedIterations)
  result.reason = "default_or_restrictive_mandate"
  if requestedIterations > 0:
    result.reason = "operator_ceiling"
  elif recovery:
    result.reason = "recovery_preserves_ceiling"
  elif step.targetFiles.len == 1 and scopeCount == 1 and not result.commandEnabled and
       step.agentProfile{"max_iterations"}.isNil:
    iterations = min(iterations, 8)
    result.reason = "explicit_single_file_fresh"
  result.maxIterations = min(iterations, ceiling.maxInferences)
  result.maxToolCalls = min(ceiling.maxToolCalls, max(16, 8 * result.maxIterations))
  result.maxToolCalls = min(result.maxToolCalls,
    max(1, step.agentProfile{"max_tool_calls"}.getInt(result.maxToolCalls)))
  result.maxInputTokens = ceiling.maxInputTokens
  result.maxOutputTokens = if requestedOutput > 0:
      min(requestedOutput, ceiling.maxOutputTokens)
    else: ceiling.maxOutputTokens
  result.maxOutputTokens = min(result.maxOutputTokens,
    max(1, step.agentProfile{"max_output_tokens"}.getInt(result.maxOutputTokens)))
  result.timeoutMs = ceiling.timeoutMs

proc hostCoderCompositionToJson*(p: HostCoderComposition): JsonNode =
  %*{"schema":"nimfactory.host-coder-composition/0.1",
    "profile_id":p.profileId,"profile_version":p.profileVersion,
    "reason":p.reason,"scope_count":p.scopeCount,"missing_count":p.missingCount,
    "needs_create":p.needsCreate,"command_enabled":p.commandEnabled,
    "max_iterations":p.maxIterations,"max_tool_calls":p.maxToolCalls,
    "max_input_tokens":p.maxInputTokens,"max_output_tokens":p.maxOutputTokens,
    "timeout_ms":p.timeoutMs}

proc addSkillRequest*(requests: var seq[CapabilityRequest]; id: string; required = false) =
  # A required occurrence dominates an optional occurrence, never the reverse.
  for request in requests.mitems:
    if request.id == id:
      request.required = request.required or required
      return
  requests.add(CapabilityRequest(id: id, required: required))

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

  let profileError = validateAgentProfile(step.agentProfile)
  if profileError.len > 0:
    result.status = "invalid_agent_profile"
    result.message = profileError
    result.effectStatus = "absent"
    return
  let scopeFiles = collectScopeFiles(step, mandate)
  var exclusions = collectExclusions(mandate, @[])
  if hasObjectiveContract(doc.objectiveContract):
    for p in doc.objectiveContract.excludedPaths:
      if p notin exclusions: exclusions.add(p)

  if step.targetFiles.len > 0:
    if scopeFiles.len != step.targetFiles.len or scopeFiles.anyIt(not pathInScope(it, scopeFiles, exclusions)):
      result.status = "invalid_task_scope"
      result.message = "explicit task scope contains excluded or invalid paths"
      result.effectStatus = "absent"
      return

  var scratchParent = absolutePath(
    if req.worktree.len > 0: req.worktree
    elif req.artifactDir.len > 0: req.artifactDir / "coder_scratch"
    else: getTempDir() / ("nf_coder_" & sha256Hex(doc.projectId)[0 .. 15]))
  let source = normalizedPath(absolutePath(sourceRoot))
  scratchParent = normalizedPath(scratchParent)
  # Do not recursively copy a source into its own descendants.
  if scratchParent == source or scratchParent.startsWith(source & $DirSep):
    scratchParent = getTempDir() / ("nf_coder_" & sha256Hex(source & "\n" & doc.projectId)[0 .. 23])
  createDir(scratchParent)

  let attemptKey =
    if req.attemptId.strip().len > 0: req.attemptId.strip()
    elif resumeKind.len > 0: resumeKind
    else: "att-live"
  let stepKey =
    if req.stepId.strip().len > 0: req.stepId.strip()
    else: step.id
  let prior = req.priorCandidate
  let reopenPath = if prior.isNil: "" else: prior{"candidate_root"}.getStr
  var basePrep: tuple[ok: bool; repoRoot, baseCommit, privateBase, message: string]
  var sourceSnapshot: JsonNode
  var stable = stableCandidateName(doc.projectId, stepKey, attemptKey, doc.currentPlanVersion)
  # Never rebind an explicit recovery to a different plan. Legacy receipts
  # reopen by their recorded path under the same base and postimage checks.
  if resumeKind.len > 0 and prior != nil and prior.kind == JObject and
     prior.hasKey("plan_version") and
     prior{"plan_version"}.getInt(-1) != doc.currentPlanVersion:
    result.status = "candidate_identity_conflict"
    result.message = "recorded candidate belongs to a different plan version; preserved"
    result.effectStatus = "indeterminate"
    return
  if resumeKind.len > 0 and reopenPath.len > 0:
    let baseRoot = prior{"private_base"}.getStr
    let baseHash = prior{"base_tree_hash"}.getStr
    let repoRoot = prior{"repo_root"}.getStr
    let commit = prior{"base_commit"}.getStr
    let recordedCandidateHash = prior{"candidate_tree_hash"}.getStr
    if prior{"project_id"}.getStr != doc.projectId or
       prior{"step_id"}.getStr != stepKey or
       prior{"source_root"}.getStr != source or
       normalizedPath(absolutePath(reopenPath)) != normalizedPath(scratchParent / "candidates" / extractFilename(reopenPath)) or
       not dirExists(reopenPath) or not dirExists(baseRoot) or
       not dirExists(repoRoot) or baseHash.len == 0 or commit.len == 0 or
       tree_id.treeFingerprint(baseRoot) != baseHash or
       resolveFullSha(baseRoot, "HEAD") != commit or
       (recordedCandidateHash.len > 0 and tree_id.treeFingerprint(reopenPath) != recordedCandidateHash):
      result.status = "candidate_identity_conflict"
      result.message = "recorded candidate/base missing, changed or outside its workspace; preserved"
      result.effectStatus = "indeterminate"
      return
    if prior{"effect_status"}.getStr == "indeterminate" and
       (recordedCandidateHash.len == 0 or prior{"agent_profile_resolved"}{"shell_criteria"}.len > 0):
      result.status = "candidate_reconciliation_required"
      result.message = "interrupted candidate lacks a durable postimage or may have opaque command effects; reconcile before relaunch"
      result.effectStatus = "indeterminate"
      result.candidateRoot = reopenPath
      return
    basePrep = (true, repoRoot, commit, baseRoot, "recorded base reopened")
    sourceSnapshot = prior{"source_snapshot"}
    stable = extractFilename(reopenPath)
  elif resumeKind == "reconcile_attempt" and not prior.isNil and
       prior{"effect_status"}.getStr == "indeterminate" and
       not prior{"pre_effect_only"}.getBool(false):
    result.status = "candidate_identity_unknown"
    result.message = "legacy interrupted attempt has no durable candidate identity; explicit reconciliation required"
    result.effectStatus = "indeterminate"
    return
  else:
    basePrep = ensurePrivateGitBase(source, scratchParent / "bases", sourceSnapshot)
  if not basePrep.ok:
    result.status = "candidate_base_failed"
    result.message = basePrep.message
    result.effectStatus = "absent"
    return
  result.privateBaseRoot = basePrep.privateBase
  result.baseCommit = basePrep.baseCommit

  let cand = preparePrivateCandidate(
    basePrep.repoRoot, basePrep.baseCommit, scratchParent / "candidates",
    stableName = stable)
  if not cand.ok:
    result.ok = false
    result.status = "candidate_prepare_failed"
    result.message = cand.message
    result.effectStatus = "indeterminate"
    return
  result.candidateRoot = cand.path
  if (resumeKind.len == 0 or reopenPath.len == 0) and not sourceSnapshot.isNil and
     sourceSnapshot{"kind"}.getStr == "git_working_tree" and
     tree_id.treeFingerprint(cand.path) != sourceSnapshot{"tree_hash"}.getStr:
    result.status = "candidate_capture_mismatch"
    result.message = "candidate checkout differs from captured working-tree bytes"
    result.effectStatus = "absent"
    return
  ## SDK pin has no durable session restore: even reconcile/resume_kind stays
  ## session_continuity=fresh so an empty newAgent never fakes mission resume.
  let sessionContinuity =
    if resumeKind.len > 0: "fresh"
    else: "none"
  result.candidateIdentity = %*{
    "project_id": doc.projectId,
    "plan_version": doc.currentPlanVersion,
    "step_id": stepKey,
    "attempt_id": attemptKey,
    "base_commit": basePrep.baseCommit,
    "candidate_root": cand.path,
    "private_base": basePrep.privateBase,
    "base_tree_hash": tree_id.treeFingerprint(basePrep.privateBase),
    "repo_root": basePrep.repoRoot,
    "source_root": source,
    "origin_attempt_id": (if reopenPath.len > 0: prior{"origin_attempt_id"}.getStr(prior{"attempt_id"}.getStr) else: attemptKey),
    "effect_status": "indeterminate",
    "resume_kind": resumeKind,
    "session_continuity": sessionContinuity
  }
  if not sourceSnapshot.isNil:
    result.candidateIdentity["source_snapshot"] = sourceSnapshot
  result.effectStatus = "indeterminate"

  let roleName =
    if step.assignedRole.strip().len > 0: step.assignedRole.strip()
    else: "coder"
  let roleBind = resolveRoleBinding(roleName)
  var binding = withEffectiveOutputBudget(roleBind.binding, "implementer")
  var missingCount = 0
  for f in scopeFiles:
    if not fileExists(cand.path / f): inc missingCount
  let shellCriteria = restrictedShellCriteria(step)
  let policy = resolveHostCoderComposition(step, scopeFiles.len, missingCount,
    shellCriteria.len > 0, req.maxSteps, binding.maxTokens,
    recovery = resumeKind.len > 0)
  binding.maxTokens = policy.maxOutputTokens
  let needsCreate = policy.needsCreate

  var toolRefs: seq[ToolRef] = @[
    toolRef("workSearch"), toolRef("workRead"), toolRef("workEdit")
  ]
  # The pinned SDK project-creation profile has no workCommand. Record
  # it as optional when desired; engine checks remain independent.
  if policy.commandEnabled:
    toolRefs.add(toolRef("workCommand"))
  if needsCreate:
    toolRefs.add(toolRef("workCreate"))

  ## Per-step leaf under project scope. Ensure nested scopes when FileBudgetLedger.
  let budgetScope = projectScope(doc.projectId, req.budgetSeries) & "/" & stepKey
  if req.budgetLedger of FileBudgetLedger:
    ensureBudgetLeaf(FileBudgetLedger(req.budgetLedger), budgetScope)
  let memory = selectProjectKnowledge(doc,
    step.title & " " & step.taskGoal & " " & mandate{"goal"}.getStr & " " &
      scopeFiles.join(" ") & " " & step.criteria.join(" "),
    tree_id.treeFingerprint(source), exclusions)
  var skillRequests: seq[CapabilityRequest] = @[]
  # Optional defaults are tied to the actual task tools; required requests may
  # never grant their prerequisites. Host tool admission remains authoritative.
  if needsCreate:
    addSkillRequest(skillRequests, "skill:create-files")
  else:
    addSkillRequest(skillRequests, "skill:revision-edit")
  if policy.commandEnabled:
    addSkillRequest(skillRequests, "skill:verify-command")
  for name in step.agentProfile{"skills"}.getElems:
    addSkillRequest(skillRequests, "skill:" & name.getStr)
  for name in step.agentProfile{"required_skills"}.getElems:
    addSkillRequest(skillRequests, "skill:" & name.getStr, required = true)
  let spec = AgentSpec(
    roleId: roleId(roleName),
    profileId: policy.profileId, profileVersion: policy.profileVersion,
    instanceId: doc.projectId & "/" & stepKey & "/" & attemptKey,
    capabilityRequests: skillRequests,
    knowledgeFragments: memory.fragments,
    binding: binding,
    tools: toolRefs,
    capabilityPolicy: CapabilityPolicy(restricted: true,
      allowedEffects: (if policy.commandEnabled: {ceRead, ceWrite, ceExecute}
                       else: {ceRead, ceWrite})),
    excludedPaths: exclusions,
    mandate: mandateRef(step.mandateKey),
    budgetScope: budgetScope,
    limits: RunLimits(
      maxSteps: policy.maxIterations,
      maxTokens: policy.maxOutputTokens,
      maxToolCalls: policy.maxToolCalls,
      timeoutMs: policy.timeoutMs
    ),
    context: PrepOrder(
      schema: PrepOrderSchema,
      stage: "step",
      purpose: "tooled_coder",
      maxInputTokens: policy.maxInputTokens + max(1024, binding.maxTokens),
      outputReserveTokens: max(1024, binding.maxTokens)
    )
  )
  # Persist actual resolved capabilities, never a model-authored claim.
  result.candidateIdentity["agent_profile_resolved"] = %*{
    "role": roleName, "tools": toolRefs.mapIt($it),
    "profile_id": spec.profileId, "profile_version": spec.profileVersion,
    "instance_id": spec.instanceId,
    "unavailable_optional_capability": policy.unavailableOptionalCapability,
    "optional_tools": spec.optionalTools.mapIt($it),
    "max_iterations": spec.limits.maxSteps,
    "max_tool_calls": spec.limits.maxToolCalls,
    "host_composition": hostCoderCompositionToJson(policy),
    "shell_criteria": (if needsCreate: newJArray() else: %shellCriteria), "write_scope": scopeFiles,
    "budget_scope": budgetScope
  }
  result.candidateIdentity["project_knowledge_selection"] = memory.receipt
  let host = HostServices(
    confirm: proc(creq: ConfirmRequest): ConfirmDecision =
      ConfirmDecision(
        approved: true, commandId: creq.commandId, reason: "tooled_coder_auto"),
    ledger: req.budgetLedger,
    artifacts: req.artifactStore,
    effectGuard: req.effectGuard
  )
  let objective =
    if req.objective.len > 0: req.objective else: doc.objective
  let agentsBody = loadScopedAgentsMd(cand.path, scopeFiles, maxBytes = 6000)
  # Prior step object survives the journal's running-state replacement.
  var failedDoc = doc
  failedDoc.steps = @[step]
  let currentFailure = buildFailureReceiptSummary(failedDoc, maxBytes = 2000)
  let failure = if currentFailure.len > 0: currentFailure
                else: step.result{"revision_feedback"}.getStr
  let proofs = dependencyBriefing(doc, step)
  let checks = coderCheckBriefing(cand.path, step)
  let prompt = buildTooledSeedPrompt(
    step, mandate, scopeFiles, objective,
    agentsMd = agentsBody,
    baseRef = result.privateBaseRoot,
    candidateRef = cand.path,
    exclusions = exclusions,
    checkTasks = checks,
    dependencyProofs = proofs,
    failureDiag = failure,
    stepCeiling = spec.limits.maxSteps)

  # Persist complete identity under the live lease before constructing any
  # mutating agent. Failure to publish the identity means zero provider/tool effects.
  if req.persistPrepared != nil:
    try:
      req.persistPrepared(result.candidateIdentity.copy())
    except CatchableError as e:
      result.status = "candidate_persist_failed"
      result.message = e.msg
      result.effectStatus = "absent"
      return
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
  if agentRes.capabilityReceipt != nil:
    result.candidateIdentity["capability_resolution"] = agentRes.capabilityReceipt
  if agentRes.contextReceipt != nil:
    result.candidateIdentity["sdk_context_manifest"] = agentRes.contextReceipt
  if agentRes.executionReceipts != nil:
    result.candidateIdentity["provider_executions"] = agentRes.executionReceipts
  if agentRes.normalizationReceipt != nil:
    result.candidateIdentity["normalization"] = agentRes.normalizationReceipt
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

  let baseTreeRoot = basePrep.privateBase
  result.readableDiff = buildReadableTreeDiff(baseTreeRoot, cand.path, changed)

  var beforeBuf = ""
  var afterBuf = ""
  for f in changed.sorted():
    let src = baseTreeRoot / f
    let dst = cand.path / f
    if fileExists(src): beforeBuf.add(readFile(src))
    if fileExists(dst): afterBuf.add(readFile(dst))

  let verifySuspended = canVerifySuspendedCandidate(agentRes, changed, violations, step.criteria)
  let refuse =
    if violations.len > 0: "scope_violation"
    elif not agentRes.ok and not verifySuspended: agentRes.status
    else: ""
  result.apply = ApplyResult(
    ok: (agentRes.ok or verifySuspended) and violations.len == 0,
    identicalToOriginal: changed.len == 0,
    worktree: cand.path,
    targetFile: (if changed.len > 0: changed[0] else: ""),
    changedFiles: changed,
    appliedTreeId: $treeId("tree-sha256-" & simpleHash(afterBuf)),
    decision: agentRes.rawText,
    message:
      if violations.len > 0: "scope violation: " & violations.join(", ")
      elif verifySuspended: "SDK iteration limit; observed candidate requires independent verification"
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
    if violations.len > 0: "scope_violation"
    elif verifySuspended: "suspended_candidate_to_verify"
    elif not agentRes.ok: agentRes.status
    elif changed.len == 0: "noop"
    else: "completed"
  result.message = result.apply.message
  result.effectStatus = tooledEffectStatus(agentRes, changed, verifySuspended, result.status)
  result.candidateIdentity{"candidate_tree_hash"} = %tree_id.treeFingerprint(cand.path)
  result.candidateIdentity{"effect_status"} = %result.effectStatus
  result.candidateIdentity["agent_status"] = %agentRes.status
  result.candidateIdentity["agent_stop_reason"] = %agentRes.stopReason
  result.candidateIdentity["verify_suspended_candidate"] = %verifySuspended
  result.candidateIdentity["agent_usage"] = %*{"broker_sends": agentRes.brokerSends,
    "cost_known": agentRes.costKnown, "cost_microusd": agentRes.costMicroUsd,
    "accounting_kind": agentRes.accountingKind, "prompt_tokens": agentRes.promptTokens,
    "completion_tokens": agentRes.completionTokens}
  result.candidateIdentity{"changed_files"} = %changed
  if changed.len > 0:
    var effects = newJArray()
    for f in changed:
      effects.add(%*{"path": f, "status": "confirmed"})
    result.candidateIdentity{"confirmed_effects"} = effects
  else:
    result.candidateIdentity{"confirmed_effects"} = newJArray()
  result.agent.changedFiles = changed
  result.agent.candidateTree = cand.path
  result.agent.executionMode = "tooled"
  result.agent.resumeKind = resumeKind
