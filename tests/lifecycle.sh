#!/usr/bin/env sh
# SPDX-License-Identifier: Apache-2.0
# Deterministic lifecycle tests: fixtures replace /proc and Android paths, and
# process inspection is overridden; real processes are never signalled.
set -eu
cd "$(dirname "$0")/.."
. ./module/common/vddropbear.sh
testdir=$(mktemp -d)
trap 'rm -rf "$testdir"' EXIT
umask 077
# Every Android path is redirected into the test directory (re-run after any
# re-source of the library, which resets them).
testvars() {
    STATE=$testdir OWNER=$testdir/owner PIDFILE=$testdir/pid LOCK=$testdir/lock
    MODDIR=$testdir DATA=$testdir/data TOYBOX=$testdir/toybox
    KEYS=$testdir/data/authorized_keys HOSTKEY=$testdir/data/host_ed25519
    MODULES=$testdir/modules MODULES_UPDATE=$testdir/modules_update
    VD_SECRET=$testdir/vdsecret BIN=$testdir/bin DAEMON=$testdir/never-exe
    PROC_TCP=$testdir/tcp PROC_TCP6=$testdir/tcp6 FIB_TRIE=tests/fixtures/fib_trie.a4
    ENVIRON_RC=tests/fixtures/init.environ.rc.a4
}
testvars
mkdir -m 700 "$DATA"
BIND=127.0.0.1
PORT=2222
ABI=armeabi-v7a
ENABLED=0
fixtures=tests/fixtures
: > "$PROC_TCP"; : > "$PROC_TCP6"
ok() { printf 'ok - %s\n' "$*"; }

# --- Enabling and ownership -------------------------------------------------
prepare() { : > "$STATE/prepared"; }
owned() { return 1; }
if start_listener; then exit 1; fi
test ! -e "$STATE/prepared"; ok 'disabled config never starts'
ENABLED=1
# A record naming a live daemon (same executable) that we cannot verify is
# ambiguous: never adopted, never cleared.
same_exe() { [ "$1" = 4321 ]; }
printf '4321 1\n' > "$OWNER"
if start_listener; then exit 1; fi
test ! -e "$STATE/prepared"; test -e "$OWNER"
if stop_listener; then exit 1; fi
test -e "$OWNER"; ok 'unverifiable live owner stays ambiguous'
# A record whose process is gone is stale tmpfs state and is cleared safely.
same_exe() { return 1; }
printf '999999 1\n' > "$OWNER"; printf '999998\n' > "$PIDFILE"
stop_listener
test ! -e "$OWNER"; test ! -e "$PIDFILE"; ok 'stale owner/pid records cleared; stop idempotent'

# --- Pre-spawn failures report clearly and spawn nothing -------------------
printf '#!/bin/sh\n: > "%s/spawned"\nexit 1\n' "$testdir" > "$TOYBOX"; chmod 755 "$TOYBOX"
BIND=192.168.1.42
if start_listener 2>"$testdir/err"; then exit 1; fi
grep -q 'not assigned' "$testdir/err"; test ! -e "$testdir/spawned"; ok 'unassigned bind address fails before spawn'
BIND=192.168.1.99
printf '  sl  local_address rem_address   st\n   0: 00000000:08AE 00000000:0000 0A 00000000:00000000 00:00000000 00000000 0 0 777 1\n' > "$PROC_TCP"
if start_listener 2>"$testdir/err"; then exit 1; fi
grep -q 'already has a listener' "$testdir/err"; test ! -e "$testdir/spawned"; ok 'occupied IPv4 port fails before spawn'
: > "$PROC_TCP"
printf '  sl  local_address remote_address st\n   0: 00000000000000000000000000000000:08AE 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000 0 0 778 1\n' > "$PROC_TCP6"
if start_listener 2>/dev/null; then exit 1; fi
test ! -e "$testdir/spawned"; ok 'occupied IPv6 port fails before spawn'
: > "$PROC_TCP6"

