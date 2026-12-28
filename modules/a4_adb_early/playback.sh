#!/system/bin/sh
# Shared A4 policy, the single app-policy owner (player exclusivity, protected
# companion priorities, bounded reclaim and protected-service recovery).
# Installed mode runs locally; the T-Dongle is optional telemetry, not a gate
# (v1.2.0, 2026-12-19). The legacy streamed mode is retained for rollback.
# No user-controlled package names.
umask 077
export PATH=/system/bin:/system/xbin:/vendor/bin
ST=com.stremio.one
KO=org.xbmc.kodi
STATE=/dev/a4play
RG=/data/adb/a4-ram-guard/health.state
GUARD=io.github.cbkii.stremioguard
DSP_SERVICE=james.dsp/me.timschneeberger.rootlessjamesdsp.service.RootAudioProcessorService
EVLOG=/data/adb/a4-playback/events.log
CANDIDATES="org.smarttube.stable"
SCORE=99
local_usb=0
usb_status=off
if [ "$0" = /data/adb/modules/a4_adb_early/playback.sh ]; then
    # shellcheck disable=SC1091
    . /data/adb/modules/a4_adb_early/dongle.sh || exit 1
    local_usb=1
fi
now() { read -r seconds _ </proc/uptime; seconds=${seconds%%.*}; }
# Bounded event log: transitions only, never per tick. 256 KiB, one rotation.
ev() {
    [ "$local_usb" = 1 ] || return 0
    [ -d "${EVLOG%/*}" ] || mkdir -m 700 "${EVLOG%/*}" 2>/dev/null || return 0
    if [ -f "$EVLOG" ] && [ "$(stat -c %s "$EVLOG" 2>/dev/null || echo 0)" -gt 262144 ]; then
        mv -f "$EVLOG" "$EVLOG.1" 2>/dev/null
    fi
    echo "$(date '+%m-%d %H:%M:%S') up=${seconds:-0} $*" >>"$EVLOG" 2>/dev/null || :
}

# Stock Android 9 awk crashed on the vendor dumps. Use the installed Magisk applet.
awk() { /data/adb/magisk/busybox awk "$@"; }

profile() {
    [ -x /data/adb/magisk/busybox ] &&
    [ "$(id -u)" = 0 ] &&
    [ "$(getprop ro.build.fingerprint)" = Toshiba/xiaoyushan_emT/xiaoyushan:9/PTMR.190127.037/01.03.00.03:user/release-keys ] &&
    [ "$(getprop ro.board.platform)" = m7322 ] &&
    [ "$(getprop ro.build.version.sdk)" = 28 ] &&
    [ "$(getenforce)" = Enforcing ] &&
    [ "$(cat /sys/module/lowmemorykiller/parameters/adj)" = 0,100,200,300,800,900 ]
}

