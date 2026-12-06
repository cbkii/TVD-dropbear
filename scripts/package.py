#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Assemble an allowlisted Magisk ZIP from newly built ARM binaries."""
import argparse, hashlib, json, pathlib, subprocess, zipfile, re
ROOT = pathlib.Path(__file__).resolve().parents[1]
MOD = ROOT / "module"
STATIC = ("module.prop", "customize.sh", "service.sh", "action.sh", "uninstall.sh",
          "tvddctl", "common/config.default", "common/profile.default", "common/vddropbear.sh",
          ".vd/sha256-gate.sh", "META-INF/com/google/android/update-binary",
          "META-INF/com/google/android/updater-script",
          "licenses/dropbear-LICENSE", "licenses/libtomcrypt-LICENSE",
          "licenses/openssh-LICENSE", "licenses/rsync-COPYING", "licenses/zlib-LICENSE")
TOOLS = ("tvddropbear", "dropbearkey", "sftp-server", "rsync")
ABIS = {"armeabi-v7a": (1, 40), "arm64-v8a": (2, 183)}
def digest(data): return hashlib.sha256(data).hexdigest()
def check_elf(data, abi):
    elfclass, machine = ABIS[abi]
    if len(data) < 64 or data[:4] != b"\x7fELF" or data[4] != elfclass or data[5] != 1 or int.from_bytes(data[18:20], "little") != machine:
        raise ValueError("wrong ELF ABI: " + abi)
# Packaged-artefact ELF gate: machine, Android interpreter, allowlisted bionic
# libraries and the NDK "Android" note API level (must run on API 28).
INTERP = {"armeabi-v7a": b"/system/bin/linker", "arm64-v8a": b"/system/bin/linker64"}
ALLOWED_NEEDED = {"libc.so", "libdl.so", "libm.so"}
MAX_API = 28
def elf_info(data):
    import struct
    is64 = data[4] == 2
    E = "<"
    if is64:
        phoff, = struct.unpack_from(E+"Q", data, 32); phentsize, phnum = struct.unpack_from(E+"HH", data, 54)
    else:
        phoff, = struct.unpack_from(E+"I", data, 28); phentsize, phnum = struct.unpack_from(E+"HH", data, 42)
    phdrs = []
    for i in range(phnum):
        o = phoff + i*phentsize
        if is64:
            typ, flags, off, vaddr, paddr, filesz, memsz, align = struct.unpack_from(E+"IIQQQQQQ", data, o)
        else:
            typ, off, vaddr, paddr, filesz, memsz, flags, align = struct.unpack_from(E+"IIIIIIII", data, o)
        phdrs.append((typ, off, vaddr, filesz))
    def v2o(v):
        for typ, off, vaddr, filesz in phdrs:
            if typ == 1 and vaddr <= v < vaddr + filesz: return off + v - vaddr
        raise ValueError("unmapped address")
    info = {"interp": None, "needed": [], "api": None, "pie": int.from_bytes(data[16:18], "little") == 3}
    for typ, off, vaddr, filesz in phdrs:
        if typ == 3:
            info["interp"] = data[off:off+filesz].rstrip(b"\0")
        elif typ == 4:
            o = off
            while o + 12 <= off + filesz:
                namesz, descsz, ntype = struct.unpack_from(E+"III", data, o)
                name = data[o+12:o+12+namesz].rstrip(b"\0")
                d = o + 12 + ((namesz + 3) & ~3)
                if name == b"Android" and ntype == 1 and descsz >= 4:
                    info["api"], = struct.unpack_from(E+"I", data, d)
                o = d + ((descsz + 3) & ~3)
        elif typ == 2:
            ent, fmt = (16, "qQ") if is64 else (8, "iI")
            dyn = [struct.unpack_from(E+fmt, data, off+i) for i in range(0, filesz, ent)]
            strtab = v2o(next(v for t, v in dyn if t == 5))
            for t, v in dyn:
                if t == 1:
                    end = data.index(b"\0", strtab + v)
                    info["needed"].append(data[strtab+v:end].decode())
    return info
def check_runtime(data, abi, name):
    info = elf_info(data)
    if info["interp"] != INTERP[abi]: raise ValueError(f"{name}: interpreter {info['interp']!r}")
    if not info["pie"]: raise ValueError(f"{name}: not PIE")
    extra = set(info["needed"]) - ALLOWED_NEEDED
    if extra: raise ValueError(f"{name}: unexpected libraries {sorted(extra)}")
    if info["api"] is None or info["api"] > MAX_API: raise ValueError(f"{name}: Android API note {info['api']}")
    return info
