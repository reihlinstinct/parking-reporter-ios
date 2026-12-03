"""Synthetic companion composition tests, no hosting or real filing."""
import base64
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from workflow_companion import CompanionApplication, DurableCompanionAttempts


class Backend:
    def __init__(self): self.calls = []; self.fail = False
    def validate(self, bound, files): self.calls.append('validate')
    def preflight(self, bound): self.calls.append('preflight')
    def submit_once(self, bound, files):
        self.calls.append('submit')
        if self.fail: raise ValueError('synthetic uncertain dispatch')
        return '7'
    def receipt(self, bound, run): return dict(state='pending')


class CompanionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.backend = Backend()
        self.app = CompanionApplication(b'synthetic-session-value-32-bytes-long',
            DurableCompanionAttempts(Path(self.tmp.name).resolve() / 'attempts'), self.backend)
        self.auth = 'Bearer synthetic-session-value-32-bytes-long'
        original, outgoing = b'original-synthetic', b'outgoing-synthetic'
        oh, jh = hashlib.sha256(original).hexdigest(), hashlib.sha256(outgoing).hexdigest()
        manifest = json.dumps(dict(schemaVersion=1, report=dict(reportId='synthetic',
            photos=[dict(sha256=jh)]), originals=[dict(sha256=oh)])).encode()
        self.bound = dict(reportID='synthetic', originalSHA256=oh, outgoingSHA256=jh,
                          manifestSHA256=hashlib.sha256(manifest).hexdigest())
        self.body = dict(self.bound, manifestBase64=base64.b64encode(manifest).decode(),
            originalBase64=base64.b64encode(original).decode(), outgoingBase64=base64.b64encode(outgoing).decode())
    def handle(self, endpoint, body=None, auth=None):
        return self.app.handle('/v1/reports/' + endpoint, auth or self.auth,
                               json.dumps(body or self.body).encode())
    def testActualBindingAndDurableAttemptBeforeEffect(self):
        result = self.handle('submit')
        self.assertEqual(result['runID'], '7')
        self.assertEqual(self.backend.calls, ['validate', 'preflight', 'submit'])
        with self.assertRaises(FileExistsError): self.handle('submit')
        self.assertEqual(self.backend.calls.count('submit'), 1)
    def testNewReportIDCannotReplayOriginalAfterRestartOrUncertainty(self):
        self.backend.fail = True
        with self.assertRaises(ValueError): self.handle('submit')
        self.backend.fail = False
        self.app = CompanionApplication(b'synthetic-session-value-32-bytes-long',
            DurableCompanionAttempts(Path(self.tmp.name).resolve() / 'attempts'), self.backend)
        with self.assertRaises(FileExistsError): self.handle('submit')
        self.assertEqual(self.backend.calls.count('submit'), 1)
    def testAuthenticationAndChangedBytesRefuseBeforeBackend(self):
        with self.assertRaises(ValueError): self.handle('submit', auth='Bearer wrong')
        self.assertEqual(self.backend.calls, [])
        self.body['outgoingBase64'] = base64.b64encode(b'changed').decode()
        with self.assertRaises(ValueError): self.handle('submit')
        self.assertEqual(self.backend.calls, [])
    def testPendingReceiptIsNotAccepted(self):
        self.handle('submit')
        result = self.handle('receipt', dict(self.bound, runID='7'))
        self.assertEqual(result['state'], 'pending')
        self.assertNotIn('claimBase64', result)
    def testPreflightAloneDoesNotStageOrDispatch(self):
        self.assertEqual(self.handle('preflight', self.bound)['state'], 'ready')
        self.assertEqual(self.backend.calls, ['preflight'])
        self.assertFalse(list((Path(self.tmp.name) / 'attempts').iterdir()))

if __name__ == '__main__': unittest.main()
