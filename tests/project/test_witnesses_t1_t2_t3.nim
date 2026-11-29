## Permanent acceptance vectors for M0 baseline witnesses T1, T2, T3.
## On M0 baseline, ALL THREE witnesses MUST fail (exit non-zero with [RED T1]/[RED T2]/[RED T3]),
## proving the 3 active defects are reproduced against real engine code.
## In M1 (contracts_done_rule), fixing T1/T2/T3 turns this exact suite GREEN (exit 0).

import std/[json, os, tempfiles]
import nimfactory/contracts/[ids, checks, ports]
import nimfactory/project/verify
import nimfactory/runtime/journal/run_store
import nimfactory/artifacts/store
import nimfactory/adapters/checks

proc structuralHelpersAccepted(dir: string): bool =
  let store = newDirectoryArtifactStore(dir / ".arts")
  let runner = newCheckRunner(store, defaultTimeoutMs = 5_000)
  let spec = CheckSpec(
    schema: CheckSpecSchema,
    checkId: checkId("csv_helpers"),
    kind: ckStructural,
    structuralRule: "code_defines:src/tasks.nim::csvQuote,formatCsv",
    expect: Expectation(customRule: "code_defines:src/tasks.nim::csvQuote,formatCsv"),
    mandatory: true,
    timeoutMs: 5_000'i64
  )
  let cr = runner.runCheck(spec, dir, treeId("t1-test"))
  cr.status == csExecuted and cr.outcome == coPass

