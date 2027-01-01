#!/bin/bash
set -eu
cd "$(dirname "$0")"
exec unshare -n sh -ec 'ip link set lo up; env -i PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 python3 "$1"' lab "${1:-webprobe.py}"
