def compute_totals(order: dict, tax_enabled: bool = True) -> dict:
    subtotal = sum(int(i["qty"]) * int(i["unit_cents"]) for i in order.get("items", []))
    pct = int(order.get("tax_rate_pct", 0)) if tax_enabled else 0
    tax = (subtotal * pct) // 100
    return {
        "order_id": order["order_id"],
        "subtotal_cents": subtotal,
        "tax_cents": tax,
        "total_cents": subtotal + tax,
    }
