"""Compile-time Git identity must survive Nim's module-relative working dir."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

REPO = Path(__file__).resolve().parents[2]
IDENTITY = Path("src/nimfactory/application/campaign_build_identity.nim")
NIM = shutil.which("nim")
assert NIM, "Nim compiler required"
ENV = dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
           GIT_TERMINAL_PROMPT="0", GIT_AUTHOR_NAME="Offline fixture",
           GIT_AUTHOR_EMAIL="fixture@example.invalid",
           GIT_COMMITTER_NAME="Offline fixture", GIT_COMMITTER_EMAIL="fixture@example.invalid")


def command(root, *args):
    result = subprocess.run(args, cwd=root, env=ENV, check=True, capture_output=True,
                            text=True, timeout=30)
    return result.stdout.strip()


def compiled(root):
    raw = command(root, NIM, "c", "-r", "--hints:off", "--warnings:off",
                  "--noNimblePath", "--path:src", "--nimcache:build/cache",
                  "-o:build/probe", "tools/probe.nim")
    return json.loads(raw)


with tempfile.TemporaryDirectory(prefix="nf-campaign-source-identity-") as temporary:
    root = Path(temporary)
    (root / IDENTITY).parent.mkdir(parents=True)
    shutil.copyfile(REPO / IDENTITY, root / IDENTITY)
    (root / "SOURCE_REVISION").write_text("fixture=original\n", encoding="utf-8")
    (root / "config.nims").write_text("# fixture\n", encoding="utf-8")
    (root / "tools").mkdir()
    (root / "tools/probe.nim").write_text(
        "import std/json\nimport nimfactory/application/campaign_build_identity\n"
        "echo $(%*{\"clean\": CampaignBuildClean, \"sha\": CampaignSourceSha, "
        "\"tree\": CampaignSourceTree})\n", encoding="utf-8")
    command(root, "git", "init", "-q")
    command(root, "git", "add", "src", "SOURCE_REVISION", "config.nims", "tools")
    command(root, "git", "commit", "-qm", "fixture")
    clean = compiled(root)
    assert clean["clean"] is True
    assert clean["sha"] == command(root, "git", "rev-parse", "HEAD")
    assert clean["tree"] == command(root, "git", "rev-parse", "HEAD^{tree}")
    (root / "src/untracked.txt").write_text("dirty\n", encoding="utf-8")
    assert compiled(root)["clean"] is False, "untracked source must be detected from nested module"
    (root / "src/untracked.txt").unlink()
    for path in (root / IDENTITY, root / "SOURCE_REVISION", root / "config.nims"):
        before = path.read_text(encoding="utf-8")
        path.write_text(before + "\n# dirty\n", encoding="utf-8")
        assert compiled(root)["clean"] is False, str(path)
        path.write_text(before, encoding="utf-8")
    assert compiled(root)["clean"] is True
    shutil.rmtree(root / ".git")
    assert compiled(root)["clean"] is False, "Git failure must never masquerade as clean"

print("NF_CAMPAIGN_BUILD_IDENTITY_OK witnesses=7")