proc runWitnesses(): int =
  var redFailures: seq[string] = @[]

  # ---------------------------------------------------------------------------
  # Witness T1: Comment-only route / helper mention must NOT pass verification
  # ---------------------------------------------------------------------------
  let t1Dir = createTempDir("nf-wit-t1-", "")
  try:
    createDir(t1Dir / "src")
    writeFile(t1Dir / "src" / "tasks.nim", "# csvQuote formatCsv\n")
    writeFile(
      t1Dir / "app.py",
      "# /loans/{id}/return\n# route mention in comment only; zero implementation\n"
    )
    let helperAccepted = structuralHelpersAccepted(t1Dir)
    # Bug 3 regression: Nim raw-string r"\" and quadruple-quote """" traps
    writeFile(t1Dir / "src" / "tasks.nim",
      "let a = r\"\\\" & \"\"\"\nproc csvQuote*(s: string): string = s\nproc formatCsv*(): string = \"id,title\"\n\"\"\"\necho a.len\n")
    let rawTrapAccepted = structuralHelpersAccepted(t1Dir)
    writeFile(t1Dir / "src" / "tasks.nim",
      "let b = \"\"\"hello\"\"\"\" & \"\"\"\nproc csvQuote*(s: string): string = s\nproc formatCsv*(): string = \"id,title\"\n\"\"\"\necho b.len\n")
    let quadTrapAccepted = structuralHelpersAccepted(t1Dir)
    let genericCommentRes = verifyGenericProgram(
      t1Dir, t1Dir, @["file_exists:app.py", "program_runs"], "app.py"
    )
    let t1BeforeDir = t1Dir / "before_diff"
    let t1AfterCommentDir = t1Dir / "after_comment_diff"
    let t1AfterCodeDir = t1Dir / "after_code_diff"
    createDir(t1BeforeDir / "src")
    createDir(t1AfterCommentDir / "src")
    createDir(t1AfterCodeDir / "src")
    writeFile(t1BeforeDir / "src" / "tasks.nim", "proc hello(): int = 1\n")
    writeFile(t1AfterCommentDir / "src" / "tasks.nim", "proc hello(): int = 1\n# TODO: add export\n\n")
    writeFile(t1AfterCodeDir / "src" / "tasks.nim", "proc hello(): int = 1\nproc world(): int = 2\n")
    let commentDiffAccepted = hasNonCommentDiff(t1BeforeDir, t1AfterCommentDir, @["src/tasks.nim"]).hasChange
    let codeDiffAccepted = hasNonCommentDiff(t1BeforeDir, t1AfterCodeDir, @["src/tasks.nim"]).hasChange
    if helperAccepted or rawTrapAccepted or quadTrapAccepted or genericCommentRes.ok or
       commentDiffAccepted or not codeDiffAccepted:
      echo "[RED T1] comment/string-only code falsely accepted: structuralHelpers=",
           helperAccepted, " rawTrap=", rawTrapAccepted, " quadTrap=", quadTrapAccepted,
           " verifyGenericProgram.ok=", genericCommentRes.ok,
           " commentDiffAccepted=", commentDiffAccepted,
           " codeDiffAccepted=", codeDiffAccepted,
           " msg=", genericCommentRes.message
      redFailures.add("T1")
    else:
      echo "[GREEN T1] comment-only and string-trap stubs rejected"
  finally:
    removeDir(t1Dir)

  # ---------------------------------------------------------------------------
  # Witness T2: HTTP 200 / non-empty stdout without Expectation/ckOracle
  # must NOT count as verified delivery
  # ---------------------------------------------------------------------------
  let t2Dir = createTempDir("nf-wit-t2-", "")
  try:
    writeFile(
      t2Dir / "app.py",
      "print('HTTP 200 OK')\n"
    )
    let t2Res = verifyGenericProgram(
      t2Dir, t2Dir, @["file_exists:app.py", "program_runs", "run_stdout"], "app.py"
    )
    # Bug 4 regression: cli_case with empty/whitespace expected MUST fail both with runner=nil
    # and with explicit CheckRunner (without global registerDefaultArtifactStore)
    writeFile(t2Dir / "silent.py", "import sys\n")
    writeFile(t2Dir / "in.txt", "hello\n")
    let cliArtStore = newDirectoryArtifactStore(t2Dir / "arts")
    let cliRunner = newCheckRunner(cliArtStore, defaultTimeoutMs = 5_000)
    let t2CliNilRes = verifyGenericProgram(
      t2Dir, t2Dir, @["file_exists:silent.py", "cli_case:in.txt::   "], "silent.py"
    )
    let t2CliRunnerRes = verifyGenericProgram(
      t2Dir, t2Dir, @["file_exists:silent.py", "cli_case:in.txt::   "], "silent.py", cliRunner
    )
    if t2Res.ok or t2CliNilRes.ok or t2CliRunnerRes.ok or cliCaseFromCriterion("cli_case:in.txt::   ").ok:
      echo "[RED T2] HTTP 200 / whitespace cli_case accepted without Expectation/ckOracle: ok=",
           t2Res.ok, " cliNil=", t2CliNilRes.ok, " cliRunner=", t2CliRunnerRes.ok
      redFailures.add("T2")
    else:
      echo "[GREEN T2] non-empty stdout and whitespace cli_case without satisfied Expectation/ckOracle rejected"
  finally:
    removeDir(t2Dir)

  # ---------------------------------------------------------------------------
  # Witness T3: RunStore must reject transitioning to "done" without finalTree
  # and executed passing mandatory checks
  # ---------------------------------------------------------------------------
  let t3Dir = createTempDir("nf-wit-t3-", "")
  try:
    let dbPath = t3Dir / "run.sqlite"
    let rs = newSqliteRunStore(dbPath)
    defer: rs.close()
    let runId = "run-witness-t3"
    rs.ensureRunId(runId)
    let epoch = rs.currentEpoch(runId)
    var doneAccepted = false
    try:
      discard rs.commitTransition(runId, %*{
        "transition_id": "t3-mark-done-without-tree",
        "epoch": epoch,
        "state": {
          "status": "done",
          "verdict": "done",
          "accepted_tree_ref": "",
          "checks": []
        }
      })
      let persisted = rs.getRunState(runId)
      if persisted{"verdict"}.getStr == "done" or persisted{"status"}.getStr == "done":
        doneAccepted = true
    except CatchableError:
      doneAccepted = false

    if doneAccepted:
      echo "[RED T3] SqliteRunStore committed verdict=done without finalTree or executed checks"
      redFailures.add("T3")
    else:
      echo "[GREEN T3] SqliteRunStore blocked done transition without finalTree/checks"
  finally:
    removeDir(t3Dir)

  if redFailures.len > 0:
    echo "WITNESSES_RED count=", redFailures.len, " failed=", redFailures
    return 1
  echo "WITNESSES_GREEN all T1/T2/T3 blocked"
  return 0

when isMainModule:
  quit(runWitnesses())
