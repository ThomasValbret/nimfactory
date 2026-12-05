#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/scripts/vendor_pins.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
sha="$(read_vendor_pin NimAgentLibrary)"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]]
graph="$(read_vendor_pin nimgraph)"
[[ "$graph" =~ ^[0-9a-f]{40}$ ]]
printf 'NimAgentLibrary=%s\n' "$sha" > "$tmp/pins"
test "$(read_vendor_pin NimAgentLibrary "$tmp/pins")" = "$sha"
if read_vendor_pin nimgraph "$tmp/pins"; then exit 1; fi
printf 'NimAgentLibrary=%s\n' "$sha" >> "$tmp/pins"
if read_vendor_pin NimAgentLibrary "$tmp/pins"; then exit 1; fi
printf 'NimAgentLibrary=main\n' > "$tmp/pins"
if read_vendor_pin NimAgentLibrary "$tmp/pins"; then exit 1; fi
printf 'NimAgentLibrary=%s=extra\n' "$sha" > "$tmp/pins"
if read_vendor_pin NimAgentLibrary "$tmp/pins"; then exit 1; fi
echo "VENDOR_PINS_OK"
