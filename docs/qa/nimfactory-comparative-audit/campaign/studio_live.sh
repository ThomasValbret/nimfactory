#!/bin/bash
# Chemin de l'export attendu. Aucun appel réseau, aucun accès au coffre.
set -eu
cd "$(dirname "$0")"
app=${1:-/tmp/nfc27/bench/special_nimfactory2_openai_D5_gtk_1/output/bin/app}
dest=${2:-../results/studio_live.json}
if ! test -f "$app" || test -L "$app" || ! test -x "$app"; then
  printf '%s\n' '{"sha":"c61d726e381c71d4dfe236f7a147155abde94ab5","case":"D5_gtk","status":"BLOQUÉ","reason":"aucun exécutable exporté"}' > "$dest"
  exit 2
fi
tmp=$(mktemp -d)
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$tmp"' EXIT
printf 'root:x:0:0:root:/tmp/home:/bin/sh\n' > "$tmp/passwd"
printf 'root:x:0:\n' > "$tmp/group"
printf '3263a1a0bd721ff0b2f552565bed512f\n' > "$tmp/id"
mkdir "$tmp/obs"
# Le bus et le serveur X n'existent que dans la première enceinte. L'application
# n'accède qu'aux sockets de l'essai, aux bibliothèques et à son dossier de données.
env -i PATH=/usr/bin:/bin LANG=C.UTF-8 HOME=/tmp/home XDG_RUNTIME_DIR=/tmp/runtime GTK_A11Y=atspi GSK_RENDERER=cairo GDK_BACKEND=x11 __EGL_VENDOR_LIBRARY_FILENAMES=/usr/share/glvnd/egl_vendor.d/50_mesa.json \
  timeout -k 2 80 bwrap --die-with-parent --unshare-all --dev /dev --proc /proc --tmpfs /tmp \
  --ro-bind /usr /usr --ro-bind /bin /bin --ro-bind /lib /lib --ro-bind /lib64 /lib64 \
  --ro-bind /etc/alternatives /etc/alternatives --ro-bind /etc/fonts /etc/fonts --ro-bind /etc/ld.so.cache /etc/ld.so.cache \
  --ro-bind "$tmp/passwd" /etc/passwd --ro-bind "$tmp/group" /etc/group --ro-bind "$tmp/id" /etc/machine-id \
  --ro-bind "$app" /pkg/app --ro-bind studio_live.py /oracle.py --bind "$tmp/obs" /obs \
  --chdir /tmp -- /bin/sh -ec 'mkdir -m 700 home runtime state; exec xvfb-run -a -s "-screen 0 1280x850x24 -extension GLX -nolisten tcp" dbus-run-session -- python3 /oracle.py'
cp "$tmp/obs/live.json" "$dest"
