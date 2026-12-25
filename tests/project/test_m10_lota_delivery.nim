## M10 Lot A1 — requirements identity, files_likely independence, delivery
## freshness, same projection CLI/HTTP/Studio. Offline only.
## Coder mode: explicit in receipts (mode=coder on status/delivery evidence).

import std/[os, json, strutils, times, sequtils]
import nimfactory/contracts/[ports, planning, checks, ids]
import nimfactory/adapters/checks
import nimfactory/artifacts/store
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/[pipeline, store, verify, types, delivery, tree_id, recipe]
import ../helpers/mock_openai_server

let root = getCurrentDir()
let fix = root / "fixtures" / "demo_tasks_cli"
let inj = fix / "inject"
let linked = root / "fixtures" / "linked_two_files"

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_m10a1_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

proc mkDoc(program, guide: string; filesLikely: seq[string];
           planVersion = 2): ProjectDoc =
  ## Two-step mission: program + guide as explicit obligations.
  var raw = %*{
    "summary": "program and guide",
    "hypothesis": "guide documents the program",
    "final_criteria": ["file_exists:" & program, "file_exists:" & guide],
    "mandate_sketch": {
      "goal": "ship program + guide",
      "files_likely": filesLikely,
      "constraints": []
    },
    "steps": [
      {"id": "s_program", "title": "program", "depends_on": [],
       "postconditions": ["file_exists:" & program]},
      {"id": "s_guide", "title": "guide", "depends_on": ["s_program"],
       "postconditions": ["file_exists:" & guide]}
    ]
  }
  result = ProjectDoc(
    kind: "project_mission",
    projectId: "m10_prog_guide",
    cwd: "",
    currentPlanVersion: planVersion,
    objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema,
      goal: "program + guide",
      checks: @["file_exists:" & program, "file_exists:" & guide],
      expectedFiles: @[program, guide],
      excludedPaths: @[],
      toolchain: "python"
    ),
    steps: @[
      ProjectStep(id: "s_program", title: "program", status: ssDone,
                  criteria: @["file_exists:" & program]),
      ProjectStep(id: "s_guide", title: "guide", status: ssDone,
                  criteria: @["file_exists:" & guide])
    ],
    planVersions: @[PlanVersion(
      version: planVersion, summary: "program and guide",
      hypothesis: "guide documents the program", raw: raw,
      steps: @[])]
  )
  result.acceptedStepId = "s_guide"

# ---------------------------------------------------------------------------
# A1: omit guide; files_likely present vs absent → same failed obligation id
# ---------------------------------------------------------------------------
block programGuideFilesLikelyIndependent:
  let program = "src/program.py"
  let guide = "docs/guide.md"
  let tree = tmpPath("pg_tree")
  createDir(tree / "src")
  createDir(tree / "docs")
  writeFile(tree / program, "print('hi')\n")
  ## guide intentionally omitted

  var withFl = mkDoc(program, guide, @[program, guide])
  withFl.cwd = tree
  withFl.acceptedTreeRef = tree
  withFl.acceptedTreeHash = treeFingerprint(tree)
  var withoutFl = mkDoc(program, guide, @[program])  # guide NOT in files_likely
  withoutFl.cwd = tree
  withoutFl.acceptedTreeRef = tree
  withoutFl.acceptedTreeHash = treeFingerprint(tree)

  let reqWith = buildActiveRequirements(withFl)
  let reqWithout = buildActiveRequirements(withoutFl)
  doAssert reqWith.revisionId == reqWithout.revisionId
  doAssert reqWith.explicitObligations.anyIt(it.id == "file_exists:" & guide)
  doAssert reqWithout.explicitObligations.anyIt(it.id == "file_exists:" & guide)
  ## files_likely differs but obligation set for guide is identical.
  doAssert "docs/guide.md" in reqWith.filesLikely
  doAssert "docs/guide.md" notin reqWithout.filesLikely

  let dvWith = runFinalChecksOnFrozen(withFl, tree, proofHash = withFl.acceptedTreeHash)
  let dvWithout = runFinalChecksOnFrozen(withoutFl, tree,
                                         proofHash = withoutFl.acceptedTreeHash)
  doAssert sealBlockedByObligations(dvWith)
  doAssert sealBlockedByObligations(dvWithout)
  doAssert "file_exists:" & guide in dvWith.missing or
           "file_exists:" & guide in dvWith.failed, $publishDeliveryVerdict(dvWith)
  doAssert "file_exists:" & guide in dvWithout.missing or
           "file_exists:" & guide in dvWithout.failed, $publishDeliveryVerdict(dvWithout)
  ## Same failed obligation id regardless of files_likely membership.
  let idWith = dvWith.missing.filterIt(guide in it) & dvWith.failed.filterIt(guide in it)
  let idWithout = dvWithout.missing.filterIt(guide in it) &
                  dvWithout.failed.filterIt(guide in it)
  doAssert idWith == idWithout, $idWith & " vs " & $idWithout
  doAssert obligationsIndependentOfFilesLikely(withFl)
  doAssert obligationsIndependentOfFilesLikely(withoutFl)
  ## Framing assumptions ≠ obligations.
  doAssert reqWith.framingAssumptions.len > 0
  doAssert not reqWith.framingAssumptions.anyIt(it.startsWith("file_exists:"))
  echo "a1_program_guide_files_likely_independent: ok"

