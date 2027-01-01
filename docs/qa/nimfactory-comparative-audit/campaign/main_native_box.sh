#!/bin/bash
set -eu
s=$1
shift
exec env -i PATH=/opt/nim-2.4.2/bin:/usr/bin:/bin LANG=C.UTF-8 HOME=/cache NIMFACTORY_DISABLE_KEYS_FILE=1 USER=root  taskset -c "${NF_CORES:-0-7}" bwrap --die-with-parent --unshare-all --new-session --ro-bind /usr /usr --ro-bind /opt/nim-2.4.2 /opt/nim-2.4.2 --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/sbin /sbin --ro-bind /etc/ld.so.cache /etc/ld.so.cache --ro-bind /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt --ro-bind /etc/alternatives /etc/alternatives --ro-bind /etc/hosts /etc/hosts --ro-bind /etc/nsswitch.conf /etc/nsswitch.conf --ro-bind /etc/fonts /etc/fonts --proc /proc --dev /dev --tmpfs /tmp --bind "$s" /src --bind "$s/../cache-main" /cache --chdir /src "$@"
