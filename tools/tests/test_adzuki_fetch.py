"""The adzuki release is used only when its checksum is the pinned one."""
from pathlib import Path
import hashlib
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'adzuki'))
import fetch


def make_zip(into: Path, names) -> Path:
    path = into / 'AdzukiFFI.zip'
    with zipfile.ZipFile(path, 'w') as z:
        for name in names:
            z.writestr(name, 'x')
    return path


class FetchTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.src = self.tmp / 'src'
        self.src.mkdir()
        self.vendor = self.tmp / 'Vendor'

    def release(self, zipped):
        return dict(repo='o/r', tag='v1', asset='AdzukiFFI.zip', sha256=hashlib.sha256(zipped.read_bytes()).hexdigest())

    def test_unpacks_once_and_then_keeps_it(self):
        zipped = make_zip(self.src, ['AdzukiFFI.xcframework/Info.plist', 'Sources/adzuki_ffi.swift'])
        calls = []

        def download(release, into):
            calls.append(release['tag'])
            return zipped

        release = self.release(zipped)
        self.assertTrue(fetch.fetch(release, self.vendor, download))
        self.assertTrue((self.vendor / 'Sources' / 'adzuki_ffi.swift').is_file())
        self.assertFalse(fetch.fetch(release, self.vendor, download))
        self.assertEqual(calls, ['v1'])

    def test_a_different_checksum_is_refused_and_keeps_the_old_one(self):
        zipped = make_zip(self.src, ['Sources/a.swift'])
        good = self.release(zipped)
        fetch.fetch(good, self.vendor, lambda r, i: zipped)
        bad = dict(good, sha256='0' * 64, tag='v2')
        with self.assertRaises(ValueError):
            fetch.fetch(bad, self.vendor, lambda r, i: zipped)
        self.assertEqual((self.vendor / '.sha256').read_text().strip(), good['sha256'])

    def test_paths_outside_the_folder_are_refused(self):
        good = make_zip(self.src, ['Sources/a.swift'])
        fetch.fetch(self.release(good), self.vendor, lambda r, i: good)
        evil_dir = self.tmp / 'evil'
        evil_dir.mkdir()
        zipped = make_zip(evil_dir, ['../evil.swift'])
        with self.assertRaises(ValueError):
            fetch.fetch(self.release(zipped), self.vendor, lambda r, i: zipped)
        self.assertFalse((self.tmp / 'evil.swift').exists())
        self.assertTrue((self.vendor / 'Sources' / 'a.swift').is_file())


if __name__ == '__main__':
    unittest.main()
