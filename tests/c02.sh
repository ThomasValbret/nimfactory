#!/usr/bin/env bash
# Required offline Linux tests. A fired outer watchdog fails the entire suite.
set -euo pipefail
cd "$(dirname "$0")/.."
for tool in /usr/bin/bwrap /usr/bin/tar /usr/bin/xvfb-run xwininfo xauth timeout /usr/bin/python3; do
  command -v "$tool" >/dev/null || { echo "BLOQUÉ C02 — $tool absent" >&2; exit 1; }
done
/usr/bin/bwrap --help | grep -- '--json-status-fd' >/dev/null || { echo "BLOQUÉ C02 — statut JSON Bubblewrap absent" >&2; exit 1; }
test -x build/nf || { echo 'BLOQUÉ C02 — compiler nf' >&2; exit 1; }
nim c -d:release --hints:off -o:build/test_outcomes tests/test_outcomes.nim
nim c -d:release --hints:off -o:build/test_seal tests/test_seal.nim
nim c -d:release -d:ssl -d:c02MissingBwrap --hints:off -o:build/nf-no-bwrap src/nf.nim
sha256sum build/{nf,nf-no-bwrap,test_seal,test_outcomes} tests/fixtures/c02_window.nim
timeout --kill-after=5s 70s build/test_outcomes
timeout --kill-after=5s 300s /usr/bin/python3 tests/c02_v21.py build/nf
echo C02_OK