# --- A daemon that cannot bind is reported as failed, quickly ---------------
# Fake toybox runs "setsid env -i ... DAEMON args" as a process that exits at
# once (like dropbear's "Early exit: No listening ports available").
printf '#!/bin/sh\n: > "%s/spawned"\nexit 1\n' "$testdir" > "$TOYBOX"
before=$(date +%s)
if start_listener 2>"$testdir/err"; then exit 1; fi
elapsed=$(( $(date +%s) - before ))
test -e "$testdir/spawned"; test ! -e "$OWNER"
grep -q 'start failed' "$STATE/last-result"
[ "$elapsed" -lt "$READY_WAIT" ]; ok "failed bind reported in ${elapsed}s, no false success"

# --- Idempotent start; verified stop ----------------------------------------
rm -f "$testdir/spawned"
owned() { listener=1234; token=5678; return 0; }
socket_ready() { [ "$1" = 1234 ]; }
start_listener
test ! -e "$testdir/spawned"; ok 'second start with healthy listener spawns nothing'
same_exe() { [ "$1" = 1234 ] && [ ! -f "$STATE/signalled" ]; }
start_id() { printf '9999\n'; }
kill() { printf '%s\n' "$1" > "$STATE/signalled"; }
if stop_listener; then exit 1; fi
test ! -e "$STATE/signalled"; ok 'changed process identity is never signalled'
start_id() { printf '5678\n'; }
printf '1234 5678\n' > "$OWNER"; printf '1234\n' > "$PIDFILE"
stop_listener
test "$(cat "$STATE/signalled")" = 1234
test ! -e "$OWNER"; test ! -e "$PIDFILE"; ok 'verified stop signals only the owned listener'
unset -f kill same_exe start_id owned socket_ready prepare
. ./module/common/vddropbear.sh
testvars

# --- Controller lock: exclusive, and released when the holder dies ----------
if command -v flock >/dev/null 2>&1; then
    printf '#!/bin/sh\nexec "$@"\n' > "$TOYBOX"
    ( lock && echo held > "$testdir/held" && exec sleep 30 ) &
    holder=$!
    i=0; while [ ! -e "$testdir/held" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
    if ( lock 1 ) 2>/dev/null; then kill "$holder"; exit 1; fi
    kill "$holder"; wait "$holder" 2>/dev/null || :
    ( lock 2 ); ok 'lock exclusive; no stale lock after holder is killed'
else
    echo 'skip - flock unavailable on this host (covered on Android)'
fi

# --- Network readiness from /proc/net/fib_trie (A4 sample) -----------------
address_assigned 127.0.0.1; address_assigned 0.0.0.0
address_assigned 192.168.1.99
if address_assigned 192.168.1.98; then exit 1; fi
if address_assigned 192.168.1.0; then exit 1; fi   # route entry, not a local address
if address_assigned 192.168.1.255; then exit 1; fi # broadcast entry
FIB_TRIE=$testdir/missing
if address_assigned 192.168.1.99; then exit 1; fi
FIB_TRIE=$fixtures/fib_trie.a4
BIND=192.168.1.99; wait_address 0
BIND=192.168.1.98; if wait_address 2; then exit 1; fi
ok 'address readiness: local only, bounded wait'
test "$(hex_address 192.168.1.99)" = 6301A8C0
test "$(hex_address 0.0.0.0)" = 00000000; ok 'listener address encoding'

# --- Android environment for pm/am over SSH --------------------------------
ENVIRON_RC=$fixtures/init.environ.rc.a4
unset BOOTCLASSPATH ANDROID_ROOT 2>/dev/null || :
case "$(platform_value BOOTCLASSPATH)" in /system/framework/core-oj.jar:*) ;; *) exit 1;; esac
test "$(platform_value ANDROID_ROOT)" = /system
ANDROID_ROOT=/override; test "$(platform_value ANDROID_ROOT)" = /override
test -z "$(platform_value ANDROID_ART_ROOT)"; ok 'platform environment falls back to init.environ.rc'

