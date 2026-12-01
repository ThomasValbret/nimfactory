import std/tables

# Package
version       = "0.1.0"
author        = "nimfactory maintainers"
description   = "Local software factory engine: contracts, artifacts, graphs, preparation, budgets"
license       = "Apache-2.0"
srcDir        = "src"
binDir        = "build"
namedBin      = {"nimfactory_cli": "nimfactory_cli", "nimfactory_studio": "nimfactory-studio"}.toTable
installExt    = @["nim"]
skipDirs      = @["tests", "docs", "examples", "recipes", "build"]

# Dependencies
requires "nim >= 2.4.0"
requires "nimagent >= 0.3.0"

# Local path pin: NimAgentLibrary @ 2c8972af2daab88616e9e2a824a171e227248229
# Install with: nimble setup (or set NIMBLE_DIR=/home/nimFactory/.cache/nimble)
# Path override in nimble.paths & config.nims points to vendor/NimAgentLibrary/src

task setup, "Fetch pinned vendor dependencies into vendor/":
  exec "bash scripts/fetch_sdk.sh"

before build:
  exec "nim e scripts/build_studio.nims --js-only"

task test, "Run global Wave A (+A.1) suite":
  exec "bash scripts/test_wave_a.sh"

task testf0, "Run F0 contract tests":
  exec "nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_contracts.nim"
  exec "nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_message_roundtrip.nim"
  exec "nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_message_codec_fidelity.nim"
  exec "nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_fixture_consumers.nim"
  exec "nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_validation_strict.nim"
  exec "nim c -r --path:src --path:vendor/NimAgentLibrary/src tests/f0/test_a1_r5.nim"
  exec "nim c -r --path:src tests/f0/test_contracts_v02.nim"
  exec "nim c -r --path:src tests/f0/test_contracts_purity.nim"

task testwavea, "Alias of test (Wave A + A.1)":
  testTask()

task studio, "Build the local Studio server with its embedded Nim browser client":
  exec "nim e scripts/build_studio.nims"