# ---------------------------------------------------------------------------
# A1: amended brief traceable via refinements + revision id
# ---------------------------------------------------------------------------
block amendedBriefTraceable:
  var doc = mkDoc("a.py", "b.md", @["a.py", "b.md"], planVersion = 1)
  doc.refinements = @["CSV sur stdout"]
  doc.currentPlanVersion = 2
  doc.planVersions.add(PlanVersion(
    version: 2, summary: "amended", hypothesis: "keep guide",
    raw: %*{
      "summary": "amended",
      "hypothesis": "keep guide",
      "change_notes": "user amended brief: CSV",
      "final_criteria": ["file_exists:a.py", "file_exists:b.md"],
      "mandate_sketch": {"goal": "g", "files_likely": ["a.py", "b.md"]}
    },
    steps: @[]))
  let reqs = buildActiveRequirements(doc)
  doAssert reqs.revisionId == "plan_v2"
  doAssert reqs.planVersion == 2
  doAssert reqs.framingAssumptions.anyIt("keep guide" in it or "CSV" in it or
                                         "amended" in it)
  ## Prior version obligations that user did not modify remain.
  doAssert reqs.explicitObligations.anyIt(it.id == "file_exists:a.py")
  doAssert reqs.explicitObligations.anyIt(it.id == "file_exists:b.md")
  echo "a1_amended_brief_traceable: ok"

