import std/[json, unittest]
import nimfactory/project/[pipeline, types]

suite "execution route evidence":
  test "adaptive preserves explicit choices and deterministic controls":
    var s = ProjectStep(id:"s", assignedRole:"implementer")
    check stepUsesNativeCoder(s, newJObject(), "adaptive")
    s.executionMode = "json_patch"
    check not stepUsesNativeCoder(s, newJObject(), "adaptive")
    check stepUsesNativeCoder(s, newJObject(), "tooled")
    s.executionMode = "deterministic_verify"
    check not stepUsesNativeCoder(s, newJObject(), "tooled")
  test "diagnostic exposes only attested closed route fields":
    var r = ProjectReport(report: %*{"execution_route":{"selected":"tooled","entered":"not_entered"}})
    let d = interventionDiagnostic(r)
    check d["execution_selected"].getStr == "tooled"
    check d["execution_entered"].getStr == "not_entered"
    r.report = %*{"execution_route":{"selected":"private path","entered":"private model"}}
    let hidden = interventionDiagnostic(r)
    check not hidden.hasKey("execution_selected")
    check not hidden.hasKey("execution_entered")
    r.report = newJObject()
    check not interventionDiagnostic(r).hasKey("execution_entered")
