#!/system/bin/sh
# Sourced only by the installed A4 playback worker. The dongle is a USB device,
# not a command interpreter. No bytes from it become shell input or app names.
USB=/sys/bus/usb/devices/1-1
BB=/data/adb/magisk/busybox
OWNER=/dev/.a4_adb_early.lock/pid
MOD=/data/adb/modules/a4_adb_early
usb_due=0
usb_status=pending
usb_node=''
usb_generation=''

value_is() { [ -r "$1" ] && read -r got <"$1" && [ "$got" = "$2" ]; }

attached() {
    [ -r "$MOD/dongle.serial" ] && read -r expected <"$MOD/dongle.serial" || return 1
    case "$expected" in ''|*[!a-zA-Z0-9_-]*) return 1;; esac
    value_is "$USB/idVendor" 303a && value_is "$USB/idProduct" 4004 &&
    value_is "$USB/serial" "$expected" && value_is "$USB/authorized" 1 &&
    value_is "$USB/bConfigurationValue" 1 && value_is "$USB/power/runtime_status" active &&
    value_is "$USB/devnum" "$usb_generation" && [ -c "/dev/$usb_node" ] &&
    [ -e "/sys/class/hidraw/$usb_node/device/driver" ]
}

discover() {
    read -r usb_generation <"$USB/devnum" || return 1
    for path in /sys/class/hidraw/hidraw*; do
        usb_node=${path##*/}
        case "$usb_node" in hidraw[0-9]|hidraw[0-9][0-9]) :;; *) continue;; esac
        attached || continue
        event=$(cat "$path/device/uevent") || continue
        case "$event" in
            *"HID_ID=0003:0000303A:00004004"*"HID_NAME=cbkii A4 Bridge HID (M1)"*"HID_PHYS=usb-mstar-1/input0"*"HID_UNIQ=$expected"*) ;;
            *) continue;;
        esac
        hash=$(sha256sum "$path/device/report_descriptor") || continue
        [ "${hash%% *}" = 6c9bc942e38e709e4ead90bf78c6c3b8434ad74cd5eabfdfe91738aa5a61520c ] && return 0
    done
    return 1
}

# Report 4, STATUS, sequence 0 (reserved here, the remote uses 1..255).
# Open once for both directions so the reply cannot race the read. Suppressed
# ACKs after fw2 RELEASE_ALL must never be "fixed" by sending a key.
status_report() (
    exec 8<>"/dev/$usb_node" || exit 1
    attached || exit 1
    "$BB" printf '\004\244\001\000\000\000\000\000\245' >&8 || exit 1
    "$BB" timeout 2 "$BB" dd bs=64 count=1 <&8 2>/dev/null | "$BB" od -An -tu1
)
classify_report() {
    case "$#:$1:$2:$3:$4:$5:$6" in
        9:4:164:1:0:0:2|9:4:164:1:0:208:2) usb_status=fw2;;
        9:4:164:1:0:*) return 1;;
        *) usb_status=bound;; # no ACK or a concurrent input/remote report
    esac
}

# shellcheck disable=SC2034  # usb_status is read by the sourcing worker.
# v1.2.0: the dongle is optional telemetry. Enforcement depends only on the
# owner, opt-out flags and display wakefulness, so unplugging the dongle or a
# deep-standby USB power cut no longer ends protection. Presence is checked
# from sysfs at the same 30 s cadence as wakefulness; no HID report is sent
# (status_report/classify_report remain for manual diagnostics).
local_ready() {
    [ ! -e "$MOD/playback.off" ] && [ ! -e "$MOD/disable" ] && [ ! -e "$MOD/remove" ] &&
        value_is "$OWNER" "$PPID" && [ -d "/proc/$PPID" ] || return 1
    # seconds is set by now() in the shared playback policy.
    # shellcheck disable=SC2154
    if [ "$seconds" -ge "$usb_due" ]; then
        timeout 3 dumpsys power | grep -q 'mWakefulness=Awake' || return 1
        usb_due=$((seconds+30))
        if { [ -n "$usb_node" ] && attached; } || { usb_node='' && discover; }; then
            usb_status=attached
        else
            usb_node='' usb_status=absent
        fi
    fi
    return 0
}
