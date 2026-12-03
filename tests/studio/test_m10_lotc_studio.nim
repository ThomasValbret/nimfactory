## M10 Lot C — Studio projection for typed recipe public path.
## HTTP/production path: attach → clarify → publish; same plan id as CLI.
## Chromium soft-skip when Playwright missing (same pattern as Lot A).

import std/[json, os, strutils, tempfiles, unittest, options, sequtils]
import nimfactory/contracts/ports
import nimfactory/application/[compose, project_command, project_view]
import nimfactory/project/pipeline
import ../e2e/lib/studio_driver

let root = currentSourcePath().parentDir.parentDir.parentDir
let recipeOk = root / "tests/fixtures/contracts/typed_recipe_ok.json"
let recipeFrame = root / "tests/fixtures/contracts/typed_recipe_framing.json"

suite "M10 LotC Studio typed recipe surface":
  test "client exposes attach/clarify/publish and framing UI":
    let clientSrc = readFile(root / "src/nimfactory/studio/client.nim")
    check "attach_typed_recipe" in clientSrc
    check "clarify_framing" in clientSrc
    check "publish_revision" in clientSrc
    check "QUESTIONS BLOQUANTES" in clientSrc
    check "recipe_nodes" in clientSrc

  test "CLI attach+publish ids match Studio snapshot":
    let tmp = createTempDir("nf-m10c-studio-", "")
    defer: removeDir(tmp)
    let storePath = tmp / "store.sqlite"
    let cwd = tmp / "cwd"
    createDir(cwd)
    writeFile(cwd / "AGENTS.md", "Studio Lot C\n")
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m10c_studio"
    req.cwd = cwd
    req.route = "api"
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "s-create",
      kind: CreateProjectCommand, projectId: "m10c_studio",
      payload: %*{"cwd": cwd, "objective": "hello"}
    ), req)
    let ask = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "s-ask",
      kind: AskPlanCommand, projectId: "m10c_studio",
      payload: %*{
        "cwd": cwd, "objective": "hello",
        "typed_recipe_path": recipeOk
      }
    ), req)
    check ask.ok
    let planId = ask.doc.currentPlanVersion
    let view = readProjectView(storePath, "m10c_studio")
    check view{"current_plan_version"}.getInt == planId
    check view{"typed_recipe","recipe_id"}.getStr == "hello.typed.v1"
    check view{"recipe_nodes"}.len == 4
    check view{"qualify_status"}.getStr == "ready"
    check "attach_typed_recipe" in view{"capabilities","commands"}.mapIt(it.getStr)
    var sawPub = false
    for e in view{"events"}:
      if e{"kind"}.getStr == "typed_recipe.published":
        sawPub = true
    check sawPub

  test "framing then clarify on production capabilities":
    let tmp = createTempDir("nf-m10c-studio-f-", "")
    defer: removeDir(tmp)
    let storePath = tmp / "store.sqlite"
    let cwd = tmp / "cwd"
    createDir(cwd)
    var req = defaultProjectRequest()
    req.storePath = storePath
    req.projectId = "m10c_studio_f"
    req.cwd = cwd
    discard executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "f-create",
      kind: CreateProjectCommand, projectId: "m10c_studio_f",
      payload: %*{"cwd": cwd, "objective": "cli"}
    ), req)
    let att = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "f-att",
      kind: AttachTypedRecipeCommand, projectId: "m10c_studio_f",
      payload: %*{"typed_recipe_path": recipeFrame}
    ), req)
    check att.verdict == "blocked_framing"
    let view = readProjectView(storePath, "m10c_studio_f")
    check view{"framing_questions"}.len == 1
    check "clarify_framing" in view{"capabilities","commands"}.mapIt(it.getStr)
    let clar = executeCommand(storePath, CommandEnvelope(
      schema: CommandEnvelopeSchema, commandId: "f-clar",
      kind: ClarifyFramingCommand, projectId: "m10c_studio_f",
      payload: %*{
        "clarify_answers": [{
          "question": "Quel est le nom exact du binaire CLI à créer ?",
          "answer": "pair_diff.py"
        }]
      }
    ), req)
    check clar.ok
    let view2 = readProjectView(storePath, "m10c_studio_f")
    check view2{"qualify_status"}.getStr == "ready"
    check "publish_revision" in view2{"capabilities","commands"}.mapIt(it.getStr)

  test "studio binary present or soft-skip (Chromium not required for Lot C projection)":
    let studioOpt = resolveStudioBinary(root, strict = false)
    if studioOpt.isNone:
      echo "SKIP_STUDIO_BIN_MISSING — projection tests above remain authoritative"
    else:
      check fileExists(studioOpt.get())
      echo "studio_bin_ok"
