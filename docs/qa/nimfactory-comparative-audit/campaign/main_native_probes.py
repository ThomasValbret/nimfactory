from main_native import *
run('f0-b3',nim+'-r -o:build/probe-b3 tests/f0/sondes/b3_formal_probe.nim')
if not run('f0-roundtrip',nim+'-o:build/probe-roundtrip tests/f0/sondes/roundtrip_actuel.nim'):
 for mode in ('sdk','factory'):run('f0-roundtrip-'+mode,'build/probe-roundtrip '+mode)
run('identities','sha256sum build/{main_native_context.nim,main_native_ledger.nim,probe-ledger,probe-repomap,probe-outage,nimfactory_cli,nimfactory-studio,studio/client.js,run_e2e}; for dep in vendor/NimAgentLibrary vendor/nimgraph .; do echo "$dep"; git -C "$dep" rev-parse HEAD; git -C "$dep" status --porcelain --untracked-files=no; done',True)
