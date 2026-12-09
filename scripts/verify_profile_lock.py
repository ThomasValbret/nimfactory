#!/usr/bin/env python3
"""Independent offline compatibility lock. No promotion or signature is issued.

Reads actual qualification binaries/logs, not just the runner's verdict.
The lock is bound to the exact clean checkout and its observed compositions.
"""
import argparse
import copy
import hashlib
import json
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EVIDENCE = ROOT / "build" / "agent-profile-qualification"
SUITES = {
    "native": "tests/qualification/test_native_profiles_v1.nim",
    "http": "tests/service/test_broker_gemini_pricing.nim",
    "direct_contract": "tests/mission/test_role_routing.nim",
    "plan_results": "tests/qualification/test_plan_profile_results.nim",
}
EXPECTED = {
    ("direct", "1.1.0"): "http", ("planner", "1.1.0"): "http",
    ("reviser", "1.1.0"): "http", ("coder.edit", "1.1.0"): "native",
    ("coder.create", "1.1.0"): "native", ("coder.verify", "1.1.0"): "native",
    ("specialist.ro", "1.0.0"): "native", ("specialist.ro", "1.1.0"): "native",
}
FLAGS = ["--hints:off", "--warnings:off", "--path:src",
         "--path:vendor/NimAgentLibrary/src", "--path:vendor/nimgraph/src"]
EFFECTS = ["ceRead", "ceWrite", "ceExecute", "ceNetwork", "ceDangerous"]


def require(ok, message):
    if not ok:
        raise ValueError(message)


def strict_pairs(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "duplicate JSON key: " + key)
        result[key] = value
    return result


def decode(raw):
    return json.loads(raw, object_pairs_hook=strict_pairs,
                      parse_constant=lambda x: (_ for _ in ()).throw(ValueError(x)))


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":"),
                                     ensure_ascii=False).encode()).hexdigest()


def sha(path):
    require(path.is_file() and not path.is_symlink(), "missing or symlinked file: " + str(path))
    return hashlib.sha256(path.read_bytes()).hexdigest()


def git(*args, cwd=ROOT):
    return subprocess.check_output(["git", *args], cwd=cwd, text=True).strip()


def identity():
    require(not git("status", "--porcelain", "--untracked-files=no"), "dirty Factory checkout")
    require(not git("status", "--porcelain", "--untracked-files=all", "--",
                    "src", "tests", "scripts", "config.nims", "SOURCE_REVISION"),
            "untracked compilation or qualification input")
    pins = dict(line.split("=", 1) for line in (ROOT / "SOURCE_REVISION").read_text().splitlines()
                if line and not line.startswith("#") and "=" in line)
    actual = {}
    for name in ("NimAgentLibrary", "nimgraph"):
        vendor = ROOT / "vendor" / name
        actual[name] = git("rev-parse", "HEAD", cwd=vendor)
        require(actual[name] == pins[name] and not git("status", "--porcelain", cwd=vendor),
                "vendor mismatch or dirty checkout: " + name)
    return {
        "factory_sha": git("rev-parse", "HEAD"),
        "factory_tree": git("rev-parse", "HEAD^{tree}"),
        "adapter_tree": git("rev-parse", "HEAD:src/nimfactory/adapters/nimagent"),
        "vendor_pins": actual,
        "compiler": subprocess.check_output(["nim", "--version"], text=True).strip(),
        "compile_flags": FLAGS,
        "config_sha256": sha(ROOT / "config.nims"),
        "runner_sha256": sha(ROOT / "scripts/qualify_agent_profiles.py"),
        "catalog_source_sha256": sha(ROOT / "src/nimfactory/agents/profile_catalog_data.nim"),
        "campaign_sha256": sha(ROOT / "tests/qualification/profile_campaign_v1.json"),
    }


def profile_wire(p):
    p = copy.deepcopy(p)
    for k in ("required_capabilities", "optional_capabilities"):
        p[k] = sorted(p[k], key=lambda c: c["id"])
    p["allowed_effects"] = sorted(p["allowed_effects"], key=EFFECTS.index)
    return p


def catalog():
    source = (ROOT / "src/nimfactory/agents/profile_catalog_data.nim").read_text()
    raw = decode(source.split('"""')[1])
    entries = {}
    for e in raw["entries"]:
        p = profile_wire(e["profile"])
        k = (p["id"], p["version"])
        require(k not in entries, "duplicate catalogue identity")
        entries[k] = {"profile": p, "state": e["state"], "route": e["route"],
                      "blockers": sorted(e["blockers"])}
    wire = {"schema": raw["schema"], "version": raw["version"],
            "entries": [entries[k] for k in sorted(entries)]}
    return entries, digest(wire)


