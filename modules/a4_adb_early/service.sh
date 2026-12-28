#!/system/bin/sh
[ "$(getprop ro.adb.secure)" = 1 ] || exit 0
# Magisk late_start: keep Android 9 USB debugging and authenticated TCP ADB on.
# No persist.* writes, USB gadget overrides, SELinux edits, or disk logging.

# a4-tv-bridge 1.0.2: single instance. On this TV Magisk ran late_start scripts twice (two loops observed after the
# first boot, 2026-11-23). /dev is a tmpfs cleared at boot, so a stale lock can't survive a reboot.
umask 077
LOCK=/dev/.a4_adb_early.lock
if ! mkdir "$LOCK" 2>/dev/null; then
    log -p i -t A4ADB "second late_start instance ($$) exits; already running: $(cat "$LOCK/pid" 2>/dev/null)" >/dev/null 2>&1
    exit 0
fi
echo $$ > "$LOCK/pid"

PORT=5555
ATTEMPTS=0
LAST_REPAIR=0
NEXT_SETTINGS_CHECK=0
CYCLE=0

note() { log -p i -t A4ADB "$*" >/dev/null 2>&1 || :; }

# Use kernel sockets to avoid a self-ADB connection or requiring ss/netstat.
# Return 2 if procfs cannot be inspected; never restart on that evidence alone.
tcp_listening() {
    local f _idx local_addr _peer state _remainder any
    any=0
    for f in /proc/net/tcp /proc/net/tcp6; do
        [ -r "$f" ] || continue
        any=1
        while read -r _idx local_addr _peer state _remainder; do
            case "$local_addr:$state" in
                *:15B3:0A) return 0 ;; # 5555 hex, TCP LISTEN
            esac
        done < "$f"
    done
    [ "$any" -eq 0 ] && return 2
    return 1
}

