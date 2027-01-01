"""Reproduce the pure CI group without either vendor or any SDK in Nimble's search path."""
from main_native import *
import shutil
tree=S.with_name('pure-main')
if not tree.exists():
 tree.mkdir()
 sha_ref=sp.Popen(['git','archive',sha],stdout=sp.PIPE,cwd=S)
 sp.run(['tar','-x','-C',str(tree)],check=True,stdin=sha_ref.stdout)
 assert sha_ref.wait()==0
(tree/'build').mkdir(exist_ok=True)
assert not (tree/'vendor/NimAgentLibrary/src').exists() and not (tree/'vendor/nimgraph/src').exists()
workflow=(S/'.github/workflows/ci.yml').read_text()
units=workflow.split('      - name: Compile pure contracts',1)[1].split('run: |',1)[1].split('  offline-shards:',1)[0].replace('\\\n',' ')
for i,cmd in enumerate(['python3 scripts/m12_campaign.py --self-test',*units.strip().splitlines()]):
 cmd=cmd.strip()
 if cmd:
  assert cmd.startswith(('nim c ','python3 tests/f0/','python3 scripts/m12_campaign.py --self-test'))
  run('isolated-pure-'+str(i),'export HOME=/tmp NIMBLE_DIR=/tmp/.nimble; '+cmd,src=tree)