# --- Public keys -------------------------------------------------------------
good=AAAAC3NzaC1lZDI1NTE5AAAAIB6t5vBpOd3OZQ4zJh3yPPV0EuBSpaXv5i1qD9VDf8mS
test "$(canon_key "ssh-ed25519 $good host@pc")" = "ssh-ed25519 $good"
for bad in "ssh-rsa $good" "ssh-ed25519 ${good}A" "ssh-ed25519 AAAA;id" 'command="id" ssh-ed25519 '"$good" '' "ssh-ed25519"; do
    if canon_key "$bad" >/dev/null; then echo "accepted bad key: $bad" >&2; exit 1; fi
done
ok 'only plain ssh-ed25519 keys are accepted'
printf '# comment\nssh-ed25519 %s a4_tv\nssh-rsa AAAAB3Nza x\nssh-ed25519 %s dup\n' "$good" "$good" > "$testdir/in"
import_keys "$testdir/in" > "$testdir/out"
grep -q '1 imported, 1 skipped' "$testdir/out"
test "$(cat "$KEYS")" = "ssh-ed25519 $good"
import_keys "$testdir/in" | grep -q '0 imported'; ok 'key import canonical and deduplicated'

# --- Upstream coexistence ----------------------------------------------------
mkdir -p "$MODULES"
upstream_running() { return 1; }
if upstream_blocks 2>/dev/null; then exit 1; fi
mkdir -p "$MODULES/vddropbear"
upstream_blocks 2>/dev/null
: > "$MODULES/vddropbear/disable"
if upstream_blocks 2>/dev/null; then exit 1; fi
upstream_running() { return 0; }
upstream_blocks 2>/dev/null
upstream_running() { return 1; }
mkdir -p "$MODULES_UPDATE/vddropbear"
upstream_blocks 2>/dev/null
ok 'upstream may remain only disabled and stopped'

# --- Migration from upstream VD Dropbear ------------------------------------
rm -f "$KEYS" "$HOSTKEY"
mkdir -m 700 "$VD_SECRET"
printf 'PRIVATE-KEY-BYTES\n' > "$VD_SECRET/hostkey_ed25519"
printf 'ssh-ed25519 HOSTPUB root@a4\n' > "$VD_SECRET/hostkey_ed25519.pub"
printf 'ssh-ed25519 %s a4_tv\n' "$good" > "$VD_SECRET/authorized_keys"
chmod 600 "$VD_SECRET"/*
stat() { case "$2" in %u) echo 0;; *) echo "0:$(command stat -c %a "$3")";; esac; }
mkdir -p "$BIN"
printf '#!/bin/sh\ngrep -q PRIVATE "$3" && printf "Public key portion is:\\nssh-ed25519 HOSTPUB root@a4\\n"\n' > "$BIN/dropbearkey"
chmod 755 "$BIN/dropbearkey"
import_vd > "$testdir/out"
cmp -s "$HOSTKEY" "$VD_SECRET/hostkey_ed25519"
test "$(cat "$KEYS")" = "ssh-ed25519 $good"
if grep -q PRIVATE "$testdir/out"; then exit 1; fi
test -f "$VD_SECRET/hostkey_ed25519"; ok 'import copies host key and keys; source untouched, no secret printed'
import_vd | grep -q 'already identical'; ok 'repeat import is idempotent'
echo OTHER > "$HOSTKEY"; chmod 600 "$HOSTKEY"
if import_vd 2>/dev/null; then exit 1; fi
grep -q OTHER "$HOSTKEY"; ok 'different existing host key is never overwritten'
rm -f "$HOSTKEY"
printf 'ssh-ed25519 MISMATCH root@a4\n' > "$VD_SECRET/hostkey_ed25519.pub"
if import_vd 2>/dev/null; then exit 1; fi
test ! -e "$HOSTKEY"; ok 'host key not matching its .pub is rejected'
unset -f stat

# start_id field extraction against a real process, no signal.
( . ./module/common/vddropbear.sh; value=$(start_id "$$"); case "$value" in ''|*[!0-9]*) exit 1;; esac )
echo 'Lifecycle simulation passed (not device qualification).'
