#!/usr/bin/env bash
# Xvfb et AT-SPI sont obligatoires pour ce point d'entrée.
set -euo pipefail
cd "$(dirname "$0")/.."
for tool in xvfb-run Xvfb xauth dbus-run-session /usr/bin/python3; do
  command -v "$tool" >/dev/null || { echo "BLOQUÉ C01 GTK — $tool absent" >&2; exit 1; }
done
bin=$(realpath "${1:-build}")
test -x "$bin/nf" && test -x "$bin/nfstudio" || { echo 'BLOQUÉ C01 GTK — compiler nf et nfstudio' >&2; exit 1; }
mode=${2:-full}
case "$mode" in
  full|witness) pilot=tests/test_c01_gtk.py ;;
  q01|q02) pilot=tests/c01_q.py ;;
  *) echo "Mode GTK inconnu ($mode)" >&2; exit 1 ;;
esac
tmp=$(mktemp -d)
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$tmp"' EXIT
env -i HOME="$tmp" TMPDIR="$tmp" XDG_RUNTIME_DIR="$tmp" LANG=C.UTF-8 PATH=/usr/bin:/bin \
  GTK_A11Y=atspi GSK_RENDERER=cairo GDK_BACKEND=x11 \
  __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json \
  timeout 180s xvfb-run -a -s '-screen 0 1440x1000x24 -nolisten tcp -extension GLX' \
  dbus-run-session -- python3 "$pilot" "$bin" "$mode"
