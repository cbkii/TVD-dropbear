#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# End-to-end test of the native TVD daemon and tvddctl lifecycle on a real
# Android API 28 userspace (bionic, mksh, toybox), for the CI emulator.
# It is NOT physical A4 qualification. It runs from a disposable emulator
# directory and must never be pointed at a physical device.
#   SERIAL=emulator-5554 ABI=x86_64 bash tests/android_e2e.sh
set -euo pipefail
cd "$(dirname "$0")/.."
SERIAL=${SERIAL:-emulator-5554}
ABI=${ABI:-x86_64}
PORT=2222
FWD=22222
A=(adb -s "$SERIAL")
case "$SERIAL" in emulator-*) ;; *) echo "refusing: $SERIAL is not an emulator" >&2; exit 2;; esac
T=/data/local/tmp/tvd-e2e
CTL="/system/bin/sh $T/module/tvddctl"
work=$(mktemp -d)
trap 'rm -rf "$work"; "${A[@]}" forward --remove tcp:$FWD >/dev/null 2>&1 || :' EXIT
pass=0
ok() { pass=$((pass+1)); printf 'ok %d - %s\n' "$pass" "$*"; }
die() { printf 'not ok - %s\n' "$*" >&2; "${A[@]}" shell "logcat -d -s dropbear | tail -n 20; $CTL logs" >&2 || :; exit 1; }
dev() { "${A[@]}" shell "$@"; }
listeners() { dev "cat /proc/net/tcp /proc/net/tcp6" | awk -v p=":$(printf '%04X' $PORT)" '$4=="0A" && substr($2,length($2)-4)==p' | wc -l | tr -d ' '; }

"${A[@]}" root >/dev/null; "${A[@]}" wait-for-device
test "$(dev getprop ro.build.version.sdk | tr -d '\r')" = 28 || die 'emulator is not API 28'
test "$(dev id -u | tr -d '\r')" = 0 || die 'adb root unavailable'
dev "[ ! -e /etc/passwd ] && [ ! -e /etc/shells ] && [ ! -e /system/etc/shells ]" || die 'expected no Linux account files'
ok 'API 28 root userspace without /etc/passwd or /etc/shells'

ssh-keygen -q -t ed25519 -N '' -C ci -f "$work/id"
ssh-keygen -q -t ed25519 -N '' -C other -f "$work/other"
ssh-keygen -q -t rsa -b 2048 -N '' -C rsa -f "$work/rsa"
dev "rm -rf $T /data/adb/tvddropbear /dev/tvddropbear /data/misc_ce/0/vddropbear /data/adb/modules/vddropbear"
dev "mkdir -p $T" && "${A[@]}" push module "$T/" >/dev/null
dev "chmod 755 $T/module/tvddctl $T/module/bin/$ABI/*"
# What customize.sh does on a Magisk install: seed the disabled default config.
dev "mkdir -m 700 /data/adb/tvddropbear && cp $T/module/common/config.default /data/adb/tvddropbear/config && chmod 600 /data/adb/tvddropbear/config"
dev "ls -l $T/module/bin/$ABI/tvddropbear" | grep -q '^-rwxr-xr-x' || die 'daemon not executable'

# --- Migration from an upstream-style VD Dropbear store ---------------------
dev "mkdir -p /data/misc_ce/0/vddropbear/secret && chmod 700 /data/misc_ce/0/vddropbear /data/misc_ce/0/vddropbear/secret"
dev "$T/module/bin/$ABI/dropbearkey -t ed25519 -f /data/misc_ce/0/vddropbear/secret/hostkey_ed25519 >/dev/null"
dev "$T/module/bin/$ABI/dropbearkey -y -f /data/misc_ce/0/vddropbear/secret/hostkey_ed25519 | grep ^ssh-ed25519 > /data/misc_ce/0/vddropbear/secret/hostkey_ed25519.pub"
"${A[@]}" shell "cat > /data/misc_ce/0/vddropbear/secret/authorized_keys" < "$work/id.pub"
dev "chmod 600 /data/misc_ce/0/vddropbear/secret/*"
upstream_pub=$(dev "cut -d' ' -f1,2 /data/misc_ce/0/vddropbear/secret/hostkey_ed25519.pub" | tr -d '\r')
dev "mkdir -p /data/adb/modules/vddropbear"   # installed and enabled upstream
dev "$CTL import-vd --accept-de-storage" | tr -d '\r' > "$work/import" || die 'import-vd failed'
grep -q '1 imported' "$work/import" || die 'key not imported'
if grep -q 'PRIVATE\|BEGIN' "$work/import"; then die 'import printed key material'; fi
fp=$(dev "$CTL fingerprint" | tr -d '\r' | awk '$1=="ssh-ed25519"{print $1" "$2}')
[ "$fp" = "$upstream_pub" ] || die 'host key not preserved'
dev "test \$(stat -c %u:%a /data/adb/tvddropbear/host_ed25519) = 0:600 && test \$(stat -c %u:%a /data/adb/tvddropbear/authorized_keys) = 0:600" || die 'imported credential permissions'
dev "test -f /data/misc_ce/0/vddropbear/secret/hostkey_ed25519" || die 'upstream store modified'
ok 'import-vd preserved host key and authorised key with 0600 root ownership'

