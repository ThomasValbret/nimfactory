## Admission and safety guards for the JSON Schema subset actually checked by
## the pinned SDK. Value validation remains in the SDK; this is not a second
## semantic validator and never repairs a value or a schema.
import std/[json, math]
import nimagent/messages
import nimagent/core/runtime
import nimagent/normalization/normalizer as sdkNormalization
import nimagent/validation/json_schema as sdkSchema
import nimagent/validation/strict_json as sdkStrict
import ../../contracts/canonical as canonical

const
  StructuredNormalizationVersion* = "nimfactory.structured-normalization/0.1"
  SchemaMaxDepth = 32
  SchemaMaxNodes = 4096
  SchemaMaxTextBytes = 65536
  StandardTypes = ["object", "array", "string", "number", "integer", "boolean", "null"]
  AdmittedKeywords = ["type", "properties", "required", "additionalProperties",
    "items", "enum", "title", "description", "$comment"]

type TraversalBudget = object
  nodes, textBytes: int

proc jsonSafetyBudget(node: JsonNode; depth: int; budget: var TraversalBudget): string =
  if node.isNil: return "missing_node"
  if depth > SchemaMaxDepth: return "depth_limit"
  inc budget.nodes
  if budget.nodes > SchemaMaxNodes: return "node_limit"
  case node.kind
  of JFloat:
    if node.getFloat.classify in {fcNan, fcInf, fcNegInf}: return "nonfinite_number"
  of JString:
    budget.textBytes += node.getStr.len
  of JObject:
    for key, child in node:
      budget.textBytes += key.len
      if budget.textBytes > SchemaMaxTextBytes: return "text_limit"
      let error = jsonSafetyBudget(child, depth + 1, budget)
      if error.len > 0: return error
  of JArray:
    for child in node:
      let error = jsonSafetyBudget(child, depth + 1, budget)
      if error.len > 0: return error
  else: discard
  if budget.textBytes > SchemaMaxTextBytes: return "text_limit"

proc schemaTypes(schema: JsonNode): seq[string] =
  if schema.isNil or schema.kind != JObject: return
  let node = schema{"type"}
  if node.isNil: return
  if node.kind == JString:
    result.add(node.getStr)
  elif node.kind == JArray:
    for item in node:
      if item.kind == JString: result.add(item.getStr)

proc admitNode(schema: JsonNode; root: bool; path: string): string =
  if schema.isNil or schema.kind != JObject: return "schema_node_not_object:" & path
  for key, _ in schema:
    if key notin AdmittedKeywords: return "schema_keyword_unsupported:" & key
  let typeNode = schema{"type"}
  if typeNode.isNil: return "schema_type_required:" & path
  let types = schemaTypes(schema)
  if typeNode.kind == JString:
    if types.len != 1 or types[0] notin StandardTypes:
      return "schema_type_unsupported:" & path
  elif typeNode.kind == JArray:
    if typeNode.len != 2 or types.len != 2 or types[0] == types[1] or
        "null" notin types or types[0] notin StandardTypes or types[1] notin StandardTypes:
      return "schema_union_unsupported:" & path
  else:
    return "schema_type_invalid:" & path
  if root and (typeNode.kind != JString or types != @["object"]):
    return "schema_root_must_be_object"
  for key in ["title", "description", "$comment"]:
    if schema.hasKey(key) and schema[key].kind != JString:
      return "schema_annotation_not_string:" & key
  for key in ["properties", "required", "additionalProperties"]:
    if schema.hasKey(key) and "object" notin types:
      return "schema_keyword_wrong_type:" & key
  if schema.hasKey("properties"):
    if schema["properties"].kind != JObject: return "schema_properties_not_object"
    for name, child in schema["properties"]:
      let error = admitNode(child, false, path & "." & name)
      if error.len > 0: return error
  if schema.hasKey("required"):
    if schema["required"].kind != JArray: return "schema_required_not_array"
    var required: seq[string]
    for name in schema["required"]:
      if name.kind != JString: return "schema_required_not_string"
      if name.getStr in required: return "schema_required_duplicate"
      required.add(name.getStr)
  if schema.hasKey("additionalProperties") and schema["additionalProperties"].kind != JBool:
    return "schema_additional_properties_not_boolean"
  if schema.hasKey("items"):
    if "array" notin types: return "schema_keyword_wrong_type:items"
    let error = admitNode(schema["items"], false, path & "[]")
    if error.len > 0: return error
  if schema.hasKey("enum"):
    if schema["enum"].kind != JArray or schema["enum"].len == 0:
      return "schema_enum_not_nonempty_array"

