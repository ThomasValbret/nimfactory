## Pure JSON transport envelope: factory meta + pure JSON message object (zero SDK imports).
## SDK Message-typed FactoryEnvelope lives in adapters/ directory.

import std/json
import ./meta
import ./errors
import ./validate
import ./result

const
  ContractMessageRoles* = ["System", "User", "Assistant", "Tool"]

type
  ContractEnvelope* = object
    factory*: FactoryMeta
    message*: JsonNode
    payload*: JsonNode

proc validatePureMessageNode*(msg: JsonNode; path = "envelope.message") =
  requireObject(msg, path)
  let role = requireNonEmptyString(msg, "role", path)
  if role notin ContractMessageRoles:
    raise newFactoryError(fecValidationFailed,
      "unknown role at " & path & ".role: " & role, phase = "envelope")
  if msg.hasKey("content") and msg["content"].kind != JString:
    raise newFactoryError(fecValidationFailed,
      path & ".content must be string", phase = "envelope")
  if msg.hasKey("images") and msg["images"].kind != JArray:
    raise newFactoryError(fecValidationFailed,
      path & ".images must be array", phase = "envelope")
  if msg.hasKey("toolCalls") and msg["toolCalls"].kind != JArray:
    raise newFactoryError(fecValidationFailed,
      path & ".toolCalls must be array", phase = "envelope")
  if msg.hasKey("usage") and msg["usage"].kind != JObject:
    raise newFactoryError(fecValidationFailed,
      path & ".usage must be object", phase = "envelope")

proc contractEnvelopeToJson*(e: ContractEnvelope): JsonNode =
  result = newJObject()
  result["factory"] = metaToJson(e.factory)
  result["message"] = if e.message.isNil: newJObject() else: e.message
  if not e.payload.isNil:
    result["payload"] = e.payload

proc contractEnvelopeFromJson*(node: JsonNode): ContractEnvelope =
  requireObject(node, "envelope")
  rejectUnknownKeys(node, ["factory", "message", "payload"], "envelope")
  if not node.hasKey("factory") or not node.hasKey("message"):
    raise newFactoryError(fecMissingRequiredInput,
      "envelope requires factory and message", phase = "envelope")
  result.factory = metaFromJson(node["factory"])
  validatePureMessageNode(node["message"], "envelope.message")
  result.message = node["message"]
  if node.hasKey("payload"):
    result.payload = node["payload"]
    if result.payload.kind == JObject and
       result.payload{"schema"}.getStr("") == ResultSchema:
      discard resultFromJson(result.payload)
  else:
    result.payload = nil

proc contractEnvelopeFromJsonStrict*(raw: string): ContractEnvelope =
  contractEnvelopeFromJson(parseJsonStrict(raw))

proc contractNdjsonLine*(e: ContractEnvelope): string =
  $contractEnvelopeToJson(e)
