#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
SKIPUNZIP=0
[ "$BOOTMODE" = true ] || abort 'Install only through the running rooted Android system'
[ "$API" -ge 28 ] || abort 'TVD Dropbear requires Android API 28+'
case "$ARCH" in arm|arm64) ;; *) abort 'ARM Android required';; esac
. "$MODPATH/.vd/sha256-gate.sh"
# Upstream VD Dropbear may remain installed for rollback, but only disabled and
# stopped: never two SSH listeners. Its credentials are left untouched.
. "$MODPATH/common/vddropbear.sh"
if upstream_blocks; then
    abort 'Disable upstream VD Dropbear (touch /data/adb/modules/vddropbear/disable) and stop its daemon first'
fi
ABI=$(getprop ro.product.cpu.abi)
case "$ABI" in arm64-v8a|armeabi-v7a) ;; *) abort "Unsupported userspace ABI: $ABI";; esac
for tool in tvddropbear dropbearkey sftp-server rsync; do
    [ -f "$MODPATH/bin/$ABI/$tool" ] || abort "Wrong ABI package or missing $tool: use $ABI ZIP"
done
if pgrep -x tvddropbear >/dev/null 2>&1; then
    abort "Stop TVD listener and close active sessions over ADB before upgrading"
fi
set_perm_recursive "$MODPATH/bin" 0 0 0755 0755
set_perm "$MODPATH/tvddctl" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
DATA=/data/adb/tvddropbear
umask 077
[ ! -L "$DATA" ] || abort 'Unsafe data path'
[ -d "$DATA" ] || mkdir -m 700 "$DATA" || abort 'Cannot create data directory'
[ "$(stat -c '%u:%a' "$DATA")" = 0:700 ] || abort 'Unsafe data directory permissions'
[ ! -L "$DATA/config" ] || abort 'Unsafe config path'
if [ ! -e "$DATA/config" ]; then
    cp "$MODPATH/common/config.default" "$DATA/config" && chmod 600 "$DATA/config" ||
        abort 'Cannot seed disabled configuration'
fi
ui_print 'TVD Dropbear: disabled on fresh install; configure via existing ADB.'
