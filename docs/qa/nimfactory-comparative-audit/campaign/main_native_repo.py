"""Generate fresh, nested synthetic repos, deterministic across engines."""
from pathlib import Path
import sys
TARGETS=['z/ledger.py','z/checksum.py']
BRIEF='Fix compute_polar_balance for negative values. Preserve the existing checksum.'
def generate(root,n):
 root=Path(root)
 assert n>=2 and not root.exists()
 root.mkdir(parents=True)
 for i in range(n-2):
  kind='tests' if i%50==0 else 'views'
  f=root/f'{kind}/{i//100:04}/item{i:05}.py'
  f.parent.mkdir(exist_ok=True,parents=True)
  f.write_text(f'def render_item_{i}(x):\n    return str(x)\n')
 (root/'z').mkdir()
 (root/TARGETS[0]).write_text('from .checksum import checksum\ndef compute_polar_balance(n):\n    return abs(n), checksum(n)\n')
 (root/TARGETS[1]).write_text('def checksum(n):\n    return n % 17\n')
if __name__=='__main__':generate(sys.argv[1],int(sys.argv[2]))