# --- Key management ----------------------------------------------------------
if "${A[@]}" shell "$CTL keys add" < "$work/rsa.pub" 2>/dev/null; then die 'RSA key accepted'; fi
"${A[@]}" shell "$CTL keys add" < "$work/id.pub" || die 'keys add'
test "$(dev "$CTL keys list" | grep -c ssh-ed25519)" = 1 || die 'duplicate key added'
ok 'key add is canonical, idempotent and Ed25519-only'

# --- Coexistence and enabling -------------------------------------------------
dev "$CTL enable" 2>/dev/null && die 'enabled while upstream module enabled'
dev "touch /data/adb/modules/vddropbear/disable"
dev "$CTL enable" || die 'enable'
ok 'upstream module must be disabled before TVD runs'

# --- Startup: duplicate and concurrent requests yield one listener ----------
dev "$CTL start & $CTL start & wait" >/dev/null 2>&1 || :
dev "$CTL start" || die 'start'
dev "$CTL status" | grep -q state=listening || die 'not listening'
[ "$(listeners)" = 1 ] || die "expected exactly one listener, got $(listeners)"
pid1=$(dev "$CTL status --json" | tr -d '\r' | sed 's/.*"pid":\([0-9]*\).*/\1/')
dev "$CTL start" || die 'repeat start'
pid2=$(dev "$CTL status --json" | tr -d '\r' | sed 's/.*"pid":\([0-9]*\).*/\1/')
[ "$pid1" = "$pid2" ] && [ "$(listeners)" = 1 ] || die 'repeat start spawned another daemon'
ok "concurrent and repeated start: exactly one listener (pid $pid1)"

# --- SSH ---------------------------------------------------------------------
"${A[@]}" forward tcp:$FWD tcp:$PORT >/dev/null
printf '[127.0.0.1]:%s %s\n' "$FWD" "$fp" > "$work/known_hosts"
SSHO=(-F /dev/null -o BatchMode=yes -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes
      -o UserKnownHostsFile="$work/known_hosts" -o ConnectTimeout=10 -p "$FWD")
SCPO=("${SSHO[@]:0:${#SSHO[@]}-2}" -P "$FWD")
s() { ssh "${SSHO[@]}" -i "$work/id" root@127.0.0.1 "$@"; }
test "$(s id -u)" = 0 || die 'root shell'
s id | grep -q 'uid=0(root)' || die 'id'
ok 'public-key root login, host key verified strictly'
test "$(s getprop ro.build.version.sdk)" = 28 || die 'getprop'
test "$(s 'echo $SHELL')" = /system/bin/sh || die 'shell'
s 'echo $BOOTCLASSPATH' | grep -q core-oj.jar || die 'BOOTCLASSPATH missing'
s 'pm list packages' | grep -qx 'package:android' || die 'pm'
s 'dumpsys -l' | grep -q activity || die 'dumpsys'
s 'am get-config' >/dev/null 2>&1 || s 'am stack list' >/dev/null || die 'am'
s 'content query --uri content://settings/global --projection name' | grep -q name= || die 'content'
s 'logcat -d -t 1' >/dev/null || die 'logcat'
ok 'Android framework commands: getprop pm am dumpsys content logcat'
set +e; s 'exit 7'; rc=$?; set -e
[ "$rc" = 7 ] || die "exit status $rc"
out=$(printf 'id -u\nexit\n' | ssh "${SSHO[@]}" -tt -i "$work/id" root@127.0.0.1 2>/dev/null | tr -d '\r')
printf '%s\n' "$out" | grep -qx 0 || die 'interactive PTY session'
ok 'non-interactive exit status and interactive PTY session'

# --- Authentication rejections ----------------------------------------------
for user in shell system nosuchuser; do
    if ssh "${SSHO[@]}" -i "$work/id" "$user@127.0.0.1" true 2>/dev/null; then die "user $user accepted"; fi
