"""Offline export packaging only. No network, secrets, encryption or filing.

Pins identify bytes already reviewed in the app. A digest does not supply approval.
The existing protected runner must independently validate the resulting package.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import tempfile
import zipfile

# Mirrors the broker's admission rules for the shared archive: at most five photos
# per case, stored members only, no empty members, bounded expanded size. The
# single-package export carries one original and one outgoing.
MAX_PHOTOS_PER_CASE = 5
MAX_EXPANDED_BYTES = 64 * 1024 * 1024


class ExportRejected(ValueError):
    pass


def need(condition):
    if not condition:
        raise ExportRejected('export refused')


def pairs(items):
    result = {}
    for key, value in items:
        need(key not in result)
        result[key] = value
    return result


def read_at(directory, name, limit):
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=directory)
    try:
        info = os.fstat(fd)
        need(stat.S_ISREG(info.st_mode) and 0 < info.st_size <= limit)
        with os.fdopen(os.dup(fd), 'rb') as stream:
            data = stream.read(limit + 1)
        need(len(data) == info.st_size and len(data) <= limit)
        return data
    finally:
        os.close(fd)


def pack(directory, manifest_sha256, original_sha256, outgoing_sha256, output):
    for pin in (manifest_sha256, original_sha256, outgoing_sha256):
        need(isinstance(pin, str) and re.fullmatch('[0-9a-f]{64}', pin) is not None)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    root = os.open(directory, flags)
    originals = photos = None
    try:
        need(set(os.listdir(root)) == {'trial.json', 'originals', 'photos'})
        raw = read_at(root, 'trial.json', 65_536)
        need(hashlib.sha256(raw).hexdigest() == manifest_sha256)
        manifest = json.loads(raw, object_pairs_hook=pairs,
                              parse_constant=lambda _: (_ for _ in ()).throw(ExportRejected('export refused')))
        need(isinstance(manifest, dict) and set(manifest) == {'schemaVersion', 'report', 'originals'}
             and type(manifest['schemaVersion']) is int and manifest['schemaVersion'] == 1)
        # Full report field/policy validation belongs to approved_report.validate_package,
        # not this file copier. Admit only the exact single-photo inventory here.
        report = manifest['report']
        need(isinstance(report, dict) and isinstance(report.get('photos'), list) and len(report['photos']) == 1)
        need(isinstance(manifest['originals'], list) and len(manifest['originals']) == 1)
        original, photo = manifest['originals'][0], report['photos'][0]
        need(isinstance(original, dict) and set(original) == {'path', 'sha256'})
        need(isinstance(photo, dict) and set(photo) == {'path', 'sha256'})
        need(original['path'] in {'originals/photo-1.jpg', 'originals/photo-1.png'})
        need(photo['path'] == 'photos/approved-1.jpg')
        need(original['sha256'] == original_sha256 and photo['sha256'] == outgoing_sha256)
        originals = os.open('originals', flags, dir_fd=root)
        photos = os.open('photos', flags, dir_fd=root)
        original_name = original['path'].split('/')[1]
        need(set(os.listdir(originals)) == {original_name} and set(os.listdir(photos)) == {'approved-1.jpg'})
        original_bytes = read_at(originals, original_name, 25 * 1024 * 1024)
        outgoing_bytes = read_at(photos, 'approved-1.jpg', 1_100_000)
        need(hashlib.sha256(original_bytes).hexdigest() == original_sha256)
        need(hashlib.sha256(outgoing_bytes).hexdigest() == outgoing_sha256)
        need(original_bytes.startswith(b'\x89PNG\r\n\x1a\n') if original_name.endswith('.png')
             else original_bytes.startswith(b'\xff\xd8'))
        need(outgoing_bytes.startswith(b'\xff\xd8'))
        # The two photo members are the exact inventory admitted above; count them
        # against the shared admission cap instead of comparing a literal with it.
        photo_members = len(os.listdir(originals)) + len(os.listdir(photos))
        need(0 < photo_members <= MAX_PHOTOS_PER_CASE)
        need(len(raw) + len(original_bytes) + len(outgoing_bytes) <= MAX_EXPANDED_BYTES)
    finally:
        for fd in (photos, originals, root):
            if fd is not None:
                os.close(fd)
    output = Path(output)
    fd, temporary = tempfile.mkstemp(prefix='.workflow-export-', dir=output.parent)
    try:
        with os.fdopen(fd, 'w+b') as stream:
            with zipfile.ZipFile(stream, 'w', compression=zipfile.ZIP_STORED) as archive:
                for name, data in [('trial.json', raw), (original['path'], original_bytes), (photo['path'], outgoing_bytes)]:
                    entry = zipfile.ZipInfo(name, date_time=(1980, 1, 1, 0, 0, 0))
                    entry.external_attr = (stat.S_IFREG | 0o600) << 16
                    archive.writestr(entry, data)
            stream.flush()
            os.fsync(stream.fileno())
        # Atomic no-replace publication. Existing file or symlink is always refused.
        os.link(temporary, output)
    finally:
        os.unlink(temporary)
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--directory', required=True)
    parser.add_argument('--manifest-sha256', required=True)
    parser.add_argument('--original-sha256', required=True)
    parser.add_argument('--outgoing-sha256', required=True)
    parser.add_argument('--output', required=True)
    args = parser.parse_args()
    try:
        pack(args.directory, args.manifest_sha256, args.original_sha256, args.outgoing_sha256, args.output)
    except (ExportRejected, OSError, ValueError, KeyError, TypeError):
        raise SystemExit('WORKFLOW_EXPORT_REFUSED') from None
    print('WORKFLOW_EXPORT_PACKAGED_OFFLINE_ONLY')


if __name__ == '__main__':
    main()
