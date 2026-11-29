## Invoke with "nim e scripts/build_studio.nims [--js-only]" from the repository root.
import std/os

let root = currentSourcePath().parentDir.parentDir
let nim = getCurrentCompilerExe().quoteShell
let jsOnly = "--js-only" in commandLineParams()
withDir root:
  mkDir "build/studio"
  mkDir "build/nimcache_studio_js"
  exec nim & " js -d:release --nimcache:build/nimcache_studio_js -o:build/studio/client.js src/nimfactory/studio/client.nim"
  if not jsOnly:
    mkDir "build/nimcache_studio"
    exec nim & " c -d:release -d:ssl --nimcache:build/nimcache_studio --path:src --path:vendor/NimAgentLibrary/src -o:build/nimfactory-studio src/nimfactory_studio.nim"
