## M11 Étape 1.1 / 1.2 — check contract, prep proofs, deterministic verify/decision.
## Offline only. No preload of synth.py into cwd.

import std/[os, json, strutils, tempfiles, sequtils]
import nimfactory/contracts/[ports, checks, typed_recipe, ids]
import nimfactory/artifacts/store
import nimfactory/adapters/checks
import nimfactory/project/[pipeline, types, tree_id, typed_recipe_workflow]

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m11_etape1: " & msg)

proc writeOracle(path, body: string) =
  writeFile(path, body)
  setFilePermissions(path, {fpUserRead, fpUserWrite, fpUserExec})

block expandCandidateTreeToken:
  let tmp = createTempDir("nf-m11-tok-", "")
  defer: removeDir(tmp)
  let tree = tmp / "cand"
  createDir(tree)
  writeFile(tree / "synth.py", "print('x')\n")
  let expanded = expandCheckCmdTokens(
    @["python3", "/tmp/oracle.py", "$NF_CANDIDATE_TREE"], tree)
  check(expanded.len == 3, "len")
  check(expanded[2] == absolutePath(tree), "token expands to abs tree")
  let braced = expandCheckCmdTokens(@["{candidate_tree}"], tree)
  check(braced[0] == absolutePath(tree), "brace token")
  echo "e1_token_expand: ok"

block oracleWithoutRootConfigVsBehavior:
  ## Distinct diagnostics: oracle missing root argv, command missing input, bad behaviour.
  let tmp = createTempDir("nf-m11-ora-", "")
  defer: removeDir(tmp)
  let tree = tmp / "cand"
  createDir(tree)
  writeFile(tree / "synth.py",
    "import sys,json\n" &
    "p=open(sys.argv[1]).read()\n" &
    "print(json.dumps({'words':len(p.split()),'chars':len(p)}))\n")
  let artDir = tmp / "art"
  createDir(artDir)
  let art = newDirectoryArtifactStore(artDir)
  let runner = newCheckRunner(art, defaultTimeoutMs = 10_000)
  let tid = treeIdForDir(tree)

  let oraNeedRoot = tmp / "ora_need_root.py"
  writeOracle(oraNeedRoot,
    "#!/usr/bin/env python3\nimport sys\n" &
    "if len(sys.argv)<2:\n print('usage: need root', file=sys.stderr); raise SystemExit(2)\n" &
    "print('PASS')\n")

  ## 1) Oracle declared without root token → exit 2 when empty cmd.
  let rNoRoot = runner.runCheck(CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("oracle_no_root"),
    kind: ckOracle,
    oracleRef: artifactRef(oraNeedRoot),
    cmd: @[],
    expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["PASS"]),
    mandatory: true,
    timeoutMs: 5_000
  ), tree, tid)
  check(rNoRoot.outcome == coFail, "empty cmd oracle without argv root fails")
  check(rNoRoot.exitCode == 2, "usage exit 2")
  check(rNoRoot.diagnostic.startsWith("behavior:") or "exit_code" in rNoRoot.diagnostic,
    "diagnostic class for missing argv: " & rNoRoot.diagnostic)

  ## 2) Same oracle with explicit $NF_CANDIDATE_TREE → PASS
  let py = findExe("python3")
  check(py.len > 0, "python3")
  let rWithRoot = runner.runCheck(CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("oracle_with_root"),
    kind: ckOracle,
    oracleRef: artifactRef(oraNeedRoot),
    cmd: @[py, oraNeedRoot, "$NF_CANDIDATE_TREE"],
    expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["PASS"]),
    mandatory: true,
    timeoutMs: 5_000
  ), tree, tid)
  check(rWithRoot.status == csExecuted, rWithRoot.diagnostic)
  check(rWithRoot.outcome == coPass, rWithRoot.diagnostic)

  ## 3) Command missing input file → distinct from (2)
  let rMissingIn = runner.runCheck(CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("cmd_missing_input"),
    kind: ckCommand,
    cmd: @[py, tree / "synth.py", tree / "no_such_sample.txt"],
    expect: Expectation(hasExitCode: true, exitCode: 0),
    mandatory: true,
    timeoutMs: 5_000
  ), tree, tid)
  check(rMissingIn.outcome == coFail, "missing input fails")
  check(rMissingIn.diagnostic.len > 0, "has diagnostic")
  check(rMissingIn.diagnostic != rWithRoot.diagnostic, "distinct from pass")

  ## 4) Oracle with root but bad program behaviour
  writeFile(tree / "synth.py", "import sys\nsys.exit(1)\n")
  let oraBeh = tmp / "ora_beh.py"
  writeOracle(oraBeh,
    "#!/usr/bin/env python3\nimport sys,subprocess\n" &
    "root=sys.argv[1]\n" &
    "r=subprocess.run([sys.executable, root+'/synth.py'], capture_output=True)\n" &
    "print('PASS' if r.returncode==0 else 'FAIL')\n" &
    "raise SystemExit(0 if r.returncode==0 else 1)\n")
  let rBadBeh = runner.runCheck(CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("oracle_bad_beh"),
    kind: ckOracle,
    oracleRef: artifactRef(oraBeh),
    cmd: @[py, oraBeh, "$NF_CANDIDATE_TREE"],
    expect: Expectation(hasExitCode: true, exitCode: 0, stdoutContains: @["PASS"]),
    mandatory: true,
    timeoutMs: 5_000
  ), tree, tid)
  check(rBadBeh.outcome == coFail, "bad behaviour fails")
  check(rBadBeh.diagnostic.startsWith("behavior:"), "behavior class: " & rBadBeh.diagnostic)
  echo "e1_oracle_diagnostics: ok"

