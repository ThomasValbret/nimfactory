#!/usr/bin/env python3
"""Independent consumer of the same stable wire fixtures as the pure Nim test.

This verifies the fixture fingerprints and presence semantics. It is not a
second production admission policy or a replacement for the Nim validator.
"""

import hashlib
import json
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2] / "tests/fixtures/provider_execution"


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate key: {key}")
        result[key] = value
    return result


def read(name):
    return json.loads((ROOT / f"{name}.json").read_text(), object_pairs_hook=unique_object)


def fingerprint(receipt):
    body = {key: value for key, value in receipt.items() if key != "fingerprint"}
    canonical = json.dumps(body, sort_keys=True, separators=(",", ":"), ensure_ascii=False, allow_nan=False)
    return hashlib.sha256(canonical.encode()).hexdigest()


def main():
    accepted = read("valid_consumer_json")
    refused = read("valid_refusal")
    for receipt in (accepted, refused):
        assert receipt["schema"] == "nimfactory.provider-execution/0.1"
        assert receipt["fingerprint"] == fingerprint(receipt)
        assert not {"api_key", "headers", "prompt", "messages"} & receipt.keys()
    requested = accepted["requested"]["options"]
    effective = accepted["effective"]["options"]
    assert requested["force_json"] is True and effective["force_json"] is False
    assert effective["temperature"] == 0.0 and effective["max_retries"] == 0
    assert effective["reasoning_effort"] == "" and effective["stop"] == []
    assert "timeout_ms" not in effective
    assert accepted["effective"]["output_mode"] == "consumer_json"
    assert accepted["adaptations"][0]["version"] == "1"
    assert accepted["capabilities"][1]["support"] == "unknown"
    assert accepted["capabilities"][1]["required"] is False
    assert refused["admitted"] is False and refused["effective"] is None
    assert refused["capabilities"][0]["required"] is True
    # These negative vectors have correct hashes; Nim must still reject their
    # unrecorded adaptation/unknown option rather than treating hashes as permission.
    for name in ("invalid_unrecorded_option", "invalid_extra_option"):
        receipt = read(name)
        assert receipt["fingerprint"] == fingerprint(receipt)
    corrupt = read("invalid_fingerprint")
    assert corrupt["fingerprint"] != fingerprint(corrupt)
    print("NF_PROVIDER_EXECUTION_WIRE_OK fixtures=5 inference_spend=0")


if __name__ == "__main__":
    main()
