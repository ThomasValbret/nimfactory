#!/bin/bash
set -eu
C=$(cd "$(dirname "$0")" && pwd)
s=$(realpath "$1")
mkdir -p "$s/../cache-main" "$s/build"
cd "$s"
env -i HOME="$s/../cache-main" PATH=/usr/bin:/bin NIMAGENT_SOURCE="${NIMAGENT_SOURCE:-}" NIMGRAPH_SOURCE="${NIMGRAPH_SOURCE:-}" GIT_TERMINAL_PROMPT=0 bash scripts/fetch_sdk.sh
bash "$C/main_native_box.sh" "$s" bash -c 'cd vendor/NimAgentLibrary && nimble --offline --useSystemNim -n install'
