## Factory-owned instructional skills. No dynamic code or permissions.
## Each entry is explicitly versioned and requires already admitted tools.
import std/[strutils]
import ./[agent_capabilities, canonical]

type FactorySkill* = object
  id*, version*, content*: string
  tools*: seq[string]

proc factorySkills*(): seq[FactorySkill] =
  @[
    FactorySkill(id: "revision-edit", version: "1",
      tools: @["workRead", "workEdit"],
      content: "REVISION_EDIT_V1: Read the exact current revision before editing. Make a minimal change against that revision. Re-read after a stale revision refusal; never invent a preimage. Check the resulting behavior against the mandate."),
    FactorySkill(id: "create-files", version: "1",
      tools: @["workCreate"],
      content: "CREATE_FILES_V1: Create only missing files in the authorized scope. Do not overwrite an existing file via creation. Check imports and entrypoints against the project layout. Let the independent engine checks decide acceptance."),
    FactorySkill(id: "verify-command", version: "1",
      tools: @["workCommand"],
      content: "VERIFY_COMMAND_V1: Invoke only a command already approved by the host. Inspect its actual exit code and diagnostic; distinguish a failed check from an unavailable check. Never alter the oracle to obtain a pass."),
    FactorySkill(id: "diagnose-readonly", version: "1",
      tools: @["workSearch", "workRead"],
      content: "DIAGNOSE_READONLY_V1: Identify the smallest relevant evidence set. Read the actual source and distinguish observation from hypothesis. Return file and revision references. Do not modify the tree or request wider permissions.")
  ]

proc skillDescriptor*(s: FactorySkill): CapabilityDescriptor =
  result = CapabilityDescriptor(id: "skill:" & s.id, version: s.version,
    kind: ckSkill, origin: "factory-builtin", revision: sha256Hex(s.content),
    scope: "instruction_only", available: s.content.len > 0)
  for t in s.tools: result.prerequisites.add("tool:" & t)

proc validSkillName*(name: string): bool =
  name.len in 1..64 and name.allCharsInSet({'a'..'z','0'..'9','-'})