done
dev "logcat -d -s dropbear" > "$work/logcat" || :
grep -q 'non-root account rejected' "$work/logcat" || die 'non-root rejection not logged'
if grep -q 'invalid shell' "$work/logcat"; then die 'root shell rejected as invalid'; fi
if ssh "${SSHO[@]}" -i "$work/other" root@127.0.0.1 true 2>/dev/null; then die 'unknown key accepted'; fi
if ssh "${SSHO[@]}" -i "$work/rsa" root@127.0.0.1 true 2>/dev/null; then die 'unlisted RSA key accepted'; fi
methods=$(ssh -F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$work/known_hosts" \
    -o PubkeyAuthentication=no -o PreferredAuthentications=password,keyboard-interactive -p "$FWD" -v root@127.0.0.1 true 2>&1 | grep 'Authentications that can continue' | sort -u || :)
[ -n "$methods" ] || die 'no auth negotiation seen'
printf '%s\n' "$methods" | grep -q password && die "password offered: $methods"
ok 'non-root, unknown, wrong keys rejected; only publickey offered'

# --- File transfer -------------------------------------------------------------
head -c 1048576 /dev/urandom > "$work/blob"
sftp "${SSHO[@]}" -i "$work/id" -b - root@127.0.0.1 >/dev/null <<EOF
put $work/blob $T/blob
get $T/blob $work/blob.back
EOF
cmp -s "$work/blob" "$work/blob.back" || die 'sftp round trip'
scp "${SCPO[@]}" -i "$work/id" "$work/blob" root@127.0.0.1:$T/blob2 >/dev/null || die 'scp (SFTP protocol)'
rsync -a -e "ssh ${SSHO[*]} -i $work/id" "$work/blob" root@127.0.0.1:$T/blob3 || die 'rsync'
remote=$(s "sha256sum $T/blob $T/blob2 $T/blob3" | awk '{print $1}' | sort -u)
[ "$remote" = "$(sha256sum "$work/blob" | awk '{print $1}')" ] || die 'transfer hashes'
ok 'sftp, scp (SFTP) and rsync transfers hash-identical'

# --- Lifecycle ------------------------------------------------------------------
rss=$(dev "awk '/VmRSS/{print \$2}' /proc/$pid1/status" | tr -d '\r')
ok "idle listener VmRSS ${rss} kB (emulator x86_64, informational)"
dev "$CTL restart" || die 'restart'
pid3=$(dev "$CTL status --json" | tr -d '\r' | sed 's/.*"pid":\([0-9]*\).*/\1/')
[ "$pid3" != "$pid1" ] && [ "$(listeners)" = 1 ] || die 'restart'
test "$(s id -u)" = 0 || die 'login after restart'
dev "$CTL stop" && dev "$CTL stop" || die 'stop not idempotent'
[ "$(listeners)" = 0 ] || die 'listener survived stop'
dev "$CTL status" | grep -q state=stopped || die 'status after stop'
ok 'restart replaces listener; stop is idempotent and leaves no listener'

# Occupied port: fail fast, never report success, never kill the other owner.
dev "toybox nc -L -p $PORT -s 127.0.0.1 true </dev/null >/dev/null 2>&1 & echo \$! > $T/nc.pid"
sleep 1
if dev "$CTL start" 2>"$work/err"; then die 'start succeeded on occupied port'; fi
grep -q 'already has a listener' "$work/err" || die 'occupied port message'
dev "kill \$(cat $T/nc.pid)" || die 'other listener was killed by tvddctl'
sleep 1
ok 'occupied port reported, other listener untouched'

# Bind address not assigned (network not up): fail with a clear message.
dev "$CTL config set BIND 192.168.77.77" || die 'config set'
if dev "$CTL start" 2>"$work/err"; then die 'start succeeded without address'; fi
grep -q 'not assigned' "$work/err" || die 'address message'
dev "$CTL config set BIND 127.0.0.1"
ok 'unassigned bind address reported without spawning'

# Explicit wildcard bind (the A4 boot fix option) and the boot entry point.
dev "$CTL config set BIND 0.0.0.0" && dev "$CTL start" || die 'wildcard start'
dev "awk '\$4==\"0A\"' /proc/net/tcp" | grep -q "00000000:$(printf '%04X' $PORT)" || die 'wildcard socket'
test "$(s id -u)" = 0 || die 'login over wildcard bind'
dev "/system/bin/sh $T/module/tvddctl boot" || die 'boot entry with running listener'
[ "$(listeners)" = 1 ] || die 'boot entry duplicated the listener'
dev "$CTL disable" || die 'disable'
[ "$(listeners)" = 0 ] || die 'disable left listener'
ok 'explicit 0.0.0.0 bind works; boot entry idempotent; disable stops'

dev "[ -c /dev/null ]" || die '/dev/null is no longer a character device'
ok '/dev/null still a character device after all lifecycle operations'
dev "rm -rf $T /data/adb/tvddropbear /dev/tvddropbear /data/misc_ce/0/vddropbear /data/adb/modules/vddropbear"
echo "Android API 28 emulator end-to-end: $pass checks passed (not physical A4 qualification)."
