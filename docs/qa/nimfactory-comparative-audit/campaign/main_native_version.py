"""Read-only binary provenance. This subcommand performs no work and accesses no provider."""
from main_native import *
for name,path in [('ci',S),('nimble',S.with_name('nimble-main'))]:
 run('version-'+name,'build/nimfactory_cli campaign version',True,path)
