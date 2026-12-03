"""Dormant protected GitHub+VPN backend for the iOS companion.

No CLI, default credentials or implicit authority. `authority` is a REQUIRED
protected owner-approval/source/reporter/history/fence provider; its grant is not
accepted from upload JSON. A backend cannot prove its own permission. No calls
occur at import/construction. All effects remain behind submit_once, and the
companion burns the durable attempt before invoking that method.
"""
import base64
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import uuid

from pack_workflow_export import pack
from workflow_private_reader import (need, strict, PUBLIC_REPO, PRIVATE_REPO, read_primary,
    load_owner_decryptor)


class ProtectedGitHubBackend:
    """Exact current-main single-report route only. No batch/fallback/resume.

    github: host-injected authenticated fixed-repo GET/write transport; writer
    must refuse redirects, sanitize exceptions and never retry ambiguous writes.
    authority.admit(bound) returns a protected grant with sourceSHA, expiresAt,
    reporterIdentityVerified, historicalExclusionsVerified, writersFenced,
    exactCaseApprovalVerified and sourceReviewAndCIVerified. These flags must be
    computed from authenticated owner state, never request-supplied booleans.
    authority.check(grant,bound) revalidates the grant immediately before writes.
    """
    def __init__(self, github, authority, owner_checkout, source_sha, encryption_password):
        self.github, self.authority = github, authority
        self.source_sha, self.checkout = source_sha, Path(owner_checkout)
        need(isinstance(encryption_password, bytes) and len(encryption_password) >= 16)
        self._password = encryption_password
        self.decrypt = load_owner_decryptor(owner_checkout, source_sha)
        self._approved = {}
        self._prepared = {}

    def _owner_module(self, name):
        # Only exact qualified checkout modules, never uploaded report code.
        import sys
        sys.path.insert(0, str(self.checkout / 'scripts'))
        try:
            spec = importlib.util.spec_from_file_location('ios_owner_' + name,
                self.checkout / 'scripts' / (name + '.py'))
            module = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(module)
            return module
        finally:
            sys.path.pop(0)

    def preflight(self, bound):
        grant = self.authority.admit(dict(bound))
        need(isinstance(grant, dict) and grant.get('sourceSHA') == self.source_sha)
        for flag in ('reporterIdentityVerified', 'historicalExclusionsVerified', 'writersFenced',
                     'exactCaseApprovalVerified', 'sourceReviewAndCIVerified'):
            need(grant.get(flag) is True)
        expires = datetime.fromisoformat(grant['expiresAt'])
        need(expires.utcoffset() is not None and 0 < (expires - datetime.now(timezone.utc)).total_seconds() <= 21600)
        code, main = self.github.get(PUBLIC_REPO, '/git/ref/heads/main')
        need(code == 200 and main.get('object', {}).get('sha') == self.source_sha)
        self._approved[bound['manifestSHA256']] = grant

    def validate(self, bound, files):
        self.preflight(bound)
        manifest = strict(files['manifest'])
        original_path = manifest['originals'][0]['path']
        need(original_path in {'originals/photo-1.jpg', 'originals/photo-1.png'})
        with tempfile.TemporaryDirectory(prefix='ios-protected-validate-') as temporary:
            root = Path(temporary)
            export = root / 'export'; export.mkdir(mode=0o700)
            (export / 'originals').mkdir(mode=0o700)
            (export / 'photos').mkdir(mode=0o700)
            for relative, raw in [('trial.json', files['manifest']), (original_path, files['original']),
                                  ('photos/approved-1.jpg', files['outgoing'])]:
                path = export / relative
                fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
                with os.fdopen(fd, 'wb') as output: output.write(raw)
            archive = root / 'input.zip'
            pack(export, bound['manifestSHA256'], bound['originalSHA256'], bound['outgoingSHA256'], archive)
            # Owning production validator, not an inferred duplicate schema.
            self._owner_module('approved_report').validate_package(archive,
                dict(trialSha256=bound['manifestSHA256'], originalSha256=bound['originalSHA256'],
                     outgoingSha256=bound['outgoingSHA256']))
            # Existing outer package format. Password exists only in the child
            # environment, never argv or output. Encryption generates its own salt.
            encrypted = root / 'input.zip.enc'
            env = {'PATH': os.environ.get('PATH', ''), 'TRIAL_DATA_KEY': self._password.decode('utf-8')}
            subprocess.run(['openssl', 'enc', '-aes-256-cbc', '-pbkdf2', '-md', 'sha256',
                '-iter', '200000', '-salt', '-in', str(archive), '-out', str(encrypted),
                '-pass', 'env:TRIAL_DATA_KEY'], env=env, check=True,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
            blob = encrypted.read_bytes()
            need(0 < len(blob) <= 64 * 1024 * 1024)
        self._prepared[bound['manifestSHA256']] = (dict(bound), blob, bytes(files['manifest']))

    def submit_once(self, bound, files):
        digest = bound['manifestSHA256']
        prepared = self._prepared.pop(digest, None)
        grant = self._approved.pop(digest, None)
        need(prepared is not None and grant is not None and prepared[0] == bound)
        # Validation and the just-confirmed bytes must still be identical.
        need(hashlib.sha256(files['manifest']).hexdigest() == digest)
        need(hashlib.sha256(files['original']).hexdigest() == bound['originalSHA256'])
        need(hashlib.sha256(files['outgoing']).hexdigest() == bound['outgoingSHA256'])
        self.authority.check(grant, dict(bound))
        opaque = uuid.uuid4().hex
        private_path = 'batches/' + opaque + '/input.zip.enc'
        blob = prepared[1]
        result = self.github.write(PRIVATE_REPO, '/contents/' + private_path, 'PUT', dict(
            message='Stage encrypted approved iOS report [skip ci]', branch='main',
            content=base64.b64encode(blob).decode()))
        private_ref = result.get('commit', {}).get('sha')
        oid = hashlib.sha1(b'blob ' + str(len(blob)).encode() + b'\0' + blob).hexdigest()
        need(re.fullmatch('[0-9a-f]{40}', private_ref or '') and result.get('content', {}).get('sha') == oid)
        self.authority.check(grant, dict(bound))
        branch = 'submission/' + bound['originalSHA256'][:24]
        # Create-only mirror. Existing branch or timeout is held, never updated
        # or deleted, and this method does not retry any operation.
        result = self.github.write(PUBLIC_REPO, '/git/refs', 'POST',
            dict(ref='refs/heads/' + branch, sha=self.source_sha))
        need(result.get('object', {}).get('sha') == self.source_sha)
        self.authority.check(grant, dict(bound))
        inputs = dict(confirm='FILE_ONE_APPROVED_REPORT', source_sha='', source_policy='current',
            fallback_pin='', private_ref=private_ref, private_path=private_path,
            outer_sha256=hashlib.sha256(blob).hexdigest(), json_sha256=digest,
            original_sha256=bound['originalSHA256'], outgoing_sha256=bound['outgoingSHA256'],
            expires_at=grant['expiresAt'], other_writers_fenced='CONFIRMED')
        self.github.write(PUBLIC_REPO, '/actions/workflows/submission-branch.yml/dispatches',
                          'POST', dict(ref=branch, inputs=inputs))
        # GitHub's dispatch 204 has no run ID. The protected backend must locate
        # the exact new first-attempt run, never infer an ID or dispatch again.
        run_id = self.authority.locate_dispatched_run(branch, self.source_sha, dict(bound))
        need(isinstance(run_id, str) and re.fullmatch('[1-9][0-9]{0,19}', run_id))
        self.authority.remember_run(run_id, self.source_sha, dict(bound), prepared[2])
        return run_id

    def receipt(self, bound, run_id):
        # Protected durable state, not the caller, binds source/run/manifest.
        manifest = self.authority.require_run(run_id, self.source_sha, dict(bound))
        expected = dict(runID=run_id, sourceSHA=self.source_sha,
            originalSHA256=bound['originalSHA256'], outgoingSHA256=bound['outgoingSHA256'],
            manifestSHA256=bound['manifestSHA256'], reportID=bound['reportID'])
        return read_primary(self.github, self.decrypt, self._password,
                            expected=expected, manifest_bytes=manifest)
