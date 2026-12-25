"""Public counterexamples only. The reserved evaluation pack never enters Git."""
import argparse
import importlib.util
from pathlib import Path
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("prepare_lot4", REPO / "scripts/prepare_lot4.py")
protocol = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(protocol)


class Protocol(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        base = Path(temp.name)
        pack = base / "private"
        pack.mkdir()
        for case in "ABC":
            (pack / f"{case}.txt").write_text("Dummy objective " + case)
            (pack / f"{case}.py").write_text("raise SystemExit(1)")
        (pack / "C.amendment.txt").write_text("A new constraint")
        (pack / "B.seed").mkdir()
        (pack / "B.local").mkdir()
        (pack / "B.seed/note").write_text("a")
        (pack / "B.local/note").write_text("b")
        (pack / "B.local/draft").write_text("c")
        self.args = argparse.Namespace(instances=pack, provider="llamacpp", model="model",
                                       port=8080, candidate="1" * 40, catalog=None,
                                       ceiling_microusd=0, out=base / "output")
        self.version = {"build_clean": True, "candidate_sha": "1" * 40, "inference_calls": 0}

    def build(self):
        return protocol.manifest(self.args, self.version)

    def test_strict_gate_and_independent_cases(self):
        spec = self.build()
        self.assertEqual(spec["mode"], "strict")
        self.assertEqual(spec["budget"], {"max_sends": 48, "ceiling_microusd": "0"})
        self.assertTrue(spec["targets"][0]["local_only"])
        gate, first, second, third = spec["scenarios"]
        self.assertEqual([x["phase"] for x in spec["scenarios"]], ["prequal", "main", "main", "main"])
        self.assertTrue(all(x["verify_delivery"] for x in spec["scenarios"]))
        self.assertNotIn("seed_dir", first)
        self.assertIn("local_edits_dir", second)
        self.assertEqual(third["amendment"], "A new constraint")
        self.assertNotIn(third["amendment"], third["objective"])
        self.assertEqual(gate["oracle"]["oracle_ref"], str(protocol.GATE))

    def test_mismatch_and_unwitnessed_scenarios_refused(self):
        for key, value in (("build_clean", False), ("candidate_sha", "2" * 40), ("inference_calls", 1)):
            old = self.version[key]
            self.version[key] = value
            with self.assertRaises(ValueError):
                self.build()
            self.version[key] = old
        for name, value in (("C.amendment.txt", ""), ("B.local/note", "a"), ("B.local/draft", None)):
            path = self.args.instances / name
            old = path.read_text()
            if value is None:
                path.unlink()
            else:
                path.write_text(value)
            with self.assertRaises(ValueError):
                self.build()
            path.write_text(old)

    def test_cloud_is_distinct_and_has_no_default_price_or_budget(self):
        self.args.provider = "ollama-cloud"
        with self.assertRaises(ValueError):
            self.build()
        self.args.ceiling_microusd = 1234
        with self.assertRaises(ValueError):
            self.build()
        self.args.catalog = self.args.instances.parent / "catalog.json"
        self.args.catalog.write_text("{}")  # Native CLI validates contents.
        spec = self.build()
        self.assertFalse(spec["targets"][0]["local_only"])
        self.assertNotIn("base_url", spec["targets"][0])
        self.assertEqual(spec["budget"]["ceiling_microusd"], "1234")


if __name__ == "__main__":
    unittest.main()
