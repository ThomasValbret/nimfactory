"""Adapter unit and negative witnesses; zero provider calls."""
import argparse
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location("recipe", ROOT/"scripts/qa/omnitest_campaign.py")
recipe=importlib.util.module_from_spec(spec)
spec.loader.exec_module(recipe)

class Tests(unittest.TestCase):
    def test_bootstrap_refuses_tamper_before_execution(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            raw=b"VERSION = 1\n"
            (root/recipe.KIT).write_bytes(raw)
            plan={"recipe_kit_sha256":hashlib.sha256(raw).hexdigest()}
            (root/"plan.json").write_text(json.dumps(plan))
            sha=hashlib.sha256(json.dumps(plan,sort_keys=True,separators=(",",":")).encode()).hexdigest()
            self.assertEqual(recipe.bootstrap(root,sha).VERSION,1)
            (root/recipe.KIT).write_bytes(b"raise AssertionError('must never execute')")
            with self.assertRaises(ValueError):
                recipe.bootstrap(root,sha)

    def test_environment_no_credentials_or_role_override(self):
        with patch.dict(os.environ, {"OLLAMA_API_KEY":"fake","NIMFACTORY_ROLE_CODER_MODEL":"bad",
                                     "GITHUB_TOKEN":"fake","NF_CHECK_NETWORK":"open"}):
            self.assertNotIn("OLLAMA_API_KEY",recipe.child_environment())
            self.assertNotIn("GITHUB_TOKEN",recipe.child_environment())
            self.assertNotIn("NIMFACTORY_ROLE_CODER_MODEL",recipe.child_environment())
            self.assertEqual(recipe.child_environment()["NIMFACTORY_ALLOW_NETWORK"],"0")

    def test_projection_only_typed_evidence(self):
        plan={"source_sha":"a"*40,"binary_sha256":"b"*64,"native_fingerprint":"c"*64}
        report={"status":"unknown","ok":False,"cases":[{"scenario_id":"secret","phase":"main",
                 "status":"unknown","qualified":False,"reason":"secret","trace":"secret",
                 "metrics":{"input_tokens":None,"output_tokens":5,"cost_microusd":"secret"}}]}
        result=recipe.projection(report,plan)
        self.assertNotIn("secret",json.dumps(result))
        self.assertIsNone(result["cases"][0]["metrics"]["input_tokens"])
        self.assertEqual(result["cases"][0]["metrics"]["output_tokens"],5)
        self.assertIsNone(result["budget"]["spent_microusd"])

    def test_pack_references_no_escape(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            (root/"oracle.py").write_text("")
            self.assertEqual(recipe.safe_ref(root,"oracle.py"),str(root/"oracle.py"))
            for name in ("../escape","/etc/passwd"):
                with self.assertRaises(ValueError):
                    recipe.safe_ref(root,name)

    def test_missing_native_journal_refuses_without_call(self):
        with tempfile.TemporaryDirectory() as d, patch.object(recipe,"checked_json") as command:
            with self.assertRaises(ValueError):
                recipe.inspect(None,Path(d),None,{}, {})
            command.assert_not_called()

    def test_public_pack_has_same_prequalification_policy(self):
        data=json.loads((ROOT/"tests/fixtures/campaigns/omnitest/scenarios.json").read_text())
        cases=data["scenarios"]
        gate={(c["coder_mode"],c["verify_delivery"]) for c in cases if c["phase"]=="prequal"}
        self.assertEqual(len(cases),3)
        for c in cases:
            self.assertIn((c["coder_mode"],c["verify_delivery"]),gate)
            self.assertTrue((ROOT/"tests/fixtures/campaigns/omnitest"/c["oracle"]["oracle_ref"]).is_file())

if __name__=="__main__":
    unittest.main()
