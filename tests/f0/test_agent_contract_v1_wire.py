"""Independent consumer of portable v1 JSON fixtures and wire schemas.
No Nim/SDK import or external Python dependency. This checks only the structural
subset used by the schemas, not Factory semantic admission or qualification.
"""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def load(path):
    def unique(pairs):
        out = {}
        for key, value in pairs:
            if key in out:
                raise ValueError(f"duplicate key: {key}")
            out[key] = value
        return out

    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique)


def check(value, schema, root):
    known = {"$schema", "title", "description", "$defs", "$ref", "allOf",
             "type", "additionalProperties", "required", "properties", "const",
             "enum", "minLength", "pattern", "minimum", "maximum", "items",
             "uniqueItems"}
    assert not (schema.keys() - known), schema.keys() - known
    if "$ref" in schema:
        prefix = "#/$defs/"
        assert schema["$ref"].startswith(prefix)
        check(value, root["$defs"][schema["$ref"][len(prefix):]], root)
    for sub in schema.get("allOf", []):
        check(value, sub, root)
    types = {"object": dict, "array": list, "string": str,
             "integer": int, "boolean": bool}
    if "type" in schema:
        assert type(value) is types[schema["type"]], value
    if "const" in schema:
        assert type(value) is type(schema["const"]) and value == schema["const"]
    if "enum" in schema:
        assert value in schema["enum"], value
    if "minLength" in schema:
        assert len(value) >= schema["minLength"]
    if "pattern" in schema:
        assert re.fullmatch(schema["pattern"], value)
    if "minimum" in schema:
        assert value >= schema["minimum"]
    if "maximum" in schema:
        assert value <= schema["maximum"]
    if isinstance(value, dict):
        props = schema.get("properties", {})
        assert set(schema.get("required", [])) <= value.keys()
        if schema.get("additionalProperties") is False:
            assert value.keys() <= props.keys()
        for key in value.keys() & props.keys():
            check(value[key], props[key], root)
    if isinstance(value, list):
        if schema.get("uniqueItems"):
            assert len({json.dumps(x, sort_keys=True) for x in value}) == len(value)
        if "items" in schema:
            for item in value:
                check(item, schema["items"], root)


profiles_schema = load(ROOT / "schemas/agent-profile.v1.schema.json")
composition_schema = load(ROOT / "schemas/agent-composition.v1.schema.json")
fixtures = ROOT / "tests/fixtures/agent_contract_v1"
profiles = load(fixtures / "profiles.json")
composition = load(fixtures / "composition.json")
assert len(profiles) == 16 and len({p["id"] for p in profiles}) == 16
for profile in profiles:
    check(profile, profiles_schema, profiles_schema)
check(composition, composition_schema, composition_schema)

def reject(value, schema):
    try:
        check(value, schema, schema)
    except AssertionError:
        return
    raise AssertionError("invalid wire fixture accepted")


reject({**composition, "sdk_type": "AgentOptions"}, composition_schema)
reject({**composition, "limits": {**composition["limits"], "max_children": -1}}, composition_schema)
reject({**composition, "capabilities": [{"id": "workRead", "version": "1", "required": True}]}, composition_schema)
reject({**composition, "capabilities": [{"id": "file.read", "version": "2", "required": True}]}, composition_schema)
print("agent_contract_v1_wire: ok")