note 'late_start entered; enforcing ADB and TCP/5555'
note "persist.adb.tcp.port=$(getprop persist.adb.tcp.port) (read-only check)"
# Only the existing late_start service supervises playback. Do not depend on
# adb, a TCP connection, a LAN host, or a second persistent watchdog.
MOD=/data/adb/modules/a4_adb_early
child=''
retry_after=0
child_started=0
boot_ready=0
# A cheap hint only. The worker checks profile, package map, USB and TOP itself.
player_hint() {
    for group in /acct/uid_@ST@/pid_* /acct/uid_@KO@/pid_*; do
        [ -d "$group" ] || continue
        app_pid=${group##*_}
        if [ -r "/proc/$app_pid/oom_score_adj" ] &&
           read -r score <"/proc/$app_pid/oom_score_adj" && [ "$score" = 0 ]; then
            return 0
        fi
    done
    # The overlay outlives a player. This score is only a wake-up hint.
    for group in /acct/uid_@RM@/pid_*; do
        [ -d "$group" ] || continue
        app_pid=${group##*_}
        if [ -r "/proc/$app_pid/oom_score_adj" ] &&
           read -r score <"/proc/$app_pid/oom_score_adj" && [ "$score" = 200 ]; then
            return 0
        fi
    done
    return 1
}
playback_tick() {
    read -r up _ </proc/uptime || return 0
    up=${up%%.*}
    if [ -n "$child" ]; then
        if kill -0 "$child" 2>/dev/null; then return 0; fi
        # Like init restart_period, bound failed launches per unit time.
        # A stable worker has already served its cooldown. Keep all of
        # the normal opt-out and eligibility checks on the next launch.
        if ! wait "$child" 2>/dev/null; then retry_after=$((child_started+30)); fi
        child=''
    fi
    [ "$up" -ge "$retry_after" ] || return 0
    if [ "$boot_ready" = 0 ]; then
        [ "$up" -ge 45 ] && [ "$(getprop sys.boot_completed)" = 1 ] || return 0
        boot_ready=1
    fi
    # Recover conditional undo records even after an abrupt worker death
    # with no player, no USB device or an admin opt-out.
    if [ ! -f /dev/a4play/status ] && [ ! -f /dev/a4play/com.cbkii.redmoontv ] &&
       [ ! -f /dev/a4play/io.github.cbkii.stremioguard ] &&
       [ ! -f /dev/a4play/james.dsp ] && [ ! -f /dev/a4play/com.stremio.one:stremio_server_process ]; then
        [ ! -e "$MOD/playback.off" ] && [ ! -e "$MOD/disable" ] && [ ! -e "$MOD/remove" ] || return 0
        # v1.2.0: no T-Dongle requirement; the worker treats it as telemetry.
        player_hint || return 0
    fi
    [ -f "$MOD/playback.sh" ] && [ -f "$MOD/dongle.sh" ] || return 0
    /system/bin/sh "$MOD/playback.sh" </dev/null >/dev/null 2>&1 &
    child=$!
    child_started=$up
}
while :; do
    # adbd reads this port at service start; vendor startup code may clear it.
    if [ "$(getprop service.adb.tcp.port)" != "$PORT" ]; then
        setprop service.adb.tcp.port "$PORT" >/dev/null 2>&1 || \
            resetprop -n service.adb.tcp.port "$PORT" >/dev/null 2>&1
    fi

    now="$(date +%s)"
    case "$now" in ''|*[!0-9]*) now=0 ;; esac

    # SettingsProvider is NOT ready at post-fs-data. Retry at 10-second
    # intervals until available, then check once per minute (not every 3 s).
    if [ "$now" -ge "$NEXT_SETTINGS_CHECK" ]; then
        setting="$(timeout 5 settings get global adb_enabled 2>/dev/null)"
        case "$setting" in
            0|null)
                if timeout 5 settings put global adb_enabled 1 >/dev/null 2>&1; then
                    note 'restored Settings.Global adb_enabled=1'
                    NEXT_SETTINGS_CHECK=$((now + 60))
                else
                    NEXT_SETTINGS_CHECK=$((now + 10))
                fi
                ;;
            # a4-tv-bridge 1.0.1: once confirmed, re-check every 10 min (each `settings` call starts a JVM
            # on this low-RAM TV; the plan asks to minimise resident/periodic load).
            1) NEXT_SETTINGS_CHECK=$((now + 600)) ;;
            *) NEXT_SETTINGS_CHECK=$((now + 10)) ;;
        esac
    fi

    state="$(getprop init.svc.adbd)"
    healthy=0
    probe=1
    if [ "$state" = running ]; then
        tcp_listening
        probe=$?
        [ "$probe" -eq 0 ] && healthy=1
    fi

    if [ "$healthy" -eq 1 ]; then
        ATTEMPTS=0
    elif [ "$probe" -ne 2 ]; then
        # Three repair attempts per outage; 10-minute cooldown thereafter.
        if [ "$ATTEMPTS" -ge 3 ] && [ "$now" -ge "$((LAST_REPAIR + 600))" ]; then
            ATTEMPTS=0
        fi
        if [ "$ATTEMPTS" -lt 3 ] && [ "$now" -ge "$((LAST_REPAIR + 15))" ]; then
            if [ "$state" = running ]; then
                setprop ctl.restart adbd >/dev/null 2>&1
                note 'requested adbd restart to restore TCP listener'
            else
                setprop ctl.start adbd >/dev/null 2>&1
                note 'requested adbd start'
            fi
            ATTEMPTS=$((ATTEMPTS + 1))
            LAST_REPAIR="$now"
        fi
    fi

    # Rapid initial recovery; low-cost maintenance after 2 minutes.
    CYCLE=$((CYCLE + 1))
    if [ "$CYCLE" -le 40 ]; then
        playback_tick
        sleep 3
    else
        for _slice in 1 2 3 4 5 6 7 8 9 10; do
            playback_tick
            sleep 6
        done
    fi
done
