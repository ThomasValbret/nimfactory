## Host-owned, bounded static Python check vocabulary.
## No candidate-provided verifier source or command is accepted.
import std/strutils

type HostConstraint* = object
  ok*: bool
  kind*, path*, symbol*, reason*: string

const HostConstraintPrefixes* = ["python_stdlib_imports:", "python_no_network_imports:",
  "python_project_imports:", "python_defines:"]

proc isHostConstraint*(token: string): bool =
  for prefix in HostConstraintPrefixes:
    if token.startsWith(prefix): return true

proc safePythonPath(path: string): bool =
  if path.len notin 1..512 or path != path.strip or not path.endsWith(".py") or
      path.startsWith("/") or '\\' in path or ':' in path or '\0' in path: return false
  for part in path.split('/'):
    if part in ["", ".", "..", ".git", ".nimfactory", ".venv", "venv", "node_modules",
                 "build", "nimcache", "__pycache__", "inject"]: return false
    for ch in part:
      if ord(ch) < 32 or ord(ch) == 127: return false
  true

proc parseHostConstraint*(token: string): HostConstraint =
  if token != token.strip or token.len > 640:
    result.reason = "invalid host constraint token"; return
  var suffix = ""
  for prefix in HostConstraintPrefixes:
    if token.startsWith(prefix):
      result.kind = prefix[0 ..< prefix.len-1]
      suffix = token[prefix.len .. ^1]
      break
  if result.kind.len == 0:
    result.reason = "unknown host constraint"; return
  if result.kind == "python_defines":
    let sep = suffix.find("::")
    if sep <= 0:
      result.reason = "python_defines requires path::symbol"; return
    result.path = suffix[0 ..< sep]
    result.symbol = suffix[sep+2 .. ^1]
    if result.symbol.len notin 1..80 or
       result.symbol[0] notin {'a'..'z','A'..'Z','_'}:
      result.reason = "invalid Python symbol"; return
    for ch in result.symbol:
      if ch notin {'a'..'z','A'..'Z','0'..'9','_'}:
        result.reason = "invalid Python symbol"; return
  else:
    result.path = suffix
  if not safePythonPath(result.path):
    result.reason = "unsafe host constraint source path"; return
  result.ok = true
