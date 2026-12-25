## M10 Lot D — Studio projection for local delivery + catalog (same IDs as CLI).

import std/[os, json, strutils, tempfiles, sequtils]
import nimfactory/contracts/ports
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/pipeline

proc check(cond: bool; msg: string) =
  if not cond:
    raise newException(AssertionError, "test_m10_lotd_studio: " & msg)

proc main() =
  let tmp = createTempDir("nf-m10d-studio-", "")
  defer: removeDir(tmp)
  let storePath = tmp / "store.sqlite"
  let cwd = tmp / "work"
  let cand = tmp / "cand"
  createDir(cwd)
  createDir(cand)
  writeFile(cand / "hello.txt", "Hello Studio\n")
  let oracle = tmp / "oracle.py"
  writeFile(oracle, "import sys\nfrom pathlib import Path\n" &
    "p=Path(sys.argv[1])/'hello.txt'\n" &
    "print('PASS' if p.is_file() and 'Hello' in p.read_text() else 'FAIL')\n" &
    "raise SystemExit(0 if p.is_file() and 'Hello' in p.read_text() else 1)\n")

  var req = defaultProjectRequest()
  req.storePath = storePath
  req.projectId = "m10d_studio"
  req.cwd = cwd
  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-create",
    kind: CreateProjectCommand, projectId: "m10d_studio",
    payload: %*{"cwd": cwd, "objective": "studio delivery"}
  ), req)

  let insp = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-inspect",
    kind: InspectCandidateCommand, projectId: "m10d_studio",
    payload: %*{"cwd": cwd, "candidate_tree_ref": cand}
  ), req)
  check(insp.ok, "inspect")
  let view1 = readProjectView(storePath, "m10d_studio")
  check(view1{"delivery_seal"}.getStr == "inspected", "seal")
  check(view1{"local_delivery","candidate_tree_hash"}.getStr ==
        insp.report{"candidate_tree_hash"}.getStr, "same identity CLI/Studio")
  proc assertDeliveryCaps(view: JsonNode; expected: seq[string]) =
    let caps = view{"capabilities","commands"}.mapIt(it.getStr)
    let disabled = view{"capabilities","disabled_commands"}.mapIt(it{"name"}.getStr)
    for c in ["inspect_candidate", "compare_tracks", "promote_recipe", "invalidate_convention"]:
      check(c in caps, "capability " & c)
    for c in ["preview_candidate", "accept_candidate", "deliver_local", "rollback_local"]:
      check((c in caps) == (c in expected), "capability " & c & " at " & view{"delivery_seal"}.getStr)
      check((c in disabled) == (c notin expected), "disabled capability " & c)

  assertDeliveryCaps(view1, @["preview_candidate"])
  let early = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-early-accept",
    kind: AcceptCandidateCommand, projectId: "m10d_studio",
    payload: newJObject()
  ), req)
  check(not early.ok, "server refuses accept before preview")
  check(readProjectView(storePath, "m10d_studio"){"delivery_seal"}.getStr == "inspected", "early accept preserves seal")
  let preview = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-preview",
    kind: PreviewCandidateCommand, projectId: "m10d_studio",
    payload: %*{"cwd": cwd, "oracle_path": oracle}
  ), req)
  check(preview.ok, "preview")
  let view2 = readProjectView(storePath, "m10d_studio")
  check(view2{"delivery_seal"}.getStr == "executed", "executed in studio")
  check(view2{"delivery_diffs"}.len >= 1, "diffs visible")
  assertDeliveryCaps(view2, @["preview_candidate", "accept_candidate"])
  let accepted = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-accept",
    kind: AcceptCandidateCommand, projectId: "m10d_studio",
    payload: newJObject()
  ), req)
  check(accepted.ok, "accept after preview")
  let view3 = readProjectView(storePath, "m10d_studio")
  check(view3{"delivery_seal"}.getStr == "accepted", "accepted in studio")
  assertDeliveryCaps(view3, @["deliver_local"])
  let delivered = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-deliver",
    kind: DeliverLocalCommand, projectId: "m10d_studio",
    payload: %*{"cwd": cwd}
  ), req)
  check(delivered.ok, "deliver after accept: " & delivered.message)
  check(readFile(cwd / "hello.txt") == "Hello Studio\n", "actual destination")
  let view4 = readProjectView(storePath, "m10d_studio")
  check(view4{"delivery_seal"}.getStr == "delivered", "delivered in studio")
  check(view4{"delivery_recovery"}.isNil or not view4{"delivery_recovery","required"}.getBool,
    "normal delivery completes its durable effect")
  check(view4{"destination_preview_verified"}.getBool, "actual preview proof visible")
  check(not view4{"destination_verified"}.getBool, "no mission proof without plan")
  check(view4{"materialized_local"}.getBool, "actual destination materialized")
  check(view4{"delivery_status"}.getStr == "delivered_preview_only", "preview-only projection")
  check(not view4{"current_verdict_valid"}.getBool, "no verified mission verdict")
  check(delivered.verdict == "delivered_preview_only", "public command distinguishes preview")
  assertDeliveryCaps(view4, @["rollback_local"])
  let rolled = executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-rollback",
    kind: RollbackLocalCommand, projectId: "m10d_studio",
    payload: %*{"cwd": cwd}
  ), req)
  check(rolled.ok, "rollback after delivery: " & rolled.message)
  check(not fileExists(cwd / "hello.txt"), "rollback removes managed creation")
  let view5 = readProjectView(storePath, "m10d_studio")
  check(view5{"delivery_seal"}.getStr == "inspected", "rollback returns to inspection")
  assertDeliveryCaps(view5, @["preview_candidate"])
  echo "test_m10_lotd_studio: ok"

main()