EXECUTABLE = ("tvddctl", "customize.sh", "service.sh", "action.sh", "uninstall.sh",
              "common/vddropbear.sh", ".vd/sha256-gate.sh", "META-INF/com/google/android/update-binary")
def main():
    p = argparse.ArgumentParser()
    p.add_argument("--abi", choices=ABIS, required=True)
    p.add_argument("--out", type=pathlib.Path, default=ROOT/"dist")
    a = p.parse_args()
    items = {n:(MOD/n).read_bytes() for n in STATIC}
    for n in STATIC:
        if b"\r" in items[n]: raise ValueError(f"{n}: CR line endings break Android shells")
    for n in ("LICENSE","NOTICE","THIRD-PARTY-NOTICES.md"):
        items[n] = (ROOT/n).read_bytes()
    binaries = {}
    for n in TOOLS:
        path = f"bin/{a.abi}/{n}"
        data = (MOD/path).read_bytes()
        check_elf(data,a.abi)
        rt = check_runtime(data, a.abi, n)
        items[path] = data
        binaries[n] = {"sha256":digest(data),"size":len(data),"target_api":rt["api"],"interp":rt["interp"].decode(),"needed":rt["needed"]}
    # Single ABI in each ZIP. Explicit build provenance, not a claim of bitwise reproducibility.
    sha = subprocess.check_output(["git","rev-parse","HEAD"], cwd=ROOT,text=True).strip()
    source_hashes = (ROOT/"build/bundles/source-sha256.txt").read_text()
    source_revision = (ROOT/"build/dropbear.commit").read_text().strip()
    info = {"components":{"dropbear":"2026.94","rsync":"3.5.2","openssh":"10.4p1","zlib":"1.4"},"source_sha":sha,"abi":a.abi,"dropbear_commit":source_revision,"bundle_source_hashes":source_hashes,
            "ndk":"27.0.12077973","binaries":binaries}
    items["bin/PROVENANCE.json"] = (json.dumps(info,indent=2)+"\n").encode()
    items["manifest.sha256"] = "".join(digest(data)+"  "+n+"\n" for n,data in sorted(items.items()) if not n.startswith("META-INF/")).encode()
    version = re.search(r"^version=(.+)$",items["module.prop"].decode(),re.M).group(1)
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+(?:-testing\.[0-9]+)?",version): raise ValueError("invalid version")
    a.out.mkdir(parents=True,exist_ok=True)
    out = a.out/f"TVD-dropbear-{version}-{a.abi}.zip"
    with zipfile.ZipFile(out,"w",compression=zipfile.ZIP_DEFLATED,compresslevel=9) as z:
        for name,data in sorted(items.items()):
            meta=zipfile.ZipInfo(name,date_time=(2020,1,1,0,0,0))
            meta.create_system=3; meta.compress_type=zipfile.ZIP_DEFLATED
            executable = name in EXECUTABLE or name.startswith("bin/"+a.abi+"/")
            meta.external_attr=(0o100755 if executable else 0o100644)<<16
            z.writestr(meta,data)
    with zipfile.ZipFile(out) as z:
        assert z.testzip() is None and set(z.namelist()) == set(items)
        for name,data in items.items(): assert z.read(name)==data
        for info in z.infolist():
            mode = info.external_attr >> 16
            want = 0o100755 if (info.filename in EXECUTABLE or info.filename.startswith("bin/"+a.abi+"/")) else 0o100644
            if mode != want: raise ValueError(f"{info.filename}: mode {oct(mode)}")
        for n in EXECUTABLE:
            if n not in z.namelist(): raise ValueError(f"missing entrypoint {n}")
    out.with_suffix(".zip.sha256").write_text(digest(out.read_bytes())+"  "+out.name+"\n")
    # Corresponding GPL rsync source and the exact build recipe are release assets.
    import tarfile
    src=a.out/f"TVD-dropbear-rsync-source-{a.abi}.tar.gz"
    with tarfile.open(src,"w:gz") as t:
        t.add(ROOT/"build/bundles/rsync.tar.gz",arcname="rsync.tar.gz")
        t.add(ROOT/"scripts/build-bundles.sh",arcname="build-bundles.sh")
        t.add(ROOT/"build/bundles/source-sha256.txt",arcname="source-sha256.txt")
        t.add(ROOT/"module/licenses/rsync-COPYING",arcname="COPYING")
    src.with_suffix(".gz.sha256").write_text(digest(src.read_bytes())+"  "+src.name+"\n")
    print(out)
if __name__=="__main__": main()
