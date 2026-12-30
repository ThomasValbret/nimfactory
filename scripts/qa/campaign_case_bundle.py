#!/usr/bin/env python3
"""Private diagnostic snapshots of existing native campaigns; never run/retry a case.

Linux/POSIX only. The existing native `campaign inspect` command reads RunStore.
The original approved plan pins the inspector, source and campaign identity.
No database reader, model transport, verdict logic or budget settlement lives here.
"""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile

SCHEMA = "nimfactory.case-bundle/1"
RECEIPT_SCHEMA = "nimfactory.case-bundle-receipt/1"
MAX_FILE_BYTES = 16 * 1024 * 1024
MAX_TOTAL_BYTES = 128 * 1024 * 1024
MAX_FILES = 8192
MAX_REPORT_BYTES = 32 * 1024 * 1024
MAX_BINARY_BYTES = 256 * 1024 * 1024
MAX_DEPTH = 64
COMMANDS = ("run", "ask_plan", "revise_plan", "pause_after_step", "resume")


class Refusal(ValueError):
    """Fixed codes only: raw paths, exceptions and process output stay private."""
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def require(condition, code):
    if not condition:
        raise Refusal(code)


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"),
                      ensure_ascii=True, allow_nan=False).encode("utf-8")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def strict_json(raw):
    def pairs(items):
        result = {}
        for key, value in items:
            require(key not in result, "invalid_json")
            result[key] = value
        return result
    def constant(_):
        raise Refusal("invalid_json")
    try:
        return json.loads(raw, object_pairs_hook=pairs, parse_constant=constant)
    except (ValueError, UnicodeError, RecursionError):
        raise Refusal("invalid_json") from None


def hex_value(value, length):
    return isinstance(value, str) and re.fullmatch("[0-9a-f]{" + str(length) + "}", value) is not None


def parts(relative):
    require(isinstance(relative, str) and relative and "\\" not in relative and
            "\x00" not in relative, "unsafe_path")
    segments = relative.split("/")
    require(len(segments) <= MAX_DEPTH and all(p not in ("", ".", "..") for p in segments), "unsafe_path")
    return segments


def absolute(path):
    path = Path(path).absolute()
    require(".." not in path.parts, "unsafe_path")
    return path


def stamp(info):
    return (info.st_dev, info.st_ino, info.st_mode, info.st_nlink, info.st_size,
            info.st_mtime_ns, info.st_ctime_ns)


class Directory:
    """Anchor every read to descriptors; never follow a symlink ancestor."""
    def __init__(self, path):
        self.path = absolute(path)
        require(os.name == "posix" and sys.platform.startswith("linux") and
                hasattr(os, "O_NOFOLLOW"), "unsupported_platform")
        fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
        try:
            for component in self.path.parts[1:]:
                nxt = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW |
                              os.O_CLOEXEC, dir_fd=fd)
                os.close(fd)
                fd = nxt
            self.fd = fd
        except OSError:
            os.close(fd)
            raise Refusal("unsafe_path") from None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        os.close(self.fd)

    @contextmanager
    def parent(self, relative):
        segments = parts(relative)
        fd = os.dup(self.fd)
        try:
            for component in segments[:-1]:
                nxt = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW |
                              os.O_CLOEXEC, dir_fd=fd)
                os.close(fd)
                fd = nxt
            yield fd, segments[-1]
        except FileNotFoundError:
            raise
        except OSError:
            raise Refusal("unsafe_path") from None
        finally:
            os.close(fd)

    def write_new(self, relative, raw):
        """Write inside a newly created private directory, anchored to its descriptor."""
        segments = parts(relative)
        fd = os.dup(self.fd)
        try:
            for name in segments[:-1]:
                try:
                    os.mkdir(name, mode=0o700, dir_fd=fd)
                except FileExistsError:
                    pass
                nxt = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW |
                              os.O_CLOEXEC, dir_fd=fd)
                os.close(fd)
                fd = nxt
            target = os.open(segments[-1], os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                             os.O_NOFOLLOW | os.O_CLOEXEC, 0o600, dir_fd=fd)
            with os.fdopen(target, "wb") as stream:
                stream.write(raw)
        finally:
            os.close(fd)

    def open_file(self, relative):
        with self.parent(relative) as (parent, name):
            try:
                fd = os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW |
                             os.O_CLOEXEC, dir_fd=parent)
            except FileNotFoundError:
                raise
            except OSError:
                raise Refusal("unsafe_file") from None
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            os.close(fd)
            raise Refusal("unsafe_file")
        return fd

    def read(self, relative, limit=None):
        if limit is None:
            limit = MAX_FILE_BYTES
        fd = self.open_file(relative)
        with os.fdopen(fd, "rb") as stream:
            before = os.fstat(stream.fileno())
            require(before.st_size <= limit, "size_limit")
            raw = stream.read(limit + 1)
            require(len(raw) <= limit, "size_limit")
            require(stamp(before) == stamp(os.fstat(stream.fileno())), "evidence_changed")
        return raw, bool(before.st_mode & stat.S_IXUSR)

    def files(self, relative, skip_git=True):
        """Return a bounded inventory, refusing special entries, even empty symlinks."""
        names = []
        visited = 0
        with self.parent(relative) as (parent, name):
            try:
                fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW |
                             os.O_CLOEXEC, dir_fd=parent)
            except FileNotFoundError:
                raise
            except OSError:
                raise Refusal("unsafe_path") from None
        def visit(current, prefix, depth):
            nonlocal visited
            require(depth <= MAX_DEPTH, "size_limit")
            entries = []
            with os.scandir(current) as listing:
                for entry in listing:
                    require(len(entries) < MAX_FILES, "size_limit")
                    entries.append(entry.name)
            for name in sorted(entries):
                if skip_git and name == ".git":
                    continue
                parts(name)
                visited += 1
                require(visited <= MAX_FILES, "size_limit")
                info = os.stat(name, dir_fd=current, follow_symlinks=False)
                rel = prefix + name
                if stat.S_ISDIR(info.st_mode):
                    child = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW |
                                    os.O_CLOEXEC, dir_fd=current)
                    try:
                        visit(child, rel + "/", depth + 1)
                    finally:
                        os.close(child)
                else:
                    require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "unsafe_file")
                    names.append(rel)
        try:
            visit(fd, "", 0)
        finally:
            os.close(fd)
        return names