proc schemaAdmissionError*(schema: JsonNode): string =
  ## Closed subset, bounded before inspecting its semantics. The SDK performs
  ## the actual instance validation after this guard has accepted the schema.
  var budget: TraversalBudget
  let bounded = jsonSafetyBudget(schema, 0, budget)
  if bounded.len > 0: return "schema_" & bounded
  admitNode(schema, true, "$")

proc integerFloatSafety(value, schema: JsonNode; path: string): string =
  if value.isNil: return "value_missing_node"
  let types = schemaTypes(schema)
  if value.kind == JFloat and "integer" in types:
    # SDK matchesSingleType converts a floating integer through machine int.
    # 2^(bits-1) is exact; float(high(int)) rounds up on 64-bit platforms.
    let bound = pow(2.0, float(sizeof(int) * 8 - 1))
    let number = value.getFloat
    if number < -bound or number >= bound:
      return "unsafe_integer_float:" & path
  if value.kind == JObject:
    for key, child in value:
      let childSchema = if not schema.isNil and schema.kind == JObject and
          schema{"properties"} != nil and schema["properties"].kind == JObject:
        schema["properties"]{key} else: nil
      let error = integerFloatSafety(child, childSchema, path & "." & key)
      if error.len > 0: return error
  elif value.kind == JArray:
    let itemSchema = if not schema.isNil and schema.kind == JObject:
      schema{"items"} else: nil
    for i, child in value.getElems:
      let error = integerFloatSafety(child, itemSchema, path & "[" & $i & "]")
      if error.len > 0: return error

proc schemaValueSafetyError*(value, schema: JsonNode): string =
  ## Prevent resource exhaustion and the pinned SDK's machine-integer overflow.
  ## Deliberately leaves ordinary type/enum/required mismatches to the SDK.
  let admission = schemaAdmissionError(schema)
  if admission.len > 0: return admission
  var budget: TraversalBudget
  let bounded = jsonSafetyBudget(value, 0, budget)
  if bounded.len > 0: return "value_" & bounded
  integerFloatSafety(value, schema, "$")

proc normalizeWithSchema*(rules: sdkNormalization.NormalizationRules;
                          call: ToolCall; schema: JsonNode): CallAdjustment =
  ## Exact SDK envelope extraction against object shape first, then safety and
  ## the real SDK schema check. A rejected second stage restores original bytes.
  result.arguments = call.arguments
  var refusal = schemaAdmissionError(schema)
  let admitted = refusal.len == 0
  var phase = "schema_admission"
  if refusal.len == 0:
    phase = "extraction"
    try:
      result = sdkNormalization.normalizeCall(rules, call, %*{"type": "object"})
      refusal = result.refusal
      for receipt in result.receipts.mitems:
        receipt["schema_scope"] = %"root_object_only"
        receipt["sdk_validator"] = receipt{"validator"}
        receipt["validator"] = %"exact_capture+strict_json_object"
      if refusal.len == 0:
        phase = "value_safety"
        let value = sdkStrict.parseStrictObject(result.arguments)
        refusal = schemaValueSafetyError(value, schema)
        if refusal.len == 0:
          phase = "schema_validation"
          if sdkSchema.validateToolArguments(value, schema).len > 0:
            refusal = "invalid_arguments"
    except RangeDefect:
      refusal = "unsafe_numeric_conversion"
    except CatchableError:
      refusal = "invalid_structured_arguments"
  if refusal.len > 0:
    result.arguments = call.arguments
    result.refusal = refusal
    result.guardedPatch = false
  let bounded = rules.maxBytes in 1..1048576 and call.arguments.len <= rules.maxBytes
  result.receipts.add(%*{"stage": "normalization", "rule": "factory.schema", "version": "1",
    "adapter": StructuredNormalizationVersion, "schema_scope": "admitted_factory_subset",
    "schema_fingerprint": (if admitted: %canonical.sha256Hex(canonical.canonicalJson(schema)) else: newJNull()),
    "phase": phase, "sourceFormat": "structured_json", "targetFormat": "structured_arguments",
    "callId": call.id, "tool": call.name,
    "status": (if refusal.len > 0: "refused" elif result.arguments == call.arguments: "unchanged" else: "validated"),
    "reason": refusal, "validator": "admitted_subset+value_safety+sdk_json_schema",
    "inputSha256": (if bounded: %canonical.sha256Hex(call.arguments) else: newJNull()),
    "outputSha256": (if bounded: %canonical.sha256Hex(result.arguments) else: newJNull()),
    "inputBytes": call.arguments.len, "outputBytes": result.arguments.len})
