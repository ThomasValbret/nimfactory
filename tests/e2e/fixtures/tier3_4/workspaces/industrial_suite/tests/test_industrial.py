import unittest
from svc_core.schema import validate_order
from svc_pricing.pricing import compute_totals


class TestIndustrialSuite(unittest.TestCase):
    def test_schema_and_pricing(self):
        order = validate_order({
            "order_id": "ORD-UNIT-1",
            "items": [{"sku": "X", "qty": 2, "unit_cents": 1000}],
            "tax_rate_pct": 20,
        })
        res = compute_totals(order, tax_enabled=True)
        self.assertEqual(res["total_cents"], 2400)


if __name__ == "__main__":
    unittest.main()
