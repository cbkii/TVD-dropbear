# Magisk app installer. The scripts depend on this exact Android TV profile.
[ "${BOOTMODE:-false}" = true ] || abort "! Install in the Magisk app on a running TV"
case "${MAGISK_VER_CODE:-}" in ''|*[!0-9]*) abort "! Magisk 26+ required";; esac
[ "$MAGISK_VER_CODE" -ge 26000 ] && [ "$(getprop ro.build.version.sdk)" = 28 ] &&
    [ "$(getprop ro.product.device)" = xiaoyushan ] &&
    [ "$(getprop ro.product.name)" = xiaoyushan_emT ] &&
    [ "$(getprop ro.hardware)" = m7322 ] && [ "$(getprop ro.board.platform)" = m7322 ] &&
    [ "$(getenforce)" = Enforcing ] || abort "! Requires the A4 Android 9 profile with SELinux enforcing"
case "$(ls -Z /dev/mma 2>/dev/null)" in *mstar_mma_device*) ;; *) abort "! Wrong media device label";; esac
for old in a4_media_policy_fix a4_media_permissive_fallback; do
    d=/data/adb/modules/$old
    if [ -d "$d" ] && [ ! -e "$d/disable" ] && [ ! -e "$d/remove" ]; then
        abort "! Conflicting media module $old"
    fi
done
[ ! -e /data/adb/service.d/99-a4-ram-guard.sh ] || abort "! Resolve the legacy RAM Guard owner first"
[ ! -e /data/adb/modules/a4_media_rm_compat/config.conf ] || abort "! Refusing to downgrade a module-managed configuration"
for file in a4-ram-guard.sh a4rg-daemon.sh service.sh action.sh uninstall.sh; do
    [ -f "$MODPATH/$file" ] || abort "! Missing $file"
    set_perm "$MODPATH/$file" 0 0 0755
done
[ -f "$MODPATH/sepolicy.rule" ] || abort "! Missing policy"
set_perm "$MODPATH/sepolicy.rule" 0 0 0644
ui_print "- Domain mt_mtk_rm is permissive. Global enforcement remains on."
ui_print "- Existing RAM Guard runtime settings and recovery state are retained."
