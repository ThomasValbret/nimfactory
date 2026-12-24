"""Check new evidence files through the real, read-only trace auditor.

This focused fixture is deliberately not a full campaign: unrelated missing
project/SQLite/ledger evidence must still keep its overall verdict incomplete.
"""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
from audit_private_trace import audit


class ProviderTraceEvidence(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.trace = self.root / "trace"
        self.trace.mkdir(mode=0o700)
        self.agent = self.trace / "agent-fixture"
        self.agent.mkdir(mode=0o700)
        self.write("agent.json", {
            "trace_agent_id": self.agent.name,
            "correlation": {"project_id": "fixture", "trace_activation_id": "project-fixture"},
        })
        self.write("context.json", {})
        self.write("capabilities.json", {})
        self.write("normalization.json", {"enabled": False})
        self.write("provider-executions.json", [])
        self.write("journal.jsonl", "")
        self.end = {"broker_invocations": 0, "tool_invocations": 0}
        for name, field in (("agent.json", "agent_sha256"),
                            ("journal.jsonl", "journal_sha256"),
                            ("context.json", "context_sha256"),
                            ("capabilities.json", "capabilities_sha256"),
                            ("normalization.json", "normalization_sha256"),
                            ("provider-executions.json", "provider_executions_sha256")):
            self.end[field] = hashlib.sha256((self.agent / name).read_bytes()).hexdigest()
        self.write("completion.json", self.end)

    def write(self, name, value):
        path = self.agent / name
        path.write_text(value if isinstance(value, str) else json.dumps(value) + "\n")
        path.chmod(0o600)

    def relevant_issues(self):
        result = audit(self.trace, self.root / "absent.sqlite", "fixture",
                       self.root / "absent-ledger", self.root / "absent-artifacts")
        self.assertFalse(result["complete"], "partial evidence cannot become a qualified campaign")
        return [issue for issue in result["issues"]
                if any(name in issue["ref"] for name in
                       ("normalization.json", "provider-executions.json"))]

    def test_intact_additional_evidence_is_accepted(self):
        self.assertEqual(self.relevant_issues(), [])

    def test_tampering_is_detected_in_each_new_file(self):
        for name in ("normalization.json", "provider-executions.json"):
            with self.subTest(name=name):
                before = (self.agent / name).read_bytes()
                self.write(name, {"tampered": True})
                self.assertIn("file_hash_mismatch", [x["code"] for x in self.relevant_issues()])
                (self.agent / name).write_bytes(before)

    def test_declared_but_missing_file_is_refused(self):
        (self.agent / "provider-executions.json").unlink()
        self.assertIn("missing_or_unsafe_file", [x["code"] for x in self.relevant_issues()])

    def test_present_file_without_digest_is_refused(self):
        del self.end["normalization_sha256"]
        self.write("completion.json", self.end)
        self.assertIn("missing_file_hash", [x["code"] for x in self.relevant_issues()])

    def test_old_capture_without_these_files_remains_readable(self):
        for name, field in (("normalization.json", "normalization_sha256"),
                            ("provider-executions.json", "provider_executions_sha256")):
            (self.agent / name).unlink()
            del self.end[field]
        self.write("completion.json", self.end)
        self.assertEqual(self.relevant_issues(), [])


if __name__ == "__main__":
    unittest.main(verbosity=2)
