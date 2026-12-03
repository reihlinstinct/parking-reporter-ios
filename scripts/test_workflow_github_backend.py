"""Synthetic effects-boundary tests. No credentials, network, VPN or filing."""
import hashlib
from datetime import datetime, timezone, timedelta
import unittest
from workflow_github_backend import ProtectedGitHubBackend


class Authority:
    def __init__(self): self.checks = 0; self.remembered = None
    def check(self, grant, bound): self.checks += 1
    def locate_dispatched_run(self, branch, source, bound): return '7'
    def remember_run(self, *values): self.remembered = values


class GitHub:
    def __init__(self): self.calls = []; self.fail = False
    def write(self, repo, path, method, body):
        self.calls.append((repo, path, method, body))
        if self.fail: raise ValueError('synthetic ambiguous write')
        if '/contents/' in path:
            import base64
            blob = base64.b64decode(body['content'])
            return dict(commit={'sha': 'd'*40}, content={'sha': hashlib.sha1(
                b'blob '+str(len(blob)).encode()+b'\0'+blob).hexdigest()})
        if path == '/git/refs': return {'object': {'sha': 'c'*40}}
        return {}


class BackendTests(unittest.TestCase):
    def setUp(self):
        self.backend = object.__new__(ProtectedGitHubBackend)
        self.backend.github = GitHub(); self.backend.authority = Authority()
        self.backend.source_sha = 'c'*40
        files = {'manifest': b'synthetic-manifest', 'original': b'synthetic-original', 'outgoing': b'synthetic-jpeg'}
        self.files = files
        self.bound = dict(reportID='synthetic', manifestSHA256=hashlib.sha256(files['manifest']).hexdigest(),
            originalSHA256=hashlib.sha256(files['original']).hexdigest(),
            outgoingSHA256=hashlib.sha256(files['outgoing']).hexdigest())
        digest = self.bound['manifestSHA256']
        self.backend._approved = {digest: dict(expiresAt=(datetime.now(timezone.utc)+timedelta(hours=1)).isoformat())}
        self.backend._prepared = {digest: (self.bound, b'synthetic-encrypted-bytes', files['manifest'])}
    def testFixedPrivateStageMirrorAndExactlyOneDispatch(self):
        self.assertEqual(self.backend.submit_once(self.bound,self.files), '7')
        calls = self.backend.github.calls
        self.assertEqual(len(calls), 3)
        self.assertEqual(calls[0][0], 'reihlinstinct/parking-reports')
        self.assertEqual(calls[1][1], '/git/refs')
        self.assertEqual(calls[1][3]['sha'], 'c'*40)
        dispatch = calls[2]
        self.assertEqual(dispatch[1], '/actions/workflows/submission-branch.yml/dispatches')
        self.assertEqual(dispatch[3]['inputs']['confirm'], 'FILE_ONE_APPROVED_REPORT')
        self.assertEqual(dispatch[3]['inputs']['other_writers_fenced'], 'CONFIRMED')
        self.assertEqual(self.backend.authority.checks, 3)
        self.assertIsNotNone(self.backend.authority.remembered)
        with self.assertRaises(ValueError): self.backend.submit_once(self.bound,self.files)
        self.assertEqual(len(calls), 3)
    def testAmbiguousPrivateWriteCannotReplayOrDispatch(self):
        self.backend.github.fail = True
        with self.assertRaises(ValueError): self.backend.submit_once(self.bound,self.files)
        self.backend.github.fail = False
        with self.assertRaises(ValueError): self.backend.submit_once(self.bound,self.files)
        self.assertEqual(len(self.backend.github.calls), 1)
    def testChangedBytesRefuseBeforeAnyPrivateWrite(self):
        self.files['outgoing'] = b'changed'
        with self.assertRaises(ValueError): self.backend.submit_once(self.bound,self.files)
        self.assertEqual(self.backend.github.calls, [])

if __name__ == '__main__': unittest.main()
