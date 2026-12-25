#!/usr/bin/env bash
# Exact stable Linux x64 build also used by nimlang/nim:2.4.2 (amd64).
# Fail before extraction on any HTTP failure or mismatched release artifact.
set -euo pipefail
: "${RUNNER_TEMP:?GitHub runner temporary directory required}"
: "${GITHUB_PATH:?GitHub path file required}"
test "$(uname -sm)" = "Linux x86_64"
dest="$(mktemp -d "$RUNNER_TEMP/nim-toolchain.XXXXXXXX")"
asset="nim-2.4.2-linux_x64.tar.xz"
release="2026-11-13-version-2-4-b27dcb4f70883978e984e427cc24b64eeb7c875f"
digest="0ee5b16e81852a956d4fddb4aa44b5958c645c992132fa43be45f489573ee325"
cd "$dest"
curl --fail --silent --show-error --location --retry 3 --connect-timeout 15 --max-time 120 \
  "https://github.com/nim-lang/nightlies/releases/download/$release/$asset" -o "$asset"
echo "$digest  $asset" | sha256sum --check --strict -
tar -xJf "$asset" --strip-components=1 nim-2.4.2
export PATH="$dest/bin:$PATH"
nim --version | tee version.txt
grep -Fq 'Nim Compiler Version 2.4.2 [Linux: amd64]' version.txt
grep -Fq "git hash: ${release##*-}" version.txt
nimble --version
echo "$dest/bin" >> "$GITHUB_PATH"
