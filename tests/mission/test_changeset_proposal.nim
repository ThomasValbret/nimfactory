## Unit & integration tests for atomic multi-file ChangeSetProposal
## (ops, changes, edits, patched_content), symlink containment, TreeId SHA-256,
## atomic rollback on failure, and preserved acceptedTreeRef (0.00 EUR spend).

import std/[os, json, strutils, times]
import nimfactory/contracts/[ids, planning]
import nimfactory/mission/apply
import nimfactory/project/[pipeline, tree_id, types]
import nimfactory/application/compose
import ../helpers/mock_openai_server

proc tmpPath(tag: string): string =
  getTempDir() / ("nf_cs_" & tag & "_" & $getCurrentProcessId() & "_" &
                  $epochTime().int)

# 1. All 3 normalized shapes (ops, changes, edits/patched_content) + TreeId recalculation.
block multiFileOpsAndShapes:
  let repo = tmpPath("repo1")
  createDir(repo / "src")
  defer: removeDir(repo)
  writeFile(repo / "src" / "app.py", "def add(a, b):\n    return 0\n")

  let beforeTid = treeIdForDir(repo)

  # (a) Canonical ops: patch + create + replace in one atomic ChangeSetProposal
  let csJson = %*{
    "schema": "nimfactory.changeset/0.2",
    "step_id": "step_multi",
    "ops": [
      {
        "kind": "patch",
        "path": "src/app.py",
        "search": "return 0",
        "replace": "return a + b"
      },
      {
        "kind": "create",
        "path": "tests/test_app.py",
        "content": "import unittest\nfrom src.app import add\nclass T(unittest.TestCase):\n    def test_add(self): self.assertEqual(add(2, 3), 5)\n"
      },
      {
        "kind": "replace",
        "path": "README.md",
        "content": "# Multi-file app\n"
      }
    ],
    "postconditions": ["chk-ok"],
    "rationale": "Implement add and tests atomically"
  }
  let cs = normalizeProposalInput(csJson, "step_multi")
  let wt = tmpPath("wt1")
  defer:
    if dirExists(wt): removeDir(wt)

  let diag = diagnoseRawAgainstTree(repo, $csJson)
  doAssert not diag.needsRefuse, diag.finding
  doAssert diag.proposalCount == 1

  let res = applyChangeSet(repo, wt, cs, expectedBase = beforeTid)
  doAssert res.ok, res.message
  doAssert res.changedFiles.len == 3
  doAssert "src/app.py" in res.changedFiles
  doAssert "tests/test_app.py" in res.changedFiles
  doAssert "README.md" in res.changedFiles
  doAssert res.appliedTreeId.startsWith("tree-sha256-")
  doAssert res.appliedTreeId.len == "tree-sha256-".len + 64
  doAssert res.appliedTreeId == $treeIdForDir(res.worktree)
  doAssert res.appliedTreeId != $beforeTid
  doAssert "return a + b" in readFile(res.worktree / "src" / "app.py")
  doAssert fileExists(res.worktree / "tests" / "test_app.py")
  doAssert readFile(res.worktree / "README.md") == "# Multi-file app\n"
  # Original repo stays pristine
  doAssert "return 0" in readFile(repo / "src" / "app.py")
  doAssert not fileExists(repo / "tests" / "test_app.py")

  # (b) Legacy "changes" shape
  let changesNode = %*{
    "step_id": "step_changes",
    "changes": [
      {"path": "src/app.py", "content": "def add(a, b): return a + b\n"},
      {"path": "docs/note.txt", "kind": "create", "content": "ok\n"}
    ]
  }
  let cs2 = normalizeChangeSetProposal(changesNode, "step_changes")
  let wt2 = tmpPath("wt2")
  defer:
    if dirExists(wt2): removeDir(wt2)
  let res2 = applyChangeSet(repo, wt2, cs2)
  doAssert res2.ok, res2.message
  doAssert res2.changedFiles == @["src/app.py", "docs/note.txt"]

  # (c) Legacy "edits" shape normalized into ChangeSetProposal
  let editsNode = %*{
    "target_file": "src/app.py",
    "decision": "fix_add",
    "edits": [{"oldText": "return 0", "newText": "return a + b"}]
  }
  let cs3 = normalizeChangeSetProposal(editsNode, "step_edits")
  let wt3 = tmpPath("wt3")
  defer:
    if dirExists(wt3): removeDir(wt3)
  let res3 = applyChangeSet(repo, wt3, cs3)
  doAssert res3.ok, res3.message
  doAssert res3.changedFiles == @["src/app.py"]
  echo "changeset_shapes_and_tree_id: ok"

