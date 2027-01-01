"""User guide build and controls on a fresh stand-alone export."""
from main_native import *
import shutil
tree=S.with_name('nimble-main')
if not tree.exists():
 tree.mkdir()
 sha_ref=sp.Popen(['git','archive',sha],stdout=sp.PIPE,cwd=S)
 sp.run(['tar','-x','-C',str(tree)],check=True,stdin=sha_ref.stdout)
 assert sha_ref.wait()==0
 shutil.copytree(S/'vendor',tree/'vendor')
(tree/'build').mkdir(exist_ok=True)
run('nimble-guided','nimble --offline --useSystemNim -n build && stat -c "%n %s" build/nimfactory_cli build/nimfactory-studio && sha256sum build/nimfactory_cli build/nimfactory-studio',True,tree)
run('missing-nimgraph','nim c --compileOnly --noNimblePath --hints:off --warnings:off -d:nimgraphSrc=/nonexistent --nimcache:build/nimcache-no-graph src/nimfactory_cli.nim',True,tree)