def binary_fd(directory, expected):
    fd = directory.open_file("frozen/nimfactory")
    try:
        before = os.fstat(fd)
        require(before.st_size <= MAX_BINARY_BYTES, "size_limit")
        digest = hashlib.sha256()
        size = 0
        while True:
            chunk = os.read(fd, 1024 * 1024)
            if not chunk:
                break
            size += len(chunk)
            require(size <= MAX_BINARY_BYTES, "size_limit")
            digest.update(chunk)
        require(stamp(before) == stamp(os.fstat(fd)), "evidence_changed")
        require(digest.hexdigest() == expected, "binary_mismatch")
        os.lseek(fd, 0, os.SEEK_SET)
        return fd
    except BaseException:
        os.close(fd)
        raise


def inspect_native(fd, native, private_home):
    """Only process boundary: the pinned executable's existing read-only command."""
    import resource
    def limits():
        resource.setrlimit(resource.RLIMIT_FSIZE, (MAX_REPORT_BYTES, MAX_REPORT_BYTES))
    env = {"PATH": os.defpath, "HOME": str(private_home), "LANG": "C.UTF-8",
           "NIMFACTORY_ALLOW_NETWORK": "0", "NIMFACTORY_DISABLE_KEYS_FILE": "1",
           "GIT_TERMINAL_PROMPT": "0", "PYTHONDONTWRITEBYTECODE": "1"}
    # Use the verified open descriptor, not a second lookup of the executable.
    with tempfile.TemporaryFile(dir=private_home) as output:
        try:
            proc = subprocess.run(["/proc/self/fd/" + str(fd), "campaign", "inspect", "--out", str(native)],
                                  stdin=subprocess.DEVNULL, stdout=output, stderr=subprocess.DEVNULL,
                                  env=env, cwd=private_home, pass_fds=(fd,), timeout=30,
                                  check=False, preexec_fn=limits)
        except (OSError, subprocess.TimeoutExpired):
            raise Refusal("inspection_failed") from None
        require(proc.returncode == 0, "inspection_failed")
        output.seek(0)
        raw = output.read(MAX_REPORT_BYTES + 1)
        require(len(raw) <= MAX_REPORT_BYTES, "size_limit")
    return strict_json(raw)


