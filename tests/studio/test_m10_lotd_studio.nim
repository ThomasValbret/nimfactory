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
  let caps = view1{"capabilities","commands"}.mapIt(it.getStr)
  for c in ["inspect_candidate", "preview_candidate", "accept_candidate",
            "deliver_local", "rollback_local", "compare_tracks",
            "promote_recipe", "invalidate_convention"]:
    check(c in caps, "capability " & c)

  discard executeCommand(storePath, CommandEnvelope(
    schema: CommandEnvelopeSchema, commandId: "st-preview",
    kind: PreviewCandidateCommand, projectId: "m10d_studio",
    payload: %*{"cwd": cwd, "oracle_path": oracle}
  ), req)
  let view2 = readProjectView(storePath, "m10d_studio")
  check(view2{"delivery_seal"}.getStr == "executed", "executed in studio")
  check(view2{"delivery_diffs"}.len >= 1, "diffs visible")
  echo "test_m10_lotd_studio: ok"

main()
