#!/usr/bin/env python3
"""Omnitest recipe adapter. No model transport or business ledger lives here."""
import argparse
from contextlib import contextmanager, nullcontext
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import sys
import types

REPO = Path(__file__).resolve().parents[2]
KIT = "omnitest-recipe-kit.py"

class PreflightRefusal(ValueError):
    """Fixed diagnostic codes only; never expose exception text or secrets."""
    def __init__(self, code, phase, checkpoint):
        super().__init__(code)
        self.code, self.phase, self.checkpoint = code, phase, checkpoint


@contextmanager
def preflight(code, phase, checkpoint):
    try:
        yield
    except PreflightRefusal:
        raise
    except subprocess.TimeoutExpired:
        if phase == "preparation":
            checkpoint += "_timeout"
        raise PreflightRefusal(code, phase, checkpoint) from None
    except Exception:
        raise PreflightRefusal(code, phase, checkpoint) from None


def credential_values(kit, path, section, definition):
    if not path or not section:
        raise PreflightRefusal("credential_configuration", "credentials", "missing_binding")
    names = [definition["key_env"], *definition.get("key_env_aliases", [])]
    try:
        keys = kit.project_keys(Path(path), section, names)
    except OSError:
        raise PreflightRefusal("credential_file_unreadable", "credentials", "credential_read") from None
    except kit.Refusal as exc:
        # Fixed messages from the shared kit, never arbitrary source lines.
        reason = str(exc)
        if reason == "credential file permissions or type":
            code, checkpoint = "credential_file_permissions", "credential_permissions"
        elif reason == "project credential missing":
            code, checkpoint = "credentials", "credential_section_or_key_missing"
        elif reason in ("credential file type", "credential file too large"):
            code, checkpoint = "credential_file_unreadable", "credential_read"
        elif reason == "credential section missing":
            code, checkpoint = "credential_section_missing", "credential_section"
        elif reason == "credential key missing":
            code, checkpoint = "credential_key_missing", "credential_key"
        else:
            code, checkpoint = "credential_configuration", "credential_format"
        raise PreflightRefusal(code, "credentials", checkpoint) from None
    except (ValueError, UnicodeError):
        raise PreflightRefusal("credential_configuration", "credentials", "credential_format") from None
    if not keys:
        raise PreflightRefusal("credential_key_missing", "credentials", "credential_key")
    if len(set(keys.values())) != 1:
        raise PreflightRefusal("credential_environment_conflict", "credentials", "credential_aliases")
    return keys


def emit_preflight_refusal(refusal, kit=None):
    # Only the verified frozen kit may publish a structured proof. Publication
    # failure must not mask the refusal. No native run has been dispatched.
    if kit is not None:
        try:
            kit.public_json("nimfactory-preflight.json", {
                "schema": "nimfactory.omnitest-preflight/1",
                "code": refusal.code, "phase": refusal.phase,
                "checkpoint": refusal.checkpoint, "native_run_dispatched": False})
        except Exception:
            pass
    diagnostic = {"code": refusal.code, "phase": refusal.phase}
    if refusal.phase == "preparation":
        # Omnitest keeps this line in the private preparation log. Its public
        # projection only accepts the standard code and phase vocabulary.
        diagnostic["checkpoint"] = refusal.checkpoint
    print("OMNITEST_DIAGNOSTIC_V2=" + json.dumps(diagnostic))
    print("OMNITEST_DIAGNOSTIC_V1=" + refusal.code)


