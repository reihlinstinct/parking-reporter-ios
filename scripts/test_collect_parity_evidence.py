"""Synthetic missing/malformed GitHub event tests for ci_refs (issue #124)."""
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import collect_parity_evidence as c

WORKSPACE = "w" * 40
HEAD = "a" * 40
BASE = "b" * 40


def run_refs(event_name, event_text=None, write=True):
    """Call ci_refs with a fake git and a synthetic event file."""
    with tempfile.TemporaryDirectory() as tmp:
        env = {}
        if event_name is not None:
            env["GITHUB_EVENT_NAME"] = event_name
        if write:
            path = Path(tmp) / "event.json"
            if event_text is not None:
                path.write_text(event_text, encoding="utf-8")
            env["GITHUB_EVENT_PATH"] = str(path)
        else:
            env["GITHUB_EVENT_PATH"] = str(Path(tmp) / "absent.json")
        with mock.patch.dict(os.environ, env, clear=True), \
                mock.patch.object(c, "sh", return_value=WORKSPACE):
            return c.ci_refs()


def pr_event(head=HEAD, base=BASE):
    return json.dumps({"pull_request": {"head": {"sha": head}, "base": {"sha": base}}})


class CiRefsTests(unittest.TestCase):
    def test_pull_request_records_head_base_and_workspace(self):
        refs = run_refs("pull_request", pr_event())
        self.assertEqual(refs, {"workspace_sha": WORKSPACE,
                                "pull_request_head_sha": HEAD,
                                "pull_request_base_sha": BASE})

    def test_pull_request_missing_event_file_fails_closed(self):
        with self.assertRaises(SystemExit):
            run_refs("pull_request", write=False)

    def test_pull_request_malformed_json_fails_closed(self):
        with self.assertRaises(SystemExit):
            run_refs("pull_request", "{not json")

    def test_pull_request_event_without_pr_object_fails_closed(self):
        with self.assertRaises(SystemExit):
            run_refs("pull_request", json.dumps({"action": "opened"}))

    def test_pull_request_missing_head_fails_closed(self):
        with self.assertRaises(SystemExit):
            run_refs("pull_request", pr_event(head=""))

    def test_pull_request_missing_base_fails_closed(self):
        with self.assertRaises(SystemExit):
            run_refs("pull_request", pr_event(base=None))

    def test_pull_request_malformed_non_empty_values_fail_closed(self):
        for bad in ("abc123", "a" * 39, "a" * 41, "A" * 40, "g" * 40, " " + "a" * 39,
                    "a" * 40 + "\n", "not-a-sha"):
            with self.subTest(head=bad):
                with self.assertRaises(SystemExit):
                    run_refs("pull_request", pr_event(head=bad))
            with self.subTest(base=bad):
                with self.assertRaises(SystemExit):
                    run_refs("pull_request", pr_event(base=bad))

    def test_pull_request_accepts_sha256_length_ids(self):
        refs = run_refs("pull_request", pr_event(head="c" * 64, base="d" * 64))
        self.assertEqual(refs["pull_request_head_sha"], "c" * 64)

    def test_pull_request_wrong_types_fail_closed(self):
        with self.assertRaises(SystemExit):
            run_refs("pull_request",
                     json.dumps({"pull_request": {"head": "x", "base": ["y"]}}))

    def test_workflow_dispatch_keeps_workspace_only(self):
        self.assertEqual(run_refs("workflow_dispatch", write=False),
                         {"workspace_sha": WORKSPACE})


if __name__ == "__main__":
    unittest.main()
