"""Protected companion application core, independent of hosting choice.

No default backend or credential source. The production backend must implement
its own authenticated owner approval and protected GitHub+VPN execution using
the existing source contract. This core authenticates the provisioned session,
checks exact content bindings, burns a durable attempt before a backend effect,
and never retries. No network server or new cloud deployment is started here.
"""
import base64
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
from workflow_private_reader import strict, need

BINDING = {'reportID', 'manifestSHA256', 'originalSHA256', 'outgoingSHA256'}


def binding(body):
    need(isinstance(body, dict) and BINDING <= body.keys())
    result = {key: body[key] for key in BINDING}
    need(isinstance(result['reportID'], str) and re.fullmatch('[A-Za-z0-9-]{1,200}', result['reportID']))
    for key in BINDING - {'reportID'}:
        need(isinstance(result[key], str) and re.fullmatch('[0-9a-f]{64}', result[key]))
    return result


class DurableCompanionAttempts:
    """Create-only no-replay fence. Never clears failed or uncertain attempts."""
    def __init__(self, root):
        self.root = Path(root)
        need(not any(p.is_symlink() for p in (self.root, *self.root.parents)))
        self.root.mkdir(mode=0o700, parents=True, exist_ok=True)
        need(self.root.is_dir() and self.root.stat().st_mode & 0o077 == 0)

    def reserve(self, bound):
        raw = json.dumps(bound, sort_keys=True, separators=(',', ':')).encode()
        # One primary-original name, independent of client report IDs.
        path = self.root / (bound['originalSHA256'] + '.attempt')
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, 'wb', closefd=False) as stream:
                stream.write(raw); stream.flush(); os.fsync(stream.fileno())
        finally:
            os.close(fd)
        directory = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY)
        try: os.fsync(directory)
        finally: os.close(directory)

    def acknowledge_run(self, bound, run_id):
        path = self.root / (bound['originalSHA256'] + '.run')
        raw = json.dumps(dict(bound, runID=run_id), sort_keys=True).encode()
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            with os.fdopen(fd, 'wb', closefd=False) as stream:
                stream.write(raw); stream.flush(); os.fsync(stream.fileno())
        finally:
            os.close(fd)
        directory = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY)
        try: os.fsync(directory)
        finally: os.close(directory)

    def require_run(self, bound, run_id):
        path = self.root / (bound['originalSHA256'] + '.run')
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
        try:
            with os.fdopen(fd, 'rb', closefd=False) as stream:
                raw = stream.read(2049)
        finally:
            os.close(fd)
        need(len(raw) <= 2048 and strict(raw) == dict(bound, runID=run_id))


class CompanionApplication:
    def __init__(self, session_token, attempts, backend):
        need(isinstance(session_token, bytes) and len(session_token) >= 32)
        self._session = session_token
        self.attempts, self.backend = attempts, backend

    def handle(self, endpoint, authorization, raw):
        need(isinstance(authorization, str) and authorization.startswith('Bearer '))
        need(hmac.compare_digest(authorization[7:].encode(), self._session))
        need(len(raw) <= 37 * 1024 * 1024)
        # Uploads exceed the receipt reader's JSON byte limit, but duplicate keys
        # and invalid constants still refuse before any effect.
        from workflow_private_reader import pairs
        body = json.loads(raw, object_pairs_hook=pairs, parse_constant=lambda _: need(False))
        bound = binding(body)
        if endpoint == '/v1/reports/preflight':
            need(set(body) == BINDING)
            # Backend verifies exact source/case authority, protected reporter,
            # complete historical exclusions and exclusive writer fencing.
            self.backend.preflight(bound)
            return dict(bound, state='ready')
        if endpoint == '/v1/reports/submit':
            need(set(body) == BINDING | {'manifestBase64', 'originalBase64', 'outgoingBase64'})
            files = {}
            for key, maximum in [('manifest', 65536), ('original', 25*1024*1024), ('outgoing', 1100000)]:
                encoded = body[key + 'Base64']
                need(isinstance(encoded, str) and len(encoded) <= (maximum + 2) // 3 * 4)
                files[key] = base64.b64decode(encoded, validate=True)
                need(0 < len(files[key]) <= maximum)
                pin = 'manifestSHA256' if key == 'manifest' else key + 'SHA256'
                need(hashlib.sha256(files[key]).hexdigest() == bound[pin])
            manifest = strict(files['manifest'])
            need(manifest.get('report', {}).get('reportId') == bound['reportID'])
            need(manifest.get('originals') and len(manifest['originals']) == 1
                 and manifest['originals'][0]['sha256'] == bound['originalSHA256'])
            need(len(manifest['report']['photos']) == 1
                 and manifest['report']['photos'][0]['sha256'] == bound['outgoingSHA256'])
            # Actual owning package validator and freshly source-grounded authority
            # check must acknowledge BEFORE reserving or staging anything remotely.
            self.backend.validate(bound, files)
            self.backend.preflight(bound)
            self.attempts.reserve(bound)
            # Exactly once. Exceptions leave the attempt held; no retry or fallback.
            run_id = self.backend.submit_once(bound, files)
            need(isinstance(run_id, str) and re.fullmatch('[1-9][0-9]{0,19}', run_id))
            self.attempts.acknowledge_run(bound, run_id)
            return dict(bound, runID=run_id)
        if endpoint == '/v1/reports/receipt':
            need(set(body) == BINDING | {'runID'})
            need(isinstance(body['runID'], str) and re.fullmatch('[1-9][0-9]{0,19}', body['runID']))
            # Backend resolves run/source from its own protected attempt, not the
            # caller's plausible run ID; the authoritative reader verifies it.
            self.attempts.require_run(bound, body['runID'])
            result = self.backend.receipt(bound, body['runID'])
            need(result['state'] in {'accepted', 'pending'})
            response = dict(bound, runID=body['runID'], state=result['state'])
            if result['state'] == 'accepted':
                response['claimBase64'] = base64.b64encode(json.dumps(result['record'],
                    sort_keys=True, ensure_ascii=False, allow_nan=False).encode()).decode()
            return response
        raise ValueError('unknown companion endpoint')
