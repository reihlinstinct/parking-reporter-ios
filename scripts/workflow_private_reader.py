"""Protected host-side authoritative private-primary reader for iOS.

No dispatch, filing, credential provisioning or automatic retry. Credentials and
claim decryption stay on the protected host, never in the iOS binary. This reader
uses the owning Android source's authenticated decryptor, after checking its exact
Git commit. Fixed GitHub destinations, no redirects, bounded bytes, exact Git blob
identity and explicit pending/accepted outcomes. Errors and 404s never mean absent.
"""
import base64
import hashlib
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import sys
import urllib.error
import urllib.request

PUBLIC_REPO = 'reihlinstinct/parking-reporter-app'
PRIVATE_REPO = 'reihlinstinct/parking-reports'
OWNER_ID = 337939899
REPO_ID = 1411863751
MAX_RECORD = 1024 * 1024


class ReceiptUnavailable(ValueError):
    pass


def need(value):
    if not value:
        raise ReceiptUnavailable('authoritative receipt unavailable; hold without replay')


def pairs(items):
    result = {}
    for key, value in items:
        need(key not in result)
        result[key] = value
    return result


def strict(raw):
    need(isinstance(raw, bytes) and 0 < len(raw) <= 2 * MAX_RECORD)
    return json.loads(raw, object_pairs_hook=pairs,
                      parse_constant=lambda _: need(False))


def hex_value(value, count):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{%d}' % count, value) is not None


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        raise ReceiptUnavailable('redirect refused')


class GitHubReadOnly:
    """Token is host-injected and never serialized or included in exceptions."""
    def __init__(self, token, opener=None):
        need(isinstance(token, str) and bool(token.strip()))
        self._token = token
        self._opener = opener or urllib.request.build_opener(NoRedirect())

    def get(self, repo, path):
        need(repo in {PUBLIC_REPO, PRIVATE_REPO})
        need(isinstance(path, str) and (path == '' or path.startswith('/')) and '..' not in path
             and '?' not in path and '#' not in path)
        request = urllib.request.Request('https://api.github.com/repos/' + repo + path,
            headers={'Authorization': 'Bearer ' + self._token,
                     'Accept': 'application/vnd.github+json', 'X-GitHub-Api-Version': '2022-11-28'})
        try:
            with self._opener.open(request, timeout=45) as response:
                need(response.status == 200)
                return 200, strict(response.read(2 * MAX_RECORD + 1))
        except urllib.error.HTTPError as error:
            if error.code == 404:
                return 404, None
            raise ReceiptUnavailable('private source access failed; not absence') from None
        except Exception:
            raise ReceiptUnavailable('private source unavailable; not absence') from None


def load_owner_decryptor(checkout, source_sha):
    """Execute only a separately qualified exact source checkout, never package code.

    The caller supplies its qualified source pin. A random commit is not qualified
    by this comparison alone. No credentials or records are read by this loader.
    """
    need(hex_value(source_sha, 40))
    root = Path(checkout).resolve()
    head = subprocess.check_output(['git', '-C', str(root), 'rev-parse', 'HEAD'], text=True).strip()
    need(head == source_sha)
    status = subprocess.check_output(['git', '-C', str(root), 'status', '--porcelain'], text=True)
    need(not status)
    sys.path.insert(0, str(root / 'scripts'))
    try:
        spec = importlib.util.spec_from_file_location('ios_owner_claim_reader', root / 'scripts/approved_batch_history.py')
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        return module.decrypt_claim
    finally:
        sys.path.pop(0)