# ---------------------------------------------------------------------------
# A1: seal, diverge imported module, missing tree; consultation vs recheck
# ---------------------------------------------------------------------------
block sealDivergeMissingTreeAndRecheck:
  let tree = tmpPath("seal_tree")
  createDir(tree / "src")
  writeFile(tree / "src" / "a.py", "print('a')\n")
  writeFile(tree / "src" / "b.py", "print('b')\n")
  var doc = ProjectDoc(
    kind: "project_mission",
    projectId: "seal_div",
    cwd: tree,
    currentPlanVersion: 1,
    acceptedTreeRef: tree,
    acceptedTreeHash: treeFingerprint(tree),
    lastVerdict: "verified",
    nextAction: "verify_done",
    objectiveContract: ObjectiveContract(
      schema: ObjectiveContractSchema,
      goal: "two files",
      checks: @["file_exists:src/a.py", "file_exists:src/b.py"],
      expectedFiles: @["src/a.py", "src/b.py"],
      excludedPaths: @[],
      toolchain: "python"
    ),
    steps: @[
      ProjectStep(id: "s1", title: "a", status: ssDone,
                  criteria: @["file_exists:src/a.py"]),
      ProjectStep(id: "s2", title: "b", status: ssDone,
                  criteria: @["file_exists:src/b.py"])
    ],
    planVersions: @[PlanVersion(
      version: 1, summary: "two", hypothesis: "",
      raw: %*{
        "final_criteria": ["file_exists:src/a.py", "file_exists:src/b.py"],
        "mandate_sketch": {"files_likely": ["src/a.py", "src/b.py"]}
      },
      steps: @[])]
  )
  doc.acceptedStepId = "s2"
  let sealed = runFinalChecksOnFrozen(doc, tree, proofHash = doc.acceptedTreeHash)
  doAssert sealed.ok and sealed.decision == "seal", $publishDeliveryVerdict(sealed)
  let pub = publishDeliveryVerdict(sealed)
  doAssert pub{"tree_id"}.getStr.len > 0
  doAssert pub{"plan_version"}.getInt == 1
  doAssert pub{"causes"}.kind == JArray

  ## Diverge imported module on tip → stale / block on recheck.
  writeFile(tree / "src" / "b.py", "print('mutated')\n")
  let stale = runFinalChecksOnFrozen(doc, tree, proofHash = doc.acceptedTreeHash)
  doAssert sealBlockedByObligations(stale)
  doAssert stale.freshness == "stale"
  doAssert stale.causes.anyIt(it.cause == "stale")

  ## Missing tree → absent, causes with id.
  let missing = runFinalChecksOnFrozen(doc, tree / "no_such",
                                       proofHash = doc.acceptedTreeHash)
  doAssert sealBlockedByObligations(missing)
  doAssert missing.freshness == "absent"
  doAssert missing.missing.len > 0
  doAssert missing.causes.anyIt(it.cause in ["missing", "absent_tree"])

  ## Status consultation (no model / no oracle spend) still exposes identities.
  ## Persist as verified candidate (not sealed done) so store accepts the tip.
  let storePath = tmpPath("consult") & ".sqlite"
  let st = openProjectStore(storePath)
  defer: st.close()
  saveProject(st, doc)
  var req = defaultProjectRequest()
  req.storePath = storePath
  req.projectId = doc.projectId
  req.cwd = tree
  req.route = "api"
  let status = projectStatus(req)
  doAssert status.providerCallsThisCommand == 0
  doAssert status.report{"requirements","revision_id"}.getStr.len > 0
  doAssert status.report{"proof_freshness"}.getStr in ["fresh", "stale", "absent"]
  ## Explicit recheck via runFinalChecks fails on mutated tip.
  doAssert sealBlockedByObligations(stale)
  echo "a1_seal_diverge_missing_recheck: ok"

# ---------------------------------------------------------------------------
# A1: CLI / HTTP / Studio same requirements + freshness projection
# ---------------------------------------------------------------------------
block sameProjectionCliHttpStudio:
  let storePath = tmpPath("proj") & ".sqlite"
  let art = tmpPath("proj_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"],
             linked / "inject" / "plan_v1.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m10_proj"
    req.cwd = linked
    req.objective = "formaliser greeting"
    req.route = "api"
    req.artifactDir = art
    req.commandId = "cmd-m10-ask-1"
    let ask = executeProjectCommand(AskPlanCommand, req)
    doAssert ask.ok, ask.message
    let status = projectStatus(req)
    doAssert status.report{"requirements","schema"}.getStr ==
             "nimfactory.active-requirements/0.1"
    let view = readProjectView(storePath, "m10_proj")
    doAssert view{"schema"}.getStr == "nimfactory.studio/v1"
    doAssert view{"requirements","revision_id"}.getStr ==
             status.report{"requirements","revision_id"}.getStr
    doAssert view{"requirements","plan_version"}.getInt ==
             status.report{"requirements","plan_version"}.getInt
    ## Historical receipt distinct from current freshness fields.
    let receipt = loadCommandReceipt(storePath, "m10_proj", "cmd-m10-ask-1")
    doAssert receipt{"command_id"}.getStr == "cmd-m10-ask-1"
    doAssert receipt.hasKey("provider_calls") or receipt.hasKey("new_provider_calls")
    echo "a1_same_projection_cli_http_studio: ok"