# Check package and UID in both directions. Refuse uninstalls, shared UIDs and system apps.
map_packages() {
    packages=$(timeout 5 cmd package list packages -U) || return 1
    third=$(timeout 5 cmd package list packages -3 -U) || return 1
    [ -n "$packages" ] && [ -n "$third" ] || return 1
    audio=0 guard=0
    if [ @DSP@ != absent ] && unique james.dsp @DSP@; then audio=1; fi
    if [ @GUARD@ != absent ] && unique "$GUARD" @GUARD@; then guard=1; fi
    for entry in "$ST:@ST@" "$KO:@KO@" dev.vodik7.tvquickactions:@QA@ com.cbkii.redmoontv:@RM@; do
        unique "${entry%:*}" "${entry#*:}" || return 1
    done
}
unique() {
    [ "$(printf '%s\n' "$packages" | grep -F " uid:$2" | grep " uid:$2$")" = "package:$1 uid:$2" ] &&
    printf '%s\n' "$third" | grep -Fxq "package:$1 uid:$2"
}
top() { [ "$(timeout 2 cmd activity get-uid-state "$1" 2>/dev/null)" = "2 (TOP)" ]; }
# During overlay-only viewing, avoid two ActivityManager calls every tick.
player_candidate() {
    for group in /acct/uid_@ST@/pid_* /acct/uid_@KO@/pid_*; do
        [ -d "$group" ] || continue
        app_pid=${group##*_}
        if [ -r "/proc/$app_pid/oom_score_adj" ] &&
           read -r rank <"/proc/$app_pid/oom_score_adj" && [ "$rank" = 0 ]; then
            return 0
        fi
    done
    return 1
}
foreground() {
    if [ "$previous" = moon ] && ! player_candidate; then return 1; fi
    # /acct is populated by Android's process groups. An unchanged TOP hint
    # avoids repeated Binder calls. Never use this hint for a destructive action.
    if [ "$seconds" -lt "$verify_at" ] && [ -n "$winner" ]; then
        for group in /acct/uid_"$winner"/pid_*; do
            app_pid=${group##*_}
            [ -r "$group/cgroup.procs" ] && [ -r "/proc/$app_pid/oom_score_adj" ] &&
                read -r rank <"/proc/$app_pid/oom_score_adj" && [ "$rank" = 0 ] && return 0
        done
    fi
    verify_at=$((seconds+18))
    if top @ST@; then player=$ST; winner=@ST@; peer=$KO
    elif top @KO@; then player=$KO; winner=@KO@; peer=$ST
    else return 1; fi
}

# Work relative to an open proc directory. Reused PID paths cannot redirect writes.
# A changed Android score always wins. Never promote cached/background processes.
identity() {
    [ "$(stat -c %u .)" = "$1" ] && [ "$(tr -d '\000' <cmdline)" = "$2" ] || return 1
    read -r row <stat || return 1
    row=${row##*) }
    set -- $row
    born=${20}
    case "$born" in ''|*[!0-9]*) return 1;; esac
    read -r adj <oom_score_adj
}
service() (
    name=$1 uid=$2 op=$3
    file="$STATE/$name"
    if [ -f "$file" ]; then
        read -r pid start original <"$file" || exit 1
        case "$pid:$start:$original" in *[!0-9:]*) exit 1;; esac
        case "$original" in 100|200) :;; *) exit 1;; esac
        if cd "/proc/$pid" 2>/dev/null && identity "$uid" "$name" && [ "$start" = "$born" ] && [ "$adj" = "$SCORE" ]; then
            [ "$op" = hold ] && exit 0
            # Never overwrite a concurrent Android adjustment.
            read -r adj <oom_score_adj || exit 1
            if [ "$adj" = "$SCORE" ]; then
                echo "$original" >oom_score_adj || exit 1
                echo "restored=$name:$original"
            fi
        elif [ ! -d "/proc/$pid" ]; then
            ev "lost=$name pid=$pid"
        fi
        rm -f "$file" || exit 1
    fi
    [ "$op" = hold ] || exit 0
    pid=$(pidof "$name") || exit 0
    case "$pid" in ''|*[!0-9]*) exit 0;; esac
    cd "/proc/$pid" 2>/dev/null && identity "$uid" "$name" || exit 0
    case "$adj" in 100|200) :;; *) exit 0;; esac
    [ -z "${4:-}" ] || [ "$adj" = "$4" ] || exit 0
    printf '%s %s %s\n' "$pid" "$born" "$adj" >"$file.new" && mv "$file.new" "$file" || exit 1
    read -r check <oom_score_adj && [ "$check" = "$adj" ] || exit 1
    echo "$SCORE" >oom_score_adj && read -r check <oom_score_adj && [ "$check" = "$SCORE" ] || exit 1
    echo "held=$name:$adj"
)
# No fork or write on the common unchanged path.
held() {
    [ -f "$STATE/$1" ] && read -r saved_pid saved_start _ <"$STATE/$1" || return 1
    [ -r "/proc/$saved_pid/stat" ] && read -r statline <"/proc/$saved_pid/stat" || return 1
    statline=${statline##*) }
    set -- $statline
    [ "${20}" = "$saved_start" ] && read -r score <"/proc/$saved_pid/oom_score_adj" && [ "$score" = "$SCORE" ]
}
maintain() {
    held "$1" && return 0
    if [ ! -f "$STATE/$1" ] && [ -d "/acct/uid_$2" ]; then
        for g in /acct/uid_"$2"/pid_*; do
            [ -d "$g" ] || return 0
            break
        done
    fi
    service "$1" "$2" hold "${3:-}"
}
services() {
    if [ "$audio" = 1 ]; then maintain james.dsp @DSP@ || return 1; fi
    maintain com.cbkii.redmoontv @RM@ &&
    maintain dev.vodik7.tvquickactions @QA@ || return 1
    if [ "$player" = "$ST" ] || [ "$dependency" = 1 ]; then
        maintain "$ST:stremio_server_process" @ST@ || return 1
    elif [ -f "$STATE/$ST:stremio_server_process" ]; then
        service "$ST:stremio_server_process" @ST@ release
    fi
    # Stremio Guard is Stremio's recovery owner; keep it alive with Stremio.
    if [ "$guard" = 1 ] && [ "$player" = "$ST" ]; then
        maintain "$GUARD" @GUARD@
    elif [ -f "$STATE/$GUARD" ]; then
        service "$GUARD" @GUARD@ release
    fi
}
# JamesDSP's root service is stopIfKilled: Android never restarts it after an
# LMK kill and the audio effect silently disappears. Restart it with its own
# start intent, only if it was running earlier in this session (an intentional
# user stop before the session is respected), after a 12 s grace, with a
# 300 s cooldown and at most three attempts per session.
dsp_check() {
    [ "$audio" = 1 ] || return 0
    # Before the first sighting an empty UID group can skip a global
    # process scan. Never infer a death or start DSP from this hint.
    if [ "$dsp_seen" = 0 ] && [ -d /acct/uid_@DSP@ ]; then
        set -- /acct/uid_@DSP@/pid_*
        [ -d "$1" ] || return 0
    fi
    if pidof james.dsp >/dev/null; then
        dsp_seen=1 dsp_gone=0; return 0
    fi
    [ "$dsp_seen" = 1 ] || return 0
    if [ "$dsp_gone" = 0 ]; then dsp_gone=$seconds; ev "lost=james.dsp"; return 0; fi
    [ $((seconds-dsp_gone)) -ge 12 ] && [ "$seconds" -ge "$dsp_next" ] && [ "$dsp_tries" -lt 3 ] || return 0
    dsp_tries=$((dsp_tries+1)) dsp_next=$((seconds+300))
    if timeout 5 am start-foreground-service --user 0 -a james.dsp.root.service.START_ENHANCED -n "$DSP_SERVICE" >/dev/null 2>&1; then
        sleep 2
        if pidof james.dsp >/dev/null; then ev "recovered=james.dsp try=$dsp_tries"; dsp_gone=0
        else ev "recover_pending=james.dsp try=$dsp_tries"; fi
    else ev "recover_failed=james.dsp try=$dsp_tries"; fi
}
release() {
    service com.cbkii.redmoontv @RM@ release
    release_others
}
release_others() {
    service james.dsp @DSP@ release
    service dev.vodik7.tvquickactions @QA@ release
    service "$ST:stremio_server_process" @ST@ release
    service "$GUARD" @GUARD@ release
    rm -f "$STATE/status"
}

# The existing lease and undo record span player changes. No app launch,
# competitor cleanup, DSP recovery or other score changes in this path.
moon_only() {
    [ "$local_usb" = 1 ] || return 1
    if [ "$previous" != moon ] || [ "$seconds" -ge "$moon_due" ] || ! held com.cbkii.redmoontv; then
        [ "$(timeout 2 cmd activity get-uid-state @RM@ 2>/dev/null)" = "3 (FOREGROUND_SERVICE)" ] || return 1
        moon_due=$((seconds+60))
        maintain com.cbkii.redmoontv @RM@ 200 || return 1
        held com.cbkii.redmoontv || return 1
    fi
    if [ "$previous" != moon ]; then
        if [ -n "$previous" ]; then release_others; fi
        previous=moon winner='' verify_at=0 dependency=0
        dsp_seen=0 dsp_gone=0 warnings=0 starved=0
    fi
    echo "pid=$$ at=$seconds player=none boost=0 moon=99 paging=${paging_fast:-0} owner=$PPID" >"$STATE/status"
}

# Revalidate immediately before a destructive action, independently of cached RAM Guard state.
focused() {
    activity=$(timeout 3 dumpsys activity activities 2>/dev/null) || return 1
    case "$activity" in *"mResumedActivity: ActivityRecord{"*" u0 $player/"*) :;; *) return 1;; esac
    [ "$(timeout 2 cmd activity get-current-user)" = 0 ] && top "$winner"
}
# Check the session belonging to the loser. Do not grep through into another session.
quiet_peer() {
    timeout 3 dumpsys media_session 2>/dev/null | awk -v pkg="$peer" '
        /Sessions Stack - have [0-9]+ sessions:/ {ok=1; n=$5}
        ok && $1 ~ /^package=/ {seen++; mine=($1=="package=" pkg); if (mine) waiting++}
        mine && /state=PlaybackState/ {
            if ($0 !~ /state=PlaybackState [{]state=[0127],/) busy=1
            mine=0; waiting--
        }
        END {exit !(ok && n+0==seen+0 && !busy && !waiting)}'
}
# The active player may need the other app to serve a URL. Match both ends of
# TCP tuples by UID, not a hardcoded single Stremio port or stale task name.
independent() {
    printf '%s\n' "$activity" | awk -v target="$player/" -v src="$peer" '
        /\* Hist #[0-9]+: ActivityRecord/ {current=index($0," u0 " target)>0}
        current && /launchedFromPackage=/ {
            found=1; if (index($0,"launchedFromPackage=" src)) shared=1
        }
        current && /Intent [{]/ && /android.intent.action.VIEW/ &&
            /127\.0\.0\.1|localhost|\[::1\]|:11470|:12470|content:\/\// {shared=1}
        END {exit !(found && !shared)}' || return 1
    awk -v w="$winner" -v l="$loser" '
        /local_address/ {headers++}
        $4=="01" && $8==w {client[$3,$2]=1}
        $4=="01" && $8==l {server[$2,$3]=1}
        END {if (headers!=2) exit 1; for (k in client) if (k in server) exit 1}
    ' /proc/net/tcp /proc/net/tcp6 || return 1
    # Some vendor/IPv4-mapped sockets are listed in different families.
    [ "$player" != "$KO" ] && return 0
    awk -v w="$winner" '$8==w && $4=="01" && $3 ~ /:(2CCE|30B6)$/ {busy=1}
        END {exit busy}' /proc/net/tcp /proc/net/tcp6
}
peer_present() {
    if [ "$peer" = "$ST" ]; then
        loser=@ST@
        pidof "$ST" "$ST:stremio_server_process" >/dev/null
    else
        loser=@KO@
        pidof "$KO" >/dev/null
    fi
}
switch_player() {
    [ "$seconds" -ge "$check_peer" ] || return 0
    if [ "$peer" = "$ST" ]; then loser=@ST@; else loser=@KO@; fi
    if [ -d "/acct/uid_$loser" ]; then
        set -- /acct/uid_"$loser"/pid_*
        if [ ! -d "$1" ]; then dependency=0; return 0; fi
    fi
    peer_present || { dependency=0; return 0; }
    # Retain a producer across a handoff. Retry a deferred decision sparingly.
    lastfile="$STATE/stop.$peer"
    last=-120
    if [ -f "$lastfile" ]; then read -r last <"$lastfile"; fi
    [ $((seconds-last)) -ge 90 ] || return 0
    check_peer=$((seconds+20))
    if ! focused || ! quiet_peer || ! independent; then
        [ "$peer" = "$ST" ] && dependency=1
        echo "defer=$peer"; return 0
    fi
    dependency=0
    check_peer=$((seconds+5))
    # The target may have become TOP while the previous checks were running.
    peer_present && focused || return 0
    case "$(timeout 2 cmd activity get-uid-state "$loser")" in
        "2 (TOP)"|"0 "*|"1 "*|"") return 0;;
        [3-9]" ("*|1[0-8]" ("*) :;;
        *) return 0;;
    esac
    top "$winner" || return 0
    echo "$seconds" >"$lastfile" || return 1
    if timeout 5 cmd activity force-stop --user 0 "$peer"; then
        if peer_present; then sleep 1; fi
        if peer_present; then echo "residual=$peer"; ev "residual=$peer"; else echo "stopped=$peer"; ev "stopped=$peer for=$player"; fi
    else echo "stop_failed=$peer"; ev "stop_failed=$peer"; fi
}

