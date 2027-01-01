#!/bin/bash
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'python3 -c "import shutil,sys;shutil.rmtree(sys.argv[1])" "$tmp"' EXIT
cp fixtures/studio_counter.nim "$tmp/reference.nim"
sed '/^discard g_signal_connect_data(add,/d' fixtures/studio_counter.nim > "$tmp/mutant.nim"
for kind in reference mutant; do
  env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$tmp" nim c -d:release --hints:off -o:"$tmp/$kind" "$tmp/$kind.nim"
  bash studio_live.sh "$tmp/$kind" "../results/studio_live_$kind.json"
done
python3 - <<'PY'
import json
assert [json.load(open('../results/studio_live_'+x+'.json'))['oracle'] for x in ('reference','mutant')]==[True,False]
PY