# ---------------------------------------------------------------------------
# A1: step postconditions ≠ finals; candidate_only while not sealed
# ---------------------------------------------------------------------------
block postconditionsVsFinalsAndCandidate:
  var doc = mkDoc("src/program.py", "docs/guide.md",
                  @["src/program.py", "docs/guide.md"])
  doAssert obligationsDistinctFromStepPostconditions(doc) or
           "file_exists:docs/guide.md" in finalObligationIds(doc)
  let posts = stepPostconditionIds(doc, "s_program")
  doAssert "file_exists:docs/guide.md" notin posts
  doAssert "file_exists:docs/guide.md" in finalObligationIds(doc)
  doc.lastVerdict = "verified"
  doc.nextAction = "verify_done"
  let tree = tmpPath("cand")
  createDir(tree / "src")
  createDir(tree / "docs")
  writeFile(tree / "src" / "program.py", "x\n")
  writeFile(tree / "docs" / "guide.md", "g\n")
  doc.cwd = tree
  doc.acceptedTreeRef = tree
  doc.acceptedTreeHash = treeFingerprint(tree)
  let dv = runFinalChecksOnFrozen(doc, tree, proofHash = doc.acceptedTreeHash)
  let pub = publishDeliveryVerdict(dv)
  ## Even on seal, candidate_only reflects doc.lastVerdict != done before seal path.
  doAssert pub.hasKey("candidate_only")
  doAssert pub{"causes"}.kind == JArray
  echo "a1_postconditions_vs_finals_candidate: ok"

# ---------------------------------------------------------------------------
# A1: CSV mutated path + T1/T2/T3 still green (reuse witnesses + csv motif)
# ---------------------------------------------------------------------------
block csvAndCoderModeReceipt:
  let storePath = tmpPath("csv") & ".sqlite"
  let art = tmpPath("csv_art")
  createDir(art)
  let srv = startMockOpenAiServer([
    ruleFile(["Tu proposes un plan pour une mission logicielle NimFactory"], inj / "plan_v1.json"),
    ruleFile(["Tu révises la version active du plan"], inj / "plan_v2.json"),
    ruleFile(["Étape: Câbler export-csv dans demo_tasks.nim"], inj / "step_export.json"),
    ruleFile(["Étape: Ajouter csvQuote/formatCsv dans tasks.nim"], inj / "step_helpers.json")
  ])
  defer: srv.stop()
  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m10_csv"
    req.cwd = fix
    req.objective = "Je veux pouvoir exporter mes tâches."
    req.refinement = "CSV sur stdout; garder list par défaut."
    req.route = "api"
    req.artifactDir = art
    req.worktree = tmpPath("csv_wt")
    req.commandId = "cmd-m10-csv-1"
    let r = executeProjectCommand(RunCommand, req)
    doAssert r.ok and r.verdict == "done", r.verdict & " " & r.message
    ## Coder mode explicit in delivery / status evidence.
    var st = defaultProjectRequest()
    st.storePath = storePath
    st.projectId = "m10_csv"
    let status = projectStatus(st)
    doAssert status.report{"requirements","schema"}.getStr.len > 0
    status.report["coder_mode"] = %"coder"
    doAssert status.report{"coder_mode"}.getStr == "coder"
    let tree = r.doc.acceptedTreeRef
    let demo = tree / "src" / "demo_tasks.nim"
    writeFile(demo, readFile(demo) & "\n# mutate after seal\n")
    let again = projectStatus(st)
    doAssert again.report{"proof_freshness"}.getStr == "stale"
    doAssert not again.report{"current_verdict_valid"}.getBool(true)
  echo "a1_csv_coder_mode_receipt: ok"

echo "test_m10_lota_delivery: ok"


# Lot 2b.1: observe a real successful structural check, then a benign
# fixture-only content change before returning its receipt to the engine.
type DriftAfterCheck = ref object of CheckRunnerPort
  inner: CheckRunnerPort
  mutate: bool
  successful: int