def read_primary(read, decrypt, password, *, expected, manifest_bytes):
    """Read fixed private primary claim and bind it to an exact approved run.

    expected is protected broker state, not untrusted HTTP request content:
    runID, sourceSHA, originalSHA256, outgoingSHA256, manifestSHA256, reportID.
    Returns {state: pending|accepted, record, blobSHA, runID}.
    This reader never proves absence from a 404. A claim pointer is held, not followed to an unbound original. Aggregate
    schemaVersion2 is recognized and only the exact matching case slot is read.
    """
    need(set(expected) == {'runID', 'sourceSHA', 'originalSHA256', 'outgoingSHA256',
                           'manifestSHA256', 'reportID'})
    run = expected['runID']
    need(isinstance(run, str) and re.fullmatch('[1-9][0-9]{0,19}', run) is not None)
    need(hex_value(expected['sourceSHA'], 40))
    for key in ('originalSHA256', 'outgoingSHA256', 'manifestSHA256'):
        need(hex_value(expected[key], 64))
    need(0 < len(manifest_bytes) <= 65536)
    need(isinstance(expected['reportID'], str) and re.fullmatch('[A-Za-z0-9-]{1,200}', expected['reportID']))
    need(hashlib.sha256(manifest_bytes).hexdigest() == expected['manifestSHA256'])
    manifest = strict(manifest_bytes)
    need(manifest.get('schemaVersion') == 1 and manifest['report']['reportId'] == expected['reportID'])
    need(len(manifest['originals']) == len(manifest['report']['photos']) == 1)
    need(manifest['originals'][0]['sha256'] == expected['originalSHA256'])
    need(manifest['report']['photos'][0]['sha256'] == expected['outgoingSHA256'])
    code, repository = read.get(PRIVATE_REPO, '')
    need(code == 200 and repository.get('private') is True and repository.get('full_name') == PRIVATE_REPO)
    code, metadata = read.get(PUBLIC_REPO, '/actions/runs/' + run)
    need(code == 200 and str(metadata.get('id')) == run and metadata.get('run_attempt') == 1)
    need(metadata.get('event') == 'workflow_dispatch' and metadata.get('head_sha') == expected['sourceSHA'])
    need(metadata.get('repository', {}).get('id') == REPO_ID
         and metadata['repository'].get('full_name') == PUBLIC_REPO)
    need(metadata.get('actor', {}).get('id') == OWNER_ID
         and metadata.get('triggering_actor', {}).get('id') == OWNER_ID)
    need(metadata.get('path') == '.github/workflows/submission-branch.yml')
    need(metadata.get('head_repository', {}).get('full_name') == PUBLIC_REPO)
    need(metadata.get('head_branch') == 'submission/' + expected['originalSHA256'][:24])
    code, body = read.get(PRIVATE_REPO, '/contents/api-trials/' + expected['originalSHA256'] + '.aesgcm')
    if code == 404:
        # GitHub can hide authorization failures behind 404. Without an
        # independently complete private tree, absence is not established.
        raise ReceiptUnavailable('claim not readable; absence unproven, hold without replay')
    need(code == 200 and body.get('type') == 'file' and body.get('encoding') == 'base64')
    need(body.get('path') == 'api-trials/' + expected['originalSHA256'] + '.aesgcm')
    need(isinstance(body.get('content'), str) and len(body['content']) <= 2 * MAX_RECORD)
    blob = base64.b64decode(''.join(body['content'].split()), validate=True)
    need(0 < len(blob) <= MAX_RECORD + 128 and body.get('size') == len(blob))
    oid = hashlib.sha1(b'blob ' + str(len(blob)).encode() + b'\0' + blob).hexdigest()
    need(body.get('sha') == oid)
    record = strict(decrypt(blob, password))
    need(isinstance(record, dict) and record.get('noReplay') is True and record.get('runId') == run)
    if record.get('schemaVersion') == 2:
        need(record.get('sharedOriginalSha256') == expected['originalSHA256'])
        need(isinstance(record.get('cases'), dict) and 2 <= len(record['cases']) <= 100)
        record = record['cases'].get(expected['reportID'])
        need(isinstance(record, dict))
    need(record.get('schemaVersion') == 1 and record.get('noReplay') is True and record.get('runId') == run)
    if 'primaryOriginalSha256' in record:
        raise ReceiptUnavailable('secondary pointer is held; primary identity must be independently bound')
    need(record.get('manifest') == manifest)
    need(record.get('state') in {'reserved', 'creating', 'created', 'attaching', 'complete'})
    result = {'state': 'pending', 'runID': run, 'blobSHA': oid, 'record': record}
    if record['state'] != 'complete':
        return result
    need(record.get('municipalCreateAccepted') is True and record.get('photosAttached') is True)
    need(record.get('photos') == [{'sha256': expected['outgoingSHA256'], 'state': 'attached'}])
    case = record.get('case')
    need(isinstance(case, dict))
    crm, web = case.get('CaseIdInCRM'), case.get('WebCaseIdInCRM')
    need(isinstance(crm, str) and bool(crm.strip()) and isinstance(web, str) and bool(web.strip()))
    need(bool(crm.strip('0- \t\r\n')) or bool(web.strip('0- \t\r\n')))
    result['state'] = 'accepted'
    return result
