"""Bind a previously built candidate to a private three-family evaluation.

Only calls 'campaign version' and 'campaign prepare'. The native CLI remains the
sole runner, admission authority, source of verdicts and budget owner.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys

REPO = Path(__file__).resolve().parents[1]
GATE = REPO / "tests/fixtures/campaigns/hello_oracle.py"


def scenario(name, objective, oracle):
    return {
        "id": name, "phase": "prequal" if name == "gate" else "main",
        "objective": objective, "verify_delivery": True, "coder_mode": "json_patch",
        "max_steps": 8, "max_agent_iterations": 8,
        "oracle": {
            "schema": "nimfactory.check-spec/0.2", "check_id": "external-" + name,
            "kind": "oracle", "oracle_ref": str(oracle.resolve(strict=True)), "mandatory": True,
            "expect": {"exit_code": 0, "stdout_contains": [
                "PASS campaign hello oracle" if name == "gate" else "PASS independent " + name]},
            "timeout_ms": 60000,
        },
    }


def manifest(args, version):
    if (version.get("build_clean") is not True or version.get("inference_calls") != 0
            or version.get("candidate_sha") != args.candidate):
        raise ValueError("the clean candidate and the authorized revision must agree")
    pack = args.instances.resolve(strict=True)
    if pack.is_relative_to(REPO) or args.out.resolve().is_relative_to(pack):
        raise ValueError("keep private instances outside the checkout and separate from output")
    if any(entry.is_symlink() for entry in pack.iterdir()):
        raise ValueError("private inputs cannot redirect to another directory")
    local = args.provider == "llamacpp"
    if local and (args.catalog or args.ceiling_microusd):
        raise ValueError("the local protocol requires a zero provider ceiling and no catalogue")
    if not local and (not args.catalog or args.ceiling_microusd <= 0):
        raise ValueError("Ollama Cloud requires an explicit verified catalogue and a micro-USD ceiling")
    target = {"id": args.provider, "provider": args.provider, "model": args.model,
              "local_only": local, "generation": {"temperature": 0, "max_retries": 0}}
    if local:
        target["base_url"] = "http://127.0.0.1:" + str(args.port) + "/v1"
        target["generation"].update(timeout_ms=120000, max_output_tokens=1024)
    brief = ("Créer hello.py qui affiche exactement bonjour suivi de LF. "
             "Vérifier par exécution que le programme termine avec le code 0 et que sa sortie "
             "standard est exactement bonjour suivi d’un saut de ligne.")
    cases = [scenario("gate", brief, GATE)]
    for name in ("A", "B", "C"):
        task = (pack / (name + ".txt")).read_text(encoding="utf-8").strip()
        case = scenario(name, task, pack / (name + ".py"))
        if name == "B":
            case.update(seed_dir=str(pack / "B.seed"), local_edits_dir=str(pack / "B.local"))
            tracked = {p.relative_to(pack / "B.seed"): p for p in (pack / "B.seed").rglob("*")
                       if p.is_file() and not p.is_symlink() and ".git" not in p.parts}
            edits = {p.relative_to(pack / "B.local"): p for p in (pack / "B.local").rglob("*")
                     if p.is_file() and not p.is_symlink() and ".git" not in p.parts}
            if (not edits.keys() - tracked.keys() or not any(
                    edits[p].read_bytes() != tracked[p].read_bytes() for p in edits.keys() & tracked.keys())):
                raise ValueError("B requires both an untracked file and a modified tracked file")
        if name == "C":
            amendment = (pack / "C.amendment.txt").read_text(encoding="utf-8").strip()
            if not amendment or amendment in task:
                raise ValueError("C requires a distinct amendment after the first plan")
            case["amendment"] = amendment
        cases.append(case)
    return {
        "schema": "nimfactory.campaign/0.1", "id": "lot4-generalist", "mode": "strict",
        "candidate_sha": args.candidate, "targets": [target], "scenarios": cases,
        "catalog_path": str(args.catalog.resolve(strict=True)) if args.catalog else "",
        "budget": {"max_sends": 48, "ceiling_microusd": str(args.ceiling_microusd)},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--binary", type=Path, required=True)
    parser.add_argument("--candidate", required=True, help="frozen Git SHA, 40 lowercase hex digits")
    parser.add_argument("--instances", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--provider", choices=("llamacpp", "ollama-cloud"), required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--port", type=int, default=8080, help="loopback llama.cpp port")
    parser.add_argument("--catalog", type=Path)
    parser.add_argument("--ceiling-microusd", type=int, default=0)
    args = parser.parse_args()
    cli = [str(args.binary.resolve(strict=True)), "campaign"]
    version = json.loads(subprocess.check_output([*cli, "version"], timeout=30))
    spec = manifest(args, version)
    args.out.mkdir(mode=0o700, exist_ok=False)
    path = args.out / "manifest.json"
    with path.open("x", encoding="utf-8") as file:
        json.dump(spec, file, ensure_ascii=False, indent=2)
    result = subprocess.run([*cli, "prepare", "--input", path, "--out", args.out / "run"],
                            stdout=subprocess.PIPE, timeout=120)
    report = json.loads(result.stdout)
    if report.get("inference_calls_this_command") != 0:
        raise ValueError(report.get("error", "missing zero-call preparation receipt"))
    print(json.dumps({key: report.get(key) for key in (
        "candidate_sha", "source_tree", "binary_sha256", "fingerprint", "admitted",
        "admission_blockers", "root", "inference_calls_this_command")}, indent=2))
    return result.returncode


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
