"""Fetch the pinned adzuki release (release.json) into Vendor/ (the Adzuki package beside it), checking its SHA-256.

Usage: uv run tools/adzuki/fetch.py

adzuki is private: `gh` downloads the asset with its own login, or on CI with GH_TOKEN (the ADZUKI_TOKEN secret).
Vendor/ then holds AdzukiFFI.xcframework/ and Sources/ (the Swift bindings and their packed reader).
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
VENDOR = HERE / 'Vendor'


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            h.update(block)
    return h.hexdigest()


def gh_download(release: dict, into: Path) -> Path:
    got = subprocess.run(['gh', 'release', 'download', release['tag'], '--repo', release['repo'],
                          '--pattern', release['asset'], '--dir', str(into)], capture_output=True, text=True)
    if got.returncode:
        raise RuntimeError(f"cannot download {release['asset']} {release['tag']}: {got.stderr.strip()}\n"
                           + access(release['repo']))
    return into / release['asset']


def access(repo: str) -> str:
    """What the token can see, to tell a missing release from a token without access to the repository."""
    if not (os.environ.get('GH_TOKEN') or os.environ.get('GITHUB_TOKEN')) and os.environ.get('CI'):
        return 'GH_TOKEN is empty: is the ADZUKI_TOKEN secret set?'
    seen = subprocess.run(['gh', 'api', f'repos/{repo}', '--jq', '.full_name'], capture_output=True, text=True)
    if seen.returncode:
        return (f'the token cannot see {repo} ({seen.stderr.strip()}): it needs access to that repository '
                'with Contents: Read-only')
    return f'the token sees {repo}; check the tag and asset in release.json'


def fetch(release: dict, vendor: Path = VENDOR, download=gh_download) -> bool:
    """Put the release in `vendor`; False when it is already there. Raises on a wrong checksum."""
    stamp = vendor / '.sha256'
    if stamp.is_file() and stamp.read_text().strip() == release['sha256']:
        return False
    with tempfile.TemporaryDirectory() as tmp:
        zipped = download(release, Path(tmp))
        got = sha256(zipped)
        if got != release['sha256']:
            raise ValueError(f"{release['asset']} {release['tag']}: SHA-256 {got}, release.json pins {release['sha256']}")
        with zipfile.ZipFile(zipped) as z:
            for name in z.namelist():
                if name.startswith('/') or '..' in Path(name).parts:
                    raise ValueError(f'unsafe path in {release["asset"]}: {name}')
            shutil.rmtree(vendor, ignore_errors=True)
            vendor.mkdir(parents=True)
            z.extractall(vendor)
    stamp.write_text(release['sha256'] + '\n')
    return True


def main() -> int:
    release = json.loads((HERE / 'release.json').read_text())
    fresh = fetch(release)
    print(f"adzuki {release['tag']}: {'fetched' if fresh else 'already there'} in {VENDOR.relative_to(HERE.parents[1])}")
    return 0


if __name__ == '__main__':
    sys.exit(main())