memory() {
    avail='' free='' cma='' swap='' total=0 starved=0
    while read -r k v _; do
        case "$k" in
            MemAvailable:) avail=$v;; MemFree:) free=$v;; CmaFree:) cma=$v;; SwapFree:) swap=$v;; SwapTotal:) total=$v;;
        esac
    done </proc/meminfo
    case "$avail:$free:$cma:$swap" in *[!0-9:]*|:*|*::*|*:) return 1;; esac
    # Match RAM Guard's integer percentage on this profile. A full swap
    # device alone says nothing about current paging or reclaim activity.
    case "$total" in ''|*[!0-9]*) return 1;; esac
    if [ "$total" -gt 0 ] && [ $((swap*100/total)) -le 5 ]; then starved=1; fi
    # Treat unreserved free memory as a warning signal, never an LMK prediction.
    headroom=$((free-cma))
    rg=unknown stamp=-100 valid=0
    if [ -r "$RG" ]; then
        while IFS='=' read -r k v; do
            case "$k" in pressure) rg=$v;; mono_s) stamp=$v;; meminfo_valid) valid=$v;; esac
        done <"$RG"
    fi
    case "$stamp" in ''|*[!0-9]*) stamp=-100;; esac
    freshness=35
    [ "$rg" = NORMAL ] && freshness=75
    if [ "$valid" != 1 ] || [ "$stamp" -gt "$seconds" ] || [ $((seconds-stamp)) -gt "$freshness" ]; then rg=unknown; fi
    case "$rg" in NORMAL|LOW_HEADROOM|SWAP_LOW|SWAP_STARVED|PRESSURED_SWAP|PRESSURED|CRITICAL_PENDING|CRITICAL|EMERGENCY) :;; *) rg=unknown;; esac
    if [ "$avail" -lt 224000 ] || { [ "$headroom" -lt 98304 ] && [ "$avail" -lt 327680 ]; } ||
       [ "$rg" = PRESSURED_SWAP ] || [ "$rg" = CRITICAL_PENDING ] ||
       [ "$rg" = PRESSURED ] || [ "$rg" = CRITICAL ] || [ "$rg" = EMERGENCY ]; then
        warnings=$((warnings+1))
    else warnings=0; fi
}
# This kernel lacks PSI and vmstat's pswpout/pgmajfault. Sample ZRAM's
# 512-byte sector counters once per normal tick, without starting a process.
# Activity affects the Red Moon check interval only, never reclaim decisions.
paging() {
    if ! read -r _ _ zr _ _ _ zw _ _ _ ztail 2>/dev/null </sys/block/zram0/stat ||
       [ -z "$ztail" ]; then
        paging_fast=0 ztime=0
        return 0
    fi
    case "$zr:$zw" in
        *[!0-9:]*|:*|*:|*:*:*) paging_fast=0 ztime=0; return 0;;
    esac
    # Keep the low nine digits within Android 9 mksh's signed arithmetic.
    # Treat a rollover, restart or long sampling gap as a fresh baseline.
    zr=000000000$zr zw=000000000$zw
    # Prefix 1 to prevent octal interpretation of the nine-digit suffix.
    zr=$((1${zr#"${zr%?????????}"} - 1000000000))
    zw=$((1${zw#"${zw%?????????}"} - 1000000000))
    span=$((seconds-${ztime:-0}))
    if [ "${ztime:-0}" -gt 0 ] && [ "$span" -gt 0 ] && [ "$span" -le 12 ] &&
       [ "$zr" -ge "$last_zr" ] && [ "$zw" -ge "$last_zw" ]; then
        # Enter at 384 KiB/s in either direction. Stay sensitive down
        # to 96 KiB/s, then require 12 s of quiet before backing off.
        rate=768
        if [ "$paging_fast" = 1 ]; then rate=192; fi
        if [ $((zr-last_zr)) -ge $((span*rate)) ] || [ $((zw-last_zw)) -ge $((span*rate)) ]; then
            paging_fast=1 zbusy=$seconds
        elif [ "$paging_fast" = 1 ] && [ $((seconds-zbusy)) -ge 12 ]; then
            paging_fast=0
        fi
    else
        paging_fast=0
    fi
    last_zr=$zr last_zw=$zw ztime=$seconds
}
# Android 9 mksh can time out a read without forking /system/bin/sleep.
# The private pipe has no producer. Unlink it immediately after opening.
open_timer() {
    timer_ready=0
    mkfifo -m 600 "$STATE/timer.$$" 2>/dev/null || return 0
    exec 7<>"$STATE/timer.$$"
    rm -f "$STATE/timer.$$" || return 0
    timer_ready=1
}
wait_tick() {
    if [ "${timer_ready:-0}" = 1 ]; then
        # This A4's mksh returns 142 on timeout. On any other result,
        # use ordinary sleep from here on so a broken fd cannot spin.
        # shellcheck disable=SC3045
        if IFS= read -r -t "$1" _ <&7; then :
        elif [ "$?" = 142 ]; then return 0
        fi
        timer_ready=0
    fi
    sleep "$1"
}
# Only split the installed worker's wait while Red Moon is protected and
# pressure is high. Do not run policy, dumpsys or cleanup every second.
playback_wait() {
    remaining=6
    if [ "$warnings" -gt 0 ]; then remaining=4; fi
    if [ "${paging_fast:-0}" = 1 ] || [ "$starved" = 1 ] || [ "$warnings" -gt 0 ]; then
        while [ "$remaining" -gt 1 ] && held com.cbkii.redmoontv; do
            wait_tick 1
            remaining=$((remaining-1))
            if ! held com.cbkii.redmoontv; then
                now
                local_ready || return 0
                # Only the foreground service is eligible for early renewal.
                if [ "$(timeout 2 cmd activity get-uid-state @RM@ 2>/dev/null)" = "3 (FOREGROUND_SERVICE)" ]; then
                    maintain com.cbkii.redmoontv @RM@ 200 || break
                fi
            fi
        done
    fi
    wait_tick "$remaining"
}
reclaim() {
    # A single batched lookup; no package enumeration or Java VM per sample.
    # ActivityManager decides whether a background process is safe to kill.
    # Never force-stop other services or touch creator data/cache.
    # shellcheck disable=SC2086
    pidof $CANDIDATES >/dev/null || return 0
    count=0
    for name in $CANDIDATES; do
        pid=$(pidof "$name") || continue
        case "$pid" in ''|*[!0-9]*) continue;; esac
        uid=$(stat -c %u "/proc/$pid") || continue
        [ "$uid" -ge 10000 ] && [ "$uid" -lt 20000 ] && unique "$name" "$uid" || continue
        adj=$(cat "/proc/$pid/oom_score_adj") || continue
        [ "$adj" -ge 700 ] || continue
        focused || return 0
        if timeout 3 cmd activity kill --user 0 "$name"; then echo "reclaim_requested=$name"; ev "reclaim=$name adj=$adj"; fi
        count=$((count+1))
        [ "$count" -lt 3 ] || break
    done
}

session() {
    profile || return 1
    # Never let an old host compete with the installed controller.
    if [ "$local_usb" = 0 ] && [ -f /data/adb/modules/a4_adb_early/dongle.sh ]; then return 1; fi
    if [ ! -d "$STATE" ]; then mkdir -m 700 "$STATE" || return 1; fi
    [ ! -L "$STATE" ] && [ "$(stat -c %u:%a "$STATE")" = 0:700 ] || return 1
    exec 9>"$STATE/lock"
    flock -n 0 <&9 || return 1
    trap 'release' EXIT
    trap 'exit 1' HUP INT TERM
    # A worker SIGKILL can leave a conditional undo in tmpfs, never across boot.
    release
    if [ "$local_usb" = 1 ]; then
        now
        local_ready || return 1
    fi
    map_packages || return 1
    if [ "$local_usb" = 1 ]; then open_timer; fi
    winner='' verify_at=0 dependency=0
    boosted=0 previous='' moon_due=0 warnings=0 next_reclaim=0 check_peer=0 last_reclaim=-90
    dsp_seen=0 dsp_gone=0 dsp_next=0 dsp_tries=0 reason=exit
    echo ready
    while :; do
        if [ "$local_usb" = 1 ]; then
            now
            local_ready || { reason=not_ready; break; }
            paging
        else
            # Android 9 mksh supports bounded read.
            # shellcheck disable=SC3045
            IFS= read -r -t 23 signal && [ "$signal" = tick ] || break
            now
        fi
        if ! foreground; then
            moon_only || { reason=no_player; break; }
            playback_wait
            continue
        fi
        if [ "$player" != "$previous" ]; then
            if ! focused; then
                # TOP may precede a resumed activity during launch. Keep
                # only a revalidated overlay and retry on the ordinary tick.
                winner='' verify_at=0 moon_due=0
                if [ "$local_usb" = 1 ] &&
                   [ "$(timeout 2 cmd activity get-current-user)" = 0 ] && moon_only; then
                    playback_wait
                    continue
                fi
                reason=unfocused
                break
            fi
            # An explicit new foreground turn is not an automatic respawn.
            rm -f "$STATE/stop.$player"
            [ -n "$previous" ] || ev "session=start player=$player usb=$usb_status"
            [ -z "$previous" ] || ev "session=switch player=$player from=$previous"
            previous=$player
            dependency=0
            check_peer=0
            next_reclaim=0
        fi
        # Protection covers the whole foreground player session (launch,
        # catalogue, playback, pause). v1.1 dropped it in a catalogue, which
        # left the protected companions at 100/200 while the player was up.
        services || return 1
        boosted=1
        dsp_check
        memory || return 1
        switch_player || return 1
        if [ "$boosted" != 1 ]; then :
        elif [ "$seconds" -ge "$next_reclaim" ]; then
            reclaim
            last_reclaim=$seconds
            if [ "$warnings" -ge 2 ]; then next_reclaim=$((seconds+35))
            else next_reclaim=$((seconds+90)); fi
        elif [ "$warnings" -ge 2 ] && [ $((seconds-last_reclaim)) -ge 35 ]; then
            reclaim
            last_reclaim=$seconds
            next_reclaim=$((seconds+35))
        fi
        echo "pid=$$ at=$seconds player=$player boost=$boosted avail=$avail free_non_cma=$headroom swap_free=$swap pressure=$rg count=$warnings paging=${paging_fast:-0} usb=$usb_status generation=${usb_generation:-0} checked_until=${usb_due:-0} owner=$PPID" >"$STATE/status"
        if [ "$local_usb" = 1 ]; then
            playback_wait
        else
            echo "ok $player $avail $headroom $rg $warnings"
        fi
    done
    ev "session=end reason=$reason player=${previous:-none} avail=${avail:-0} swap_free=${swap:-0}"
    # Screen off or opt-out: a non-zero status retains the startup rate limit.
    [ "$reason" != not_ready ]
}
session; exit $?
