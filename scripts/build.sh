#!/usr/bin/env bash
# ======================================================================
#  VD Dropbear  ::  standalone, configurable rooted SSH daemon
#  A private SSH server for KernelSU/APatch/Magisk. No invasive ADB exposure.
#  Build the server binary for every Android ABI.
#
#  Copyright (C) 2026  VD171
#  SPDX-License-Identifier: Apache-2.0
#
#  Licensed under the Apache License, Version 2.0; you may obtain a copy at
#  http://www.apache.org/licenses/LICENSE-2.0
#
#  Site           : https://vd171.ru
#  Site           : https://vd.priv8.ru
#  Source         : https://github.com/VD171/VD-dropbear
#  GitHub         : @VD171 https://github.com/VD171
#  XDA-Developers : @VD171 https://xdaforums.com/m/vd171.4699873/
#  XDA thread     : https://xdaforums.com/t/VD-Dropbear.4808524/
#  Telegram       : @VD_Priv8 https://t.me/VD_Priv8
#  Channel        : @Priv8_VD https://t.me/Priv8_VD
#  Discord        : @VD.Priv8 https://discord.com/users/1296831918989639721
#  E-mail         : vd.priv8@pm.me
# ======================================================================
#
# Fetches upstream Dropbear at the tag in ../UPSTREAM_VERSION, applies the
# auditable patch set in ../patches/, and cross-compiles a DYNAMIC `dropbear`
# and `dropbearkey` for ARM Android ABIs:
#     arm64-v8a  armeabi-v7a
# Outputs land in ../module/bin/<abi>/ as `tvddropbear` and `dropbearkey`.
#
# Requirements: Android NDK (r27+), git, make, patch. Set NDK to its path.
#   NDK=/path/to/android-ndk ./scripts/build.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
: "${NDK:?set NDK to your Android NDK path}"
: "${API:=24}"                          # minimum supported Android API (openpty needs >=23)
VERSION="$(tr -d ' \n' < "$ROOT/UPSTREAM_VERSION")"
ABIS="${ABIS:-arm64-v8a armeabi-v7a}"   # x86_64: CI emulator test only, never packaged
PROGRAMS="dropbear dropbearkey"

# Reproducible build (adopted from upstream VD v1.15.2): fixed epoch, build-path
# remapping and no random ELF build-id, so CI and local builds emit identical bytes.
: "${SOURCE_DATE_EPOCH:=1735689600}"; export SOURCE_DATE_EPOCH   # 2025-01-01 UTC
REPRO_FLAGS="-ffile-prefix-map=$ROOT=. -ffile-prefix-map=$NDK=/ndk -Wl,--build-id=none"

WORK="$ROOT/build"
SRC="$WORK/dropbear-$VERSION"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$(uname | tr '[:upper:]' '[:lower:]')-x86_64/bin"

triple() {
  case "$1" in
    arm64-v8a)   echo aarch64-linux-android ;;
    armeabi-v7a) echo armv7a-linux-androideabi ;;
    x86)         echo i686-linux-android ;;
    x86_64)      echo x86_64-linux-android ;;
    *) echo "unknown ABI: $1" >&2; exit 1 ;;
  esac
}

echo "==> upstream Dropbear $VERSION"
mkdir -p "$WORK"
if [ ! -d "$SRC" ]; then
  git clone --depth 1 --branch "$VERSION" https://github.com/mkj/dropbear "$SRC"
fi

echo "==> applying patch set"
test "$(git -C "$SRC" rev-parse "$VERSION^{commit}")" = 28216cd9af822732a1549b78621c2ea9a76a0fe5 || { echo "Unexpected Dropbear source revision" >&2; exit 1; }
git -C "$SRC" reset --hard 28216cd9af822732a1549b78621c2ea9a76a0fe5
git -C "$SRC" clean -fdx
# Record the exact source revision for artefact provenance.
git -C "$SRC" rev-parse HEAD > "$WORK/dropbear.commit"
cp "$ROOT/patches/localoptions.h" "$SRC/localoptions.h"
for p in "$ROOT"/patches/*.patch; do
  [ -e "$p" ] || continue
  echo "    - $(basename "$p")"
  patch -p1 -d "$SRC" < "$p"
done

for ABI in $ABIS; do
  TGT="$(triple "$ABI")"
  echo "==> building $ABI ($TGT, API $API, dynamic)"
  export CC="$TOOLCHAIN/${TGT}${API}-clang $REPRO_FLAGS"
  export AR="$TOOLCHAIN/llvm-ar" RANLIB="$TOOLCHAIN/llvm-ranlib" STRIP="$TOOLCHAIN/llvm-strip"
  ( cd "$SRC"
    make clean >/dev/null 2>&1 || true
    # TVD: bionic (Android 9) has no getusershell(); force Dropbear's compat
    # implementation at every API so COMPAT_USER_SHELLS (localoptions.h) is the
    # single, auditable valid-shell list. Syslog is enabled: bionic routes
    # syslog() to logcat (bounded ring buffer, tag "dropbear"), so no log file.
    ./configure --host="$TGT" --disable-zlib CC="$CC" ac_cv_func_getusershell=no >/dev/null
    if grep -q '^#define HAVE_GETUSERSHELL' config.h; then
      echo "HAVE_GETUSERSHELL must be undefined for Android" >&2; exit 1
    fi
    # DYNAMIC build (links /system/bin/linker64 + bionic): static-PIE binaries
    # SIGSEGV on-device (verified on a real arm64 Android 16). See docs/BUILDING.md.
    make -j"$(nproc)" PROGRAMS="$PROGRAMS" >/dev/null
    "$STRIP" dropbear dropbearkey
    # The Android root shell list must be compiled in; upstream's default is not.
    grep -aq '/system/bin/sh' dropbear || { echo "Android shell list missing from dropbear" >&2; exit 1; }
    if grep -aq '/bin/csh' dropbear; then echo "upstream default shell list leaked into dropbear" >&2; exit 1; fi
  )
  OUT="$ROOT/module/bin/$ABI"; mkdir -p "$OUT"
  cp "$SRC/dropbear"    "$OUT/tvddropbear"
  cp "$SRC/dropbearkey" "$OUT/dropbearkey"
  chmod 0755 "$OUT/tvddropbear" "$OUT/dropbearkey"
done

echo "==> done. Binaries in module/bin/<abi>/"
