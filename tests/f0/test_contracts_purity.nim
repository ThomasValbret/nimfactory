## P2 Ports & Adapters purity verification:
## 1. src/nimfactory/contracts.nim must compile without NimAgentLibrary.
## 2. Domain modules under src/nimfactory/ must not import sqlite_ffi, nimagent,
##    nimgraph, asynchttpserver, runtime/journal, or application/compose.

import std/[os, osproc, strutils]

proc checkContractsCompilesPure() =
  let nim = getCurrentCompilerExe().quoteShell
  let outBin = "build/contracts_purity_probe"
  createDir("build")
  defer:
    if fileExists(outBin):
      removeFile(outBin)
  let cmd = nim & " c --noNimblePath -d:nimagentSrc=/nonexistent --hints:off --warnings:off -o:" &
            outBin & " --path:src src/nimfactory/contracts.nim"
  let (output, rc) = execCmdEx(cmd)
  doAssert rc == 0, "contracts.nim failed pure compilation without NimAgentLibrary:\n" & output

proc checkDomainImportsPure() =
  let forbiddenTokens = [
    "sqlite_ffi",
    "nimagent",
    "nimgraph",
    "asynchttpserver",
    "runtime/journal",
    "application/compose"
  ]
  let pureDirs = [
    "src/nimfactory/contracts",
    "src/nimfactory/artifacts",
    "src/nimfactory/budget",
    "src/nimfactory/graph",
    "src/nimfactory/context",
    "src/nimfactory/agents",
    "src/nimfactory/project",
    "src/nimfactory/mission",
    "src/nimfactory/service",
    "src/nimfactory/runtime/executor"
  ]
  let pureFiles = [
    "src/nimfactory/contracts.nim",
    "src/nimfactory/application/project_view.nim",
    "src/nimfactory/application/project_command.nim"
  ]
  var filesToScan: seq[string] = @[]
  for f in pureFiles:
    if fileExists(f):
      filesToScan.add(f)
  for d in pureDirs:
    if dirExists(d):
      for path in walkDirRec(d):
        if path.endsWith(".nim"):
          filesToScan.add(path)

  var violations: seq[string] = @[]
  for path in filesToScan:
    var lineNo = 0
    for line in lines(path):
      inc lineNo
      let trimmed = line.strip()
      if trimmed.startsWith("#"):
        continue
      if trimmed.startsWith("import ") or trimmed.startsWith("from ") or trimmed.startsWith("include "):
        for tok in forbiddenTokens:
          if tok in trimmed:
            violations.add(path & ":" & $lineNo & ": " & trimmed)
  doAssert violations.len == 0, "P2 import violations detected:\n" & violations.join("\n")

checkContractsCompilesPure()
checkDomainImportsPure()
echo "test_contracts_purity: ok"