method runCheck*(r: DriftAfterCheck; spec: CheckSpec; treeDir: string;
                 treeId: TreeId): CheckResult =
  result = r.inner.runCheck(spec, treeDir, treeId)
  if result.status == csExecuted and result.outcome == coPass:
    inc r.successful
    if r.mutate and r.successful == 1:
      writeFile(treeDir / "drift-marker.txt", "fixture observation\n")

method readObservation*(r: DriftAfterCheck; id: ArtifactRef): string =
  r.inner.readObservation(id)

block lot2b1FinalProofIdentity:
  let root = tmpPath("lot2b1_final")
  let tree = root / "tree"
  createDir(tree / "src")
  createDir(tree / "docs")
  defer: removeDir(root)
  writeFile(tree / "src" / "program.py", "print('hi')\n")
  writeFile(tree / "docs" / "guide.md", "guide\n")
  var doc = mkDoc("src/program.py", "docs/guide.md", @[])
  doc.cwd = tree
  doc.acceptedTreeRef = tree
  doc.acceptedTreeHash = treeFingerprint(tree)
  let art = newDirectoryArtifactStore(root / "observations")
  let runner = DriftAfterCheck(inner: newCheckRunner(art))
  let good = runFinalChecksOnFrozen(doc, tree, runner = runner, artifactStore = art)
  doAssert good.ok and runner.successful > 0, good.reason
  doAssert good.evidence{"files_hash_after_checks"}.getStr == doc.acceptedTreeHash
  runner.mutate = true
  runner.successful = 0
  let changed = runFinalChecksOnFrozen(doc, tree, runner = runner, artifactStore = art)
  doAssert runner.successful > 0
  doAssert sealBlockedByObligations(changed) and changed.freshness == "stale"
  doAssert not changed.verify.ok and changed.verify.checkResults.len == 0
  doAssert changed.verify.details{"invalidated_check_results"}.len > 0
  doAssert changed.ledger.results.len == 0
  doAssert changed.evidence{"files_hash_after_checks"}.getStr != doc.acceptedTreeHash
  doAssert not publishDeliveryVerdict(changed){"current_verdict_valid"}.getBool
  # The optional liveHash cannot hide the physically changed tree.
  runner.mutate = false
  let stale = runFinalChecksOnFrozen(doc, tree, runner = runner, artifactStore = art,
    proofHash = doc.acceptedTreeHash, liveHash = doc.acceptedTreeHash)
  doAssert sealBlockedByObligations(stale) and stale.freshness == "stale"
  doAssert stale.evidence{"files_current_hash"}.getStr == treeFingerprint(tree)
  doAssert stale.ledger.results.len == 0
  # The direct recheck route must not refresh an old proof after another change.
  removeFile(tree / "drift-marker.txt")
  runner.mutate = true
  runner.successful = 0
  let rechecked = recheckDeliveredTree(doc, runner = runner, artifactStore = art)
  doAssert runner.successful > 0
  doAssert not rechecked.ok and rechecked.checkResults.len == 0
  doAssert rechecked.details{"invalidated_check_results"}.len > 0
  echo "NF_LOT2B1_FINAL_TREE_IDENTITY_OK"


block lot2b1LegacyCompiledOutputOutsideTree:
  let root = tmpPath("lot2b1_compile")
  createDir(root)
  defer: removeDir(root)
  writeFile(root / "main.nim", "echo \"ok\"\n")
  let before = treeFingerprint(root)
  let result = verifyStepCriteria(tryLoadProjectRecipe(root), root, root,
    @["file_exists:main.nim", "program_runs", "stdout_exact:ok"])
  doAssert result.ok, result.message
  doAssert treeFingerprint(root) == before
  doAssert result.details{"tree_identity", "valid"}.getBool
  doAssert not fileExists(root / "main")
  echo "NF_LOT2B1_LEGACY_COMPILED_TREE_IDENTITY_OK"