def validated_state(envelope, plan, native):
    require(isinstance(envelope, dict) and envelope.get("schema") == "nimfactory.campaign-state/0.1" and
            type(envelope.get("revision")) is int and envelope["revision"] >= 0 and
            envelope.get("root") == str(native), "native_identity")
    identity, state = envelope.get("identity"), envelope.get("state")
    require(isinstance(identity, dict) and isinstance(state, dict) and
            state.get("schema") == "nimfactory.campaign-report/0.1" and
            state.get("root") == str(native), "native_identity")
    for native_key, plan_key in (("candidate_sha", "source_sha"), ("fingerprint", "native_fingerprint"),
                                 ("binary_sha256", "binary_sha256")):
        require(identity.get(native_key) == plan[plan_key] and state.get(native_key) == plan[plan_key],
                "native_identity")
    require(isinstance(state.get("cases"), list) and len(state["cases"]) == len(plan["jobs"]), "native_identity")
    return state


def inside(path, root):
    require(isinstance(path, str) and Path(path).is_absolute(), "path_escape")
    value = absolute(path)
    require(value != root and value.is_relative_to(root), "path_escape")
    return value.relative_to(root).as_posix()


class Collector:
    def __init__(self, source):
        self.source = source
        self.data = {}
        self.entries = {}
        self.reads = {}
        self.trees = {}
        self.total = 0

    def add(self, target, raw, executable=False, source=None, binding="captured_now"):
        parts(target)
        require(target not in self.data, "duplicate_file")
        self.total += len(raw)
        require(len(self.data) < MAX_FILES and self.total <= MAX_TOTAL_BYTES, "size_limit")
        self.data[target] = raw
        self.entries[target] = {"path": target, "bytes": len(raw), "sha256": sha(raw),
                                "source_executable": executable, "binding": binding}
        if source is not None:
            self.reads[source] = (sha(raw), executable)

    def file(self, source, target, missing, binding="captured_now"):
        try:
            raw, executable = self.source.read(source)
        except FileNotFoundError:
            missing.append(target)
            return None
        self.add(target, raw, executable, source, binding)
        return {"bytes": len(raw), "sha256": sha(raw), "executable": executable}

    def tree(self, source, target, missing, expected=None):
        try:
            names = self.source.files(source)
        except FileNotFoundError:
            missing.append(target)
            return
        self.trees[source] = names
        actual = []
        for name in names:
            item = self.file(source + "/" + name, target + "/" + name, missing,
                             "native_inventory" if expected is not None else "captured_now")
            if item is not None:
                actual.append({"path": name, **item})
        if expected is not None:
            require(isinstance(expected, list), "invalid_inventory")
            by_name = {}
            for item in expected:
                require(isinstance(item, dict) and set(item) == {"path", "bytes", "sha256", "executable"},
                        "invalid_inventory")
                parts(item["path"])
                require(item["path"] not in by_name and type(item["bytes"]) is int and item["bytes"] >= 0 and
                        hex_value(item["sha256"], 64) and type(item["executable"]) is bool, "invalid_inventory")
                by_name[item["path"]] = item
            for item in actual:
                require(item["path"] in by_name and item == by_name[item["path"]], "evidence_changed")
            for name in by_name.keys() - set(names):
                missing.append(target + "/" + name)

    def unchanged(self):
        for source, expected in self.reads.items():
            try:
                raw, executable = self.source.read(source, MAX_REPORT_BYTES)
            except FileNotFoundError:
                raise Refusal("evidence_changed") from None
            require((sha(raw), executable) == expected, "evidence_changed")
        for source, names in self.trees.items():
            try:
                require(self.source.files(source) == names, "evidence_changed")
            except FileNotFoundError:
                raise Refusal("evidence_changed") from None