# 2. Atomic rollback: failure on 2nd op leaves zero partial writes on disk.
block atomicRollbackOnFailures:
  let repo = tmpPath("repo_rb")
  let outside = tmpPath("outside_rb")
  createDir(repo / "src")
  createDir(outside)
  defer:
    removeDir(repo)
    removeDir(outside)
  writeFile(repo / "src" / "a.py", "A = 1\n")
  writeFile(repo / "src" / "b.py", "B = 2\n")
  writeFile(outside / "secret.txt", "OUTSIDE\n")

  # (a) 1st op valid create, 2nd op has missing anchor -> zero writes, worktree not created!
  let wtBadAnchor = tmpPath("wt_bad_anchor")
  let badAnchorCs = normalizeChangeSetProposal(%*{
    "step_id": "s1",
    "ops": [
      {"kind": "create", "path": "src/new_file.py", "content": "X = 10\n"},
      {"kind": "patch", "path": "src/b.py", "search": "NON_EXISTENT", "replace": "B = 99"}
    ]
  }, "s1")
  let rBad = applyChangeSet(repo, wtBadAnchor, badAnchorCs)
  doAssert not rBad.ok
  doAssert rBad.refuseCode == "anchor_missing"
  doAssert not dirExists(wtBadAnchor), "failed atomic apply must not write candidate worktree"

  # (b) Path traversal ../escape refused before write (both by normalizer & applyChangeSet)
  let wtEsc = tmpPath("wt_escape")
  var normRejected = false
  try:
    discard normalizeProposalInput(%*{
      "step_id": "s2",
      "ops": [
        {"kind": "replace", "path": "../escape.txt", "content": "pwn\n"}
      ]
    }, "s2")
  except CatchableError:
    normRejected = true
  doAssert normRejected
  let escCs = ChangeSetProposal(
    schema: ChangeSetProposalSchema,
    stepId: stepId("s2"),
    ops: @[FileOp(kind: foReplace, path: "../escape.txt", content: "pwn\n", hasContent: true)]
  )
  let rEsc = applyChangeSet(repo, wtEsc, escCs)
  doAssert not rEsc.ok
  doAssert rEsc.refuseCode == "unsafe_target"
  doAssert not dirExists(wtEsc)

  # (b2) Lenient foCreate/foPatch via normalizeProposalInput
  let wtLenient = tmpPath("wt_lenient")
  defer:
    if dirExists(wtLenient): removeDir(wtLenient)
  let lenCs = normalizeProposalInput(%*{
    "schema": "nimfactory.changeset/0.2",
    "step_id": "s_len",
    "ops": [
      {"kind": "foPatch", "path": "src/a.py", "search": "A = 1", "replace": "A = 42"},
      {"kind": "foCreate", "path": "src/c.py", "content": "C = 3\n"}
    ]
  }, "s_len")
  let rLen = applyChangeSet(repo, wtLenient, lenCs)
  doAssert rLen.ok, rLen.message
  doAssert rLen.changedFiles == @["src/a.py", "src/c.py"]

  # (c) Symlink escape refused before write
  createSymlink(outside, repo / "src" / "sym_out")
  let wtSym = tmpPath("wt_sym")
  let symCs = normalizeChangeSetProposal(%*{
    "step_id": "s3",
    "ops": [
      {"kind": "replace", "path": "src/sym_out/secret.txt", "content": "pwn\n"}
    ]
  }, "s3")
  let rSym = applyChangeSet(repo, wtSym, symCs)
  doAssert not rSym.ok
  doAssert rSym.refuseCode == "unsafe_target"
  doAssert not dirExists(wtSym)
  doAssert readFile(outside / "secret.txt") == "OUTSIDE\n"

  # (d) Stale base TreeId refused before write
  let wtStale = tmpPath("wt_stale")
  let staleCs = normalizeChangeSetProposal(%*{
    "step_id": "s4",
    "ops": [
      {"kind": "replace", "path": "src/a.py", "base": "tree-sha256-0000", "content": "A = 2\n"}
    ]
  }, "s4")
  let rStale = applyChangeSet(repo, wtStale, staleCs, expectedBase = treeIdForDir(repo))
  doAssert not rStale.ok
  doAssert rStale.refuseCode == "stale_base"
  doAssert not dirExists(wtStale)
  echo "changeset_atomic_rollback: ok"