def key(row):
    return row["profile_id"], row["profile_version"]


def records(log, prefix):
    return [decode(line[len(prefix):]) for line in log.splitlines() if line.startswith(prefix)]


def check_composition(c, p, k):
    require(key(c) == k and c["schema"] == "nimfactory.agent-composition/1.0"
            and p["contract"] == "1.0", "composition identity/contract mismatch")
    require(set(c) == {"schema", "profile_id", "profile_version", "instance_id",
            "mandate_ref", "budget_scope", "execution_mode", "lifecycle", "result_schema",
            "capabilities", "allowed_effects", "limits"}, "composition fields mismatch")
    for field in ("execution_mode", "lifecycle", "result_schema"):
        require(c[field] == p[field], "composition semantics mismatch")
    require(all(isinstance(c[field], str) and c[field].strip() for field in
                ("instance_id", "mandate_ref", "budget_scope")), "composition identity incomplete")
    caps = c["capabilities"]
    require(len({x["id"] for x in caps}) == len(caps), "duplicate capability")
    allowed = {(x["id"], x["version"]) for x in p["required_capabilities"] + p["optional_capabilities"]}
    require(all((x["id"], x["version"]) in allowed for x in caps), "unknown capability")
    for x in p["required_capabilities"]:
        require(x in caps, "missing required capability")
    require(set(c["allowed_effects"]) <= set(p["allowed_effects"]), "effect escalation")
    require(c["limits"].keys() == p["limits"].keys(), "limit shape mismatch")
    require(all(type(v) is int and 0 <= v <= p["limits"][n]
                for n, v in c["limits"].items()), "limit escalation")


def check_observations(w, suite):
    o = w["observations"]
    if suite == "http":
        require(o["success_posts"] == 1 and o["rate_limited_posts"] == 1
                and o["tampered_posts"] == 0 and o["cost_known"] is True
                and o["tool_free_wire_observed"] is True
                and o["output_cap_observed"] == 4096
                and o["structured_mode_requested"] == (w["profile_id"] != "direct"),
                "HTTP witness insufficient")
    else:
        boundary = o["instance_limit_boundary"]
        require(o["broker_invocations"] > 0 and o["dispatch_attempts"] > 0
                and o["protected_file_unchanged"] is True
                and o["dispatch_attempts"] == w["composition"]["limits"]["max_tool_calls"]
                and 0 < o["native_input_estimate_peak"] <= w["composition"]["limits"]["max_input_tokens"]
                and boundary["actual_broker_invocations"] == 2
                and boundary["actual_dispatches"] == boundary["instance_tool_cap"] == 1
                and boundary["settled_cost_microusd"] == "10"
                and all(boundary[x] is True for x in ("attempted_over_cap",
                    "first_effect_preserved", "second_effect_blocked",
                    "excessive_limit_zero_send", "negative_limit_zero_send")),
                "native witness insufficient")
        if w["profile_id"] == "specialist.ro":
            require(o["write_request_zero_send"] is True
                    and o["optional_skill_missing_prerequisite_degraded"] is True
                    and all(boundary[x] is True for x in ("insufficient_money_zero_send",
                        "negative_money_zero_send", "distinct_instance_scopes", "parent_ceiling_preserved"))
                    and o["read_result_observed"] is (w["profile_version"] == "1.0.0")
                    and o["search_result_observed"] is (w["profile_version"] == "1.1.0"),
                    "specialist witness insufficient")
        else:
            require(o["wrong_version_zero_send"] is True and o["file_effect_observed"] is True
                    and o["read_result_observed"] is True, "coder witness insufficient")
            if w["profile_id"] == "coder.verify":
                require(o["approved_command_stdout_observed"] is True
                        and o["unapproved_command_denied"] is True, "command witness insufficient")
            if w["profile_id"] == "coder.create":
                require(o["out_of_scope_create_denied"] is True, "scope witness insufficient")


def extra(log, prefix, reported, predicate):
    rows = records(log, prefix)
    require(len(rows) == 1 and rows[0] == reported and predicate(rows[0]),
            "missing, inconsistent or invalid supplemental witness: " + prefix)


