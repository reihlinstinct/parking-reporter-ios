"""Synthetic-only authoritative-reader tests. No network or persistent secret."""
import base64
import copy
import hashlib
import json
import unittest
from workflow_private_reader import (read_primary, ReceiptUnavailable, PUBLIC_REPO,
    PRIVATE_REPO, OWNER_ID, REPO_ID)


class ReaderTests(unittest.TestCase):
    def setUp(self):
        self.manifest = {'schemaVersion': 1, 'report': {'reportId': 'synthetic',
            'photos': [{'path': 'photos/approved-1.jpg', 'sha256': 'b' * 64}]},
            'originals': [{'path': 'originals/photo-1.jpg', 'sha256': 'a' * 64}]}
        self.raw = json.dumps(self.manifest).encode()
        self.expected = dict(runID='7', sourceSHA='c' * 40, originalSHA256='a' * 64,
            outgoingSHA256='b' * 64, manifestSHA256=hashlib.sha256(self.raw).hexdigest(), reportID='synthetic')
        self.record = dict(schemaVersion=1, runId='7', noReplay=True, manifest=self.manifest,
            state='complete', municipalCreateAccepted=True, photosAttached=True,
            photos=[{'sha256': 'b' * 64, 'state': 'attached'}],
            case={'CaseIdInCRM': '0', 'WebCaseIdInCRM': 'synthetic-web'})
        self.metadata = dict(id=7, run_attempt=1, event='workflow_dispatch', head_sha='c' * 40,
            repository={'id': REPO_ID, 'full_name': PUBLIC_REPO}, head_repository={'full_name': PUBLIC_REPO}, actor={'id': OWNER_ID},
            triggering_actor={'id': OWNER_ID}, path='.github/workflows/submission-branch.yml',
            head_branch='submission/' + 'a' * 24)
        self.code = 200
        self.blob = b'synthetic-authenticated-envelope'
        self.oid = hashlib.sha1(b'blob ' + str(len(self.blob)).encode() + b'\0' + self.blob).hexdigest()
        self.body = dict(type='file', path='api-trials/' + 'a' * 64 + '.aesgcm', encoding='base64', content=base64.b64encode(self.blob).decode(),
                         size=len(self.blob), sha=self.oid)
        self.calls = []

    def get(self, repo, path):
        self.calls.append((repo, path))
        if repo == PRIVATE_REPO and path == '':
            return 200, dict(private=True, full_name=PRIVATE_REPO)
        if repo == PUBLIC_REPO:
            return 200, self.metadata
        return self.code, self.body

    def read(self):
        return read_primary(self, lambda blob, password: json.dumps(self.record).encode(),
                            b'synthetic-not-a-real-key', expected=self.expected, manifest_bytes=self.raw)

    def testAcceptedExactRunOriginalAndManifest(self):
        result = self.read()
        self.assertEqual(result['state'], 'accepted')
        self.assertEqual(result['blobSHA'], self.oid)
        self.assertEqual(result['record']['case']['WebCaseIdInCRM'], 'synthetic-web')
        self.assertEqual(self.calls[-1], (PRIVATE_REPO, '/contents/api-trials/' + 'a' * 64 + '.aesgcm'))

    def testUsableCRMAllowsMissingOrEmptyWebButMalformedPairsRefuse(self):
        for web in (None, ''):
            self.record['case'] = {'CaseIdInCRM': 'synthetic-crm'}
            if web is not None: self.record['case']['WebCaseIdInCRM'] = web
            self.assertEqual(self.read()['state'], 'accepted')
        for case in ({'WebCaseIdInCRM': 'synthetic-web'},
                     {'CaseIdInCRM': '', 'WebCaseIdInCRM': 'synthetic-web'},
                     {'CaseIdInCRM': '0000-000', 'WebCaseIdInCRM': ''},
                     {'CaseIdInCRM': 'synthetic-crm', 'WebCaseIdInCRM': None}):
            self.record['case'] = case
            with self.assertRaises(ReceiptUnavailable): self.read()

    def testEveryNonCompleteStateIsHeldNotAbsent(self):
        for state in ('reserved', 'creating', 'created', 'attaching'):
            self.record['state'] = state
            self.assertEqual(self.read()['state'], 'pending')

    def test404IsNotAbsence(self):
        self.code = 404
        with self.assertRaises(ReceiptUnavailable): self.read()

    def testWrongRunSourceOwnerWorkflowAndBranchRefuse(self):
        good = copy.deepcopy(self.metadata)
        for key, value in [('run_attempt', 2), ('event', 'push'), ('head_sha', 'd' * 40),
                           ('path', '.github/workflows/other.yml'), ('head_branch', 'main'),
                           ('actor', {'id': 1}), ('triggering_actor', {'id': 1}),
                           ('repository', {'id': 1, 'full_name': PUBLIC_REPO})]:
            self.metadata = copy.deepcopy(good); self.metadata[key] = value
            with self.assertRaises(ReceiptUnavailable): self.read()

    def testWrongBlobOrPartialCompleteRefuse(self):
        self.body['sha'] = '0' * 40
        with self.assertRaises(ReceiptUnavailable): self.read()
        self.body['sha'] = self.oid
        for key in ('municipalCreateAccepted', 'photosAttached', 'noReplay'):
            self.record[key] = False
            with self.assertRaises(ReceiptUnavailable): self.read()
            self.record[key] = True
        self.record['photos'][0]['state'] = 'attaching'
        with self.assertRaises(ReceiptUnavailable): self.read()

    def testSharedOriginalSelectsOnlyExactBoundSlot(self):
        slot = copy.deepcopy(self.record)
        self.record = dict(schemaVersion=2, runId='7', noReplay=True, state='in-progress',
                           sharedOriginalSha256='a' * 64, cases={'synthetic': slot, 'other': {}})
        self.assertEqual(self.read()['state'], 'accepted')
        self.record['cases']['synthetic']['manifest']['report']['reportId'] = 'foreign'
        with self.assertRaises(ReceiptUnavailable): self.read()

    def testPointerNeverFollowedAsAuthoritativeReceipt(self):
        self.record = dict(schemaVersion=1, runId='7', noReplay=True,
                           state='reserved', primaryOriginalSha256='d' * 64)
        with self.assertRaises(ReceiptUnavailable): self.read()

    def testDecryptFailureIsNotAbsent(self):
        def refuse(blob, password): raise ValueError('synthetic corrupt envelope')
        with self.assertRaises(ValueError):
            read_primary(self, refuse, b'synthetic', expected=self.expected, manifest_bytes=self.raw)


if __name__ == '__main__':
    unittest.main()