block prepProofNotFailedLegacy:
  ## collectControls must not turn prep evidence into failed_legacy.
  var doc = ProjectDoc(projectId: "p", cwd: "/tmp")
  doc.steps = @[ProjectStep(
    id: "prep_1",
    title: "prep",
    status: ssDone,
    criteria: @["evidence:prep_pack"],
    result: %*{
      "typed_kind": "prep",
      "deterministic": true,
      "evidence": {"kind": "prep_pack", "ok": true, "base_fingerprint": "abc"},
      "base_fingerprint": "abc"
    }
  )]
  let controls = collectControls(doc)
  check(controls.executed.len >= 1, "executed")
  let n = controls.executed[0]
  check(n{"name"}.getStr == "evidence:prep_pack", "name")
  check(n{"status"}.getStr == "prep_proof", "status prep_proof got " & n{"status"}.getStr)
  check(n{"ok"}.getBool, "ok")
  let reason = incompletePlanReason(doc)
  check("failed_legacy" notin reason, "no failed_legacy: " & reason)
  check("evidence:prep_pack failed_legacy" notin reason, reason)
  echo "e1_prep_proof: ok"

block filesLikelyNotCriteria:
  var n = TypedRecipeNode(
    id: "coder_1",
    kind: tnkCoder,
    title: "c",
    mandate: NodeMandate(
      goal: "g",
      filesLikely: @["synth.py", "AGENTS.md"],
      constraints: @["scope:synth.py"]
    ),
    evidencePorts: @[RecipePortDecl(name: "candidate_diff", schema: "text", required: true)]
  )
  let crit = criteriaForNode(n)
  check("evidence:candidate_diff" in crit, "evidence port")
  check("scope:synth.py" in crit, "constraint")
  check(not crit.anyIt(it.startsWith("file_exists:")), "files_likely not obligations: " & $crit)
  echo "e1_files_likely_context: ok"

block collectControlsNilStillSafe:
  ## Preserve #37 guard with and without provider_attempt.
  var doc = ProjectDoc(projectId: "p37", cwd: "/tmp")
  doc.steps = @[ProjectStep(
    id: "prep_1", title: "prep", status: ssDone,
    criteria: @["evidence:prep_pack"],
    result: %*{
      "typed_kind": "prep",
      "ok": true,
      "evidence": {"kind": "prep_pack", "ok": true}
    }
  )]
  discard collectControls(doc)
  discard reportBase("status", doc)
  echo "e1_collect_controls_nil_safe: ok"

echo "M11_ETAPE1_CHECKS_OK"
