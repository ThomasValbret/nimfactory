## Bind pin NimAgent work* tools to a private candidate worktree for Factory.
## Opt-in SDK import (`nimagent/tools/work_tools`); tools run only inside the agent loop.

import std/[os, strutils, sequtils, json, monotimes]
import nimagent
import nimagent/tools/work_tools
import nimagent/storage/backend
import ./agent_builder
import ../../contracts/agent_capabilities

const
  WorkToolNames* = ["workSearch", "workRead", "workEdit", "workCommand", "workCreate"]

proc scopedWriteTool(tool: Tool; allowed, excluded: seq[string]): Tool =
  result = tool
  let upstream = tool.authorizeArgs
  result.authorizeArgs = proc(args: JsonNode): string =
    if args.isNil or args.kind != JObject or not args.hasKey("path") or
        args["path"].kind != JString:
      return "candidate_write_path_required"
    if not candidateWriteAllowed(args["path"].getStr, allowed, excluded):
      return "candidate_write_scope_denied"
    if upstream != nil: return upstream(args)
    ""

proc registerCandidateWorkTools*(
    builder: NimagentAgentBuilder;
    candidateRoot: string;
    modifiableFiles: seq[string];
    allowCreate: bool;
    approvedCommands: seq[ApprovedCommandSpec] = @[];
    excludedPaths: seq[string] = @[]
) =
  ## Registers only the tools Lot 2 opens: workSearch/Read/Edit/Command (+ Create).
  if builder.isNil:
    raise newException(ValueError, "AgentBuilder required to register work tools")
  let root = absolutePath(candidateRoot)
  if not dirExists(root):
    raise newException(IOError, "candidate root missing: " & root)

  let storeRoot = getTempDir() / ("nf_work_store_" & $getCurrentProcessId() &
                                  "_" & $getMonoTime().ticks)
  createDir(storeRoot)
  let storage = newFileStorageBackend(storeRoot, "nf-tooled-coder")
  let session = newSession(storage = storage)

  var tools: seq[Tool] = @[]
  if allowCreate:
    # Project profile unlocks workCreate; strip list/move/delete/changes.
    let projectTools = newProjectTools(
      root, session,
      permissions = {pfCreate, pfEdit},
      confirmations = {},
      stateDir = storeRoot / "project_state")
    for t in projectTools:
      if t.name in ["workSearch", "workRead", "workEdit", "workCreate"]:
        tools.add(t)
  else:
    let editor = newWorkEditor(esExact)
    tools = newWorkTools(
      root, session,
      modifiableFiles = modifiableFiles,
      readableFiles = modifiableFiles,
      readablePrefixes = (if modifiableFiles.len == 0: @["."] else: @[]),
      commands = approvedCommands,
      stateDir = storeRoot / "work_state",
      editor = editor)

  for t in tools:
    if t.name in ["workEdit", "workCreate"]:
      builder.registerTool(scopedWriteTool(t, modifiableFiles, excludedPaths))
    else:
      builder.registerTool(t)

proc criteriaToApprovedCommands*(criteria: seq[string]; cwd: string): seq[ApprovedCommandSpec] =
  ## Map simple shell: criteria into approved workCommand entries.
  ## Complex oracles stay on Factory CheckRunner (external).
  result = @[]
  discard cwd
  var idx = 0
  for c in criteria:
    let cl = c.strip()
    if cl.startsWith("shell:"):
      inc idx
      let cmd = cl["shell:".len .. ^1].strip()
      if cmd.len == 0: continue
      result.add(approvedCommand(
        commandId = "chk-" & $idx,
        executable = "/bin/sh",
        args = @["-c", cmd],
        workingDir = ".",
        timeoutMs = 30_000))
