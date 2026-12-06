import importlib.util,pathlib,unittest
spec=importlib.util.spec_from_file_location("package",pathlib.Path(__file__).resolve().parents[1]/"scripts/package.py")
m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
class PackageTest(unittest.TestCase):
    def test_abi(self):
        for abi,(c,machine) in m.ABIS.items():
            data=bytearray(64); data[:4]=b"\x7fELF"; data[4]=c; data[5]=1; data[18:20]=machine.to_bytes(2,"little")
            m.check_elf(data,abi)
            with self.assertRaises(ValueError): m.check_elf(data,"arm64-v8a" if c==1 else "armeabi-v7a")
    def test_no_updater(self):
        self.assertFalse(any("vdlu" in n or "webroot" in n for n in m.STATIC))
        self.assertEqual(set(m.TOOLS),{"tvddropbear","dropbearkey","sftp-server","rsync"})

    def test_magisk_manifest_excludes_meta_inf(self):
        # Runtime extraction omits META-INF; verify packer retains this contract.
        source=pathlib.Path(m.__file__).read_text()
        self.assertIn('if not n.startswith("META-INF/")',source)

    def test_entrypoints_executable_after_install(self):
        root=pathlib.Path(m.__file__).resolve().parents[1]
        customize=(root/"module/customize.sh").read_text()
        for n in ("tvddctl","service.sh","action.sh","uninstall.sh"):
            self.assertIn(n,m.EXECUTABLE); self.assertIn(n,m.STATIC)
            self.assertIn(f'set_perm "$MODPATH/{n}" 0 0 0755',customize)
        self.assertIn('set_perm_recursive "$MODPATH/bin" 0 0 0755 0755',customize)
        for n in ("service.sh","action.sh","uninstall.sh"):
            self.assertIn('/system/bin/sh "$MODDIR/tvddctl"',(root/"module"/n).read_text())

    def test_runtime_elf_gate(self):
        self.assertEqual(m.INTERP["armeabi-v7a"],b"/system/bin/linker")
        self.assertEqual(m.MAX_API,28)
        self.assertLessEqual(m.ALLOWED_NEEDED,{"libc.so","libdl.so","libm.so"})

    def test_testing_version_scheme(self):
        prop=(pathlib.Path(m.__file__).resolve().parents[1]/"module/module.prop").read_text()
        self.assertRegex(prop,r"(?m)^version=v[0-9]+\.[0-9]+\.[0-9]+(-testing\.[0-9]+)?$")
