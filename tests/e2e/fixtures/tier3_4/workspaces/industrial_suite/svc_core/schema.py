def validate_order(order: dict) -> dict:
    if not isinstance(order, dict) or "order_id" not in order:
        raise ValueError("order_id required")
    items = order.get("items", [])
    if not isinstance(items, list):
        raise ValueError("items must be a list")
    for item in items:
        if int(item["qty"]) < 0 or int(item["unit_cents"]) < 0:
            raise ValueError("negative quantity or price")
    return order
