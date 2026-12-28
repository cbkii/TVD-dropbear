# Magisk app installer. The scripts depend on this exact Android TV profile.
[ "${BOOTMODE:-false}" = true ] || abort "! Install in the Magisk app on a running TV"
case "${MAGISK_VER_CODE:-}" in ''|*[!0-9]*) abort "! Magisk 26+ required";; esac
[ "$MAGISK_VER_CODE" -ge 26000 ] && [ "$(getprop ro.build.version.sdk)" = 28 ] &&
    [ "$(getprop ro.product.device)" = xiaoyushan ] &&
    [ "$(getprop ro.product.name)" = xiaoyushan_emT ] &&
    [ "$(getprop ro.hardware)" = m7322 ] && [ "$(getprop ro.board.platform)" = m7322 ] &&
    [ "$(getenforce)" = Enforcing ] || abort "! Requires the A4 Android 9 profile with SELinux enforcing"
[ "$(getprop ro.build.fingerprint)" = Toshiba/xiaoyushan_emT/xiaoyushan:9/PTMR.190127.037/01.03.00.03:user/release-keys ] ||
    abort "! Unsupported A4 firmware"
[ "$(getprop ro.adb.secure)" = 1 ] && [ "$(settings get global adb_enabled)" = 1 ] ||
    abort "! Requires working authenticated ADB before installation"
ui_print "- This module keeps authenticated TCP ADB on port 5555. Trusted LAN only."
for file in post-fs-data.sh service.sh playback.sh dongle.sh; do
    [ -f "$MODPATH/$file" ] || abort "! Missing $file"
    set_perm "$MODPATH/$file" 0 0 0755
done

# Bind fixed package names to this installation. Never execute package-manager output.
packages=$(timeout 8 cmd package list packages -3 -U --user 0) || abort "! Cannot resolve app ownership"
uid_for() {
    result=absent
    while read -r pkg field extra; do
        [ "$pkg" = "package:$1" ] || continue
        [ "$result" = absent ] && [ -z "$extra" ] || return 1
        case "$field" in uid:1[0-9][0-9][0-9][0-9]) result=${field#uid:};; *) return 1;; esac
    done <<LIST
$packages
LIST
    echo "$result"
}

# Only emit numeric UIDs or the literal "absent". Only constants name packages.
bind_uid() {
    uid=$(uid_for "$2") || abort "! Ambiguous package identity"
    sed -i "s/@$1@/$uid/g" "$MODPATH/playback.sh" "$MODPATH/service.sh" || abort "! UID binding failed"
    if [ "$uid" = absent ] && [ "$3" = required ]; then ready=0; fi
}
ready=1
bind_uid ST com.stremio.one required
bind_uid KO org.xbmc.kodi required
bind_uid RM com.cbkii.redmoontv required
bind_uid QA dev.vodik7.tvquickactions required
bind_uid DSP james.dsp optional
bind_uid GUARD io.github.cbkii.stremioguard optional
if [ "$ready" != 1 ] || [ -e /data/adb/modules/a4_adb_early/playback.off ]; then
    touch "$MODPATH/playback.off" || abort "! Cannot pause playback policy"
    ui_print "- Playback policy paused. Check companion requirements before reinstalling."
fi