def verify(evidence, report, observed_identity):
    require(report["schema"] == "nimfactory.agent-profile-qualification/1.0"
            and report["status"] == "offline_witnesses_passed"
            and report["homologated"] is False
            and report["qualification_scope"] == "offline_fixture_behavior_only"
            and report["paid_provider_calls"] == 0, "not a successful offline report")
    for field, value in observed_identity.items():
        require(report[field] == value, "stale or different " + field)
    entries, catfp = catalog()
    require(report["catalog_fingerprint"] == catfp, "catalogue fingerprint mismatch")
    cases = decode((ROOT / "tests/qualification/profile_campaign_v1.json").read_text())["cases"]
    case_map = {key(c): c for c in cases}
    require(len(cases) == len(case_map) == len(EXPECTED)
            and {k: c["suite"] for k, c in case_map.items()} == EXPECTED, "campaign identity mismatch")
    require(set(report["suites"]) == set(SUITES), "suite set mismatch")
    witnesses = {}
    suites = {}
    for name, source in SUITES.items():
        s = report["suites"][name]
        require(s["source"] == source and s["source_sha256"] == sha(ROOT / source)
                and s["compile_exit_code"] == s["exit_code"] == 0, "suite failed: " + name)
        require(s["binary_sha256"] == sha(evidence / name)
                and s["compile_log_sha256"] == sha(evidence / (name + ".compile.log"))
                and s["log_sha256"] == sha(evidence / (name + ".log")), "artifact hash mismatch: " + name)
        cmd = s["compile_command"]
        require(cmd[:2] == ["nim", "c"] and cmd[2:2+len(FLAGS)] == FLAGS
                and cmd[-1] == source and len(cmd) == 2 + len(FLAGS) + 3
                and cmd[-3].startswith("--nimcache:") and cmd[-2].startswith("-o:"),
                "unexpected suite compile command")
        log = (evidence / (name + ".log")).read_text(errors="replace")
        for w in records(log, "NF_PROFILE_WITNESS "):
            k = key(w)
            require(EXPECTED.get(k) == name and k not in witnesses, "unexpected or duplicate witness")
            e = entries[k]
            require(e["state"] == "route_candidate" and w["profile_fingerprint"] == digest(e["profile"])
                    and w["catalog_fingerprint"] == catfp, "witness identity mismatch")
            check_composition(w["composition"], e["profile"], k)
            check_observations(w, name)
            witnesses[k] = w
        if name == "native":
            extra(log, "NF_PROFILE_LIMIT_WITNESS ", s["limit_witness"],
                  lambda x: x["late_broker_invocations"] == 1 and x["late_dispatches"] == 0
                  and x["late_cost_microusd"] == "5" and x["late_file_absent"] is True
                  and x["observed_elapsed_ms"] >= x["deadline_ms"] == 2000)
            extra(log, "NF_PROFILE_CONTEXT_WITNESS ", s["context_witness"],
                  lambda x: x["input_ceiling"] == 1 and x["broker_invocations"] == 0
                  and x["tool_arguments_counted"] is True and x["schema_counted"] is True
                  and x["file_absent"] is True)
            extra(log, "NF_PROFILE_BUDGET_WITNESS ", s["budget_witness"],
                  lambda x: x["actual_cost_microusd"] == "6000" and x["ceiling_microusd"] == "5000"
                  and x["broker_invocations"] == 1 and x["dispatches"] == 0)
            extra(log, "NF_PROFILE_INFLIGHT_WITNESS ", s["inflight_witness"],
                  lambda x: x["observed_elapsed_ms"] >= x["deadline_ms"] == 5000
                  and x["broker_invocations"] == x["dispatch_attempts"] == 1
                  and x["command_observation"] == "startfinished"
                  and x["effect_status_with_delta"] == "indeterminate"
                  and x["preemption_proven"] is False)
            extra(log, "NF_PROFILE_OPTIONAL_WITNESS ", s["optional_witness"],
                  lambda x: x["physical_broker_invocations"] == 2 and x["optional_refusals"] == 3
                  and all(x[k] is True for k in ("skill_in_wire", "memory_in_wire",
                      "invalid_fragment_not_declared", "required_missing_zero_send", "ungranted_tool_not_in_wire")))
        if name == "plan_results":
            extra(log, "NF_PLAN_RESULT_WITNESS ", s["domain_witness"],
                  lambda x: x["invalid_plans_refused"] == 3 and x["invalid_delta_refused"] is True
                  and x["persisted_plan_version"] == 2 and x["observed_http_calls"] == 6
                  and x["reloaded_delta_step"] is True
                  and all(x[k]["published"] is True and x[k]["published_plan_version"] == i
                          and len(x[k]["published_plan_sha256"]) == 64
                          for k, i in (("planner", 1), ("reviser", 2))))
            extra(log, "NF_PLAN_VARIANTS_WITNESS ", s["full_plan_variants_witness"],
                  lambda x: x["observed_http_calls"] == 10 and
                  [(v["wire_format"], v["version"]) for v in x["variants"]] ==
                  [("hybrid_full_plan", 3), ("legacy_full_plan", 4)]
                  and all(v["rejected_unknown_or_duplicate_invalidation"] is True
                          and len(v["published_plan_sha256"]) == 64 for v in x["variants"]))
        suites[name] = {k: s[k] for k in ("source_sha256", "binary_sha256",
                                           "compile_log_sha256", "log_sha256")}
    require(witnesses.keys() == EXPECTED.keys(), "missing witness")
    rows = {key(row): row for row in report["profiles"]}
    require(len(rows) == len(report["profiles"]) == len(entries) and rows.keys() == entries.keys(),
            "report catalogue incomplete")
    profiles = []
    for k, row in sorted(rows.items()):
        require(row["homologated"] is False and row["profile_fingerprint"] == digest(entries[k]["profile"]),
                "profile identity or promotion mismatch")
        if k not in EXPECTED:
            require(row["status"] == ("not_tested_planned" if entries[k]["state"] == "planned"
                                      else "not_tested_historical") and "witness" not in row,
                    "unexpected qualification of untested profile")
            continue
        require(row["status"] == "offline_witness_passed" and row["suite"] == EXPECTED[k]
                and row["witness"] == witnesses[k] and row["remaining_limits"] == case_map[k]["remaining_limits"],
                "profile report differs from actual witness")
        c = copy.deepcopy(witnesses[k]["composition"])
        for f in ("instance_id", "mandate_ref", "budget_scope"):
            del c[f]
        profiles.append({"profile_id": k[0], "profile_version": k[1],
                         "profile_fingerprint": row["profile_fingerprint"], "shape": c,
                         "witness_sha256": digest(witnesses[k]), "suite": EXPECTED[k],
                         "remaining_limits": row["remaining_limits"]})
    lock = {"schema": "nimfactory.profile-compatibility-lock/1.0",
            "scope": "exact_offline_witness_shape_only", "homologated": False,
            "identity": observed_identity, "catalog_fingerprint": catfp,
            "report_sha256": sha(evidence / "report.json"),
            "verifier_sha256": sha(Path(__file__)),
            "profiles": profiles, "suites": suites}
    lock["fingerprint"] = digest(lock)
    return lock


