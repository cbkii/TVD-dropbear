"""Offline verification. Installer code runs only against a synthetic Magisk directory."""
from hashlib import sha256
from pathlib import Path
import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

from fixtures import MODULE

ROOT = MODULE.parents[1]
sys.path.insert(0, str(ROOT / 'scripts'))
import package_a4 as package

REV = 'a' * 40


class Packages(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_independent_artifacts(self):
        for key, manifest in package.MODULES.items():
            path = ROOT/'modules'/key
            name, data = package.build(path, key, REV)
            self.assertEqual((name, data), package.build(path, key, REV))
            self.assertTrue(name.startswith(key+'-v'))
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                self.assertIsNone(z.testzip())
                self.assertEqual(sorted(z.namelist()), sorted((*manifest, 'PROVENANCE.json')))
                self.assertIn(('id='+key).encode(), z.read('module.prop').splitlines())
                meta = json.loads(z.read('PROVENANCE.json'))
                self.assertEqual(meta['source_sha'], REV)
                self.assertEqual(meta['module'], key)
                self.assertEqual(meta['sha256'], {n: sha256(z.read(n)).hexdigest() for n in manifest})
                for n in manifest:
                    self.assertEqual(z.read(n), (path/n).read_bytes())
                    self.assertEqual(z.getinfo(n).external_attr >> 16,
                                     0o100755 if n.endswith('.sh') else 0o100644)

    def test_extra_file_symlink_and_security_policy_drift(self):
        key = 'a4_media_rm_compat'
        path = shutil.copytree(ROOT/'modules'/key, self.root/key)
        extra = path/'config.conf'
        extra.touch()
        with self.assertRaises(ValueError):
            package.build(path, key, REV)
        extra.unlink()
        policy = path/'sepolicy.rule'
        original = policy.read_bytes()
        policy.write_bytes(original + b'\n')
        with self.assertRaises(ValueError):
            package.build(path, key, REV)
        policy.unlink()
        policy.symlink_to(ROOT/'modules'/key/'sepolicy.rule')
        with self.assertRaises(ValueError):
            package.build(path, key, REV)

    def test_post_download_corruption(self):
        cmd = [sys.executable, str(ROOT/'scripts/package_a4.py'), '--out', str(self.root)]
        subprocess.run(cmd, check=True, capture_output=True)
        subprocess.run(cmd+['--verify'], check=True)
        next(self.root.glob('*.zip')).write_bytes(b'broken')
        self.assertNotEqual(subprocess.run(cmd+['--verify'], capture_output=True).returncode, 0)

    def test_stable_promotion_only_approved_bytes(self):
        # Stand in for gh release download using a local fixture repository.
        src = self.root/'assets'
        src.mkdir()
        (self.root/'dist').mkdir()
        env = dict(os.environ, TESTING_TAG='v1.0.0-testing.1', APPROVED_ADB='', APPROVED_RAM='',
                   PATH=str(self.root)+os.pathsep+os.environ['PATH'])
        gh = self.root/'gh'
        gh.write_text("""#!/bin/sh
set -eu
[ "$1 $2" = 'release download' ]
while [ "$#" -gt 0 ]; do
    if [ "$1" = --pattern ]; then shift; cp "assets/$1" dist/; fi
    shift
done
""")
        gh.chmod(0o700)
        (self.root/'modules').symlink_to(ROOT/'modules')
        def run():
            return subprocess.run(['bash', str(ROOT/'scripts/promote-a4.sh')], cwd=self.root,
                                  env=env, capture_output=True, timeout=8).returncode
        self.assertEqual(run(), 0)
        self.assertFalse(list((self.root/'dist').iterdir()))
        for key, var in [('a4_adb_early','APPROVED_ADB'),('a4_media_rm_compat','APPROVED_RAM')]:
            name, data = package.build(ROOT/'modules'/key, key, REV)
            (src/name).write_bytes(data)
            digest = sha256(data).hexdigest()
            (src/(name+'.sha256')).write_text(f'{digest}  {name}\n')
            env[var] = '0'*64
            self.assertNotEqual(run(), 0)
            env[var] = digest
            self.assertEqual(run(), 0)
            self.assertEqual((self.root/'dist'/name).read_bytes(), data)


class Installer(unittest.TestCase):
    def install(self, extra='', secure='1', missing=False):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = shutil.copytree(MODULE, Path(temp.name)/'stage')
        names = ['org.xbmc.kodi','com.cbkii.redmoontv','com.stremio.one','dev.vodik7.tvquickactions']
        if missing:
            names.pop()
        rows = '\n'.join(f'package:{n} uid:{11501+i}' for i,n in enumerate(names))
        src = (path/'customize.sh').read_text().replace('/data/adb/modules/',temp.name+'/')
        shell = """
abort() { echo "$*" >&2; exit 1; }
ui_print() { :; }
set_perm() { :; }
settings() { echo 1; }
timeout() { printf '%s\\n' "$ROWS"; }
getprop() {
    case "$1" in
      ro.product.device) echo xiaoyushan;;
      ro.product.name) echo xiaoyushan_emT;;
      ro.hardware|ro.board.platform) echo m7322;;
      ro.build.version.sdk) echo 28;;
      ro.build.fingerprint) echo Toshiba/xiaoyushan_emT/xiaoyushan:9/PTMR.190127.037/01.03.00.03:user/release-keys;;
      ro.adb.secure) echo "$SECURE";;
    esac
}
getenforce() { echo Enforcing; }
"""
        result = subprocess.run(['busybox','sh','-c',shell+src], cwd=path, timeout=6,
                                env=dict(os.environ, MODPATH=str(path), MAGISK_VER_CODE='26000',
                                         BOOTMODE='true', ROWS=rows+'\n'+extra, SECURE=secure),
                                capture_output=True)
        return result.returncode, path

    def test_synthetic_uid_binding(self):
        rc, path = self.install()
        self.assertEqual(rc, 0)
        self.assertFalse((path/'playback.off').exists())
        for f in ['service.sh','playback.sh']:
            self.assertNotRegex((path/f).read_text(), '@[A-Z]+@')
            self.assertIn('/acct/uid_11503/', (path/f).read_text())
            subprocess.run(['busybox','sh','-n',str(path/f)], check=True)
        self.assertIn('maintain com.cbkii.redmoontv 11502', (path/'playback.sh').read_text())

    def test_insecure_ambiguous_and_missing(self):
        self.assertNotEqual(self.install(secure='0')[0], 0)
        self.assertNotEqual(self.install(extra='package:org.xbmc.kodi uid:11544')[0], 0)
        rc, path = self.install(missing=True)
        self.assertEqual(rc, 0)
        self.assertTrue((path/'playback.off').exists())
