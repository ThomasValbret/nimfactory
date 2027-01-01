#!/bin/bash
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$tmp"' EXIT
base=(env -i "PATH=/usr/local/bin:/usr/bin:/bin:/usr/sbin" LANG=C.UTF-8 "HOME=$tmp" "XDG_RUNTIME_DIR=$tmp")
case $1 in
 gtk|product) "${base[@]}" __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json GTK_A11Y=atspi GSK_RENDERER=cairo GDK_BACKEND=x11 xvfb-run -a -s '-screen 0 1440x1000x24 -nolisten tcp -extension GLX' dbus-run-session -- python3 studio_"$1".py "${2:-/tmp/nfc27/nimfactory2}";;
 web|questions)
  mkdir -p "$tmp"/{campaign,build,results,evidence/screenshots}
  cp studio_web.py "$tmp/campaign/"
  cp "${2:-/tmp/nfc27/main}/build/nimfactory-studio" "$tmp/build/"
  chown -R nobody "$tmp"
  rc=0
  unshare -n sh -ec 'ip link set lo up; cd "$1"; shift; exec runuser -u nobody -- "$@"' sh "$tmp" "${base[@]}" python3 campaign/studio_web.py "$1" || rc=$?
  cp "$tmp"/results/studio_"$1".json ../results/
  for f in "$tmp"/evidence/screenshots/web-*.png; do if test -f "$f"; then cp "$f" ../evidence/screenshots/; fi; done
  exit "$rc";;
esac