def collect_case(collector, envelope, row, job, number, include_traces):
    require(isinstance(row, dict) and isinstance(job, dict) and
            all(row.get(k) == job.get(k) and isinstance(row.get(k), str)
                for k in ("target_id", "scenario_id", "phase")), "case_identity")
    key = sha((row["target_id"] + "/" + row["scenario_id"]).encode())[:24]
    native = Path(envelope["root"])
    case = native / "cases" / key
    require(row.get("id") == key and row.get("case_root") == str(case), "case_identity")
    require(row.get("status") in ("failed", "unknown", "started", "qualified") and
            type(row.get("qualified")) is bool, "case_not_executed")
    source = "native/cases/" + key
    target = "cases/job-" + str(number).zfill(6)
    missing = []
    collector.add(target + "/case.json", canonical(row), binding="native_state")
    commands = row.get("commands", [])
    require(isinstance(commands, list), "case_identity")
    required_names = {"command.json", "project.json"}
    for command in commands:
        require(isinstance(command, dict) and command.get("kind") in COMMANDS, "case_identity")
        suffix = "" if command["kind"] == "run" else "-" + command["kind"]
        required_names.update(("command" + suffix + ".json", "project" + suffix + ".json"))
    for name in sorted(required_names):
        collector.file(source + "/" + name, target + "/" + name, missing)
    groups = (("cwd", row.get("destination_files") if row.get("destination_delivered") is True else None),
              ("artifacts", None), ("worktrees", None),
              ("oracle-observations", row.get("oracle_files")))
    for name, inventory in groups:
        collector.tree(source + "/" + name, target + "/" + name, missing, inventory)
    tree = row.get("accepted_tree")
    if tree:
        rel = inside(tree, case)
        collector.tree(source + "/" + rel, target + "/accepted-tree", missing, row.get("tree_files"))
    else:
        missing.append(target + "/accepted-tree:not_recorded")
    if include_traces:
        collector.tree(source + "/trace", target + "/trace", missing, row.get("trace_files"))
    scenario = row["scenario_id"]
    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}", scenario) is not None, "case_identity")
    inputs = envelope["identity"].get("inputs", {}).get("scenarios", {}).get(scenario)
    require(isinstance(inputs, dict), "native_identity")
    collector.tree("native/inputs/seed-" + scenario, target + "/inputs/seed", missing, inputs.get("seed_files"))
    if "local_edits" in inputs:
        require(isinstance(inputs["local_edits"], dict), "native_identity")
        collector.tree("native/inputs/edits-" + scenario, target + "/inputs/local-edits", missing,
                       inputs["local_edits"].get("files"))
    oracle = inputs.get("oracle")
    if isinstance(oracle, dict):
        require(isinstance(oracle.get("path"), str), "native_identity")
        ext = Path(oracle["path"]).suffix
        require(not ext or re.fullmatch(r"\.[A-Za-z0-9]{1,16}", ext), "unsafe_path")
        item = collector.file("native/inputs/oracle-" + scenario + ext, target + "/inputs/oracle" + ext,
                              missing, "native_inventory")
        if item is not None:
            require(item["sha256"] == oracle.get("sha256") and item["bytes"] == oracle.get("bytes"),
                    "evidence_changed")
    else:
        missing.append(target + "/inputs/oracle:not_recorded")
    return {"job": number, "recorded_status": row["status"], "recorded_qualified": row["qualified"],
            "missing": sorted(set(p.removeprefix(target + "/") for p in missing))}


