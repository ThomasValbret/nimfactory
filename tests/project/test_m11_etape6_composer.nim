## M11 Étape 6 — workflow composer + candidate user edit (offline).
import std/[json, os, sequtils, tempfiles, unittest]
import nimfactory/application/compose
import nimfactory/application/project_command
import nimfactory/application/project_view
import nimfactory/project/[pipeline, workflow_composer, tree_id]
import nimfactory/contracts/ports
import nimfactory/studio/composer_draft

suite "M11 étape 6 composer / IDE edit":
  let tmp = createTempDir("nf-m11-e6-", "")
  defer: removeDir(tmp)

  test "illegal edge and unsequenced writers refused before publish":
    let bad = %*{
      "nodes": [
        {"id": "p1", "kind": "prep", "title": "Prep", "depends_on": []},
        {"id": "c1", "kind": "coder", "title": "A", "depends_on": ["p1"]},
        {"id": "c2", "kind": "coder", "title": "B", "depends_on": ["p1"]},
        {"id": "v1", "kind": "verify", "title": "V", "depends_on": ["c1"]},
        {"id": "d1", "kind": "decision", "title": "Join", "depends_on": ["v1"]}
      ]
    }
    let v = validateWorkflowDraft(bad)
    check not v.ok
    check v.writeConcurrencyBlocked
    var reasons: seq[string]
    for e in v.invalidEdges: reasons.add(e{"reason"}.getStr)
    check "unsequenced_writers" in reasons

    let illegal = %*{
      "nodes": [
        {"id": "dec", "kind": "decision", "title": "D", "depends_on": ["prep"]},
        {"id": "prep", "kind": "prep", "title": "P", "depends_on": ["dec"]}
      ]
    }
    let v2 = validateWorkflowDraft(illegal)
    check not v2.ok
    var reasons2: seq[string]
    for e in v2.invalidEdges: reasons2.add(e{"reason"}.getStr)
    check ("decision_feeds_upstream" in reasons2) or ("cycle" in reasons2)

  test "parallel read branch + join validates; save and publish draft":
    let storePath = tmp / "composer.sqlite"
    let cwd = tmp / "src"
    createDir(cwd)
    writeFile(cwd / "README.md", "hello\n")
    var req = defaultProjectRequest()
    req.cwd = cwd
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6-create",
      kind: CreateProjectCommand, projectId: "e6_comp",
      payload: %*{"cwd": cwd, "objective": "composer"}
    ), req)

    let draft = %*{
      "base_plan_version": 0,
      "objective": "parallel reads then join",
      "nodes": [
        {"id": "prep", "kind": "prep", "title": "Prep", "depends_on": [],
         "mandate": {"goal": "read"}},
        {"id": "r1", "kind": "verify", "title": "Read A", "depends_on": ["prep"],
         "mandate": {"goal": "check a"}},
        {"id": "r2", "kind": "verify", "title": "Read B", "depends_on": ["prep"],
         "mandate": {"goal": "check b"}},
        {"id": "join", "kind": "decision", "title": "Join",
         "depends_on": ["r1", "r2"], "mandate": {"goal": "decide"}}
      ]
    }
    check validateWorkflowDraft(draft).ok

    let saved = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6-save",
      kind: SaveWorkflowDraftCommand, projectId: "e6_comp",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft": draft}
    ), req)
    check saved.ok
    check saved.verdict == "draft_saved"
    let view1 = readProjectView(storePath, "e6_comp")
    check view1{"workflow_draft","validation_ok"}.getBool
    check view1{"draft_revision"}.getInt >= 1
    var caps: seq[string]
    for c in view1{"capabilities","commands"}: caps.add(c.getStr)
    check "publish_workflow_draft" in caps

    let unsaved = draft.copy()
    unsaved["objective"] = %"unsaved content"
    unsaved["expected_draft_revision"] = view1{"draft_revision"}
    unsaved["expected_draft_hash"] = view1{"workflow_draft","draft_hash"}
    let refused = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6-unsaved",
      kind: PublishWorkflowDraftCommand, projectId: "e6_comp",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft": unsaved}
    ), req)
    check not refused.ok
    let pub = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6-pub",
      kind: PublishWorkflowDraftCommand, projectId: "e6_comp",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft": {"expected_draft_revision": view1{"draft_revision"}.getInt,
        "expected_draft_hash": view1{"workflow_draft","draft_hash"}.getStr}}
    ), req)
    check pub.ok
    check pub.verdict == "workflow_draft_published"
    let view2 = readProjectView(storePath, "e6_comp")
    check view2{"typed_recipe","recipe_id"}.getStr.len > 0
    check view2{"typed_recipe","nodes"}.len >= 4

  test "stale draft concurrent save refused":
    let storePath = tmp / "stale.sqlite"
    let cwd = tmp / "src2"
    createDir(cwd)
    var req = defaultProjectRequest()
    req.cwd = cwd
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6s-create",
      kind: CreateProjectCommand, projectId: "e6_stale",
      payload: %*{"cwd": cwd, "objective": "stale"}
    ), req)
    let draft = %*{
      "nodes": [
        {"id": "p", "kind": "prep", "title": "P", "depends_on": [],
         "mandate": {"goal": "g"}},
        {"id": "d", "kind": "decision", "title": "D", "depends_on": ["p"],
         "mandate": {"goal": "g"}}
      ]
    }
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6s-1",
      kind: SaveWorkflowDraftCommand, projectId: "e6_stale",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft": draft}
    ), req)
    var draft2 = draft.copy()
    draft2["expected_draft_revision"] = %0  ## outdated vs stored >= 1
    let stale = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6s-2",
      kind: SaveWorkflowDraftCommand, projectId: "e6_stale",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft": draft2}
    ), req)
    check not stale.ok
    check stale.verdict == "stale_draft"

  test "candidate user edit invalidates proof and requires matching hash":
    let storePath = tmp / "edit.sqlite"
    let cwd = tmp / "src3"
    let cand = tmp / "cand3"
    createDir(cwd)
    createDir(cand)
    writeFile(cand / "a.txt", "one\n")
    writeFile(cand / "b.txt", "two\n")
    let before = treeFingerprint(cand)
    var req = defaultProjectRequest()
    req.cwd = cwd
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-create",
      kind: CreateProjectCommand, projectId: "e6_edit",
      payload: %*{"cwd": cwd, "objective": "edit"}
    ), req)
    ## Seed accepted tip via inspect so edit target exists.
    req.candidateTreeRef = cand
    let insp = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-insp",
      kind: InspectCandidateCommand, projectId: "e6_edit",
      payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
    ), req)
    check insp.ok

    let badHash = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-bad",
      kind: EditCandidateFileCommand, projectId: "e6_edit",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{
        "path": "a.txt",
        "content": "changed\n",
        "base_tree_hash": "deadbeef",
        "candidate_tree_ref": cand
      }
    ), req)
    check not badHash.ok
    check badHash.verdict == "stale_candidate"

    let foreign = tmp / "foreign"
    createDir(foreign)
    writeFile(foreign / "a.txt", "one\n")
    writeFile(foreign / "b.txt", "two\n")
    let wrongRoot = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-foreign",
      kind: EditCandidateFileCommand, projectId: "e6_edit",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"path":"a.txt","content":"bad","base_tree_hash":before,"candidate_tree_ref":foreign}
    ), req)
    check not wrongRoot.ok
    check readFile(foreign / "a.txt") == "one\n"
    let metadata = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-meta",
      kind: EditCandidateFileCommand, projectId: "e6_edit",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"path":".git/config","content":"bad","base_tree_hash":before,"candidate_tree_ref":cand}
    ), req)
    check not metadata.ok
    let okEdit = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-ok",
      kind: EditCandidateFileCommand, projectId: "e6_edit",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{
        "path": "a.txt",
        "content": "changed\n",
        "base_tree_hash": before,
        "candidate_tree_ref": cand
      }
    ), req)
    check okEdit.ok
    check okEdit.verdict == "candidate_edited"
    check readFile(cand / "a.txt") == "one\n"
    check treeFingerprint(cand) == before
    let revised = okEdit.report{"candidate_tree_ref"}.getStr
    check revised != cand and readFile(revised / "a.txt") == "changed\n"
    check readFile(revised / "b.txt") == "two\n"
    defer: removeDir(revised)
    let staleEdit = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "e6e-stale",
      kind: EditCandidateFileCommand, projectId: "e6_edit",
      expectedPlanVersion: 0, hasExpectedPlanVersion: true,
      payload: %*{"path":"a.txt","content":"stale","base_tree_hash":before,"candidate_tree_ref":cand}
    ), req)
    check not staleEdit.ok
    check readFile(revised / "a.txt") == "changed\n"
    let view = readProjectView(storePath, "e6_edit")
    check view{"delivery_seal"}.getStr == "user_edited"
    check view{"blocked_reason"}.getStr.len > 0
    check "edit_candidate_file" in view{"capabilities","commands"}.mapIt(it.getStr) or
          view{"local_delivery","candidate_tree_hash"}.getStr.len > 0


  test "malformed dependencies and incomplete convergence rejected":
    let draft = %*{"nodes": [
      {"id":"p","kind":"prep","depends_on":[]},
      {"id":"a","kind":"verify","depends_on":["p"]},
      {"id":"b","kind":"verify","depends_on":["p"]},
      {"id":"d","kind":"decision","depends_on":["a"]}]}
    check not validateWorkflowDraft(draft).ok
    draft["nodes"][3]["depends_on"] = %*["a","b"]
    check validateWorkflowDraft(draft).ok
    draft["nodes"][1]["depends_on"] = %"p"
    check not validateWorkflowDraft(draft).ok


  test "graph mutations persist as a typed recipe without presentation metadata":
    let storePath = tmp / "visual.sqlite"
    let cwd = tmp / "visual-src"
    createDir(cwd)
    var req = defaultProjectRequest()
    req.cwd = cwd
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "visual-create", kind: CreateProjectCommand,
      projectId: "visual", payload: %*{"cwd":cwd,"objective":"graph"}), req)
    let draft = emptyComposerDraft("graph",0)
    let p = addComposerNode(draft,"prep")
    let c = addComposerNode(draft,"coder")
    let v = addComposerNode(draft,"verify")
    let d = addComposerNode(draft,"decision")
    check setComposerEdge(draft,p,c,true)
    check setComposerEdge(draft,c,v,true)
    check setComposerEdge(draft,v,d,true)
    check not setComposerEdge(draft,v,d,true)
    check not setComposerEdge(draft,p,p,true)
    check updateComposerNode(draft,c,"Code","Implement",
      %*{"mandate":{"execution_mode":"tooled","files_likely":["src/main.nim"]},
         "limits":{"max_steps":4,"budget_microusd":"0"}})
    check moveComposerNode(draft,c,340,100)
    check composerLayout(draft)[1].x == 340
    check validateWorkflowDraft(draft).ok
    check setComposerEdge(draft,d,p,true)
    check not validateWorkflowDraft(draft).ok
    check setComposerEdge(draft,d,p,false)
    let extra = addComposerNode(draft,"verify")
    check setComposerEdge(draft,c,extra,true)
    check setComposerEdge(draft,extra,d,true)
    check removeComposerNode(draft,extra)
    check composerNode(draft,d){"depends_on"} == %*[v]
    let bad = draft.copy()
    bad["composer_layout"]["foreign"] = %*{"x":0,"y":0}
    check not validateWorkflowDraft(bad).ok
    let invalid = draft.copy()
    composerNode(invalid,c)["limits"]["max_steps"] = %(-1)
    check not validateWorkflowDraft(invalid).ok
    let saved = executeCommand(storePath,CommandEnvelope(
      schema: CommandEnvelopeSchema,commandId: "visual-save",kind: SaveWorkflowDraftCommand,
      projectId: "visual",expectedPlanVersion: 0,hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft":draft}),req)
    check saved.ok
    let stored = readProjectView(storePath,"visual"){"workflow_draft"}
    check stored{"composer_layout",c,"x"}.getInt == 340
    check stored{"draft_hash"}.getStr.len == 64
    let pub = executeCommand(storePath,CommandEnvelope(
      schema: CommandEnvelopeSchema,commandId: "visual-publish",kind: PublishWorkflowDraftCommand,
      projectId: "visual",expectedPlanVersion: 0,hasExpectedPlanVersion: true,
      payload: %*{"workflow_draft":{"expected_draft_revision":stored{"draft_revision"},
        "expected_draft_hash":stored{"draft_hash"}}}),req)
    check pub.ok
    let recipe = readProjectView(storePath,"visual"){"typed_recipe"}
    check recipe{"composer_layout"}.isNil
    check recipe{"nodes"}.len == 4
    check recipe{"nodes"}[1]{"mandate","execution_mode"}.getStr == "tooled"
    check recipe{"nodes"}[1]{"limits","max_steps"}.getInt == 4
