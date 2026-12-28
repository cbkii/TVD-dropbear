#!/usr/bin/env python3
"""Build or independently verify the two script-only A4 Magisk archives."""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
COMMON = ('module.prop', 'customize.sh', 'service.sh', 'README.md')
MODULES = {
    'a4_adb_early': COMMON + ('post-fs-data.sh', 'dongle.sh', 'playback.sh'),
    'a4_media_rm_compat': COMMON + ('action.sh', 'uninstall.sh', 'a4-ram-guard.sh',
                                    'a4rg-daemon.sh', 'sepolicy.rule'),
}
POLICY = 'bfc3af208343913b1bf1341bdfa3ae42427d3a84e5787f151f951709492434bb'


def sha(data):
    return hashlib.sha256(data).hexdigest()


def build(directory, key, revision):
    """Read only the explicit manifest. A stray file must fail review, even if ignored by Git."""
    if not re.fullmatch('[0-9a-f]{40}', revision):
        raise ValueError('Expected a full source commit')
    if directory.is_symlink() or {p.name for p in directory.iterdir()} != set(MODULES[key]):
        raise ValueError(f'Unexpected or missing files in {key}')
    files = {}
    for name in MODULES[key]:
        path = directory / name
        if path.is_symlink() or not path.is_file():
            raise ValueError(f'Unsafe module entry: {name}')
        data = path.read_bytes()
        if not data.endswith(b'\n') or b'\r' in data or b'\0' in data:
            raise ValueError(f'Expected LF text in {name}')
        files[name] = data
    if 'sepolicy.rule' in files and sha(files['sepolicy.rule']) != POLICY:
        raise ValueError('Unexpected A4 media policy')
    props = {}
    for line in files['module.prop'].decode().splitlines():
        name, _, value = line.partition('=')
        if name in props or not value:
            raise ValueError('Invalid or duplicate module property')
        props[name] = value
    if set(props) != {'id','name','version','versionCode','author','description'} or props['id'] != key:
        raise ValueError('Unexpected module identity or property')
    version = props['version']
    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){2}-a4\.[0-9]+', version) or not re.fullmatch('[1-9][0-9]*', props['versionCode']):
        raise ValueError('Invalid module version')
    meta = dict(module=key, version=version, source_sha=revision,
                sha256={name: sha(data) for name, data in files.items()})
    files['PROVENANCE.json'] = (json.dumps(meta, sort_keys=True, indent=2) + '\n').encode()
    out = io.BytesIO()
    with zipfile.ZipFile(out, 'w', compression=zipfile.ZIP_STORED) as archive:
        for name, data in sorted(files.items()):
            entry = zipfile.ZipInfo(name, (1980, 1, 1, 0, 0, 0))
            entry.create_system = 3
            entry.external_attr = (0o100755 if name.endswith('.sh') else 0o100644) << 16
            archive.writestr(entry, data)
    return f'{key}-v{version}.zip', out.getvalue()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, default=ROOT / 'dist')
    parser.add_argument('--verify', action='store_true', help='Compare existing assets to this checkout')
    args = parser.parse_args()
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()
    expected = {}
    for key in MODULES:
        name, data = build(ROOT / 'modules' / key, key, revision)
        expected[name] = data
        expected[name + '.sha256'] = f'{sha(data)}  {name}\n'.encode()
    if not args.verify:
        args.out.mkdir(parents=True, exist_ok=True)
        for name, data in expected.items():
            path = args.out / name
            if path.is_symlink():
                raise ValueError('Refusing symlink output')
            path.write_bytes(data)
    if {p.name for p in args.out.glob('a4_*')} != set(expected):
        raise ValueError('Unexpected or missing A4 assets')
    for name, data in expected.items():
        path = args.out / name
        if path.is_symlink() or path.read_bytes() != data:
            raise ValueError(f'Asset mismatch: {name}')
        if name.endswith('.zip'):
            print(sha(data), name)


if __name__ == '__main__':
    main()
