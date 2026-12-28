"""Static and behavioural checks for the dispatch-only export staging step.

The export workflow runs on dispatch only, so PR CI never executes it. Its worst
failure mode is therefore a shell-level one: the package is up to tens of
megabytes, and macOS caps argv plus environment at about 1 MiB, so a payload
built into an argument would fail in production and pass every pull request.
These tests keep the payload on disk and prove the shipped snippet builds the
request body from the file. The guard is behavioural: a payload of the size the
workflow handles is first shown to be unexecutable as an argument on this host,
then the shipped snippet is run with a package that size and has to succeed.
"""
import base64
import errno
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / '.github' / 'workflows' / 'ios-workflow-export.yml'
STEP_NAME = 'Stage the package in the private evidence repository'


def workflow_text():
    return WORKFLOW.read_text(encoding='utf-8')


def step_body(text):
    start = text.index('- name: ' + STEP_NAME)
    rest = text[start:]
    end = rest.find('\n      - ', 1)
    return rest if end == -1 else rest[:end]


def python_snippet(body):
    match = re.search(r"<<'PY'\n(.*?)\n\s*PY\n", body, re.S)
    if match is None:
        raise AssertionError('staging step must build the request body in python')
    lines = match.group(1).splitlines()
    indent = min(len(line) - len(line.lstrip()) for line in lines if line.strip())
    return '\n'.join(line[indent:] for line in lines)


class StagingPayloadTest(unittest.TestCase):
    # A package this workflow can see, base64-encoded: comfortably past the argv
    # ceiling of both macOS (about 1 MiB for argv plus environment) and Linux
    # (128 KiB for a single argument).
    ARGV_BREAKING_PAYLOAD = 2 * 1024 * 1024

    def test_payload_of_this_size_cannot_travel_through_argv(self):
        # Behaviour, not spelling: at the size this workflow handles, a payload placed
        # in an argument cannot be executed at all. This is the failure an argv-based
        # staging step would hit in production and every PR would miss.
        payload = base64.b64encode(os.urandom(self.ARGV_BREAKING_PAYLOAD)).decode('ascii')
        with self.assertRaises(OSError) as caught:
            subprocess.run([sys.executable, '-c', 'pass', payload], check=False)
        self.assertEqual(caught.exception.errno, errno.E2BIG,
                         'the host accepted a payload this size in argv, so this test cannot prove anything')

    def test_staging_step_keeps_the_payload_out_of_argv(self):
        # Belt and braces only, not the test: the shipped step must build the body from
        # the file in-process and hand curl a file, never an argument.
        body = step_body(workflow_text())
        self.assertNotIn('$(base64', body, 'the base64 payload must not travel through argv')
        self.assertNotIn('--arg content', body, 'the base64 payload must not travel through argv')
        self.assertIn('-d @"$RUNNER_TEMP/stage.json"', body, 'curl must read the body from the file')

    def test_repo_input_rejects_dot_segments(self):
        text = workflow_text()
        self.assertIn('case "$EVIDENCE_REPO" in', text)
        self.assertIn('*/..)', text, 'the evidence repo must reject .. segments')
        self.assertIn('*/.|', text, 'the evidence repo must reject a trailing . segment')

    def test_shipped_snippet_builds_the_body_from_the_file(self):
        snippet = python_snippet(step_body(workflow_text()))
        with tempfile.TemporaryDirectory() as tmp:
            package = Path(tmp) / 'package.zip'
            payload_bytes = os.urandom(1024) * 2048  # 2 MiB, past the argv ceiling proved above
            with zipfile.ZipFile(package, 'w', compression=zipfile.ZIP_STORED) as archive:
                archive.writestr('trial.json', b'{}')
                archive.writestr('photos/approved-1.jpg', payload_bytes)
            out = Path(tmp) / 'stage.json'
            script = Path(tmp) / 'build.py'
            script.write_text(snippet, encoding='utf-8')
            env = dict(os.environ, GITHUB_RUN_ID='123', OUTER_SHA='a' * 64)
            subprocess.run([sys.executable, str(script), str(package), str(out)],
                           check=True, env=env)
            body = json.loads(out.read_text(encoding='utf-8'))
            self.assertEqual(set(body), {'message', 'content', 'branch'})
            self.assertEqual(body['branch'], 'main')
            self.assertEqual(body['message'], 'iOS workflow export 123 (%s)' % ('a' * 64))
            self.assertEqual(base64.b64decode(body['content']), package.read_bytes())


if __name__ == '__main__':
    unittest.main()
