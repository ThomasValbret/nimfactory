## Deterministic estimate of the actual native BrokerPort input, not a
## provider tokenizer. The SDK still prepares/compacts its own context.
import std/json
import ../contracts/ports
import ../context/assembler

const NativeInputEstimateKindV1* = "factory_native_message_estimate/1.0"

proc estimateNativeInputV1*(messages: openArray[BrokerMessage]; toolsSchema: JsonNode): int =
  result = 32
  for m in messages:
    result += 8 + estimateTokens(m.role) + estimateTokens(m.content) +
      estimateTokens(m.toolCallId) + estimateTokens(m.toolName)
    for tc in m.toolCalls:
      result += 8 + estimateTokens(tc.id) + estimateTokens(tc.name) + estimateTokens(tc.arguments)
  if not toolsSchema.isNil and toolsSchema.kind != JNull:
    result += estimateTokens($toolsSchema)
