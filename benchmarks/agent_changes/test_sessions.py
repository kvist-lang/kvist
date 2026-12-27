"""Synthetic counters and local snapshots for session accounting tests."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

from sessions import Rejected, read_sessions, replay


def trial(name, *candidates, **fields):
    data = dict(id=name, case="invoice.kvist", model="test-model", protocol="cold",
                tokenizer="test-tokenizer", revision="test-revision")
    data.update(fields)
    data["attempts"] = [dict(candidate=path, input_tokens=10, cached_input_tokens=3,
                             output_tokens=4, elapsed_ms=500, tool_calls=2,
                             files=["main"] if path else []) for path in candidates]
    return data


def check(case, source):
    if source == "invalid":
        raise Rejected("test failure")
    if source == "slow":
        raise subprocess.TimeoutExpired("check", 1)
    if source != "valid":
        raise AssertionError(f"unexpected fixture for {case}")


class SessionTests(unittest.TestCase):
    def load(self, *sessions):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for path, content in (("good", "valid"), ("bad", "invalid"), ("timeout", "slow")):
                (root / path).write_text(content)
            manifest = root / "sessions.json"
            manifest.write_text(json.dumps(sessions))
            return read_sessions(manifest, ("invoice.kvist", "invoice.rs"))

    def test_charges_every_attempt_and_counts_cached_input_once(self):
        data = self.load(trial("one", "bad", "good"), trial("two", "good"),
                         trial("three", "bad"), trial("four", None))
        report = replay(data, check)
        group, = report["groups"]
        self.assertEqual((group["attempts"], group["files_touched"]), (5, 3))
        self.assertEqual((group["first_pass_rate"], group["success_rate"]), (0.25, 0.5))
        self.assertEqual((group["total_tokens"], group["tokens_per_success"]), (70, 35))
        self.assertEqual(group["cached_input_tokens"], 15)
        self.assertEqual((group["elapsed_ms"], group["tool_calls"]), (2500, 10))
        first = report["sessions"][0]
        self.assertEqual(first["usage"]["total_tokens"], 28)
        self.assertEqual([a["outcome"] for a in first["attempts"]], ["rejected", "accepted"])
        self.assertNotIn("candidate", first["attempts"][0])
        self.assertEqual(report["sessions"][-1]["attempts"][0]["outcome"], "no_submission")

    def test_regression_and_timeout_leave_cost_but_no_success(self):
        report = replay(self.load(trial("a", "good", "bad"), trial("b", "timeout")), check)
        group, = report["groups"]
        self.assertEqual((group["first_pass"], group["successes"], group["total_tokens"]), (1, 0, 42))
        self.assertIsNone(group["tokens_per_success"])
        self.assertEqual(report["sessions"][1]["attempts"][0]["outcome"], "timeout")

    def test_separates_experiments(self):
        entries = [trial("base", "good")]
        for key in ("case", "model", "tokenizer", "protocol", "revision"):
            entries.append(trial(key, "good", **{key: "invoice.rs" if key == "case" else "other"}))
        self.assertEqual(len(replay(self.load(*entries), check)["groups"]), len(entries))

    @unittest.skipUnless(shutil.which("rustc"), "requires rustc")
    def test_replays_saved_submissions_against_real_checks(self):
        here = Path(__file__).resolve().parent
        task = here / "retries"
        entry = trial("repair", str(task / "start.rs"), str(task / "solution.rs"), case="retries.rs")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "runs.json"
            path.write_text(json.dumps([entry]))
            output = subprocess.check_output([sys.executable, "-B", here / "verify.py", "--sessions", path])
        report = json.loads(output)
        attempts = report["sessions"][0]["attempts"]
        self.assertEqual([a["outcome"] for a in attempts], ["rejected", "accepted"])
        self.assertEqual(attempts[0]["candidate_sha256"], report["checks"][0]["start_sha256"])
        self.assertEqual(attempts[1]["candidate_sha256"], report["checks"][0]["candidate_sha256"])

    def test_rejects_incomplete_exports_and_duplicate_sessions(self):
        for key, value in (("input_tokens", -1), ("cached_input_tokens", 11), ("tool_calls", True),
                           ("elapsed_ms", 0.1), ("files", "main"), ("output_tokens", None)):
            entry = trial("test", "good")
            entry["attempts"][0][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                self.load(entry)
        with self.assertRaises(ValueError):
            self.load(trial("a", "bad"), trial("a", "good"))
        with self.assertRaises(ValueError):
            self.load(trial("a"))
        with self.assertRaises(FileNotFoundError):
            self.load(trial("a", "missing"))


if __name__ == "__main__":
    unittest.main()
