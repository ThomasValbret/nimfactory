## Provider prices are authoritative at the broker boundary, never reconstructed
## from a model-name prefix in the project projection. Entirely offline.
import std/unittest
import nimfactory/project/types
import nimfactory/contracts/ports

suite "provider receipt accounting":
  test "unlisted provider retains its exact broker estimate":
    var u = emptyUsage()
    addUsageReceipt(u, 100, 25, "future/model", "openrouter", "37", true, "estimated")
    check u.calls == 1
    check u.promptTokens == 100
    check u.completionTokens == 25
    check u.costKnown
    check u.costMicroUsd == 37
    check u.accountingKind == "estimated"

  test "provider identity cannot substitute another provider's price":
    var u = emptyUsage()
    addUsageReceipt(u, 1000, 1000, "gpt-4o-mini", "custom", "8123", true, "estimated")
    check u.costKnown
    check u.costMicroUsd == 8123

  test "unknown is sticky while known amounts remain visible":
    var u = emptyUsage()
    addUsageReceipt(u, 100, 25, "cloud-model", "ollama-cloud", "unknown", false, "unknown")
    addUsageReceipt(u, 50, 5, "cloud-model", "ollama-cloud", "42", true, "estimated")
    check u.calls == 2
    check not u.costKnown
    check u.accountingKind == "unknown"
    check u.costMicroUsd == 42

  test "malformed or overflowing amounts never become zero cost":
    for bad in ["unknown", "-1", "+1", "1.5", " 1", "9223372036854775808"]:
      var u = emptyUsage()
      addUsageReceipt(u, 1, 1, "model", "provider", bad, true, "estimated")
      check not u.costKnown
      check u.accountingKind == "unknown"
    var u = emptyUsage()
    addUsageReceipt(u, 1, 1, "model", "provider", $high(int64), true, "estimated")
    addUsageReceipt(u, 1, 1, "model", "provider", "1", true, "estimated")
    check not u.costKnown
    check u.costMicroUsd == high(int64)

  test "known subtotal survives resume while unresolved cost stays unknown":
    var u = emptyUsage()
    addUsageReceipt(u, 100, 25, "cloud", "ollama-cloud", "unknown", false, "unknown")
    addUsageReceipt(u, 50, 5, "cloud", "ollama-cloud", "42", true, "estimated")
    u = usageFromJson(usageToJson(u))
    addUsageReceipt(u, 50, 5, "cloud", "ollama-cloud", "37", true, "estimated")
    check not u.costKnown
    check u.accountingKind == "unknown"
    check u.costMicroUsd == 79

  test "base broker quote is explicit unknown and never invokes":
    let b = BrokerPort()
    let q = b.quoteCost(ModelBinding(provider: "ollama-cloud", model: "model"), 100, 50)
    check not q.costKnown
    check q.costMicroUsd == "unknown"
    check q.accountingKind == "unknown"