def export_bundle(recipe_output, destination, approval, jobs, *, acknowledge_private_content=False,
                  include_provider_traces=False):
    require(acknowledge_private_content is True, "private_consent_required")
    require(type(include_provider_traces) is bool, "private_consent_required")
    root, out = absolute(recipe_output), absolute(destination)
    require(not out.is_relative_to(root) and not root.is_relative_to(out), "output_overlap")
    require(not out.exists() and not out.is_symlink(), "output_exists")
    with Directory(out.parent) as output_parent, Directory(root) as directory:
        raw, _ = directory.read("plan.json", 4 * 1024 * 1024)
        plan = strict_json(raw)
        require(hex_value(approval, 64) and isinstance(plan, dict) and sha(canonical(plan)) == approval, "plan_mismatch")
        require(hex_value(plan.get("source_sha"), 40) and hex_value(plan.get("binary_sha256"), 64) and
                hex_value(plan.get("native_fingerprint"), 64) and isinstance(plan.get("jobs"), list), "plan_mismatch")
        require(isinstance(jobs, list) and 0 < len(jobs) <= 256 and
                all(type(n) is int and 1 <= n <= len(plan["jobs"]) for n in jobs) and
                len(set(jobs)) == len(jobs), "invalid_jobs")
        try:
            journal = directory.open_file("native/state.sqlite")
            os.close(journal)
            lock = directory.open_file("native/campaign.lock")
        except FileNotFoundError:
            raise Refusal("journal_missing") from None
        import fcntl
        try:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise Refusal("campaign_busy") from None
            fd = binary_fd(directory, plan["binary_sha256"])
            try:
                with tempfile.TemporaryDirectory(prefix="nf-case-inspect-") as home:
                    envelope = inspect_native(fd, root / "native", Path(home))
                    state = validated_state(envelope, plan, root / "native")
                    collector = Collector(directory)
                    collector.add("approved-plan.json", raw, source="plan.json", binding="approved_plan")
                    # Export selected rows only, not the other cases' private invocations.
                    selected = {"schema": "nimfactory.selected-case-state/1",
                                "source_envelope_sha256": sha(canonical(envelope)),
                                "revision": envelope["revision"], "root": envelope["root"],
                                "recorded_campaign_status": state.get("status"),
                                "recorded_campaign_ok": state.get("ok"),
                                "budget_observation": state.get("budget"), "cases": []}
                    identity_manifest = envelope["identity"].get("manifest", {})
                    for number in sorted(jobs):
                        row = state["cases"][number - 1]
                        require(isinstance(row, dict), "case_identity")
                        scenario_id = row.get("scenario_id")
                        target_id = row.get("target_id")
                        selected["cases"].append({"job": number, "row": row,
                            "inputs": envelope["identity"].get("inputs", {}).get("scenarios", {}).get(scenario_id),
                            "scenario": next((x for x in identity_manifest.get("scenarios", [])
                                              if x.get("id") == scenario_id), None),
                            "target": next((x for x in identity_manifest.get("targets", [])
                                            if x.get("id") == target_id), None)})
                    collector.add("selected-state.json", canonical(selected), binding="native_state")
                    cases = [collect_case(collector, envelope, state["cases"][number - 1],
                                          plan["jobs"][number - 1], number, include_provider_traces)
                             for number in sorted(jobs)]
                    final = inspect_native(fd, root / "native", Path(home))
                    require(canonical(final) == canonical(envelope), "state_changed")
                    collector.unchanged()
                    # Reject an altered pinned executable, including in-place writes to its inode.
                    verify_fd = binary_fd(directory, plan["binary_sha256"])
                    os.close(verify_fd)
            finally:
                os.close(fd)
            manifest = {"schema": SCHEMA, "source_sha": plan["source_sha"],
                        "binary_sha256": plan["binary_sha256"], "native_fingerprint": plan["native_fingerprint"],
                        "approved_plan_sha256": approval, "native_revision": envelope["revision"],
                        "native_state_sha256": sha(canonical(envelope)),
                        "qualification_claim": False, "invoice_claim": False,
                        "provider_traces": "included" if include_provider_traces else "excluded",
                        "git_metadata": "excluded", "cases": cases,
                        "files": [collector.entries[k] for k in sorted(collector.entries)]}
            manifest_raw = canonical(manifest) + b"\n"
            # Exclusive destination creation and fd-relative writes prevent parent
            # substitution from redirecting private evidence into an unrelated tree.
            try:
                os.mkdir(out.name, mode=0o700, dir_fd=output_parent.fd)
            except FileExistsError:
                raise Refusal("output_exists") from None
            output_fd = os.open(out.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW |
                                os.O_CLOEXEC, dir_fd=output_parent.fd)
            sink = object.__new__(Directory)
            sink.fd, sink.path = output_fd, out
            try:
                for relative, content in collector.data.items():
                    sink.write_new(relative, content)
                sink.write_new("manifest.json", manifest_raw)
                verify_bundle(out, sha(manifest_raw))
            except BaseException:
                shutil.rmtree(out.name, dir_fd=output_parent.fd)
                raise
            finally:
                os.close(output_fd)
            return {"schema": RECEIPT_SCHEMA, "status": "partial" if any(c["missing"] for c in cases) else "collected",
                    "manifest_sha256": sha(manifest_raw), "source_sha": plan["source_sha"],
                    "binary_sha256": plan["binary_sha256"], "native_fingerprint": plan["native_fingerprint"],
                    "jobs": sorted(jobs), "files": len(collector.data), "bytes": collector.total,
                    "qualification_claim": False, "invoice_claim": False, "published": False}
        finally:
            os.close(lock)


