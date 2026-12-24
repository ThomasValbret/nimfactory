## Offline admission of the intentionally small schema subset consumed by the
## pinned SDK. This guard does not replace the SDK's value validation.
import std/[json, math, strutils, unittest]
import nimfactory/adapters/nimagent/structured_schema
import nimagent/validation/json_schema as sdkSchema
import nimagent/messages
import nimagent/normalization/normalizer

proc objectWith(field: JsonNode): JsonNode =
  %*{"type": "object", "properties": {"value": field},
    "required": ["value"], "additionalProperties": false}

suite "Admitted structured schema subset":
  test "primitive properties, arrays, nullable types and annotations are admitted":
    let schema = %*{"type": "object", "title": "Result", "description": "fixture", "$comment": "local",
      "properties": {
        "label": {"type": "string", "enum": ["a", "b"]},
        "count": {"type": "integer"}, "ratio": {"type": "number"},
        "ok": {"type": "boolean"}, "nothing": {"type": "null"},
        "optional": {"type": ["string", "null"]},
        "items": {"type": "array", "items": {"type": "integer"}}},
      "required": ["label", "count"], "additionalProperties": false}
    check schemaAdmissionError(schema) == ""
    let value = %*{"label": "a", "count": 2, "ratio": 0.5,
      "ok": true, "nothing": nil, "optional": nil, "items": [1, 2]}
    check schemaValueSafetyError(value, schema) == ""
    check sdkSchema.validateToolArguments(value, schema).len == 0

  test "pattern ignored by pinned SDK is rejected by admission":
    let schema = objectWith(%*{"type": "string", "pattern": "^a$"})
    let wrong = %*{"value": "b"}
    check sdkSchema.validateToolArguments(wrong, schema).len == 0
    check schemaAdmissionError(schema).len > 0

  test "unsupported validators and references are refused without interpretation":
    for keyword in ["pattern", "$ref", "$defs", "oneOf", "anyOf", "allOf", "not", "if",
                    "minimum", "maximum", "minLength", "maxLength", "format", "default"]:
      var field = %*{"type": "string"}
      field[keyword] = %"not-admitted"
      check schemaAdmissionError(objectWith(field)).len > 0

  test "the root is an explicitly typed object":
    for schema in [newJNull(), newJArray(), newJObject(), %*{"type": "string"},
                   %*{"type": ["object", "null"]}, %*{"properties": {"x": {"type": "string"}}}]:
      check schemaAdmissionError(schema).len > 0
    check schemaAdmissionError(%*{"type": "object"}) == ""

  test "keyword shapes are checked before the SDK sees them":
    for schema in [
        %*{"type": "object", "properties": []},
        %*{"type": "object", "properties": {"x": nil}},
        %*{"type": "object", "required": "x"},
        %*{"type": "object", "required": [7]},
        %*{"type": "object", "required": ["x", "x"]},
        %*{"type": "object", "additionalProperties": {"type": "string"}},
        %*{"type": "object", "title": 7},
        %*{"type": "object", "description": false},
        %*{"type": "object", "enum": {}},
        %*{"type": "object", "enum": []},
        objectWith(%*{"type": "array", "items": []})]:
      check schemaAdmissionError(schema).len > 0

  test "keywords that the SDK would ignore on a different type are rejected":
    check schemaAdmissionError(objectWith(%*{"type": "string", "properties": {}})).len > 0
    check schemaAdmissionError(objectWith(%*{"type": "number", "required": ["x"]})).len > 0
    check schemaAdmissionError(%*{"type": "object", "items": {"type": "integer"}}).len > 0

  test "unions are limited to one standard type plus null":
    check schemaAdmissionError(objectWith(%*{"type": ["null", "integer"]})) == ""
    for value in [%*["string", "integer"], %*["null", "null"],
                  %*["string", "null", "integer"], %*["string", 1], %"unknown"]:
      check schemaAdmissionError(objectWith(%*{"type": value})).len > 0

  test "schema traversal has depth, node and text ceilings":
    var deep = %*{"type": "string"}
    for i in 0 .. 40: deep = objectWith(deep)
    check schemaAdmissionError(deep).len > 0
    var wide = %*{"type": "object", "properties": {}}
    for i in 0 .. 5000: wide["properties"]["p" & $i] = %*{"type": "string"}
    check schemaAdmissionError(wide).len > 0
    check schemaAdmissionError(%*{"type": "object", "description": repeat("x", 65537)}).len > 0

