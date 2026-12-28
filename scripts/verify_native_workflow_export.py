"""Synthetic-only host qualification of native export against the actual pinned runner.

No network, secret, encryption, municipal adapter or workflow dispatch exists here.
The only API is synthetic. This does not authenticate a production receipt.
"""
import argparse
import hashlib
import importlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile

from pack_workflow_export import pack

PINNED_SOURCE = '6d8772a6f59b722e8ddc211f35da46b507c6f4ca'


def need(value):
    if not value:
        raise ValueError('synthetic qualification refused')


def qualify(directory, source_checkout, result_path):
    root = Path(directory)
    with (root / 'trial.json').open('rb') as stream:
        raw = stream.read(65_537)
    need(0 < len(raw) <= 65_536)
    manifest = json.loads(raw)
    # Fail closed on real inputs. This helper must never become a production broker.
    need(manifest.get('report', {}).get('reportId') == 'synthetic-report')
    need(manifest['report'].get('text') == 'דיווח סינתטי בלבד')
    original = manifest['originals'][0]
    photo = manifest['report']['photos'][0]
    mh = hashlib.sha256(raw).hexdigest()
    with tempfile.TemporaryDirectory(prefix='synthetic-workflow-') as temporary:
        temporary = Path(temporary)
        archive = subprocess.check_output(['git', '-C', str(source_checkout), 'archive', PINNED_SOURCE, 'scripts'])
        source = temporary / 'pinned-source'
        source.mkdir()
        with tarfile.open(fileobj=io.BytesIO(archive)) as files:
            for member in files:
                parts = Path(member.name).parts
                need(parts and parts[0] == 'scripts' and '..' not in parts and not Path(member.name).is_absolute())
                target = source / member.name
                if member.isdir():
                    target.mkdir(parents=True, exist_ok=True)
                else:
                    need(member.isfile())
                    target.parent.mkdir(parents=True, exist_ok=True)
                    with target.open('xb') as output:
                        output.write(files.extractfile(member).read())
        sys.path.insert(0, str(source / 'scripts'))
        try:
            actual = importlib.import_module('approved_report')
            package = temporary / 'input.zip'
            pack(root, mh, original['sha256'], photo['sha256'], package)
            validated, outgoing = actual.validate_package(package, dict(trialSha256=mh,
                originalSha256=original['sha256'], outgoingSha256=photo['sha256']))
            claim_path = temporary / 'claim.json'

            class Claim:
                def __init__(self):
                    self.reserved = False

                def save(self, record):
                    data = json.dumps(record, ensure_ascii=False, sort_keys=True, allow_nan=False).encode()
                    if not self.reserved:
                        with claim_path.open('xb') as output:
                            output.write(data); output.flush(); os.fsync(output.fileno())
                        self.reserved = True
                    else:
                        staging = temporary / 'claim-next.json'
                        with staging.open('xb') as output:
                            output.write(data); output.flush(); os.fsync(output.fileno())
                        os.replace(staging, claim_path)

            class SyntheticAPI:
                creates = attaches = 0

                def preflight(self, reports):
                    need(len(reports) == 1 and reports[0] == validated['report'])

                def create(self, report):
                    need(json.loads(claim_path.read_bytes())['state'] == 'creating')
                    self.creates += 1
                    return dict(CaseIdInCRM='0', WebCaseIdInCRM='synthetic-web-receipt')

                def attach(self, case, report, attachment):
                    state = json.loads(claim_path.read_bytes())
                    need(state['state'] == 'attaching' and state['photos'][0]['state'] == 'attaching')
                    need(hashlib.sha256(outgoing[attachment['path']]).hexdigest() == attachment['sha256'])
                    self.attaches += 1
                    return True

            api = SyntheticAPI()
            result = actual.execute(validated, lambda _: Claim(), api, lambda: None, '7')
            need(result['state'] == 'complete' and result['noReplay'] is True)
            need(api.creates == api.attaches == 1)
            try:
                actual.execute(validated, lambda _: Claim(), api, lambda: None, '8')
            except FileExistsError:
                pass
            else:
                raise ValueError('synthetic replay not refused')
            need(api.creates == api.attaches == 1)
            # A synthetic fixture only, for independent native receipt-import checks.
            fd = os.open(result_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
            with os.fdopen(fd, 'wb') as output:
                output.write(json.dumps(result, ensure_ascii=False, sort_keys=True, allow_nan=False).encode())
        finally:
            sys.path.pop(0)
    return PINNED_SOURCE


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', required=True)
    parser.add_argument('--source-checkout', required=True)
    parser.add_argument('--result', required=True)
    args = parser.parse_args()
    try:
        qualify(args.directory, args.source_checkout, args.result)
    except Exception:
        raise SystemExit('SYNTHETIC_WORKFLOW_QUALIFICATION_REFUSED') from None
    print('SYNTHETIC_WORKFLOW_EXPORT_VALIDATED_NO_CITY')


if __name__ == '__main__':
    main()
