import hashlib
import json
from pathlib import Path
import tempfile
import unittest
import zipfile

from pack_workflow_export import pack, ExportRejected


class WorkflowExportTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.export = self.root / 'export'
        (self.export / 'originals').mkdir(parents=True)
        (self.export / 'photos').mkdir()
        # Signature-only synthetic fixtures exercise the file copier, not JPEG decoding.
        self.original = b'\xff\xd8\xffsynthetic-original\xff\xd9'
        self.outgoing = b'\xff\xd8\xffsynthetic-outgoing\xff\xd9'
        self.oh = hashlib.sha256(self.original).hexdigest()
        self.ph = hashlib.sha256(self.outgoing).hexdigest()
        manifest = {'schemaVersion': 1, 'report': {
            'reportId': 'synthetic-report', 'text': 'דיווח סינתטי בלבד', 'subjectCode': '9000',
            'streetCode': '', 'streetName': '', 'houseNumber': '', 'locationDescription': 'synthetic location',
            'coordinateX': 220000, 'coordinateY': 630000,
            'photos': [{'path': 'photos/approved-1.jpg', 'sha256': self.ph}]},
            'originals': [{'path': 'originals/photo-1.jpg', 'sha256': self.oh}]}
        self.raw = json.dumps(manifest, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()
        self.mh = hashlib.sha256(self.raw).hexdigest()
        (self.export / 'trial.json').write_bytes(self.raw)
        (self.export / 'originals/photo-1.jpg').write_bytes(self.original)
        (self.export / 'photos/approved-1.jpg').write_bytes(self.outgoing)
        self.output = self.root / 'input.zip'

    def run_pack(self):
        return pack(self.export, self.mh, self.oh, self.ph, self.output)

    def test_exact_inventory_and_bytes_preserved(self):
        self.run_pack()
        with zipfile.ZipFile(self.output) as archive:
            self.assertEqual(set(archive.namelist()), {'trial.json', 'originals/photo-1.jpg', 'photos/approved-1.jpg'})
            self.assertEqual(archive.read('trial.json'), self.raw)
            self.assertEqual(archive.read('originals/photo-1.jpg'), self.original)
            self.assertEqual(archive.read('photos/approved-1.jpg'), self.outgoing)
        self.assertEqual(self.output.stat().st_mode & 0o777, 0o600)

    def test_changed_manifest_and_image_refuse(self):
        for path in ('trial.json', 'originals/photo-1.jpg', 'photos/approved-1.jpg'):
            item = self.export / path
            original = item.read_bytes()
            item.write_bytes(original + b'x')
            with self.assertRaises(ExportRejected):
                self.run_pack()
            self.assertFalse(self.output.exists())
            item.write_bytes(original)

    def test_extra_entries_refuse(self):
        for parent in (self.export, self.export / 'photos', self.export / 'originals'):
            extra = parent / 'extra.txt'
            extra.write_text('synthetic')
            with self.assertRaises(ExportRejected):
                self.run_pack()
            extra.unlink()

    def test_symlink_image_and_directory_refuse(self):
        image = self.export / 'photos/approved-1.jpg'
        image.unlink()
        outside = self.root / 'outside.jpg'
        outside.write_bytes(self.outgoing)
        image.symlink_to(outside)
        with self.assertRaises(OSError):
            self.run_pack()
        image.unlink()
        (self.export / 'photos').rmdir()
        (self.export / 'photos').symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(OSError):
            self.run_pack()

    def test_existing_output_is_never_replaced(self):
        self.output.write_bytes(b'keep')
        with self.assertRaises(FileExistsError):
            self.run_pack()
        self.assertEqual(self.output.read_bytes(), b'keep')
        self.output.unlink()
        target = self.root / 'target'
        target.write_bytes(b'keep')
        self.output.symlink_to(target)
        with self.assertRaises(FileExistsError):
            self.run_pack()
        self.assertEqual(target.read_bytes(), b'keep')

    def test_duplicate_json_key_refuses(self):
        raw = self.raw.replace(b'"schemaVersion":1', b'"schemaVersion":1,"schemaVersion":1')
        (self.export / 'trial.json').write_bytes(raw)
        with self.assertRaises(ExportRejected):
            pack(self.export, hashlib.sha256(raw).hexdigest(), self.oh, self.ph, self.output)


if __name__ == '__main__':
    unittest.main()