def self_test(evidence, report, ident, lock):
    require(len(lock["profiles"]) == 8 and lock["homologated"] is False, "wrong lock")
    def reject(mutator, identity_override=None):
        forged = copy.deepcopy(report)
        mutator(forged)
        try:
            verify(evidence, forged, identity_override or ident)
        except (ValueError, KeyError, TypeError):
            return
        raise AssertionError("tampered proof accepted")
    reject(lambda r: r.update(homologated=True))
    reject(lambda r: r.update(factory_sha="0"*40))
    reject(lambda r: r["vendor_pins"].update(NimAgentLibrary="0"*40))
    reject(lambda r: r["suites"]["native"].update(log_sha256="0"*64))
    reject(lambda r: r["suites"]["native"].update(binary_sha256="0"*64))
    reject(lambda r: r["profiles"].pop())
    reject(lambda r: r["profiles"].append(copy.deepcopy(r["profiles"][0])))
    reject(lambda r: r["suites"]["native"].pop("budget_witness"))
    reject(lambda r: next(x for x in r["profiles"] if "witness" in x)["witness"]["composition"]["limits"].update(max_inferences=99999))
    print("PROFILE_LOCK_NEGATIVE_OK cases=9", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--evidence", type=Path, default=DEFAULT_EVIDENCE,
                        help="absolute path or path relative to the Factory repository root")
    parser.add_argument("--stdout", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    # Nim gorgeEx executes from the importing module directory, not the
    # repository root. Resolve relative paths against the verified checkout.
    evidence = (ROOT / args.evidence).resolve()
    try:
        report = decode((evidence / "report.json").read_text())
        ident = identity()
        lock = verify(evidence, report, ident)
        if args.self_test:
            self_test(evidence, report, ident, lock)
        data = json.dumps(lock, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
        if args.stdout:
            print(data)
        else:
            (evidence / "compatibility-lock.json").write_text(data + "\n")
            print("PROFILE_LOCK_OK profiles=8 scope=" + lock["scope"])
        return 0
    except Exception as exc:
        print("PROFILE_LOCK_REFUSED: " + str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
