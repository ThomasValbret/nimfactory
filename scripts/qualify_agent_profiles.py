#!/usr/bin/env python3
"""Offline qualification evidence, not an execution lock or production certificate.

Run from a clean checkout with pinned vendors and Nim 2.4.2 installed.
No external Python dependencies. The witnesses execute Nim/SDK code; this
runner independently verifies exact identities and hashes and records outcomes.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import traceback

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build" / "agent-profile-qualification"
PREFIX = "NF_PROFILE_WITNESS "
SUITES = {
    "native": "tests/qualification/test_native_profiles_v1.nim",
    "http": "tests/service/test_broker_gemini_pricing.nim",
    "direct_contract": "tests/mission/test_role_routing.nim",
    "plan_results": "tests/qualification/test_plan_profile_results.nim",
}
FLAGS = ["--hints:off", "--warnings:off", "--path:src",
         "--path:vendor/NimAgentLibrary/src", "--path:vendor/nimgraph/src"]
EFFECTS = ["ceRead", "ceWrite", "ceExecute", "ceNetwork", "ceDangerous"]


def run_text(*args, cwd=ROOT):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def canonical_digest(value):
    # All profile v1 fixture fields are ASCII, strings/integers/bools.
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":"),
                                     ensure_ascii=False).encode()).hexdigest()


def profile_wire(profile):
    p = dict(profile)
    for name in ("required_capabilities", "optional_capabilities"):
        p[name] = sorted(p[name], key=lambda c: c["id"])
    p["allowed_effects"] = sorted(p["allowed_effects"], key=EFFECTS.index)
    return p


def key(row):
    return row["profile_id"], row["profile_version"]


def run_suite(name, path, env):
    binary = OUT / name
    log = OUT / (name + ".log")
    compile_log = OUT / (name + ".compile.log")
    cmd = ["nim", "c", *FLAGS, "--nimcache:" + str(OUT / ("cache-" + name)),
           "-o:" + str(binary), path]
    with compile_log.open("w") as stream:
        compile_rc = subprocess.run(cmd, cwd=ROOT, env=env, stdout=stream,
                                    stderr=subprocess.STDOUT).returncode
    result = {"source": path, "source_sha256": sha(ROOT / path), "compile_command": cmd,
              "compile_exit_code": compile_rc, "compile_log_sha256": sha(compile_log)}
    if compile_rc != 0:
        print(compile_log.read_text(), flush=True)
        return result, []
    result["binary_sha256"] = sha(binary)
    with log.open("w") as stream:
        rc = subprocess.run([str(binary)], cwd=ROOT, env=env, stdout=stream,
                            stderr=subprocess.STDOUT).returncode
    result.update(exit_code=rc, log_sha256=sha(log))
    content = log.read_text(errors="replace")
    print(content, end="", flush=True)
    if rc != 0:
        return result, []
    if name == "native":
        limit_prefix = "NF_PROFILE_LIMIT_WITNESS "
        limits = [json.loads(line[len(limit_prefix):]) for line in content.splitlines()
                  if line.startswith(limit_prefix)]
        require(len(limits) == 1, "missing or duplicate deadline/inference witness")
        o = limits[0]
        require(key(o) == ("coder.create", "1.1.0") and o["inference_ceiling"] == 1
                and o["inference_calls"] == 1 and o["deadline_ms"] == 2000
                and o["observed_elapsed_ms"] >= o["deadline_ms"]
                and o["late_broker_invocations"] == 1 and o["late_dispatches"] == 0
                and o["late_cost_microusd"] == "5" and o["late_file_absent"] is True,
                "deadline or inference witness invalid")
        result["limit_witness"] = o
        context_prefix = "NF_PROFILE_CONTEXT_WITNESS "
        contexts = [json.loads(line[len(context_prefix):]) for line in content.splitlines()
                    if line.startswith(context_prefix)]
        require(len(contexts) == 1, "missing context witness")
        ctx = contexts[0]
        require(key(ctx) == ("coder.create", "1.1.0") and ctx["input_ceiling"] == 1
                and ctx["broker_invocations"] == 0 and ctx["tool_arguments_counted"] is True
                and ctx["schema_counted"] is True and ctx["file_absent"] is True,
                "context refusal not witnessed")
        result["context_witness"] = ctx
        def single_witness(prefix):
            rows = [json.loads(line[len(prefix):]) for line in content.splitlines()
                    if line.startswith(prefix)]
            require(len(rows) == 1, "missing or duplicate " + prefix.strip())
            return rows[0]

        budget = single_witness("NF_PROFILE_BUDGET_WITNESS ")
        require(budget["actual_cost_microusd"] == "6000" and budget["ceiling_microusd"] == "5000"
                and budget["broker_invocations"] == 1 and budget["dispatches"] == 0,
                "specialist budget overrun witness invalid")
        result["budget_witness"] = budget
        inflight = single_witness("NF_PROFILE_INFLIGHT_WITNESS ")
        require(key(inflight) == ("coder.verify", "1.1.0")
                and inflight["deadline_ms"] == 5000
                and inflight["observed_elapsed_ms"] >= inflight["deadline_ms"]
                and inflight["broker_invocations"] == inflight["dispatch_attempts"] == 1
                and inflight["settled_cost_microusd"] == "5"
                and inflight["stop_reason"] == "profile_timeout"
                and inflight["guard_failure_phase"] in ("before_reserve", "after_run")
                and inflight["command_observation"] == "startfinished"
                and inflight["effect_status_with_delta"] == "indeterminate"
                and inflight["source_unchanged"] is True and inflight["preemption_proven"] is False,
                "in-flight command boundary not witnessed")
        result["inflight_witness"] = inflight
        optional = single_witness("NF_PROFILE_OPTIONAL_WITNESS ")
        require(key(optional) == ("coder.edit", "1.1.0")
                and optional["physical_broker_invocations"] == 2 and optional["optional_refusals"] == 3
                and all(optional[field] is True for field in (
                    "skill_in_wire", "memory_in_wire", "invalid_fragment_not_declared",
                    "required_missing_zero_send", "ungranted_tool_not_in_wire")),
                "optional capability boundary not witnessed")
        result["optional_witness"] = optional
    if name == "plan_results":
        prefix = "NF_PLAN_RESULT_WITNESS "
        rows = [json.loads(line[len(prefix):]) for line in content.splitlines() if line.startswith(prefix)]
        require(len(rows) == 1, "missing or duplicate domain result witness")
        row = rows[0]
        require(row["invalid_plans_refused"] == 3 and row["invalid_delta_refused"] is True
                and row["persisted_plan_version"] == 2 and row["observed_http_calls"] == 6
                and row["reloaded_delta_step"] is True, "domain persistence witness incomplete")
        for profile, version in (("planner", 1), ("reviser", 2)):
            proof = row[profile]
            require(key(proof) == (profile, "1.1.0") and proof["profiled"] is True
                    and proof["published"] is True and proof["published_plan_version"] == version
                    and len(proof["response_sha256"]) == len(proof["normalized_plan_sha256"])
                    == len(proof["published_plan_sha256"]) == 64
                    and bool(proof["attempt_id"]), "invalid publication proof")
        result["domain_witness"] = row
        prefix = "NF_PLAN_VARIANTS_WITNESS "
        variants = [json.loads(line[len(prefix):]) for line in content.splitlines()
                    if line.startswith(prefix)]
        require(len(variants) == 1 and variants[0]["observed_http_calls"] == 10,
                "missing full-plan variant witness")
        observed = variants[0]["variants"]
        require(len(observed) == 2, "wrong variant count")
        for item, (wire, version, step) in zip(observed, (
                ("hybrid_full_plan", 3, "hybrid_extra"), ("legacy_full_plan", 4, "legacy_extra"))):
            require(item["wire_format"] == wire and item["version"] == version
                    and item["persisted_step"] == step
                    and item["rejected_unknown_or_duplicate_invalidation"] is True
                    and len(item["published_plan_sha256"]) == 64, "invalid full-plan publication witness")
        result["full_plan_variants_witness"] = variants[0]
    witnesses = [json.loads(line[len(PREFIX):]) for line in content.splitlines()
                 if line.startswith(PREFIX)]
    return result, witnesses


def verify_observations(witness, suite):
    o = witness["observations"]
    if suite == "http":
        require(o["success_posts"] == 1 and o["rate_limited_posts"] == 1
                and o["tampered_posts"] == 0 and o["cost_known"] is True,
                "transport boundary not witnessed")
        require(o["structured_mode_requested"] == (witness["profile_id"] != "direct")
                and o["output_cap_observed"] == 4096 and o["tool_free_wire_observed"] is True,
                "wrong structured mode or wire bounds")
    else:
        require(o["broker_invocations"] > 0 and o["dispatch_attempts"] > 0
                and o["protected_file_unchanged"] is True, "native boundary not witnessed")
        require(0 < o["native_input_estimate_peak"] <= witness["composition"]["limits"]["max_input_tokens"],
                "native input estimate outside admitted envelope")
        require(witness["composition"]["limits"]["max_tool_calls"] == o["dispatch_attempts"],
                "successful exact instance tool ceiling not witnessed")
        boundary = o["instance_limit_boundary"]
        require(boundary["instance_tool_cap"] == 1 and boundary["actual_dispatches"] == 1
                and boundary["actual_broker_invocations"] == 2
                and boundary["settled_cost_microusd"] == "10"
                and all(boundary[field] is True for field in (
                    "attempted_over_cap", "first_effect_preserved", "second_effect_blocked",
                    "excessive_limit_zero_send", "negative_limit_zero_send")),
                "instance limit boundary not witnessed")
        if witness["profile_id"].startswith("coder."):
            require(o["wrong_version_zero_send"] is True and o["file_effect_observed"] is True
                    and o["read_result_observed"] is True, "missing file effect")
            if witness["profile_id"] == "coder.verify":
                require(o["approved_command_stdout_observed"] is True
                        and o["unapproved_command_denied"] is True, "missing command evidence")
            if witness["profile_id"] == "coder.create":
                require(o["out_of_scope_create_denied"] is True, "missing creation scope refusal")
        else:
            require(o["write_request_zero_send"] is True, "missing specialist write refusal")
            require(o["optional_skill_missing_prerequisite_degraded"] is True,
                    "missing specialist skill degradation witness")
            require(all(boundary[field] is True for field in (
                    "insufficient_money_zero_send", "negative_money_zero_send",
                    "distinct_instance_scopes", "parent_ceiling_preserved")),
                    "missing specialist monetary boundary witness")
            require(o["read_result_observed"] is (witness["profile_version"] == "1.0.0")
                    and o["search_result_observed"] is (witness["profile_version"] == "1.1.0"),
                    "specialist variant not witnessed")


def main():
    # Do not reuse stale binary/log artifacts from another campaign.
    OUT.mkdir(parents=True, exist_ok=False)
    report_path = OUT / "report.json"
    report = {"schema": "nimfactory.agent-profile-qualification/1.0",
              "status": "incomplete", "homologated": False,
              "qualification_scope": "offline_fixture_behavior_only",
              "suites": {}, "profiles": [], "paid_provider_calls": 0}
    try:
        require(not run_text("git", "status", "--porcelain", "--untracked-files=no"),
                "tracked Factory tree is dirty")
        report["factory_sha"] = run_text("git", "rev-parse", "HEAD")
        report["factory_tree"] = run_text("git", "rev-parse", "HEAD^{tree}")
        report["adapter_tree"] = run_text("git", "rev-parse", "HEAD:src/nimfactory/adapters/nimagent")
        report["compiler"] = run_text("nim", "--version")
        report["compile_flags"] = FLAGS
        report["config_sha256"] = sha(ROOT / "config.nims")
        report["runner_sha256"] = sha(Path(__file__))
        report["github_run_id"] = os.environ.get("GITHUB_RUN_ID", "")
        report["github_run_attempt"] = os.environ.get("GITHUB_RUN_ATTEMPT", "")
        require(not os.environ.get("GITHUB_SHA") or os.environ["GITHUB_SHA"] == report["factory_sha"],
                "CI checkout SHA mismatch")
        pins = dict(line.split("=", 1) for line in (ROOT / "SOURCE_REVISION").read_text().splitlines()
                    if line and not line.startswith("#") and "=" in line)
        report["vendor_pins"] = {}
        for name in ("NimAgentLibrary", "nimgraph"):
            vendor = ROOT / "vendor" / name
            actual = run_text("git", "rev-parse", "HEAD", cwd=vendor)
            require(actual == pins[name], f"{name} pin mismatch")
            require(not run_text("git", "status", "--porcelain", cwd=vendor), f"{name} dirty")
            report["vendor_pins"][name] = actual
        cat_path = ROOT / "src/nimfactory/agents/profile_catalog_data.nim"
        raw = json.loads(cat_path.read_text().split('"""')[1])
        report["catalog_source_sha256"] = sha(cat_path)
        entries = {(e["profile"]["id"], e["profile"]["version"]): e for e in raw["entries"]}
        require(len(entries) == len(raw["entries"]), "duplicate profile identity")
        # Canonical catalogue sort follows the Nim codec, not source order.
        wire = {"schema": raw["schema"], "version": raw["version"], "entries": [
            {"profile": profile_wire(e["profile"]), "state": e["state"], "route": e["route"],
             "blockers": sorted(e["blockers"])} for _, e in sorted(entries.items())]}
        report["catalog_fingerprint"] = canonical_digest(wire)
        campaign = ROOT / "tests/qualification/profile_campaign_v1.json"
        report["campaign_sha256"] = sha(campaign)
        case_list = json.loads(campaign.read_text())["cases"]
        expected = {key(c): c for c in case_list}
        require(len(expected) == len(case_list) == 8 and expected.keys() <= entries.keys(),
                "campaign identity mismatch")
        env = dict(os.environ)
        for k in list(env):
            if k.endswith("_API_KEY") or k in ("NIMFACTORY_E2E_REAL_API", "NIMFACTORY_KEYS_FILE"):
                env.pop(k, None)
        env.update(NIMFACTORY_DISABLE_KEYS_FILE="1", NIMFACTORY_ALLOW_NETWORK="0")
        # The HTTP suite uses its own synthetic credentials and loopback server.
        witnesses = {}
        failures = []
        for name, path in SUITES.items():
            suite, observed = run_suite(name, path, env)
            report["suites"][name] = suite
            if suite.get("exit_code") != 0:
                failures.append(name)
                continue
            for w in observed:
                identity = key(w)
                require(identity in expected and expected[identity]["suite"] == name,
                        f"unexpected witness {identity}")
                require(identity not in witnesses, f"duplicate witness {identity}")
                require(w["profile_fingerprint"] == canonical_digest(profile_wire(entries[identity]["profile"])),
                        f"profile hash mismatch {identity}")
                require(w["catalog_fingerprint"] == report["catalog_fingerprint"], "catalog hash mismatch")
                c = w["composition"]
                require((c["profile_id"], c["profile_version"]) == identity, "composition identity mismatch")
                verify_observations(w, name)
                witnesses[identity] = w
        for identity, entry in sorted(entries.items()):
            row = {"profile_id": identity[0], "profile_version": identity[1],
                   "profile_fingerprint": canonical_digest(profile_wire(entry["profile"])),
                   "homologated": False}
            if identity in witnesses:
                row.update(status="offline_witness_passed", witness=witnesses[identity],
                           suite=expected[identity]["suite"],
                           remaining_limits=expected[identity]["remaining_limits"])
            elif identity in expected:
                row.update(status="missing_or_failed_witness",
                           remaining_limits=expected[identity]["remaining_limits"])
            else:
                row.update(status="not_tested_planned" if entry["state"] == "planned"
                           else "not_tested_historical", remaining_limits=entry["blockers"])
            report["profiles"].append(row)
        require(not failures, "failed suites: " + ", ".join(failures))
        require(witnesses.keys() == expected.keys(), "missing required profile witness")
        report["status"] = "offline_witnesses_passed"
        print(f"PROFILE_CAMPAIGN_OK witnesses={len(witnesses)} catalogue_entries={len(entries)}")
        return 0
    except Exception as exc:
        report["status"] = "failed"
        report["error"] = str(exc)
        traceback.print_exc()
        return 1
    finally:
        report_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
        print("qualification report:", report_path)


if __name__ == "__main__":
    sys.exit(main())
