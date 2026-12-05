#!/usr/bin/env bash
# SOURCE_REVISION is data, never sourced as executable shell.
# Exactly one full lowercase commit SHA is accepted per dependency.
read_vendor_pin() {
  local key="$1"
  local revision_file="${2:-$(dirname "${BASH_SOURCE[0]}")/../SOURCE_REVISION}"
  local sha
  sha="$(awk -F= -v key="$key" '$1 == key { print substr($0, index($0, "=") + 1) }' "$revision_file")" || return 1
  if [[ ! "$sha" =~ ^[0-9a-f]{40}$ ]]; then
    echo "ERROR: missing, ambiguous or invalid pin for $key in $revision_file" >&2
    return 1
  fi
  printf '%s\n' "$sha"
}