def verify_bundle(root, expected_manifest_sha256):
    """Verify offline against a separately retained receipt; execute nothing."""
    require(hex_value(expected_manifest_sha256, 64), "manifest_mismatch")
    with Directory(root) as source:
        raw, _ = source.read("manifest.json", MAX_REPORT_BYTES)
        require(sha(raw) == expected_manifest_sha256, "manifest_mismatch")
        manifest = strict_json(raw)
        require(isinstance(manifest, dict) and manifest.get("schema") == SCHEMA and
                manifest.get("qualification_claim") is False and manifest.get("invoice_claim") is False and
                isinstance(manifest.get("files"), list), "manifest_mismatch")
        require(set(manifest) == {"schema", "source_sha", "binary_sha256", "native_fingerprint",
                                 "approved_plan_sha256", "native_revision", "native_state_sha256",
                                 "qualification_claim", "invoice_claim", "provider_traces", "git_metadata",
                                 "cases", "files"} and
                hex_value(manifest.get("source_sha"), 40) and
                all(hex_value(manifest.get(k), 64) for k in ("binary_sha256", "native_fingerprint",
                    "approved_plan_sha256", "native_state_sha256")) and
                type(manifest.get("native_revision")) is int and manifest["native_revision"] >= 0 and
                manifest.get("provider_traces") in ("included", "excluded") and
                manifest.get("git_metadata") == "excluded" and isinstance(manifest.get("cases"), list),
                "manifest_mismatch")
        seen_jobs = set()
        for case in manifest["cases"]:
            require(isinstance(case, dict) and set(case) == {"job", "recorded_status", "recorded_qualified", "missing"} and
                    type(case.get("job")) is int and case["job"] > 0 and case["job"] not in seen_jobs and
                    case.get("recorded_status") in ("failed", "unknown", "started", "qualified") and
                    type(case.get("recorded_qualified")) is bool and isinstance(case.get("missing"), list) and
                    all(isinstance(item, str) for item in case["missing"]), "manifest_mismatch")
            seen_jobs.add(case["job"])
        require(bool(seen_jobs), "manifest_mismatch")
        entries = manifest["files"]
        require(0 < len(entries) <= MAX_FILES, "size_limit")
        names, total = set(), 0
        for entry in entries:
            require(isinstance(entry, dict) and set(entry) == {"path", "bytes", "sha256", "source_executable", "binding"} and
                    isinstance(entry.get("path"), str) and type(entry.get("source_executable")) is bool and
                    entry.get("binding") in ("captured_now", "native_inventory", "native_state", "approved_plan"),
                    "manifest_mismatch")
            name = entry["path"]
            parts(name)
            require(name != "manifest.json" and name not in names, "manifest_mismatch")
            names.add(name)
            raw, _ = source.read(name, MAX_REPORT_BYTES)
            total += len(raw)
            require(total <= MAX_TOTAL_BYTES, "size_limit")
            require(type(entry.get("bytes")) is int and entry["bytes"] == len(raw) and
                    entry.get("sha256") == sha(raw), "manifest_mismatch")
        # Include dotfiles and .git here: an injected extra must never be ignored.
        with Directory(Path(root).parent) as parent:
            actual = set(parent.files(Path(root).name, skip_git=False))
        require(actual == names | {"manifest.json"}, "manifest_mismatch")
        return manifest


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    export = sub.add_parser("export")
    export.add_argument("--recipe-output", required=True)
    export.add_argument("--out", required=True)
    export.add_argument("--authorize-plan", required=True)
    export.add_argument("--jobs", required=True, help="1-based native case positions, not schedule positions")
    export.add_argument("--acknowledge-private-content", action="store_true")
    export.add_argument("--include-provider-traces", action="store_true")
    verify = sub.add_parser("verify")
    verify.add_argument("--bundle", required=True)
    verify.add_argument("--manifest-sha256", required=True)
    args = parser.parse_args(argv)
    try:
        if args.action == "export":
            require(re.fullmatch(r"[1-9][0-9]*(,[1-9][0-9]*)*", args.jobs) is not None, "invalid_jobs")
            receipt = export_bundle(args.recipe_output, args.out, args.authorize_plan,
                                    [int(n) for n in args.jobs.split(",")],
                                    acknowledge_private_content=args.acknowledge_private_content,
                                    include_provider_traces=args.include_provider_traces)
        else:
            verify_bundle(args.bundle, args.manifest_sha256)
            receipt = {"schema": RECEIPT_SCHEMA, "status": "integrity_verified",
                       "manifest_sha256": args.manifest_sha256, "qualification_claim": False}
        print(json.dumps(receipt, sort_keys=True))
        return 0
    except KeyboardInterrupt:
        return 130
    except Exception as error:
        # Never leak an unexpected parser/process traceback into a public log.
        print(json.dumps({"schema": RECEIPT_SCHEMA, "status": "refused",
                          "code": error.code if isinstance(error, Refusal) else "export_unavailable"}))
        return 2


if __name__ == "__main__":
    sys.exit(main())
