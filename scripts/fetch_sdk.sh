#!/usr/bin/env bash
# Fetch the pinned read-only NimAgentLibrary and nimgraph revisions into vendor/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=env_toolchains.sh
source "$ROOT/scripts/env_toolchains.sh"

NIMAGENT_PIN="${NIMAGENT_PIN:-bf22665ece77d7149dbe61df959a6024bf6b26f3}"
NIMAGENT_URL="https://github.com/ThomasValbret/NimAgentLibrary.git"
NIMAGENT_SRC="${NIMAGENT_SOURCE:-}"
if [ -z "$NIMAGENT_SRC" ]; then
  if [ -d /opt/NimAgentLibrary/.git ]; then
    NIMAGENT_SRC="/opt/NimAgentLibrary"
  else
    NIMAGENT_SRC="$NIMAGENT_URL"
  fi
fi

NIMGRAPH_PIN="${NIMGRAPH_PIN:-436d079f1a172d6732a9be5f2cf93b32d309e608}"
NIMGRAPH_URL="https://github.com/ThomasValbret/nimgraph.git"
NIMGRAPH_SRC="${NIMGRAPH_SOURCE:-}"
if [ -z "$NIMGRAPH_SRC" ]; then
  if [ -d /opt/nimgraph/.git ]; then
    NIMGRAPH_SRC="/opt/nimgraph"
  else
    NIMGRAPH_SRC="$NIMGRAPH_URL"
  fi
fi

ensure_repo() {
  local name="$1"
  local src="$2"
  local dest="$3"
  local pin="$4"
  if [ ! -d "$dest/.git" ]; then
    git clone "$src" "$dest"
  fi
  local cur
  cur="$(git -C "$dest" rev-parse HEAD 2>/dev/null || true)"
  if [ "$cur" != "$pin" ]; then
    git -C "$dest" fetch --all --quiet || true
    git -C "$dest" checkout --detach -f "$pin"
  fi
  if [ -n "$(git -C "$dest" status --porcelain)" ]; then
    echo "ERROR: read-only vendor repo $dest has local modifications" >&2
    exit 1
  fi
  echo "$name at $(git -C "$dest" rev-parse HEAD)"
}

mkdir -p "$ROOT/vendor"
ensure_repo "NimAgentLibrary" "$NIMAGENT_SRC" "$ROOT/vendor/NimAgentLibrary" "$NIMAGENT_PIN"
ensure_repo "nimgraph" "$NIMGRAPH_SRC" "$ROOT/vendor/nimgraph" "$NIMGRAPH_PIN"
