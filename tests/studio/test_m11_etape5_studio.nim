## M11 Étape 5 — Studio coherent projection / client contracts (offline).
import std/[json, os, strutils, tempfiles, unittest]
import nimfactory/application/compose
import nimfactory/application/project_view
import nimfactory/runtime/journal/[sqlite_ffi, schema]

suite "M11 étape 5 studio coherence":
  let tmp = createTempDir("nf-m11-e5-", "")
  defer: removeDir(tmp)
  let path = tmp / "store.sqlite"
  var writer: SqliteDb
  check sqlite3_open(path.cstring, addr writer) == SQLITE_OK
  defer: discard sqlite3_close(writer)
  applySchema(writer)

  test "recipe_nodes merge accepted_tree from matching steps":
    let doc = %*{
      "kind": "project_mission",
      "project_id": "merge_topo",
      "objective": "Fusion nœuds",
      "cwd": tmp / "src_a",
      "worktree": tmp / "wt_a",
      "next_action": "step",
      "current_plan_version": 1,
      "steps": [{
        "id": "n1",
        "title": "Coder",
        "status": "done",
        "result": {
          "accepted_tree_hash": "abc123hash",
          "accepted_tree_ref": tmp / "tree_a",
          "readable_diff": "--- a\n+++ b\n",
          "apply": {"target_file": "main.nim", "ok": true, "after_hash": "h2"}
        }
      }],
      "qualified_execution": {
        "status": "ready",
        "topology": [{"id": "n1", "kind": "coder", "depends_on": []}],
        "observations": [{
          "node_id": "n1",
          "status": "pending",
          "diff": "",
          "cost_microusd": "0"
        }]
      },
      "typed_recipe": {
        "version": 1,
        "nodes": [{"id": "n1", "title": "Coder", "mandate": {"goal": "g"}}]
      }
    }
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:merge_topo", $doc])
    let view = readProjectView(path, "merge_topo")
    check view{"recipe_nodes"}.len == 1
    let n = view{"recipe_nodes"}[0]
    check n{"status"}.getStr == "done"
    check n{"accepted_tree_hash"}.getStr == "abc123hash"
    check n{"change","target_file"}.getStr == "main.nim"
    check view{"cwd"}.getStr == tmp / "src_a"
    check view{"worktree"}.getStr == tmp / "wt_a"
    check view{"workspace","source"}.getStr == tmp / "src_a"
    check view{"workspace","destination"}.getStr == tmp / "wt_a"

  test "two projects keep distinct cwd / worktree in projection":
    let docA = %*{
      "kind": "project_mission", "project_id": "proj_a",
      "cwd": tmp / "a_src", "worktree": tmp / "a_wt",
      "objective": "A", "next_action": "ask", "current_plan_version": 0,
      "steps": []
    }
    let docB = %*{
      "kind": "project_mission", "project_id": "proj_b",
      "cwd": tmp / "b_src", "worktree": tmp / "b_wt",
      "objective": "B", "next_action": "ask", "current_plan_version": 0,
      "steps": []
    }
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:proj_a", $docA])
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:proj_b", $docB])
    let va = readProjectView(path, "proj_a")
    let vb = readProjectView(path, "proj_b")
    check va{"cwd"}.getStr != vb{"cwd"}.getStr
    check va{"worktree"}.getStr != vb{"worktree"}.getStr
    check va{"pending_intent","kind"}.getStr == "ask_plan"
    check vb{"pending_intent","objective"}.getStr == "B"

  test "delivery capabilities gated without candidate; enabled after seal":
    let bare = %*{
      "kind": "project_mission", "project_id": "gate_bare",
      "objective": "x", "current_plan_version": 1, "steps": []
    }
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:gate_bare", $bare])
    let vb = readProjectView(path, "gate_bare")
    var cmds: seq[string]
    for c in vb{"capabilities","commands"}: cmds.add(c.getStr)
    check "inspect_candidate" in cmds
    check "deliver_local" notin cmds
    check "preview_candidate" notin cmds
    var reasons: seq[string]
    for d in vb{"capabilities","disabled_commands"}:
      if d{"name"}.getStr == "deliver_local":
        reasons.add(d{"reason"}.getStr)
    check reasons.len == 1

    let sealed = %*{
      "kind": "project_mission", "project_id": "gate_seal",
      "objective": "y", "current_plan_version": 1, "steps": [],
      "local_delivery": {
        "seal": "inspected",
        "candidate_tree_hash": "deadbeef",
        "candidate_tree_ref": tmp / "cand"
      }
    }
    writer.runPrepared("INSERT INTO nf_runs(run_id,state_json) VALUES(?,?)",
      ["project:gate_seal", $sealed])
    let vs = readProjectView(path, "gate_seal")
    var cmds2: seq[string]
    for c in vs{"capabilities","commands"}: cmds2.add(c.getStr)
    check "preview_candidate" in cmds2
    check "accept_candidate" notin cmds2
    check "deliver_local" notin cmds2
    check "rollback_local" notin cmds2

  test "client source forbids silent accepté and uses dedicated framing/oracle fields":
    let clientSrc = readFile(getCurrentDir() / "src" / "nimfactory" / "studio" / "client.nim")
    check "else: \"accepté\"" notin clientSrc
    check "else: \"accepte\"" notin clientSrc
    check "framing-answer" in clientSrc
    check "oracle-path" in clientSrc
    check "Réponse de cadrage obligatoire" in clientSrc
    check "Chemin oracle requis" in clientSrc
    check "refreshGen" in clientSrc
    check "gen != sourceGen" in clientSrc
    check "resetProjectContext(pid)" in clientSrc
    check "expected_draft_revision" in clientSrc
    check "expected_draft_hash" in clientSrc
    check "editBaseHash" in clientSrc
    check "pending_intent" in clientSrc
    check "thenAskPlan = false" in clientSrc
    ## Must not prefer raw recipe_nodes over steps without merge guard.
    check "graphNodes()" in clientSrc
    check "rnHasExec" in clientSrc

  test "studio keeps session --cwd as shared source; worktree stays per-project":
    ## Regression for E2E-T4-FA3-004: non-primary projects must not lose the
    ## studio --cwd fixture root (empty worktree as cwd → revise_equivalent).
    let studioSrc = readFile(getCurrentDir() / "src" / "nimfactory_studio.nim")
    check "result.worktree = projectWorktreeDir(config, effPid)" in studioSrc
    check "if config.cwd.len > 0:" in studioSrc
    check "result.cwd = config.cwd" in studioSrc
    ## Must not unconditionally force every project onto its empty worktree.
    check "result.cwd = result.worktree\n  if effPid == config.project" notin studioSrc


  test "IDE themes and client navigation hooks remain wired":
    let root = getCurrentDir() / "src" / "nimfactory" / "studio"
    let shell = readFile(root / "shell.html")
    let css = readFile(root / "studio.css")
    let client = readFile(root / "client.nim")
    for theme in ["moss", "forge", "slate", "sand"]:
      check ("value=\"" & theme & "\"") in shell
      check ("data-theme=\"" & theme & "\"") in css
    check "/api/ide/search" in client
    check "ide_close" in client
    check "highlightCode" in client
    check "nf.studio.theme" in client


  test "graph editor uses shared draft commands and themes":
    let root = getCurrentDir() / "src" / "nimfactory" / "studio"
    let src = readFile(root / "client.nim")
    let css = readFile(root / "studio.css")
    check "composerWorkbench()" in src
    check "wireComposerDrag" in src
    check "setComposerEdge" in src
    check "composerFormDirty()" in src
    check "expected_draft_hash" in src
    check "composerDirty()" in src
    check ".composer-wire" in css
    check "var(--accent-text)" in css