# 3. Failed CheckRunner check after multi-file apply preserves acceptedTreeRef.
block failedVerifyPreservesAcceptedTree:
  let ws = tmpPath("ws_preserve")
  let art = tmpPath("art_preserve")
  let storePath = tmpPath("store_preserve") & ".sqlite"
  createDir(ws / "src")
  createDir(ws / "tests")
  createDir(art)
  defer:
    if dirExists(ws): removeDir(ws)
    if dirExists(art): removeDir(art)
    if fileExists(storePath): removeFile(storePath)

  writeFile(ws / "recipe.json", """
{
  "schema": "nimfactory.recipe/0.2",
  "recipe_id": "stack.py.cs",
  "detect": {"files": ["src/app.py", "tests/test_app.py"], "language": "python"},
  "build": ["python3", "-m", "py_compile", "src/app.py"],
  "run": [],
  "checks": [
    {
      "schema": "nimfactory.check-spec/0.2",
      "check_id": "chk-unit",
      "kind": "command",
      "cmd": ["python3", "-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"],
      "expect": {"has_exit_code": true, "exit_code": 0},
      "mandatory": true,
      "timeout_ms": 10000
    }
  ],
  "env": {"PYTHONDONTWRITEBYTECODE": "1"}
}
""")
  writeFile(ws / "src" / "app.py", "def add(a, b):\n    return a + b\n")
  writeFile(ws / "tests" / "test_app.py",
    "import unittest\nfrom src.app import add\nclass T(unittest.TestCase):\n    def test_add(self): self.assertEqual(add(1, 2), 3)\n")

  let srv = startMockOpenAiServer()
  defer: srv.stop()
  srv.enqueue(ruleMatch(@["Tu proposes un plan pour une mission logicielle NimFactory"], $(%*{
    "summary": "Two steps",
    "hypothesis": "",
    "optional_question": "",
    "final_criteria": ["chk-unit"],
    "steps": [
      {"id": "s1", "title": "Good multi-file edit", "depends_on": [], "postconditions": ["chk-unit"]},
      {"id": "s2", "title": "Broken multi-file edit", "depends_on": ["s1"], "postconditions": ["chk-unit"]}
    ],
    "mandate_sketch": {"goal": "Test", "constraints": [], "files_likely": ["src/app.py", "tests/test_app.py"]}
  })))
  srv.enqueue(ruleMatch(@["Étape: Good multi-file edit"], $(%*{
    "schema": "nimfactory.changeset/0.2",
    "step_id": "s1",
    "ops": [
      {"kind": "patch", "path": "src/app.py", "search": "return a + b", "replace": "return a + b  # ok"},
      {"kind": "create", "path": "src/helper.py", "content": "VAL = 1\n"}
    ],
    "postconditions": ["chk-unit"],
    "rationale": "s1 valid"
  })))
  srv.enqueue(ruleMatch(@["Étape: Broken multi-file edit"], $(%*{
    "schema": "nimfactory.changeset/0.2",
    "step_id": "s2",
    "ops": [
      {"kind": "patch", "path": "src/app.py", "search": "return a + b  # ok", "replace": "return a - b"},
      {"kind": "replace", "path": "src/helper.py", "content": "VAL = 999\n"}
    ],
    "postconditions": ["chk-unit"],
    "rationale": "s2 breaks unit test"
  })))

  withMockOpenAiEnv(srv):
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "cs_preserve"
    req.cwd = ws
    req.objective = "Test multi-file changeset"
    req.route = "api"
    req.artifactDir = art

    let asked = projectAsk(req)
    doAssert asked.ok, asked.message

    req.worktree = tmpPath("wt_s1")
    defer:
      if dirExists(req.worktree): removeDir(req.worktree)
    let r1 = projectStep(req)
    doAssert r1.ok, r1.message
    let accRef = r1.doc.acceptedTreeRef
    let accHash = r1.doc.acceptedTreeHash
    doAssert accRef.len > 0
    doAssert fileExists(accRef / "src" / "helper.py")

    req.worktree = tmpPath("wt_s2")
    defer:
      if dirExists(req.worktree): removeDir(req.worktree)
    let r2 = projectStep(req)
    doAssert not r2.ok
    doAssert r2.verdict == "verify_failed"
    doAssert r2.doc.acceptedTreeRef == accRef
    doAssert r2.doc.acceptedTreeHash == accHash
    doAssert r2.doc.acceptedStepId == "s1"
    doAssert r2.doc.steps[1].status == ssPending
  echo "changeset_failed_verify_preserves_accepted: ok"

block filesArrayShapeNormalized:
  ## Gemini truncation-recovery often emits {files:[{path,content}]} — must apply.
  let repo = tmpPath("files_shape")
  createDir(repo)
  defer: removeDir(repo)
  let node = %*{
    "files": [
      {
        "path": "pair_diff/comparator.py",
        "content": "def compare_files(a, b):\n    return (1, 1, 0)\n"
      }
    ]
  }
  let cs = normalizeProposalInput(node, "step_1_core_logic")
  doAssert cs.ops.len == 1, $cs.ops.len
  doAssert cs.ops[0].path == "pair_diff/comparator.py"
  doAssert cs.ops[0].kind == foReplace
  let app = applyChangeSet(repo, tmpPath("files_wt"), cs, decision = "files_shape",
                           freshChild = true)
  doAssert app.ok, app.message
  doAssert fileExists(app.worktree / "pair_diff" / "comparator.py")
  echo "files_array_shape_normalized: ok"

echo "test_changeset_proposal: ok"
