"""Regression tests for the standalone checker. Run after building the Stack package."""

import json
import os
from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]
CONTROL = [True, "CreateResponse", "control", {"max_output_tokens": 16}]
BAD = [True, "CreateResponse", "bad", {"max_output_tokens": 1}]


def run_checker(rows, settings):
    env = os.environ.copy()
    env.update(settings)
    return subprocess.run(
        ["stack", "exec", "--", "runghc", "-package=openai-responses-api", "tools/CheckExamples.hs"],
        cwd=ROOT, input=json.dumps(rows), text=True, capture_output=True, env=env, check=False,
    )


class FixtureCheckerTest(unittest.TestCase):
    def test_bad_fixture_cannot_be_skipped(self):
        for settings in ({}, {"HSPEC_OPTIONS": "--dry-run"}, {"HSPEC_MATCH": "control"},
                         {"HSPEC_MATCH": "no-such-fixture"}):
            with self.subTest(settings=settings):
                result = run_checker([CONTROL, BAD], settings)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("2 CreateResponse bad:", result.stderr)
                self.assertIn("max_output_tokens", result.stderr)
                self.assertIn("2 positive, 0 negative fixtures checked", result.stdout)

    def test_valid_fixtures_are_checked(self):
        rejected = [False, "CreateResponse", "expected rejection", BAD[3]]
        result = run_checker([CONTROL, rejected], {"HSPEC_OPTIONS": "--dry-run"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1 positive, 1 negative fixtures checked", result.stdout)

    def test_empty_fixture_set_fails(self):
        result = run_checker([], {})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("empty fixture set", result.stderr)


if __name__ == "__main__":
    unittest.main()