def bootstrap(output, approval=None):
    """Authenticate the frozen helper before evaluating it on a live run."""
    def read(name):
        fd = os.open(output / name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as f:
            info = os.fstat(f.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > 8 * 1024 * 1024:
                raise ValueError("invalid bootstrap file")
            data = f.read(8 * 1024 * 1024 + 1)
            if len(data) > 8 * 1024 * 1024:
                raise ValueError("oversized bootstrap file")
            return data
    raw = read(KIT)
    if approval is not None:
        plan = json.loads(read("plan.json"))
        canonical = json.dumps(plan, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
        if (hashlib.sha256(canonical).hexdigest() != approval or
                hashlib.sha256(raw).hexdigest() != plan.get("recipe_kit_sha256")):
            raise ValueError("unapproved plan or kit")
    module = types.ModuleType("omnitest_recipe_kit")
    exec(compile(raw, KIT, "exec"), module.__dict__)
    if module.VERSION != 1:
        raise ValueError("unsupported recipe kit")
    if getattr(module, "CREDENTIAL_FORMAT_VERSION", 0) < 2:
        # A new recipe must not silently reuse the incompatible frozen reader.
        # Existing old campaigns keep their own kit and approval.
        raise PreflightRefusal("configuration", "configuration", "recipe_kit_credentials_version")
    return module

def child_environment(network=False):
    # Do not forward inherited provider credentials, overrides, or tokens.
    env = {k: os.environ[k] for k in ("PATH", "HOME", "USER", "LOGNAME", "LANG",
                                    "LC_ALL", "TMPDIR") if k in os.environ}
    env.update(PYTHONDONTWRITEBYTECODE="1", GIT_TERMINAL_PROMPT="0",
               NIMFACTORY_DISABLE_KEYS_FILE="1",
               NIMFACTORY_ALLOW_NETWORK="1" if network else "0")
    return env

def checked_json(kit, output, label, command, env, fds=(), timeout=120):
    # Native stdout/stderr can contain private paths and evidence. Never echo.
    logs = output / "private"
    logs.mkdir(mode=0o700, exist_ok=True)
    import tempfile
    fd, filename = tempfile.mkstemp(prefix=label+"-", suffix=".json", dir=logs)
    with os.fdopen(fd, "wb") as out:
        fd2, errname = tempfile.mkstemp(prefix=label+"-", suffix=".stderr", dir=logs)
        with os.fdopen(fd2, "wb") as err:
            proc = subprocess.run([str(x) for x in command], cwd=REPO, env=env,
                                  stdout=out, stderr=err, pass_fds=fds, timeout=timeout)
    return proc.returncode, kit.read_json(Path(filename))

def build(kit, output, env):
    frozen = output / "frozen"
    frozen.mkdir(mode=0o700)
    binary = frozen / "nimfactory"
    log = output / "private"
    log.mkdir(mode=0o700, exist_ok=True)
    with (log / "build.log").open("xb") as out:
        with preflight("source", "preparation", "vendor_checkout"):
            subprocess.run(["bash", "scripts/fetch_sdk.sh"], cwd=REPO, env=env,
                           stdout=out, stderr=subprocess.STDOUT, check=True, timeout=300)
        with preflight("preparation", "preparation", "nim_compile"):
            subprocess.run(["nim", "c", "-d:release", "-d:ssl", "--hints:off", "--warnings:off",
                            "--parallelBuild:2", "--nimcache:build/omnitest-cache",
                            "-o:"+str(binary), "src/nimfactory_cli.nim"],
                           cwd=REPO, env=env, stdout=out, stderr=subprocess.STDOUT,
                           check=True, timeout=450)
    binary.chmod(0o700)
    return binary

def options(args):
    settings = {"provider": args.provider, "model": args.model, "base_url": args.base_url,
            "pack": args.pack, "catalog": args.catalog, "metadata_refresh": args.metadata_refresh,
            "max_sends": args.max_sends, "max_output_tokens": args.max_output_tokens,
            "context_window": args.context_window, "timeout_ms": args.timeout_ms,
            "inference_pool": args.inference_pool,
            "inference_wait_seconds": args.inference_wait_seconds, "local_only": args.local_only,
            "plan_format_repair": args.plan_format_repair}
    # Keep the exact settings of already sealed, single-model plans.
    if getattr(args, "compare_model", ""):
        settings.update(compare_model=args.compare_model, models=[args.model, args.compare_model])
    if getattr(args, "recovery_pack", ""):
        settings["recovery_pack"] = args.recovery_pack
    if getattr(args, "extra_pack", ""):
        settings["extra_pack"] = args.extra_pack
    if getattr(args, "comparison_rounds", 2) != 2:
        settings["comparison_rounds"] = args.comparison_rounds
    if getattr(args, "scenario_rounds", ""):
        settings["scenario_rounds"] = args.scenario_rounds.split(",")
    for key in ("patch_pair", "adaptive_pair", "series_budgets"):
        if getattr(args, key, ""):
            settings[key] = getattr(args, key)
    if getattr(args, "isolate_targets", "no") == "yes":
        settings["isolate_targets"] = "yes"
    if getattr(args, "verifier_repair", "no") == "yes":
        settings["verifier_repair"] = "yes"
    if getattr(args, "pre_delivery_oracle", "no") == "yes":
        settings["pre_delivery_oracle"] = "yes"
    if getattr(args, "transactional_delivery_oracle", "no") == "yes":
        settings["transactional_delivery_oracle"] = "yes"
    return settings

def validate_args(args):
    comparison = getattr(args, "compare_model", "")
    rounds = getattr(args, "comparison_rounds", 2)
    if getattr(args, "transactional_delivery_oracle", "no") == "yes" and getattr(args, "pre_delivery_oracle", "no") != "yes":
        raise ValueError("transactional delivery oracle requires pre-delivery oracle")
    if getattr(args, "isolate_targets", "no") == "yes" and not getattr(args, "series_budgets", ""):
        raise ValueError("target isolation requires explicit series budgets")
    if rounds not in (2, 4) or (not comparison and (rounds != 2 or getattr(args, "recovery_pack", ""))):
        raise ValueError("two tracks or extra rounds require comparison models")
    if comparison and (comparison == args.model or len(comparison) > 512 or
                       any(c.isspace() or ord(c) < 32 for c in comparison)):
        raise ValueError("invalid comparison model")
    if (not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", args.provider)
            or not args.model or any(c.isspace() or ord(c) < 32 for c in args.model)
            or len(args.model) > 512 or not 1 <= args.max_sends <= 1000000
            or not 1 <= args.max_output_tokens <= 32768
            or not args.max_output_tokens < args.context_window <= 1048576
            or not 1000 <= args.timeout_ms <= 120000
            or not 0 <= args.inference_wait_seconds <= 300):
        raise ValueError("invalid recipe parameters")
    if args.local_only == "yes":
        if args.budget_usd or args.catalog or args.metadata_refresh == "yes":
            raise ValueError("local-only has no monetary budget or remote catalogue")
    else:
        if not args.budget_usd:
            raise ValueError("paid target requires budget")
        if bool(args.catalog) == (args.metadata_refresh == "yes"):
            raise ValueError("choose imported catalogue or anonymous refresh")
    if args.prepare and (args.authorize_plan or args.key_file):
        raise ValueError("preparation never accepts a key or approval")
    if args.live and not args.authorize_plan:
        raise ValueError("missing plan approval")

def safe_ref(pack, value, directory=False):
    p = Path(value)
    if not value or p.is_absolute() or ".." in p.parts or "\\" in value:
        raise ValueError("invalid pack reference")
    path = (pack / p).resolve(strict=True)
    if not path.is_relative_to(pack) or (not path.is_dir() if directory else not path.is_file()):
        raise ValueError("pack reference outside scope or wrong type")
    return str(path)

def load_pack(kit, pack, recovery=False):
    pack = pack.resolve(strict=True)
    template = kit.read_json(pack / "scenarios.json")
    if set(template) != {"scenarios"} or not isinstance(template["scenarios"], list):
        raise ValueError("invalid pack schema")
    scenarios = template["scenarios"]
    if not scenarios or not any(c.get("phase") == "main" for c in scenarios):
        raise ValueError("missing main scenarios")
    for case in scenarios:
        if ("recovery" in case) != recovery:
            raise ValueError("wrong scenario track")
        for field in ("seed_dir", "local_edits_dir"):
            if case.get(field):
                case[field] = safe_ref(pack, case[field], True)
        oracle = case["oracle"]
        if oracle.get("kind") != "oracle":
            raise ValueError("external oracle required")
        oracle["oracle_ref"] = safe_ref(pack, oracle["oracle_ref"])
    return scenarios

def manifest(kit, pack, sha, args, catalog, endpoint, recovery_pack=None, extra_pack=None):
    if bool(getattr(args,"recovery_pack","")) != bool(recovery_pack):
        raise ValueError("missing or unexpected recovery pack")
    if bool(getattr(args,"extra_pack","")) != bool(extra_pack):
        raise ValueError("missing or unexpected extra pack")
    scenarios = load_pack(kit, pack)
    if extra_pack:
        extra = load_pack(kit, extra_pack)
        if any(case.get("phase") != "main" for case in extra):
            raise ValueError("extra pack must contain only main scenarios")
        scenarios += extra
    if recovery_pack:
        scenarios += load_pack(kit, recovery_pack, recovery=True)
    pair = getattr(args,"patch_pair","")
    allocations = getattr(args,"series_budgets","")
    if pair:
        # Derive both controls from the very same pack objects. The patch
        # run gets a separate gate; no result or accepted tree is copied.
        if not allocations:
            raise ValueError("a paired mode experiment requires isolated budgets")
        originals = [s for s in scenarios if s.get("coder_mode","tooled")=="tooled"
                     and "recovery" not in s and s.get("verify_delivery") is True]
        gates = [s for s in originals if s["phase"]=="prequal"]
        mains = [s for s in originals if s["id"]==pair and s["phase"]=="main"]
        if len(gates)!=1 or len(mains)!=1:
            raise ValueError("expected one tooled gate and one paired delivery scenario")
        scenarios += [dict(s,id=s["id"]+"-patch",coder_mode="json_patch") for s in gates+mains]
    adaptive = getattr(args,"adaptive_pair","")
    if adaptive:
        if not allocations:
            raise ValueError("an adaptive comparison requires isolated budgets")
        originals = [s for s in scenarios if s.get("coder_mode","tooled")=="tooled"
                     and "recovery" not in s and s.get("verify_delivery") is True]
        gates = [s for s in originals if s["phase"]=="prequal"]
        mains = [s for s in originals if s["id"]==adaptive and s["phase"]=="main"]
        if len(gates)!=1 or len(mains)!=1:
            raise ValueError("expected one tooled gate and one adaptive delivery scenario")
        scenarios += [dict(s,id=s["id"]+"-adaptive",coder_mode="adaptive") for s in gates+mains]
    if any("verifier_repair" in case for case in scenarios):
        raise ValueError("use explicit recipe verifier repair authorization, not a pack field")
    if getattr(args, "verifier_repair", "no") == "yes":
        ordinary = [case for case in scenarios if "recovery" not in case]
        if not ordinary or any(case.get("verify_delivery") is not True or
                               case.get("amendment") or case.get("local_edits_dir") for case in ordinary):
            raise ValueError("verifier repair requires ordinary independent delivery scenarios")
        for case in ordinary:
            case["verifier_repair"] = True
    if any("pre_delivery_oracle" in case for case in scenarios):
        raise ValueError("use explicit recipe pre-delivery oracle authorization, not a pack field")
    if getattr(args, "pre_delivery_oracle", "no") == "yes":
        if not scenarios or any(case.get("verify_delivery") is not True or
                                case.get("oracle",{}).get("kind") != "oracle" for case in scenarios):
            raise ValueError("pre-delivery oracle requires independent delivery scenarios")
        for case in scenarios:
            case["pre_delivery_oracle"] = True
    if any("transactional_delivery_oracle" in case for case in scenarios):
        raise ValueError("use explicit recipe transactional oracle authorization, not a pack field")
    if getattr(args, "transactional_delivery_oracle", "no") == "yes":
        if not scenarios or any(case.get("pre_delivery_oracle") is not True for case in scenarios):
            raise ValueError("transactional delivery oracle requires pre-delivery oracle")
        for case in scenarios:
            case["transactional_delivery_oracle"] = True
    ids = [case["id"] for case in scenarios]
    if len(set(ids)) != len(ids):
        raise ValueError("duplicate scenario across packs")
    target = {"id":"selected", "provider":args.provider, "model":args.model,
              "base_url":endpoint, "local_only":args.local_only == "yes",
              "bounded_generation_limits":True,
              "plan_format_repair":args.plan_format_repair=="yes",
              "generation":{"temperature":0, "max_retries":0,
                            "max_output_tokens":args.max_output_tokens,
                            "context_window":args.context_window,"timeout_ms":args.timeout_ms}}
    targets = [target]
    if getattr(args, "compare_model", ""):
        order = ["a1","b1","b2","a2"]
        if getattr(args,"comparison_rounds",2) == 4:
            order += ["b3","a3","a4","b4"]
        targets = [dict(target, id=key, model=args.model if key[0]=="a" else args.compare_model)
                   for key in order]
    spec = {"schema":"nimfactory.campaign/0.1", "id":"omnitest", "candidate_sha":sha,
            "mode":"strict", "catalog_path":str(catalog) if catalog else "",
            "budget":{"ceiling_microusd":str(kit.budget_micros(args.budget_usd)
                                          if args.budget_usd else 0),
                      "max_sends":args.max_sends},
            "targets":targets, "scenarios":scenarios}
    if getattr(args, "scenario_rounds", ""):
        order = args.scenario_rounds.split(",")
        if sorted(order) != sorted(case["id"] for case in scenarios if case["phase"] == "main"):
            raise ValueError("scenario rounds must list each main scenario exactly once")
        spec["scenario_rounds"] = order
    if allocations:
        parts = allocations.split(",")
        if len(parts) != len(ids):
            raise ValueError("expected one isolated budget per scenario")
        budget = spec["budget"]
        series = []
        for name, part in zip(ids,parts):
            match = re.fullmatch(r"([a-zA-Z0-9._-]{1,64}):(0|[1-9][0-9]{0,18}):([1-9][0-9]{0,6})",part)
            if not match or match[1] != name:
                raise ValueError("use scenario:microusd:sends in scenario declaration order")
            series.append({"scenario_id":name,"ceiling_microusd":match[2],"max_sends":int(match[3])})
        if (sum(int(s["ceiling_microusd"]) for s in series)>int(budget["ceiling_microusd"])
                or sum(s["max_sends"] for s in series)>budget["max_sends"]):
            raise ValueError("series exceed the shared campaign budget")
        budget["series"] = series
    if getattr(args, "isolate_targets", "no") == "yes":
        if not allocations:
            raise ValueError("target isolation requires explicit series budgets")
        spec["budget"]["isolate_targets"] = True
    return spec

def campaign_jobs(spec):
    # Native state is stored in target-major order (execution is phase-major).
    jobs = []
    paired_tracks = any("recovery" in s for s in spec["scenarios"])
    for target in spec["targets"]:
        for number, scenario in enumerate(spec["scenarios"],1):
            job = {"id":len(jobs)+1, "phase":scenario["phase"]}
            if len(spec["targets"]) > 1:
                key = target["id"]
                job.update(target_id=key, scenario_id=scenario["id"], arm=key[0].upper(),
                           repeat=int(key[1]))
            if paired_tracks:
                job["track"] = "recovery" if "recovery" in scenario else "end_to_end"
                if "recovery" in scenario:
                    job["challenge"] = scenario["recovery"]["kind"]
            if spec.get("budget",{}).get("series"):
                job.update(series=number,coder_mode=scenario.get("coder_mode","tooled"))
                if spec["budget"].get("isolate_targets") is True:
                    job["isolate_targets"] = True
            if scenario.get("verifier_repair") is True:
                job["verifier_repair_authorized"] = True
            if scenario.get("pre_delivery_oracle") is True:
                job["pre_delivery_oracle_required"] = True
            if scenario.get("transactional_delivery_oracle") is True:
                job["transactional_delivery_oracle_required"] = True
            jobs.append(job)
    return jobs

def provider_definition(kit, output, binary, env, provider):
    code, report = checked_json(kit, output, "providers", [binary,"providers","list"], env)
    if code or report.get("inference_calls") != 0:
        raise ValueError("provider registry unavailable")
    return next(d for d in report["providers"] if d["id"] == provider)

def metadata_failure(discovery, *, pricing=False):
    # Classify only an existing refusal. The native controller remains the
    # authority for admission, including partial but usable price tables.
    if pricing:
        status = discovery.get("source_document_status")
        if status == "format_changed":
            return PreflightRefusal("availability_metadata_invalid", "preparation", "pricing_format")
        if status == "transport_error":
            return PreflightRefusal("availability_unverified", "preparation", "pricing_transport")
        if isinstance(status,str) and re.fullmatch(r"http_[0-9]{3}",status):
            return PreflightRefusal("availability_http_error", "preparation", "pricing_http")
        return PreflightRefusal("accounting", "preparation", "target_price")
    status = discovery.get("models_status")
    if status == "http_error":
        return PreflightRefusal("availability_http_error", "preparation", "models_http")
    if status == "transport_error":
        return PreflightRefusal("availability_unverified", "preparation", "models_transport")
    return PreflightRefusal("availability_metadata_invalid", "preparation", "metadata_refresh")


def prepare(kit, output, args, sha, env):
    with preflight("preparation", "preparation", "build_setup"):
        binary = build(kit, output, env)
    with preflight("source", "preparation", "binary_identity"):
        code, version = checked_json(kit, output, "version", [binary,"campaign","version"], env)
        if (code or version.get("candidate_sha") != sha or version.get("build_clean") is not True
                or version.get("inference_calls") != 0 or kit.git_source(REPO) != sha):
            raise ValueError("binary source mismatch")
    with preflight("configuration", "preparation", "provider_registry"):
        definition = provider_definition(kit, output, binary, env, args.provider)
        endpoint = args.base_url or definition["base_url"]
        if not endpoint:
            raise ValueError("explicit endpoint required")
    frozen = output / "frozen"
    catalog = None
    discovery = {}
    if args.local_only == "no":
        catalog = frozen / "catalog.json"
        if args.catalog:
            with preflight("configuration", "preparation", "catalog_import"):
                kit.write_json(catalog, kit.read_json(Path(args.catalog)))
        else:
            # Explicit, anonymous metadata only. No auth, no inference, no fallback.
            if (definition["models_auth_required"] or endpoint != definition["base_url"]
                    or definition["pricing_method"] not in ("official_html","api_json")):
                raise PreflightRefusal("configuration", "preparation", "anonymous_discovery")
            with preflight("availability_metadata_invalid", "preparation", "metadata_refresh"):
                code, result = checked_json(kit, output, "metadata",
                    [binary,"providers","refresh","--provider",args.provider,"--base-url",endpoint,
                     "--catalog",catalog], child_environment(network=True))
                rows = result.get("discovery")
                if isinstance(rows,list) and len(rows)==1 and isinstance(rows[0],dict):
                    discovery = rows[0]
                if code or result.get("inference_calls") != 0 or not catalog.is_file():
                    raise metadata_failure(discovery)
    with preflight("plan", "preparation", "scenario_pack"):
        kit.copy_tree(Path(args.pack), frozen/"pack")
        recovery = None
        if getattr(args, "recovery_pack", ""):
            recovery = frozen/"recovery-pack"
            kit.copy_tree(Path(args.recovery_pack), recovery)
        extra = None
        if getattr(args, "extra_pack", ""):
            extra = frozen/"extra-pack"
            kit.copy_tree(Path(args.extra_pack), extra)
        spec = manifest(kit, frozen/"pack", sha, args, catalog, endpoint,
                        recovery_pack=recovery, extra_pack=extra)
        spec_path = frozen/"manifest.json"
        kit.write_json(spec_path, spec)
    with preflight("preparation", "preparation", "native_admission"):
        code, report = checked_json(kit, output, "prepare",
            [binary,"campaign","prepare","--input",spec_path,"--out",output/"native"], env)
        if (report.get("inference_calls_this_command") != 0 or report.get("candidate_sha") != sha
                or report.get("binary_sha256") != kit.sha_file(binary)):
            raise PreflightRefusal("evidence", "preparation", "native_identity")
        if code or report.get("admitted") is not True:
            for blocker in report.get("admission_blockers",[]):
                reason = blocker.get("reason")
                if reason == "price_unknown:model_not_observed":
                    raise PreflightRefusal("availability_model_not_found", "preparation", "model_not_observed")
                if isinstance(reason,str) and reason.startswith("price_unknown:"):
                    raise metadata_failure(discovery, pricing=True)
            raise PreflightRefusal("preparation", "preparation", "native_admission")
    with preflight("plan", "preparation", "seal_plan"):
        scopes = [KIT, "frozen"]
        plan = {"source_sha":sha, "settings":options(args), "recipe_kit_sha256":kit.sha_file(output/KIT),
                "sealed_scopes":scopes, "artifacts":kit.inventory(output,scopes),
                "native_fingerprint":report["fingerprint"], "binary_sha256":report["binary_sha256"],
                "generation_limit_policy":"positive_host_ceilings",
                "jobs":campaign_jobs(spec),
                "max_posts":args.max_sends, "provider":args.provider,"model":args.model,
                "endpoint":endpoint}
        if args.budget_usd:
            plan["budget_usd_micros"] = kit.budget_micros(args.budget_usd)
        kit.write_json(output/"plan.json", plan)

def inspect(kit, output, binary, plan, env):
    # Never allow the native run command to recreate a missing journal.
    statefile = output/"native"/"state.sqlite"
    if not statefile.is_file() or statefile.is_symlink():
        raise ValueError("missing native journal")
    code, envelope = checked_json(kit, output, "inspect",
        [binary,"campaign","inspect","--out",output/"native"], env)
    identity = envelope["identity"]
    state = envelope["state"]
    for field, expected in (("candidate_sha",plan["source_sha"]),
                            ("fingerprint",plan["native_fingerprint"]),
                            ("binary_sha256",plan["binary_sha256"])):
        if identity.get(field) != expected or state.get(field) != expected:
            raise ValueError("native identity mismatch")
    if code or len(state["cases"]) != len(plan["jobs"]):
        raise ValueError("native state mismatch")
    return state

def projection(state, plan):
    # Typed allowlist: never publish free text, scenario identifiers, paths,
    # credentials, prompts, diffs, raw invocation/trace or oracle output.
    statuses = ("not_run","blocked","started","running","prepared","completed",
                "qualified","failed","unknown")
    metrics = ("elapsed_ms","human_assists","compile_repairs","local_repairs",
               "auto_revisions","physical_exchanges","input_tokens","output_tokens",
               "cost_microusd","broker_attempts","plan_format_repairs","brief_gap_repairs")
    # Optional evidence can be missing or malformed after an interruption.
    # Keep well-typed siblings without coercing an unknown flag to False.
    def as_object(value):
        return value if isinstance(value,dict) else {}
    def as_array(value):
        return value if isinstance(value,list) else []
    def records(value):
        return (item for item in as_array(value) if isinstance(item,dict))
    def flag(value):
        return value if type(value) is bool else None
    def count(value):
        if type(value) is int and value >= 0:
            return value
        if isinstance(value,str) and re.fullmatch(r"[0-9]{1,19}",value):
            return value
        return None
    # Stable codes from the host, never arbitrary messages, roles or paths.
    engine_codes = {"deterministic_verify_failed","challenge_not_observed","done","delivered_local","delivery_base_refused","api_unavailable",
                    "parse_failed","verify_failed","budget_exhausted","delivery_pending",
                    "blocked","step_failed","provider_unavailable","plan_failed",
                    "profile_admission_denied","campaign_admission_denied","paused",
                    "aborted","active","already_exists","already_running","blocked_framing",
                    "candidate_review_required","check_recovery_required","context_failed","created",
                    "delivery_reconciliation_required","delivery_uncertain","illegal_graph","interrupted",
                    "invalid","invalid_recipe","lease_conflict","missing","missing_step","no_pending_gate",
                    "nothing_pending","objective_amendment_conflict","objective_amendment_refused",
                    "objective_met","pass","pause_requested","paused_after_step","plan_ready","plan_revised",
                    "plan_sized","plan_v","plan_v1","prep_done","prep_failed","project_created",
                    "proof_stale","reconciliation_required","recovery_exhausted","reflection_exhausted",
                    "resumed","revise_equivalent","revise_plan_needed","revision_published",
                    "stale_plan_version","step_approved","step_ceiling","step_pass","step_reassigned",
                    "step_rejected","verified","verify_done","command_active","command_conflict",
                    "tooled_failed","compile_failed","apply_failed","output_truncated","model_failed",
                    "verifier_recovery_pass","verifier_recovery_refused","verifier_recovery_exhausted",
                    "verifier_recovery_budget_blocked","verifier_recovery_stale_source",
                    "verifier_recovery_evidence_refused","verifier_recovery_recheck_refused",
                    "verifier_recovery_provider_failed","verifier_recovery_patch_refused",
                    "verifier_recovery_identity_refused","verifier_recovery_verification_failed",
                    "stale_project_state"}
    broker_codes = {"campaign_admission_denied","provider_unavailable","broker_not_configured",
                    "budget_exhausted","provider_configuration","unsupported_provider",
                    "local_only_conflict","structured_output_unsupported","trace_unavailable",
                    "generation_options_invalid","generation_option_unsupported","profile_admission_denied"}
    admission_reasons = {"explicit_provider_and_model_required","explicit_endpoint_required",
                         "campaign_selection_mismatch","campaign_scope_mismatch","attempt_id_required",
                         "fresh_catalogue_required","invalid_provider_catalogue",
                         "generation_options_invalid","campaign_quote_required",
                         "campaign_quote_unknown_or_invalid","campaign_quote_selection_mismatch",
                         "campaign_quote_output_envelope_mismatch","provider_configuration",
                         "unsupported_provider","local_only_conflict"}
    fields = {"temperature","top_p","max_output_tokens","timeout_ms","max_retries",
              "context_window","force_json","use_max_completion_tokens","reasoning_effort",
              "tool_reasoning_effort","schema_name","stop","response_schema",
              "final_normalization_profile","generation_options"}
    def refusal(invocation):
        if invocation.get("sent") is not False or invocation.get("outcome") != "refused_before_send":
            return None
        code = invocation.get("code")
        reason = invocation.get("admission_refusal")
        if not isinstance(reason,str):
            reason = None
        elif reason.startswith("price_unknown:"):
            reason = "price_unknown"
        elif reason.startswith("campaign_generation_mismatch:"):
            if reason.split(":",1)[1] not in fields:
                reason = "campaign_generation_mismatch"
        elif reason not in admission_reasons:
            reason = "other"
        options = as_object(as_object(invocation.get("request")).get("options"))
        quote = as_object(invocation.get("reservation_quote"))
        return {"code":code if isinstance(code,str) and code in broker_codes else "other",
                "admission_reason":reason,
                "delegate_invoked":invocation.get("delegate_invoked") is True,
                "requested_output_tokens":count(options.get("max_output_tokens")),
                "requested_timeout_ms":count(options.get("timeout_ms")),
                "quoted_output_tokens":count(quote.get("output_tokens")),
                "quoted_input_tokens":count(quote.get("input_tokens")),
                "quote_valid":flag(quote.get("valid"))}
    def controlled(value, allowed):
        if value is None or value == "":
            return None
        return value if isinstance(value,str) and value in allowed else "other"

    def unresolved_invocation(row):
        # A later pre-send refusal must not hide the first unresolved exchange.
        # No attempt id, exception text, model output or private path is public.
        for ordinal, item in enumerate(as_array(row.get("invocations")), 1):
            item = as_object(item)
            if item.get("outcome") != "unknown":
                continue
            return {"ordinal":ordinal, "cost_known":flag(item.get("cost_known")),
                    "reason":controlled(item.get("halt_reason"), {
                        "provider_outcome_unknown","provider_cost_unknown","provider_usage_incomplete",
                        "delegate_exception_outcome_unknown","ledger_unknown_reservation"}),
                    "code":controlled(item.get("code"), broker_codes | {
                        "provider_error","campaign_delegate_exception","empty_response",
                        "structured_output_invalid","output_truncated","effect_outcome_unknown",
                        "provider_outcome_unknown","transport_outcome_unknown"}),
                    "status":controlled(item.get("status"), {
                        "unknown","indeterminate","outcome_unknown","failed","refused",
                        "unavailable","cancelled","rsCompleted","partial"})}
        return None

    def transport_proof(trace, unresolved):
        # Do not expose response bodies, headers, errors or provider identifiers.
        item = as_object(trace.get("transport"))
        if not unresolved or trace.get("complete") is not False:
            return None
        keys = ("ordinal","request_bytes","response_bytes","message_count","tool_count")
        if any(type(item.get(k)) is not int or not 0 <= item[k] <= 268435456 for k in keys):
            return None
        if not item["request_bytes"] or item["ordinal"] != unresolved["ordinal"]:
            return None
        category, status = item.get("class"), item.get("http_status")
        if category == "transport_unknown":
            if "http_status" not in item or status is not None or item["response_bytes"]:
                return None
        elif type(status) is not int or not 100 <= status <= 599:
            return None
        elif category == "http_error":
            if 200 <= status < 300:
                return None
        elif category not in ("empty_body","provider_error_after_http","usage_incomplete","other_unsettled"):
            return None
        elif not 200 <= status < 300 or (category == "empty_body") != (item["response_bytes"] == 0):
            return None
        return {k:item[k] for k in (*keys,"class","http_status")}

    def trace_issue(trace):
        issues = as_array(trace.get("issues"))
        if not issues:
            return None
        # Exact native messages only. Unexpected messages remain private.
        codes = {"usage counters absent or incomplete":"usage_incomplete",
                 "invalid usage counter":"usage_invalid",
                 "invocation cost is unknown":"cost_unknown",
                 "physical exchange incomplete or outcome unknown":"exchange_incomplete",
                 "physical exchange count differs":"exchange_count",
                 "incomplete broker capture":"capture_incomplete",
                 "missing physical exchange":"exchange_missing",
                 "invocation refused before send":"refused_before_send",
                 "broker capture fingerprint mismatch":"capture_mismatch",
                 "broker receipts differ from physical capture completion":"receipt_mismatch",
                 "unattributed physical exchanges":"exchange_unattributed",
                 "no invocation observed":"no_invocation"}
        return codes.get(issues[0], "other") if isinstance(issues[0], str) else "other"

    def budget_evidence(scope):
        if not isinstance(scope,dict):
            return None
        return {k:count(scope.get(k)) for k in ("ceiling_microusd","max_sends",
                       "reserved_microusd","sends_reserved","spent_microusd","sends_spent")}

    def progress_evidence(progress):
        if not isinstance(progress,dict):
            return None
        steps = as_object(progress.get("step_counts"))
        return {"plan_version":count(progress.get("plan_version")),
                "step_counts":{k:count(steps.get(k)) for k in
                               ("pending","running","interrupted","done","blocked")},
                "last_verdict":controlled(progress.get("last_verdict"),engine_codes),
                "next_action":controlled(progress.get("next_action"),
                   {"aborted","blocked","clarify_framing","done","fix_check_config",
                    "inspect_failure","inspect_workspace","publish_revision","reconcile_candidate",
                    "reconcile_delivery","resume","retry_step","revise","revise_or_step","step","verify_done"})}

    def exception_evidence(error):
        if not isinstance(error,dict):
            return None
        return {"stage":controlled(error.get("stage"),{"setup","engine","receipt","verification","evidence"}),
                "code":controlled(error.get("code"),
                    {"schema_mismatch","missing_required_input","stale_snapshot","unsupported_capability",
                     "budget_exhausted","dependency_cycle","effect_outcome_unknown","validation_failed",
                     "unknown_required_feature","duplicate_key","non_finite_number","invalid_json",
                     "check_failed","lease_conflict","plan_version_conflict","oracle_boundary_violation",
                     "safety_gate_denied","unclassified"}),
                "phase":controlled(error.get("phase"),
                    {"budget","planning","checks","agent","delivery","execution","journal","runtime","store","project"})}

    def failure_reason(row):
        # A series stop is attested by the native runner, not inferred from
        # arbitrary exception text. Keep the uncertain case status unchanged.
        error = as_object(row.get("case_exception"))
        if (row.get("status") == "unknown" and row.get("series_stopped") == "series_budget_exhausted"
                and error.get("code") == "budget_exhausted" and error.get("phase") == "budget"):
            return "series_budget_exhausted"
        reason = row.get("reason")
        if isinstance(reason,str) and reason.startswith("engine:"):
            return "engine"
        return controlled(reason,{"series_budget_exhausted","series_interrupted","configuration_prequalification_not_passed","recovery_not_exercised",
            "invalid_candidate_evidence","delivery_or_owner_state_unverified",
            "verification_evidence_changed","independent_oracle_failed","incomplete_exchange_evidence",
            "pre_delivery_oracle_failed","pre_delivery_oracle_integrity",
            "transactional_oracle_failed","transactional_oracle_integrity","transactional_delivery_uncertain",
            "completed_campaign_evidence_changed_no_replay","interrupted_or_unknown_attempt_no_automatic_replay",
            "provider_outcome_unknown","provider_cost_unknown","provider_usage_incomplete",
            "delegate_exception_outcome_unknown","ledger_unknown_reservation"})

    allowed_rejections = {"outer_json","wire_contract","check_catalog","command_case",
                          "brief_binding","domain_validation","revision_wire_or_json"}
    def diagnostic_fields(item):
        diag = as_object(item.get("diagnostic"))
        if not diag:
            return {}
        vocab = {
            "stage":{"verification","plan_parse","plan_validation","brief_review",
                     "objective_admission","progress","publication","provider","apply"},
            "code":{"behavior_mismatch","check_not_executed","missing_file","unexpected_exit",
                    "check_failed","parse_rejected","brief_rejected","objective_rejected",
                    "empty_steps","missing_mandate","invalid_step_id","unknown_dependency",
                    "dependency_cycle","invalid_objective","domain_validation","revise_equivalent",
                    "reflection_exhausted","published","invalid_revision","duplicate_target",
                    "duplicate_dependency","unsafe_target","invalid_execution_mode","missing_instruction",
                    "invalid_step_shape","invalid_target","invalid_dependency","invalid_group",
                    "invalid_criteria","invalid_question","invalid_profile","invalid_verifier",
                    "structural_mismatch","no_code_change","model_failed","api_unavailable","apply_failed"} | allowed_rejections,
            "catalogue_issue":{"unknown_reference","unused_definition","duplicate_definition",
                               "invalid_alias","nested_definition","invalid_definition",
                               "missing_catalog","invalid_catalog_shape"},
            "initial_provider_code":{"structured_output_invalid"},
            "provider_code":{"structured_output_invalid","output_truncated","provider_unavailable","empty_response",
                             "provider_configuration","budget_exhausted","profile_admission_denied",
                             "campaign_admission_denied","structured_output_unsupported","trace_unavailable","other"},
            "check_family":{"python_defines","python_stdlib_imports","python_project_imports",
                            "python_no_network_imports","non_comment_diff","file","command_case",
                            "command","oracle","other"},
            "execution_selected":{"tooled","json_patch","historical_replay","supplied_candidate","not_entered"},
            "execution_entered":{"tooled","json_patch","historical_replay","supplied_candidate","not_entered"},
            "adaptive_transition":{"tooled_to_json_patch"},
            "revision_format":{"strategy_delta","canonical_delta","hybrid_full_plan",
                               "legacy_full_plan","revision_unparsed"},
            "progress_reason":{"unchanged_strategy","retry_limit","local_strategy_repeated","unconfirmed_write_repeated",
                               "failed_check_removed"},
            "objective_detail":{"invalid_recipe","duplicate_check","invalid_objective_check",
                                "invalid_final_criteria","final_not_in_objective","invalid_step_check",
                                "missing_behavior"},
            "local_repair_skip":{"repair_already_attempted","unconfirmed_candidate","replay",
                                 "implicit_objective","repair_unavailable","tree_changed","check_hold",
                                 "not_single_file","not_localized_behavior","no_executed_failure",
                                 "context_unavailable"},
            "brief_failure":{"inventory","shape","coverage_gap"},
            "brief_transport_stage":{"inventory","mapping"},
            "brief_transport_status":{"started","provider_refused","accounting_unproven",
                                       "response_observed","validated","inventory_refused","coverage_gap","shape_refused"},
            "brief_provider_code":{"structured_output_invalid","output_truncated","provider_error",
                                   "provider_unavailable","empty_response","budget_exhausted",
                                   "campaign_admission_denied","profile_admission_denied"},
            "local_repair":{"verified","proposal_refused","verification_failed","proof_identity_refused",
                            "revision_requested","provider_failed","inference_started"},
            "initial_plan_rejection":allowed_rejections}
        vocab["initial_plan_detail"] = vocab["code"]
        safe = {k:controlled(diag[k], allowed) for k, allowed in vocab.items() if k in diag}
        for key in ("plan_format_repair_attempted","brief_gap_repair_attempted","feedback_attached"):
            if key in diag: safe[key] = flag(diag[key])
        if "candidate_confirmation_failures" in diag:
            allowed = {"agent_not_completed","effect_not_confirmed","cost_unknown",
                       "scope_violation","candidate_hash_mismatch"}
            safe["candidate_confirmation_failures"] = [
                controlled(value,allowed) for value in as_array(diag["candidate_confirmation_failures"])[:5]]
        for key in ("failed_checks","linked_literals","normalized_aliases","unconfirmed_write_count"):
            if key in diag: safe[key] = count(diag[key])
        return {"diagnostic":safe} if safe else {}

    cases = []
    jobs = plan.get("jobs", [])
    paired = any("arm" in j for j in jobs)
    grouped = any("series" in j for j in jobs)
    repair_policy = any(j.get("verifier_repair_authorized") is True for j in jobs)
    preflight_policy = any(j.get("pre_delivery_oracle_required") is True for j in jobs)
    transaction_policy = any(j.get("transactional_delivery_oracle_required") is True for j in jobs)
    if (paired or grouped or repair_policy or preflight_policy or transaction_policy) and len(jobs) != len(state["cases"]):
        raise ValueError("comparison job count mismatch")
    for i, row in enumerate(state["cases"]):
        preflight_required = i < len(jobs) and jobs[i].get("pre_delivery_oracle_required") is True
        if (row.get("pre_delivery_oracle_required") is True) != preflight_required:
            raise ValueError("native pre-delivery oracle policy mismatch")
        transactional_required = i < len(jobs) and jobs[i].get("transactional_delivery_oracle_required") is True
        if (row.get("transactional_delivery_oracle_required") is True) != transactional_required:
            raise ValueError("native transactional delivery oracle policy mismatch")
        if transactional_required and not preflight_required:
            raise ValueError("transactional delivery oracle requires preflight")
        authorized = i < len(jobs) and jobs[i].get("verifier_repair_authorized") is True
        if (row.get("verifier_repair_authorized") is True) != authorized:
            raise ValueError("native verifier repair policy mismatch")
        m = as_object(row.get("metrics"))
        trace = as_object(row.get("trace"))
        invocations = records(row.get("invocations"))
        refused = [x for x in (refusal(v) for v in invocations) if x is not None]
        engine = row.get("engine_verdict")
        plan_rejections = []
        command_case_diagnostics = []
        commands = []
        case_codes = ["token_invalid","body_type","unknown_field","missing_field","schema","argv_shape","argv_literal","exit_code","timeout_ms","exact_output_type","output_conflict","contains_type","contains_item","python_module","unittest_target","python_entry","node_entry","compiled_entry","compile_timeout_ms","executable","compile_timeout_kind","fixture_paths_type","fixture_path","stdin_text","fixture_inputs_type","fixture_name","fixture_value_type","fixture_size","fixture_unused","fixture_placeholder","case_json_or_validation"]
        def safe_case_code(value):
            if value is None or value == "":
                return None
            return value if isinstance(value,str) and value in case_codes else "other"
        def action_evidence(action):
            kind = action.get("kind")
            result = {"kind":controlled(kind,{"ask","revise","revise:auto","step","repair:deterministic"}),
                      "verdict":controlled(action.get("verdict"),engine_codes),
                      "ok":flag(action.get("ok")), **diagnostic_fields(action)}
            if kind == "repair:deterministic":
                if not authorized:
                    raise ValueError("unapproved verifier repair intervention")
                diag = as_object(action.get("diagnostic"))
                calls = action.get("provider_calls")
                result["repair_receipt"] = {
                    "provider_calls":calls if type(calls) is int and calls in (0,1) else None,
                    "attempts":1 if type(diag.get("attempts")) is int and diag["attempts"] == 1 else None,
                    "limit":1 if type(diag.get("limit")) is int and diag["limit"] == 1 else None,
                    "unknown":flag(diag.get("unknown"))}
                if "scope_kind" in diag:
                    result["repair_receipt"]["scope_kind"] = controlled(diag["scope_kind"],{"direct","dependency_cone"})
                if "target_count" in diag:
                    value = diag["target_count"]
                    result["repair_receipt"]["target_count"] = value if type(value) is int and 1 <= value <= 4 else None
            return result
        for command in records(row.get("commands")):
            commands.append({
                "kind":controlled(command.get("kind"),{"run","ask_plan","revise_plan","pause_after_step","resume"}),
                "verdict":controlled(command.get("verdict"),engine_codes),
                "plan_version":count(command.get("plan_version")),
                "ok":flag(command.get("ok")),
                **diagnostic_fields(command),
                "interventions":[action_evidence(action)
                    for action in records(command.get("interventions"))]})
            admission = command.get("verifier_repair_admission")
            if authorized and isinstance(admission,dict) and admission.get("schema") == "nimfactory.verifier-repair-admission/0.1":
                if (admission.get("status") == "refused_before_claim" and admission.get("claimed") is False
                        and type(admission.get("provider_calls")) is int and admission["provider_calls"] == 0):
                    commands[-1]["verifier_repair_admission"] = {
                        "status":"refused_before_claim", "claimed":False, "provider_calls":0,
                        "reason":controlled(admission.get("reason"),{
                            "request_ineligible","lease_busy","project_missing","objective_ineligible",
                            "project_hold","plan_changed","prior_claim","step_lease_busy",
                            "multiple_blocked_verifiers","blocked_verifier_missing","source_changed",
                            "budget_blocked","evidence_refused","recheck_refused","scope_unsupported_command",
                            "scope_graph_invalid","scope_entry_unowned","scope_size_limit",
                            "scope_context_limit","scope_context_unavailable","state_changed","action_ceiling"})}
            recovery = command.get("native_recovery")
            if isinstance(recovery,dict):
                commands[-1]["native_recovery"] = {
                    "code":controlled(recovery.get("code"),broker_codes | {
                        "empty_response","provider_error","structured_output_invalid","output_truncated",
                        "ledger_settlement_failed","provider_unknown","effect_outcome_unknown",
                        "candidate_prepare_failed","candidate_base_failed","candidate_capture_mismatch",
                        "candidate_persist_failed","candidate_identity_conflict","candidate_identity_unknown",
                        "candidate_reconciliation_required","tool_bind_failed","scope_violation",
                        "lease_conflict","stale_plan_version","effect_guard_unavailable","profile_timeout"}),
                    "action":controlled(recovery.get("action"),{"reconcile","pause","revise"}),
                    "reason":controlled(recovery.get("reason"),{"unresolved_effect","unresolved_effect_or_cost",
                        "empty_response_without_completion",
                        "authority_or_safety_refusal","provider_or_budget_unavailable",
                        "iteration_ceiling_without_proof","change_strategy"}),
                    "effect_status":controlled(recovery.get("effect_status"),{"absent","confirmed","indeterminate"}),
                    "broker_sends":count(recovery.get("broker_sends"))}
            for diagnostic in records(command.get("command_case_diagnostics")):
                entry = {"initial":safe_case_code(diagnostic.get("initial")),
                         "last_observed":safe_case_code(diagnostic.get("last_observed"))}
                field_labels = ["kind","type","name","id","description","check_id","mandatory","args","command","cmd","expect","expected","expected_output","expected_stdout","expected_stderr","expected_exit_code","stdin","stdin_json","input","stdout","stderr","timeout","timeout_seconds","cwd","working_dir","env","assertions","exit_code_not","exit_code_nonzero","nonzero_exit","expected_files","output","check_type","test","case","label","title","reason","exit_status","other"]
                for key in ("initial_field","last_observed_field"):
                    if key in diagnostic:
                        value = diagnostic[key]
                        entry[key] = value if isinstance(value,str) and value in field_labels else "other"
                local = diagnostic.get("localized_repair")
                if isinstance(local,dict):
                    status = local.get("status")
                    reason = local.get("reason")
                    entry["localized_repair"] = {
                        "status":status if status in ("requested","provider_not_observed",
                                                        "refused","reconstructed") else "other",
                        "reason":reason if reason in ("no_targets","patch_shape","patch_aliases",
                                                       "patch_changed_known_field","patch_json","patch_invalid_case",
                                                       "patch_catalogue_invalid") else None,
                        "target_count":count(local.get("target_count"))}
                    if "bound_count" in local:
                        entry["localized_repair"]["bound_count"] = count(local["bound_count"])
                command_case_diagnostics.append(entry)
            for code in as_array(command.get("plan_rejections")):
                plan_rejections.append(code if isinstance(code,str) and code in allowed_rejections
                                       else "other")
        unresolved = unresolved_invocation(row)
        cases.append({"job":i+1,"plan_rejections":plan_rejections,
                      "command_case_diagnostics":command_case_diagnostics,
                      "engine_verdict":controlled(engine,engine_codes),
                      "failure_reason":failure_reason(row),
                      "case_exception":exception_evidence(row.get("case_exception")),
                      "budget_before":budget_evidence(row.get("budget_before")),
                      "budget_after":budget_evidence(row.get("budget_after")),
                      "budget_has_unresolved_reservations":flag(row.get("budget_has_unresolved_reservations")),
                      "trace_complete":flag(trace.get("complete")),
                      "trace_issue":trace_issue(trace),
                      "unresolved_invocation":unresolved,
                      "transport":transport_proof(trace,unresolved),
                      "verification_scope":controlled(row.get("verification_scope"),
                          {"none","delivered_destination","accepted_immutable_tree"}),
                      "oracle_status":controlled(row.get("oracle_status"),
                          {"executed","failed","deferred","not_executed"}),
                      "oracle_outcome":controlled(as_object(row.get("oracle")).get("outcome"),{"pass","fail"}),
                      "persisted_progress":progress_evidence(row.get("persisted_progress")),
                      "commands":commands,
                      "presend_refusals":refused, "phase":row.get("phase") if row.get("phase") in ("prequal","main") else None,
                      "status":row.get("status") if row.get("status") in statuses else "unknown",
                      "qualified":row.get("qualified") is True,
                      "destination_delivered":row.get("destination_delivered") is True,
                      "owner_work_preserved":flag(row.get("owner_work_preserved")),
                      "metrics":{k:count(m.get(k)) for k in metrics}})
        if authorized:
            cases[-1]["verifier_repair_authorized"] = True
        if preflight_required:
            cases[-1]["pre_delivery_oracle_required"] = True
            receipt = as_object(row.get("pre_delivery_oracle"))
            if receipt.get("schema") == "nimfactory.delivery-preflight/0.1":
                checked = as_object(receipt.get("check_result"))
                cases[-1]["pre_delivery_oracle"] = {
                    "status":controlled(receipt.get("status"),{"passed","refused","integrity_refused"}),
                    "reason":controlled(receipt.get("reason"),{"oracle_pass","oracle_refused",
                        "candidate_identity","destination_changed","tree_changed","proof_invalid",
                        "preflight_exception","receipt_invalid","duplicate_preflight"}),
                    "ok":flag(receipt.get("ok")),
                    "check_status":controlled(checked.get("status"),{"executed","failed","deferred","not_executed"}),
                    "check_outcome":controlled(checked.get("outcome"),{"pass","fail"})}
            else:
                cases[-1]["pre_delivery_oracle"] = None
        if transactional_required:
            cases[-1]["transactional_delivery_oracle_required"] = True
            receipt = as_object(row.get("transactional_delivery_oracle"))
            cases[-1]["transactional_delivery_phase"] = controlled(row.get("transactional_delivery_phase"),
                {"intent","delta_ready","applying","verifying","verified","staging","commit_ready",
                 "git_committed","completed","compensated","reconciled_commit","reconciled_preimage","reconciled_delta"})
            cases[-1]["transactional_delivery_uncertain"] = flag(row.get("transactional_delivery_uncertain"))
            if receipt.get("schema") == "nimfactory.delivery-commit-oracle/0.1":
                checked = as_object(receipt.get("check_result"))
                cases[-1]["transactional_delivery_oracle"] = {
                    "status":controlled(receipt.get("status"),{"passed","refused","integrity_refused"}),
                    "reason":controlled(receipt.get("reason"),{"oracle_pass","oracle_refused",
                        "destination_identity","destination_changed","proof_invalid",
                        "transactional_oracle_exception","receipt_invalid","duplicate_commit_oracle"}),
                    "ok":flag(receipt.get("ok")),
                    "check_status":controlled(checked.get("status"),{"executed","failed","deferred","not_executed"}),
                    "check_outcome":controlled(checked.get("outcome"),{"pass","fail"})}
            else:
                cases[-1]["transactional_delivery_oracle"] = None
        if "schedule_position" in row:
            position = row["schedule_position"]
            if type(position) is not int or not 1 <= position <= len(state["cases"]):
                raise ValueError("invalid native schedule position")
            cases[-1]["schedule_position"] = position
        if grouped:
            job = jobs[i]
            series = job.get("series")
            mode = job.get("coder_mode")
            if (type(series) is not int or not 1<=series<=256 or mode not in ("tooled","json_patch","adaptive")
                    or type(row.get("series")) is not int or row["series"]!=series
                    or row.get("coder_mode")!=mode):
                raise ValueError("isolated series identity mismatch")
            cases[-1].update(series=series,coder_mode=mode,
                series_stopped=controlled(row.get("series_stopped"),{"series_interrupted","series_budget_exhausted"}),
                series_budget_before=budget_evidence(row.get("series_budget_before")),
                series_budget_after=budget_evidence(row.get("series_budget_after")))
            if job.get("isolate_targets") is True:
                if state.get("isolate_targets") is not True:
                    raise ValueError("native target isolation policy mismatch")
                cases[-1]["series_stop_scope"] = controlled(row.get("series_stop_scope"),
                                                            {"effective_target","series"})
        if paired:
            job = jobs[i]
            if (job["arm"] not in ("A", "B") or type(job["repeat"]) is not int or
                    job["repeat"] not in (1, 2, 3, 4) or
                    job["target_id"] != job["arm"].lower() + str(job["repeat"]) or
                    any(job[k] != row.get(k) for k in ("target_id", "scenario_id", "phase"))):
                raise ValueError("comparison job identity mismatch")
            cases[-1].update(arm=job["arm"], repeat=job["repeat"])
            if "track" in job:
                track = job["track"]
                if track not in ("end_to_end","recovery") or row.get("track") != track:
                    raise ValueError("comparison track mismatch")
                cases[-1]["track"] = track
                if track == "recovery":
                    if job.get("challenge") not in ("local","revision"):
                        raise ValueError("unrecognized recovery challenge")
                    cases[-1].update(challenge=job["challenge"],
                        observed_challenge=controlled(row.get("observed_challenge"),{"local","revision"}))
    positions = [case["schedule_position"] for case in cases if "schedule_position" in case]
    if positions and sorted(positions) != list(range(1,len(cases)+1)):
        raise ValueError("incomplete or duplicate native schedule position")
    scopes = records(as_object(state.get("budget")).get("scopes"))
    scope = next((x for x in scopes if x.get("scope")=="default"),{})
    return {"schema":"nimfactory.omnitest-proof/1", "source_sha":plan["source_sha"],
            "binary_sha256":plan["binary_sha256"],"native_fingerprint":plan["native_fingerprint"],
            "status":state.get("status") if state.get("status") in statuses else "unknown",
            "ok":state.get("ok") is True, "cases":cases,
            "budget":budget_evidence(scope),
            "invoice_claim":False}

def live(kit, output, args, sha, env):
    with preflight("authorization", "authorization", "approved_artifacts"):
        plan = kit.verify_plan(output,args.authorize_plan,sha,options(args),
                               kit.budget_micros(args.budget_usd) if args.budget_usd else None)
        if plan["sealed_scopes"] != [KIT,"frozen"]:
            raise ValueError("missing sealed artifacts")
    binary = output/"frozen"/"nimfactory"
    with preflight("evidence", "evidence", "native_journal"):
        state = inspect(kit,output,binary,plan,env)
    if state.get("admitted") is not True:
        raise PreflightRefusal("availability_unverified", "availability", "native_admission")
    if state.get("status") == "unknown":
        proof = projection(state,plan)
        kit.public_json("nimfactory-summary.json",proof)
        return 1, "interrupted"
    with preflight("configuration", "configuration", "capacity_grant"):
        fds = kit.capacity_fds(1)
    with preflight("availability", "availability", "provider_registry"):
        definition = provider_definition(kit,output,binary,env,args.provider)
    command = [binary,"campaign","run","--input",output/"frozen"/"manifest.json",
               "--out",output/"native","--authorize-candidate",sha]
    live_env = child_environment(network=args.local_only=="no")
    if args.local_only == "no":
        with preflight("credential_configuration", "credentials", "credential_binding"):
            live_env.update(credential_values(
                kit, args.key_file, os.environ.get("OMNITEST_RECIPE_SECRET_SECTION"),
                definition))
        command.append("--allow-paid")
    lease = kit.resource_lease(args.inference_pool,args.inference_wait_seconds) if args.inference_pool else nullcontext(None)
    # The native controller is serial. Reserve one resource for the whole
    # run, conservatively, and inherit the actual lease/capacity descriptors.
    # After this boundary, failures are never classified as pre-send refusals.
    dispatched = False
    try:
        with lease as lease_fd:
            inherited = fds + ((lease_fd,) if lease_fd is not None else ())
            dispatched = True
            code, _ = checked_json(kit,output,"run",command,live_env,inherited,timeout=3300)
        state = inspect(kit,output,binary,plan,env)
        proof = projection(state,plan)
        kit.write_json(output/"result.json",proof)
        kit.public_json("nimfactory-summary.json",proof)
        spec = kit.read_json(output/"frozen"/"manifest.json")
        by_id = {c["id"]:c for c in spec["scenarios"]}
        qualified = all(c.get("qualified") is True and
                        (not by_id[c["scenario_id"]].get("verify_delivery") or
                         c.get("destination_delivered") is True) for c in state["cases"])
        if code == 0 and state.get("status") == "completed" and state.get("ok") is True and qualified:
            return 0,"execution"
        return 1,"interrupted" if state.get("status") == "unknown" else "execution_unqualified"
    except Exception:
        if not dispatched:
            raise PreflightRefusal("inference_pool_unavailable", "inference_resource", "resource_lease") from None
        # Keep all native journal and private logs. No new run or auto retry.
        return 1,"interrupted"

def main():
    parser = argparse.ArgumentParser()
    phase = parser.add_mutually_exclusive_group(required=True)
    phase.add_argument("--prepare",action="store_true")
    phase.add_argument("--live",action="store_true")
    parser.add_argument("--output",required=True)
    parser.add_argument("--authorize-plan")
    parser.add_argument("--key-file")
    parser.add_argument("--budget-usd")
    parser.add_argument("--provider",required=True)
    parser.add_argument("--model",required=True)
    parser.add_argument("--compare-model",default="",
                        help="Second model on the same endpoint, two repetitions in ABBA order")
    parser.add_argument("--comparison-rounds",type=int,choices=(2,4),default=2)
    parser.add_argument("--series-budgets",default="",
                        help="Scenario:microusd:sends allocations, comma-separated in manifest order")
    parser.add_argument("--transactional-delivery-oracle",choices=("yes","no"),default="no",
                        help="Also run the independent oracle on destination before committing the managed delta")
    parser.add_argument("--pre-delivery-oracle",choices=("yes","no"),default="no",
                        help="Run the independent oracle on a private candidate copy before delivery")
    parser.add_argument("--verifier-repair",choices=("yes","no"),default="no",
                        help="Authorize one bounded verifier repair in ordinary delivery scenarios")
    parser.add_argument("--isolate-targets",choices=("yes","no"),default="no",
                        help="Opt in to strict same-series isolation by canonical transport target")
    parser.add_argument("--patch-pair",default="",
                        help="Duplicate a tooled main and its gate under json_patch with isolated budgets")
    parser.add_argument("--adaptive-pair",default="",
                        help="Duplicate a tooled main and its gate under adaptive with isolated budgets")
    parser.add_argument("--scenario-rounds",default="",
                        help="Comma-separated main scenario IDs, each run across all targets before the next")
    parser.add_argument("--recovery-pack",default="",help="Independent gated pack of supplied failures")
    parser.add_argument("--extra-pack",default="",help="Additional main scenarios under the existing end-to-end gate")
    parser.add_argument("--base-url",default="")
    parser.add_argument("--pack",default="tests/fixtures/campaigns/omnitest")
    parser.add_argument("--catalog",default="")
    parser.add_argument("--metadata-refresh",choices=("yes","no"),default="no")
    parser.add_argument("--local-only",choices=("yes","no"),default="no")
    parser.add_argument("--plan-format-repair",choices=("yes","no"),default="no")
    parser.add_argument("--max-sends",type=int,default=24)
    parser.add_argument("--max-output-tokens",type=int,default=8192)
    parser.add_argument("--context-window",type=int,default=32768)
    parser.add_argument("--timeout-ms",type=int,default=120000)
    parser.add_argument("--inference-pool",default="")
    parser.add_argument("--inference-wait-seconds",type=int,default=60)
    args = parser.parse_args()
    kit = None
    try:
        with preflight("configuration", "configuration", "arguments"):
            validate_args(args)
            output = Path(args.output).resolve(strict=True)
            if output.is_relative_to(REPO):
                raise ValueError("private output must be outside source checkout")
        with preflight("plan", "plan", "frozen_kit"):
            kit = bootstrap(output,args.authorize_plan if args.live else None)
        with preflight("source", "source", "source_checkout"):
            sha = kit.git_source(REPO)
        env = child_environment()
        if args.prepare:
            with preflight("preparation", "preparation", "native_prepare"):
                prepare(kit,output,args,sha,env)
            return 0
        code, diagnostic = live(kit,output,args,sha,env)
        if code:
            kit.diagnostic(diagnostic,"execution")
        return code
    except PreflightRefusal as exc:
        emit_preflight_refusal(exc, kit if args.live else None)
        return 2
    except Exception:
        # Unexpected exceptions are not a proven pre-send refusal.
        print("OMNITEST_DIAGNOSTIC_V2=" + json.dumps({"code":"internal","phase":"internal"}))
        print("OMNITEST_DIAGNOSTIC_V1=internal")
        return 1

if __name__ == "__main__":
    sys.exit(main())