suite "SDK pre-validation value safety":
  test "large floating integers are refused before machine integer conversion":
    let schema = objectWith(%*{"type": "integer"})
    check schemaValueSafetyError(%*{"value": 1e30}, schema).len > 0
    check schemaValueSafetyError(%*{"value": -1e30}, schema).len > 0
    check schemaValueSafetyError(%*{"value": 2.0}, schema) == ""
    check sdkSchema.validateToolArguments(%*{"value": 2.0}, schema).len == 0
    let boundary = pow(2.0, float(sizeof(int) * 8 - 1))
    check schemaValueSafetyError(%*{"value": boundary}, schema).len > 0
    check schemaValueSafetyError(%*{"value": -boundary}, schema) == ""

  test "large finite numbers remain permitted where no integer conversion occurs":
    let schema = objectWith(%*{"type": "number"})
    let value = %*{"value": 1e200}
    check schemaValueSafetyError(value, schema) == ""
    check sdkSchema.validateToolArguments(value, schema).len == 0

  test "nested integer arrays and nullable objects receive the same safety guard":
    let schema = objectWith(%*{"type": ["object", "null"], "properties": {
      "items": {"type": "array", "items": {"type": ["integer", "null"]}}}})
    check schemaAdmissionError(schema) == ""
    check schemaValueSafetyError(%*{"value": {"items": [1e30]}}, schema).len > 0
    check schemaValueSafetyError(%*{"value": {"items": [2, nil]}}, schema) == ""

  test "nonfinite values and oversized trees are refused independently of unknown fields":
    let schema = %*{"type": "object", "additionalProperties": true}
    check schemaValueSafetyError(%*{"unknown": newJFloat(NaN)}, schema).len > 0
    check schemaValueSafetyError(%*{"unknown": newJFloat(Inf)}, schema).len > 0
    var deep = %1
    for i in 0 .. 40: deep = %*{"nested": deep}
    check schemaValueSafetyError(deep, schema).len > 0

  test "ordinary schema mismatches remain the SDK validator's responsibility":
    let schema = objectWith(%*{"type": "integer"})
    let wrong = %*{"value": "wrong-type"}
    check schemaValueSafetyError(wrong, schema) == ""
    check sdkSchema.validateToolArguments(wrong, schema).len > 0

suite "Bounded extraction followed by real SDK schema validation":
  test "exact extraction is accepted only after validation against the admitted schema":
    let schema = objectWith(%*{"type": "string", "enum": ["valid"]})
    let rules = defaultNormalization()
    let raw = "```json\n{\"value\":\"valid\"}\n```"
    let normalized = normalizeWithSchema(rules,
      ToolCall(id: "call-a", name: "lookup", arguments: raw), schema)
    check normalized.refusal == ""
    check normalized.arguments == "{\"value\":\"valid\"}"
    check normalized.receipts[0]["schema_scope"].getStr == "root_object_only"
    check normalized.receipts[^1]["rule"].getStr == "factory.schema"
    check normalized.receipts[^1]["schema_scope"].getStr == "admitted_factory_subset"
    let wrong = "```json\n{\"value\":\"invalid\"}\n```"
    let refused = normalizeWithSchema(rules,
      ToolCall(id: "call-b", name: "lookup", arguments: wrong), schema)
    check refused.refusal.len > 0
    check refused.arguments == wrong
    check refused.receipts[^1]["status"].getStr == "refused"

  test "huge floating integers are refused for both plain JSON and an exact fence":
    let schema = objectWith(%*{"type": "integer"})
    let rules = defaultNormalization()
    for raw in ["{\"value\":1e30}", "```json\n{\"value\":1e30}\n```"]:
      let refused = normalizeWithSchema(rules,
        ToolCall(id: "call-a", name: "lookup", arguments: raw), schema)
      check refused.refusal.len > 0
      check refused.arguments == raw
      check refused.receipts[^1]["status"].getStr == "refused"

  test "unsupported schema can never qualify an extracted argument object":
    let schema = objectWith(%*{"type": "string", "pattern": "^a$"})
    let raw = "```json\n{\"value\":\"b\"}\n```"
    let result = normalizeWithSchema(defaultNormalization(),
      ToolCall(id: "call-a", name: "lookup", arguments: raw), schema)
    check result.refusal.len > 0
    check result.arguments == raw
    check result.receipts[^1]["status"].getStr == "refused"
