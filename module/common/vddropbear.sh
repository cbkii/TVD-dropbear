#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Derived from VD Dropbear (Copyright 2026 VD171); TV lifecycle implementation.
# This library is sourced; it does not perform mutations on load.
# Android 9 (API 28) compatible: mksh, toybox and /system/bin/awk only.
DATA=/data/adb/tvddropbear
SHIM=/dev/tvddropbear
STATE=$SHIM/state
KEYS=$DATA/authorized_keys
HOSTKEY=$DATA/host_ed25519
CONFIG=$DATA/config
PIDFILE=$STATE/listener.pid
OWNER=$STATE/listener.identity
LOCK=$STATE/control.lock
BINLINK=$DATA/bin
# User-owned interactive shell customisation; never replaced by module updates.
SHELLDIR=$DATA/shell
TOYBOX=/system/bin/toybox
# Fixed Android sources; tests substitute fixtures after sourcing.
PROC_TCP=/proc/net/tcp
PROC_TCP6=/proc/net/tcp6
FIB_TRIE=/proc/net/fib_trie
ENVIRON_RC=/init.environ.rc
MODULES=/data/adb/modules
MODULES_UPDATE=/data/adb/modules_update
UPSTREAM_ID=vddropbear
VD_SECRET=/data/misc_ce/0/vddropbear/secret
READY_WAIT=10
BOOT_ADDRESS_WAIT=120
START_ADDRESS_WAIT=5
LOCK_WAIT=5
# Platform variables that app_process tools (pm, am, content, cmd) need.
PLATFORM_ENV='ANDROID_ROOT ANDROID_DATA ANDROID_STORAGE ANDROID_ASSETS ANDROID_BOOTLOGO EXTERNAL_STORAGE ASEC_MOUNTPOINT DOWNLOAD_CACHE BOOTCLASSPATH SYSTEMSERVERCLASSPATH DEX2OATBOOTCLASSPATH ANDROID_RUNTIME_ROOT ANDROID_ART_ROOT ANDROID_I18N_ROOT ANDROID_TZDATA_ROOT'

