import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from svc_core.schema import validate_order
from svc_pricing.pricing import compute_totals

TAX_ENABLED = False


def process_order_file(path: str) -> dict:
    order = json.loads(Path(path).read_text(encoding="utf-8"))
    validate_order(order)
    return compute_totals(order, tax_enabled=TAX_ENABLED)


if __name__ == "__main__":
    print(json.dumps(process_order_file(sys.argv[1]), sort_keys=True))