fail() { printf '%s\n' "$*" >&2; return 1; }
private_dir() {
    [ ! -L "$1" ] || return 1
    [ -d "$1" ] || mkdir -m 700 "$1" || return 1
    [ "$(stat -c '%u:%a' "$1")" = 0:700 ]
}
private_file() {
    [ -f "$1" ] && [ ! -L "$1" ] &&
        [ "$(stat -c '%u:%a' "$1")" = 0:600 ]
}
setup() {
    [ "$(id -u)" = 0 ] || { fail 'root required'; return 1; }
    umask 077
    if [ "${1:-}" = inspect ]; then
        [ -d "$DATA" ] && [ ! -L "$DATA" ] && [ "$(stat -c '%u:%a' "$DATA")" = 0:700 ] || return 1
        for dir in "$SHIM" "$STATE"; do
            if [ -e "$dir" ] || [ -L "$dir" ]; then
                [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u:%a' "$dir")" = 0:700 ] || return 1
            fi
        done
    else
        private_dir "$DATA" && private_dir "$SHIM" && private_dir "$STATE" || { fail 'unsafe state directory'; return 1; }
    fi
    ABI=$(getprop ro.product.cpu.abi)
    # x86_64 exists only for the CI Android API 28 emulator test; the installer
    # and packager accept ARM only.
    case "$ABI" in armeabi-v7a|arm64-v8a|x86_64) ;; *) fail "unsupported ABI: $ABI"; return 1;; esac
    BIN=$MODDIR/bin/$ABI
    DAEMON=$BIN/tvddropbear
    [ -x "$DAEMON" ] && [ -x "$BIN/dropbearkey" ] &&
        [ -x "$BIN/sftp-server" ] && [ -x "$BIN/rsync" ] || { fail 'incomplete native payload'; return 1; }
}
valid_bind() {
    # IPv4 loopback, RFC1918 unicast, or the explicit IPv4 wildcard 0.0.0.0
    # (all IPv4 interfaces; must be configured deliberately). No public,
    # multicast, broadcast or ambiguous octal addresses.
    case "$1" in ''|*[!0-9.]*) return 1;; esac
    printf '%s\n' "$1" | awk -F. '
      NF!=4 {exit 1}
      {for(i=1;i<=4;i++) if($i !~ /^(0|[1-9][0-9]*)$/ || $i>255) exit 1
       if($0=="127.0.0.1" || $0=="0.0.0.0") exit 0
       if($4==0 || $4==255) exit 1
       if($1==10 || ($1==172 && $2>=16 && $2<=31) || ($1==192 && $2==168)) exit 0
       exit 1}'
}
valid_port() {
    case "$1" in ''|*[!0-9]*|0*) return 1;; esac
    [ "${#1}" -le 5 ] && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]
}
load_config() {
    private_file "$CONFIG" || return 1
    ENABLED= BIND= PORT=
    while IFS='=' read -r k v || [ -n "$k$v" ]; do
        case "$k" in
            ENABLED) [ -z "$ENABLED" ] || return 1; case "$v" in 0|1) ENABLED=$v;; *) return 1;; esac;;
            BIND) [ -z "$BIND" ] && valid_bind "$v" || return 1; BIND=$v;;
            PORT) [ -z "$PORT" ] && valid_port "$v" || return 1; PORT=$v;;
            *) return 1;;
        esac
    done < "$CONFIG"
    [ -n "$ENABLED" ] && [ -n "$BIND" ] && [ -n "$PORT" ]
}
write_config() {
    tmp=$(mktemp "$DATA/config.XXXXXX") || return 1
    printf 'ENABLED=%s\nBIND=%s\nPORT=%s\n' "$ENABLED" "$BIND" "$PORT" > "$tmp" &&
        chmod 600 "$tmp" && mv -f "$tmp" "$CONFIG" || { rm -f "$tmp"; return 1; }
}
# Exclusive control lock: an atomic mkdir holding "PID START_TIME" of the
# holder. (toybox flock cannot be used: mksh opens exec'd fds close-on-exec.)
# A lock whose recorded holder no longer runs is reclaimed; the stale
# directory is moved aside atomically and discarded only if it still names
# that dead holder, so a live lock is never removed.
lock() {
    lock_wait=${1:-$LOCK_WAIT}; i=0
    [ ! -f "$LOCK" ] || rm -f "$LOCK"
    while ! mkdir -m 700 "$LOCK" 2>/dev/null; do
        holder=$(cat "$LOCK/holder" 2>/dev/null) || holder=
        set -- $holder
        if [ "$#" = 2 ] && ! { valid_pid "$1" && [ "$(start_id "$1")" = "$2" ]; }; then
            stale=$STATE/stale-lock.$$
            if mv "$LOCK" "$stale" 2>/dev/null; then
                if [ "$(cat "$stale/holder" 2>/dev/null)" = "$holder" ]; then
                    rm -rf "$stale"
                else
                    mv "$stale" "$LOCK" 2>/dev/null || rm -rf "$stale"
                fi
            fi
            continue
        fi
        [ "$i" -lt "$lock_wait" ] || { fail 'another tvddctl lifecycle operation is in progress'; return 1; }
        i=$((i+1)); sleep 1
    done
    printf '%s %s\n' "$$" "$(start_id "$$")" > "$LOCK/holder" || { rm -rf "$LOCK"; return 1; }
    trap 'rm -rf "$LOCK"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}
# /proc stat comm can contain spaces and parentheses. Strip through final ")".
start_id() {
    line=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
    rest=${line##*) }
    set -- $rest
    [ "$#" -ge 20 ] && [ "$1" != Z ] || return 1
    printf '%s\n' "${20}"
}
valid_pid() { case "$1" in ''|*[!0-9]*|0*) return 1;; esac; [ "$1" -gt 1 ] 2>/dev/null; }
same_exe() { valid_pid "$1" && [ "$(readlink "/proc/$1/exe" 2>/dev/null)" = "$DAEMON" ]; }
owned() {
    private_file "$OWNER" || return 1
    IFS=' ' read -r listener token extra < "$OWNER" || return 1
    [ -z "$extra" ] && same_exe "$listener" && [ "$(start_id "$listener")" = "$token" ] && [ -n "$token" ]
}
hex_address() { printf '%s\n' "$1" | awk -F. '{printf "%02X%02X%02X%02X",$4,$3,$2,$1}'; }
socket_ready() {
    # Verify that the recorded listener owns the exact expected listening socket.
    address=$(hex_address "$BIND")
    hexport=$(printf '%04X' "$PORT")
    for fd in /proc/"$1"/fd/*; do
        link=$(readlink "$fd" 2>/dev/null) || continue
        case "$link" in socket:\[*\]) inode=${link#socket:\[}; inode=${inode%\]};; *) continue;; esac
        awk -v addr="$address:$hexport" -v inode="$inode" \
          '$2==addr && $4=="0A" && $10==inode {found=1} END {if (found) exit 0; exit 1}' "$PROC_TCP" && return 0
    done
    return 1
}
# Any TCP listener (IPv4 or IPv6, any address) already on the configured port.
port_busy() {
    hexport=$(printf '%04X' "$PORT")
    for table in "$PROC_TCP" "$PROC_TCP6"; do
        [ -r "$table" ] || continue
        awk -v port="$hexport" '$4=="0A" {n=split($2,a,":"); if (a[n]==port) found=1} END {if (found) exit 0; exit 1}' "$table" && return 0
    done
    return 1
}
# Is the IPv4 address configured locally? /proc/net/fib_trie lists local
# addresses as a "|-- ADDR" leaf followed by "/32 host LOCAL" (no ip/ss needed).
address_assigned() {
    case "$1" in 127.0.0.1|0.0.0.0) return 0;; esac
    [ -r "$FIB_TRIE" ] || return 1
    awk -v a="$1" '
      $1=="|--" && $2==a {cand=1; next}
      $1=="|--" || $1=="+--" {cand=0}
      cand && /\/32 host LOCAL/ {found=1}
      END {if (found) exit 0; exit 1}' "$FIB_TRIE"
}
# Bounded wait for the bind address; a one-shot boot step, not a watcher.
wait_address() {
    i=0
    until address_assigned "$BIND"; do
        [ "$i" -lt "$1" ] || return 1
        i=$((i+2)); sleep 2
    done
}
record() {
    tmp=$(mktemp "$STATE/result.XXXXXX") || return 1
    printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$*" > "$tmp" &&
        mv -f "$tmp" "$STATE/last-result" || { rm -f "$tmp"; return 1; }
}
# Platform variable from this environment, else from /init.environ.rc
# (a boot or su context may lack BOOTCLASSPATH, which breaks pm/am silently).
# Names come only from the fixed PLATFORM_ENV list.
platform_value() {
    eval "pv=\${$1:-}"
    if [ -z "$pv" ] && [ -r "$ENVIRON_RC" ]; then
        pv=$(awk -v n="$1" '$1=="export" && $2==n {print $3; exit}' "$ENVIRON_RC")
    fi
    printf '%s' "$pv"
}
upstream_running() {
    for p in /proc/[0-9]*; do
        case "$(readlink "$p/exe" 2>/dev/null)" in */"$UPSTREAM_ID"/bin/*) return 0;; esac
        [ "$(cat "$p/comm" 2>/dev/null)" != "$UPSTREAM_ID" ] || return 0
    done
    return 1
}
# Upstream VD Dropbear may stay installed (for rollback) only while it is
# disabled in Magisk and has no running daemon: never two listeners.
upstream_blocks() {
    if [ -d "$MODULES_UPDATE/$UPSTREAM_ID" ]; then
        fail 'upstream VD Dropbear install/update pending; reboot or cancel it first' || :; return 0
    fi
    if [ -d "$MODULES/$UPSTREAM_ID" ] && [ ! -e "$MODULES/$UPSTREAM_ID/disable" ] && [ ! -e "$MODULES/$UPSTREAM_ID/remove" ]; then
        fail "upstream VD Dropbear is enabled; disable it: touch $MODULES/$UPSTREAM_ID/disable" || :; return 0
    fi
    if upstream_running; then
        fail 'upstream VD Dropbear daemon is running; stop it before starting TVD' || :; return 0
    fi
    return 1
}
# Remove PID/owner records whose process no longer runs our daemon. Nothing is
# signalled; a record naming a live daemon process is kept and stays ambiguous.
clear_stale() {
    for f in "$OWNER" "$PIDFILE"; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        [ -f "$f" ] && [ ! -L "$f" ] || continue
        IFS=' ' read -r p _ < "$f" 2>/dev/null || p=
        same_exe "$p" || rm -f "$f"
    done
}
prepare() {
    [ -f "$DATA/de-storage-accepted" ] && private_file "$DATA/de-storage-accepted" ||
        { fail 'run init --accept-de-storage over authenticated ADB first'; return 1; }
    private_file "$HOSTKEY" && private_file "$KEYS" && [ -s "$KEYS" ] ||
        { fail 'host key or authorised keys missing'; return 1; }
    ! upstream_blocks || return 1
    private_dir "$SHIM" && private_dir "$BINLINK" || return 1
    # The Android /data ancestors fail upstream's permission walk. Preserve
    # upstream issue #1's root-owned /dev shim; do not chmod Android ancestors.
    [ ! -e "$SHIM/authorized_keys" ] || [ -L "$SHIM/authorized_keys" ] || return 1
    ln -sfn "$KEYS" "$SHIM/authorized_keys" || return 1
    for tool in sftp-server rsync; do
        [ ! -e "$BINLINK/$tool" ] || [ -L "$BINLINK/$tool" ] || return 1
        ln -sfn "$BIN/$tool" "$BINLINK/$tool" || return 1
    done
    private_dir "$SHELLDIR" && private_dir "$SHELLDIR/bin" || return 1
    # Seed a default mksh ENV profile only if absent; existing files are kept.
    if [ ! -e "$SHELLDIR/profile" ] && [ ! -L "$SHELLDIR/profile" ]; then
        printf '%s
'             '# TVD interactive SSH profile (mksh $ENV). Yours to edit; kept across updates.'             'case $- in *i*) ;; *) return 0;; esac'             '[ ! -r /system/etc/mkshrc ] || . /system/etc/mkshrc'             "PATH=\$PATH:$SHELLDIR/bin"             "HISTFILE=$SHELLDIR/history"             'HISTSIZE=1000' > "$SHELLDIR/profile" && chmod 600 "$SHELLDIR/profile" || return 1
    fi
}
start_listener() {
    [ "$ENABLED" = 1 ] || { fail 'disabled; provision and enable first'; return 1; }
    [ ! -e "$MODDIR/disable" ] && [ ! -e "$MODDIR/remove" ] || { fail 'Magisk module disabled or pending removal'; return 1; }
    clear_stale
    if owned; then
        socket_ready "$listener" && return 0
        fail 'owned listener exists but configured socket is not ready; inspect before restart'; return 1
    fi
    # A live daemon without a verified ownership record cannot safely be adopted.
    [ ! -e "$OWNER" ] && [ ! -e "$PIDFILE" ] &&
        [ ! -L "$OWNER" ] && [ ! -L "$PIDFILE" ] ||
        { fail 'stale/ambiguous ownership; inspect over ADB before clearing state'; return 1; }
    prepare || return 1
    address_assigned "$BIND" ||
        { record "start failed: $BIND not assigned (network down?)" || :; fail "bind address $BIND is not assigned on this device (network not up?)"; return 1; }
    if port_busy; then
        record "start failed: port $PORT already in use" || :
        fail "TCP port $PORT already has a listener (another SSH server?)"; return 1
    fi
    # Session environment: only fixed platform variables, no inherited secrets.
    # No password support is compiled in; forwarding is disabled.
    # ENV: mksh sources it for interactive shells only (sh -c, sftp, rsync unaffected).
    set -- "PATH=$BINLINK:/system/bin:/system/xbin" "HOME=$DATA" "DROPBEAR_AUTHKEYS=$SHIM/authorized_keys" "ENV=$SHELLDIR/profile"
    for name in $PLATFORM_ENV; do
        value=$(platform_value "$name")
        [ -z "$value" ] || set -- "$@" "$name=$value"
    done
    "$TOYBOX" setsid env -i "$@" \
        "$DAEMON" -F -e -j -k -T 3 -r "$HOSTKEY" -P "$PIDFILE" -p "$BIND:$PORT" \
        </dev/null >/dev/null 2>&1 9>&- &
    spawned=$!
    spawned_token=$(start_id "$spawned") || spawned_token=
    i=0
    while [ "$i" -lt "$READY_WAIT" ]; do
        if [ -f "$PIDFILE" ] && [ ! -L "$PIDFILE" ]; then
            candidate=$(cat "$PIDFILE")
            if same_exe "$candidate"; then
                token=$(start_id "$candidate") || break
                if socket_ready "$candidate"; then
                    tmp=$(mktemp "$STATE/owner.XXXXXX") || break
                    printf '%s %s\n' "$candidate" "$token" > "$tmp" &&
                        mv -f "$tmp" "$OWNER" || { rm -f "$tmp"; break; }
                    record "listening $BIND:$PORT pid=$candidate" || :
                    return 0
                fi
            fi
        fi
        # The daemon exits at once if it cannot bind; do not wait out the timeout.
        if [ "$i" -ge 1 ] && ! same_exe "$spawned" && ! same_exe "$(cat "$PIDFILE" 2>/dev/null)"; then
            break
        fi
        i=$((i+1)); sleep 1
    done
    # Do not kill a guessed PID. Only stop our still-running direct child.
    if [ -n "$spawned_token" ] && same_exe "$spawned" && [ "$(start_id "$spawned")" = "$spawned_token" ]; then
        kill "$spawned" 2>/dev/null || :
        sleep 1
    fi
    clear_stale
    record 'start failed: no verified listener; see tvddctl logs' || :
    fail 'listener startup failed: daemon did not bind; run tvddctl logs'
}
stop_listener() {
    clear_stale
    if ! owned; then
        [ ! -e "$OWNER" ] && [ ! -e "$PIDFILE" ] && [ ! -L "$OWNER" ] && [ ! -L "$PIDFILE" ] && return 0
        fail 'ambiguous listener ownership; inspect via ADB'; return 1
    fi
    p=$listener; identity=$token
    # Never signal by name or a stale PID. Recheck immediately before signal.
    same_exe "$p" && [ "$(start_id "$p")" = "$identity" ] || return 1
    kill "$p" || return 1
    i=0
    while same_exe "$p" && [ "$(start_id "$p")" = "$identity" ]; do
        [ "$i" -lt 10 ] || { fail 'listener did not stop; no automatic SIGKILL'; return 1; }
        i=$((i+1)); sleep 1
    done
    rm -f "$OWNER" "$PIDFILE"
    record 'listener stopped; existing authenticated sessions may remain' || :
    return 0
}
status() {
    state=stopped; pid=null
    if owned; then
        pid=$listener
        state=not-ready
        socket_ready "$listener" && state=listening
    elif [ -e "$OWNER" ] || [ -e "$PIDFILE" ] || [ -L "$OWNER" ] || [ -L "$PIDFILE" ]; then
        state=ambiguous
    elif [ "$ENABLED" = 0 ]; then state=disabled
    fi
    if [ "${1:-}" = --json ]; then
        printf '{"state":"%s","enabled":%s,"bind":"%s","port":%s,"abi":"%s","pid":%s}\n' "$state" "$ENABLED" "$BIND" "$PORT" "$ABI" "$pid"
    else
        printf 'state=%s enabled=%s bind=%s port=%s abi=%s pid=%s\n' "$state" "$ENABLED" "$BIND" "$PORT" "$ABI" "$pid"
    fi
}
# Canonical "ssh-ed25519 BLOB" from one public-key line, or failure.
# Lines with authorized_keys options or other key types are not accepted.
# No here-documents: Android mksh needs a writable TMPDIR for them.
canon_key() {
    set -f; set -- $1; set +f
    [ "${1:-}" = ssh-ed25519 ] || return 1
    ck_blob=${2:-}
    case "$ck_blob" in ''|*[!A-Za-z0-9+/=]*) return 1;; esac
    [ "${#ck_blob}" = 68 ] || return 1
    printf 'ssh-ed25519 %s\n' "$ck_blob"
}
# Merge public keys from a file into $KEYS (dedup, canonical). Prints counts.
import_keys() {
    tmp=$(mktemp "$DATA/keys.XXXXXX") || return 1
    { [ ! -f "$KEYS" ] || cat "$KEYS"; } > "$tmp" || { rm -f "$tmp"; return 1; }
    added=0 skipped=0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue;; esac
        if key=$(canon_key "$line"); then
            grep -Fqx "$key" "$tmp" || { printf '%s\n' "$key" >> "$tmp"; added=$((added+1)); }
        else
            skipped=$((skipped+1))
        fi
    done < "$1"
    chmod 600 "$tmp" && mv -f "$tmp" "$KEYS" || { rm -f "$tmp"; return 1; }
    printf 'authorized keys: %s imported, %s skipped (not plain ssh-ed25519)\n' "$added" "$skipped"
    [ -s "$KEYS" ]
}
ed25519_public() {
    "$BIN/dropbearkey" -y -f "$1" 2>/dev/null | awk '$1=="ssh-ed25519" {print $1" "$2; exit}'
}
# Copy upstream VD Dropbear credentials (host key + authorised public keys).
# Upstream files are only read, never changed or removed. Private key contents
# are never printed; only the public half is compared.
import_vd() {
    src=$VD_SECRET
    [ -d "$src" ] && [ ! -L "$src" ] && [ "$(stat -c %u "$src")" = 0 ] ||
        { fail "no root-owned upstream secret store at $src"; return 1; }
    for f in authorized_keys hostkey_ed25519; do
        [ -f "$src/$f" ] && [ ! -L "$src/$f" ] || { fail "missing upstream $f"; return 1; }
        case "$(stat -c '%u:%a' "$src/$f")" in 0:600|0:400) ;; *) fail "unsafe owner/mode on upstream $f"; return 1;; esac
    done
    pub=$(ed25519_public "$src/hostkey_ed25519")
    [ -n "$pub" ] || { fail 'upstream host key is not a valid Ed25519 Dropbear key'; return 1; }
    if [ -f "$src/hostkey_ed25519.pub" ]; then
        [ "$(awk '{print $1" "$2; exit}' "$src/hostkey_ed25519.pub")" = "$pub" ] ||
            { fail 'upstream host key does not match its .pub; not importing'; return 1; }
    fi
    if [ -e "$HOSTKEY" ] || [ -L "$HOSTKEY" ]; then
        private_file "$HOSTKEY" || { fail 'unsafe existing TVD host key'; return 1; }
        [ "$(ed25519_public "$HOSTKEY")" = "$pub" ] ||
            { fail 'TVD already has a different host key; refusing to overwrite'; return 1; }
        printf 'host key: already identical to upstream\n'
    else
        tmp=$(mktemp "$DATA/hostkey.XXXXXX") || return 1
        cat "$src/hostkey_ed25519" > "$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$HOSTKEY" ||
            { rm -f "$tmp"; return 1; }
        printf 'host key: imported from upstream\n'
    fi
    import_keys "$src/authorized_keys"
}
