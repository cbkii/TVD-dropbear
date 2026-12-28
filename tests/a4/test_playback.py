"""Exercise the shipped shell decision paths with no device or root access."""
from pathlib import Path
import subprocess
import tempfile
import unittest

from fixtures import bound


class Policy(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.source = bound('playback.sh').split('\nsession; exit')[0]
        self.source = (self.source.replace('/data/adb/magisk/busybox', 'busybox').replace('/proc/', tmp.name + '/proc/')
                       .replace('/sys/block/zram0/stat',tmp.name+'/zstat')
                       .replace('/acct/',tmp.name+'/acct/').replace('/dev/a4play', tmp.name).replace('export PATH=', '# PATH=')
                       .replace('/data/adb/a4-ram-guard/health.state', tmp.name+'/rg'))
        (self.base/'proc/net').mkdir(parents=True)
        for name in ('tcp', 'tcp6'):
            (self.base/'proc/net'/name).write_text('sl local_address remote_address\n')

    def run_sh(self, body):
        script = self.source + '\n' + """
timeout() { shift; "$@"; }
cmd() { echo unexpected-call; return 1; }
dumpsys() { printf '%s\\n' "$dump"; }
pidof() { echo 321; }
seconds=500
winner=11202; player=$KO; peer=$ST; loser=11201
activity="* Hist #0: ActivityRecord{x u0 org.xbmc.kodi/.Main t1}
launchedFromPackage=com.android.shell userId=0
Intent { act=android.intent.action.MAIN }"
""" + body
        p = subprocess.run(['busybox', 'sh', '-c', script], text=True, capture_output=True, timeout=5)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout.strip()

    def test_handoffs(self):
        result = self.run_sh("""
independent && echo local
activity="$activity launchedFromPackage=com.stremio.one "
independent || echo shared
activity="* Hist #0: ActivityRecord{x u0 org.xbmc.kodi/.Main t1}
launchedFromPackage=another userId=0
Intent { act=android.intent.action.VIEW dat=http://localhost/ }"
independent || echo url
activity=unknown
independent || echo missing
""")
        self.assertEqual(result.splitlines(), ['local', 'shared', 'url', 'missing'])

    def test_socket_dependency(self):
        with (self.base/'proc/net/tcp').open('a') as tcp:
            tcp.write('1 a:1234 b:1133 01 0 0 0 11202\n2 b:1133 a:1234 01 0 0 0 11201\n')
        self.assertEqual(self.run_sh('independent || echo shared'), 'shared')

    def test_sessions_are_not_mixed(self):
        for state, expected in [(1,'stop'),(2,'stop'),(3,'hold'),(6,'hold'),(9,'hold')]:
            res = self.run_sh(f"""
dump="Sessions Stack - have 2 sessions:
package=com.stremio.one
state=PlaybackState {{state={state}, position=20
package=org.xbmc.kodi
state=PlaybackState {{state=3, position=20"
quiet_peer && echo stop || echo hold
""")
            self.assertEqual(res, expected)
        self.assertEqual(self.run_sh("dump=''; quiet_peer || echo hold"), 'hold')

    def test_empty_or_truncated_sessions(self):
        for count, result in [(0, "stop"), (1, "hold")]:
            self.assertEqual(self.run_sh(
                f"dump='Sessions Stack - have {count} sessions:'; quiet_peer && echo stop || echo hold"), result)

    def test_optional_audio_only_when_validated(self):
        out = self.run_sh("""
maintain() { echo "$1"; }
player=$KO
audio=0; services
audio=1; services
""")
        self.assertEqual(out.count('james.dsp'), 1)

    def test_switch_recheck_and_cooldown(self):
        out = self.run_sh("""
sleep() { :; }
peer_present() { return 0; }
focused() { return 0; }
quiet_peer() { return 0; }
independent() { return 0; }
top() { [ "$won" = yes ]; }
cmd() { if [ "$2" = get-uid-state ]; then echo "9 (SERVICE)"; else echo "$*"; fi; }
check_peer=0; won=no; switch_player
won=yes; seconds=521; switch_player
seconds=545; switch_player
""")
        self.assertEqual(out.splitlines(), ['activity force-stop --user 0 com.stremio.one',
                                            'residual=com.stremio.one'])

    def test_only_known_competitors(self):
        names = self.run_sh('echo "$CANDIDATES"').split()
        for app in ['com.cbkii.redmoontv','org.example.helper','dev.vodik7.tvquickactions',
                    'james.dsp','com.stremio.one','org.xbmc.kodi','com.android.vending',
                    'com.google.android.gms','org.example.launcher','io.github.cbkii.stremioguard']:
            self.assertNotIn(app, names)

    def test_shared_uid_rejected(self):
        s = self.run_sh("""
third="package:com.example uid:11203"; packages="$third
package:other uid:11203"
unique com.example 11203 || echo refused
""")
        self.assertEqual(s, 'refused')

    def test_priority_ownership(self):
        proc = self.base/'proc/321'
        proc.mkdir()
        (proc/'stat').write_text('321 (name with spaces) S '+'0 '*18+'9876 0\n')
        (proc/'cmdline').write_bytes(b'com.cbkii.redmoontv\x00')
        (proc/'oom_score_adj').write_text('200\n')
        output = self.run_sh("""
stat() { echo 11203; }
maintain com.cbkii.redmoontv 11203
maintain com.cbkii.redmoontv 11203
cat "$STATE/proc/321/oom_score_adj"
release
cat "$STATE/proc/321/oom_score_adj"
maintain com.cbkii.redmoontv 11203
echo 0 >"$STATE/proc/321/oom_score_adj"
release
cat "$STATE/proc/321/oom_score_adj"
echo 200 >"$STATE/proc/321/oom_score_adj"
maintain com.cbkii.redmoontv 11203
sed -i s/9876/1122/ "$STATE/proc/321/stat"
release
cat "$STATE/proc/321/oom_score_adj"
""")
        self.assertEqual([x for x in output.splitlines() if x.isdecimal()], ['99','200','0','99'])
        self.assertEqual(output.count('restored='), 1)

    def test_pressure_stale_data(self):
        (self.base/'proc/meminfo').write_text('MemFree: 200000 kB\nCmaFree: 150000 kB\n'
                                             'MemAvailable: 270000 kB\nSwapFree: 120000 kB\n')
        (self.base/'rg').write_text('pressure=CRITICAL\nmono_s=100\nmeminfo_valid=1\n')
        self.assertEqual(self.run_sh('warnings=0; memory; memory; echo "$warnings $headroom $rg"'),
                         '2 50000 unknown')

    def test_pressure_levels_and_swap_are_independent(self):
        for state, age, expected in [
            ('SWAP_STARVED', 2, '0 SWAP_STARVED'),
            ('PRESSURED_SWAP', 2, '1 PRESSURED_SWAP'),
            ('CRITICAL_PENDING', 2, '1 CRITICAL_PENDING'),
            ('PRESSURED_SWAP', 36, '0 unknown'),
            ('NORMAL', 1, '0 NORMAL'),
        ]:
            (self.base/'rg').write_text(f'pressure={state}\nmono_s={500-age}\nmeminfo_valid=1\n')
            for total, free, low in [(524284, 18000, 1), (524284, 100000, 0), (0, 0, 0)]:
                (self.base/'proc/meminfo').write_text(
                    'MemFree: 200000 kB\nCmaFree: 12000 kB\nMemAvailable: 510000 kB\n'
                    f'SwapTotal: {total} kB\nSwapFree: {free} kB\n')
                self.assertEqual(self.run_sh('warnings=0; memory; echo "$warnings $rg $starved"'),
                                 f'{expected} {low}')

    zsetup = """
sample_zram() {
    seconds=$1
    echo "12 0 $2 0 13 0 $3 0 0 0 0" >"$STATE/zstat"
    paging
    echo "$paging_fast"
}
"""

    def test_paging_rates_hysteresis_and_no_reclaim_escalation(self):
        out = self.run_sh(self.zsetup + """
warnings=0
sample_zram 100 2000 8000
sample_zram 106 2100 8300
sample_zram 112 6708 8300
sample_zram 118 6708 8300
sample_zram 124 6708 9452
sample_zram 130 6708 9452
sample_zram 136 6708 9452
sample_zram 142 6708 9900
sample_zram 146 6708 12972
echo "warnings=$warnings"
""")
        self.assertEqual(out.split(), '0 0 1 1 1 1 0 0 1 warnings=0'.split())

    def test_paging_io_errors_stale_and_counter_reset_fail_quiet(self):
        out = self.run_sh(self.zsetup + """
sample_zram 100 1000 1000
sample_zram 106 1000 6000
sample_zram 112 5 14
sample_zram 112 9000 9000
sample_zram 250 20000 20000
sample_zram 256 26000 26000
sample_zram 262 bad 99999
sample_zram 268 50000 50000
sample_zram 274 50000 60000
rm "$STATE/zstat"
paging; echo "$paging_fast"
""")
        self.assertEqual(out.split(), '0 1 0 0 0 1 0 0 1 0'.split())

    def test_idle_noise_and_smarttube_launch(self):
        # Largest idle spike, then a real launch and two quiet ticks.
        out = self.run_sh(self.zsetup + """
sample_zram 100 54719008 97876824
sample_zram 106 54721840 97878720
sample_zram 112 54723560 97878720
ztime=0
sample_zram 200 54566720 97656384
sample_zram 206 54589800 97665288
sample_zram 213 54597256 97686240
sample_zram 219 54597256 97686240
sample_zram 225 54597256 97686240
""")
        self.assertEqual(out.split(), '0 0 0 0 1 1 1 0'.split())

    def test_large_sector_counters_and_signed_android_shell(self):
        out = self.run_sh(self.zsetup + """
sample_zram 100 2999999950 3400000000
sample_zram 106 3000000008 3400000008
sample_zram 112 3000006009 3400000008
sample_zram 118 3000006009 3400000009
""")
        self.assertEqual(out.split(), ['0', '0', '1', '1'])

    def test_native_wait_timeout_and_persistent_fallback(self):
        result = self.run_sh("""
sleep() { echo "fallback=$1"; }
timer_ready=0
wait_tick 6
open_timer || exit 1
[ "$timer_ready" = 1 ] && [ ! -e "$STATE/timer.$$" ] || exit 1
read() { return 142; }
wait_tick 1
echo "ready=$timer_ready"
read() { return 1; }
wait_tick 4
echo "ready=$timer_ready"
read() { exit 1; }
wait_tick 6
""")
        self.assertEqual(result.split(), ['fallback=6','ready=1','fallback=4','ready=0','fallback=6'])

    def test_unavailable_timer_keeps_sleep_and_leaves_existing_files(self):
        out = self.run_sh("""
sleep() { echo "fallback=$1"; }
echo keep >"$STATE/timer.$$"
open_timer
wait_tick 1
cat "$STATE/timer.$$"
""")
        self.assertEqual(out.split(), ['fallback=1','keep'])

    def test_smarttube_burst_splits_wait_without_managed_cleanup(self):
        self.moon_proc()
        out = self.run_sh(self.moon_setup + """
previous=$ST; warnings=2; starved=1; paging_fast=0
sleep() { echo "sleep=$1"; }
reclaim() { exit 1; }
switch_player() { exit 1; }
moon_only && playback_wait
paging_fast=1
moon_only && playback_wait
cat "$STATE/status"
""")
        self.assertEqual(out.splitlines()[1:8], ['sleep=6']+['sleep=1']*6)
        self.assertIn('player=none boost=0 moon=99',out)
        self.assertIn('paging=1',out)

    def test_pressure_wait_checks_only_existing_moon_lease(self):
        proc = self.moon_proc()
        out = self.run_sh(self.moon_setup + """
local_ready() { :; }
sleep() { echo "delay=$1"; }
warnings=0; starved=1; playback_wait
moon_only || exit 1
starved=0; playback_wait
starved=1; playback_wait
warnings=1; starved=0
sleep() {
    echo "check=$1"
    if [ "$remaining" = 4 ]; then echo 200 >"$STATE/proc/321/oom_score_adj"; fi
}
playback_wait
service com.cbkii.redmoontv 11203 release
""")
        self.assertEqual(out.splitlines(), ['delay=6', 'held=com.cbkii.redmoontv:200', 'delay=6']
                         + ['delay=1']*6 + ['check=1', 'held=com.cbkii.redmoontv:200']
                         + ['check=1']*3 + ['restored=com.cbkii.redmoontv:200'])
        self.assertEqual((proc/'oom_score_adj').read_text(), '200\n')

    def test_fast_check_respects_cached_or_opted_out_service(self):
        proc = self.moon_proc()
        for score, ready in [(900, 'true'), (200, 'false')]:
            (proc/'oom_score_adj').write_text('200\n')
            self.run_sh(self.moon_setup + f"""
moon_only || exit 1
local_ready() {{ {ready}; }}
sleep() {{ echo {score} >"$STATE/proc/321/oom_score_adj"; }}
warnings=1; starved=0; playback_wait
service com.cbkii.redmoontv 11203 release
""")
            self.assertEqual((proc/'oom_score_adj').read_text(), f'{score}\n')

    def test_score_bounds_and_unrecognised_names(self):
        proc = self.base/'proc/321'
        proc.mkdir()
        (proc/'stat').write_text('321 (service) S '+'0 '*18+'9876 0\n')
        (proc/'cmdline').write_bytes(b'org.example.helper\x00')
        for value in [-1000, 0, 50, 99, 500, 900]:
            (proc/'oom_score_adj').write_text(str(value)+'\n')
            self.assertEqual(self.run_sh('stat() { echo 11207; }; maintain org.example.helper 11207'), '')
            self.assertEqual(int((proc/'oom_score_adj').read_text()),value)
        (proc/'oom_score_adj').write_text('200\n')
        self.assertEqual(self.run_sh('stat() { echo 11207; }; maintain com.cbkii.redmoontv 11207'), '')
        self.assertEqual(int((proc/'oom_score_adj').read_text()),200)

    def test_refuse_player_and_unknown_focus(self):
        self.assertEqual(self.run_sh("""
sleep() { :; }
check_peer=0
peer_present() { return 0; }
focused() { return 1; }
switch_player
"""), 'defer=com.stremio.one')

    def test_missing_meminfo(self):
        (self.base/'proc/meminfo').write_text('MemAvailable: 10000 kB\n')
        self.assertEqual(self.run_sh('memory || echo unavailable'), 'unavailable')

    def test_cached_candidate_only_and_focus_recheck(self):
        proc = self.base/'proc/321'
        proc.mkdir()
        for score, user, focus, accepted in [
                (200, 10011, 1, False), (700, 10011, 1, True),
                (900, 10011, 0, False), (900, 999, 1, False)]:
            (proc/'oom_score_adj').write_text(str(score)+'\n')
            out = self.run_sh(f"""
CANDIDATES=org.example.files
packages="package:$CANDIDATES uid:{user}"
third=$packages
stat() {{ echo {user}; }}
focused() {{ test {focus} = 1; }}
cmd() {{ echo "$*"; }}
reclaim
""")
            expected = 'activity kill --user 0 org.example.files'
            self.assertEqual(expected in out, accepted)
            self.assertNotIn('force-stop', out)

    def test_known_stremio_port_across_address_families(self):
        with (self.base/'proc/net/tcp6').open('a') as tcp:
            tcp.write('1 a:1234 b:2CCE 01 0 0 0 11202\n')
        self.assertEqual(self.run_sh('independent || echo shared'), 'shared')

    def test_active_session_prevents_stop(self):
        self.assertEqual(self.run_sh("""
check_peer=0
peer_present() { return 0; }
focused() { return 0; }
dump="Sessions Stack - have 1 sessions:
package=com.stremio.one
state=PlaybackState {state=3, position=20"
switch_player
echo "dependency=$dependency"
"""), 'defer=com.stremio.one\ndependency=1')

    def test_fresh_pressure_and_invalid_samples(self):
        (self.base/'proc/meminfo').write_text('MemFree: 200000 kB\nCmaFree: 12000 kB\n'
                                             'MemAvailable: 510000 kB\nSwapFree: 210000 kB\n')
        for stamp, valid, expected in [(478,1,'1 CRITICAL'),(500,0,'0 unknown'),(501,1,'0 unknown')]:
            (self.base/'rg').write_text(f'pressure=CRITICAL\nmono_s={stamp}\nmeminfo_valid={valid}\n')
            self.assertEqual(self.run_sh('warnings=0; memory; echo "$warnings $rg"'), expected)

    def test_idle_dsp_avoids_scan_only_before_first_sighting(self):
        group = self.base/'acct/uid_11205'
        group.mkdir(parents=True)
        result = self.run_sh("""
audio=1; dsp_seen=0; dsp_gone=0; dsp_next=0; dsp_tries=0
pidof() { echo scan >> "$STATE/scans"; [ "$alive" = yes ]; }
alive=no
dsp_check
[ ! -e "$STATE/scans" ] || exit 1
mkdir "$STATE/acct/uid_11205/pid_88"
alive=yes
dsp_check
echo "seen=$dsp_seen"
rmdir "$STATE/acct/uid_11205/pid_88"
dsp_check
echo "gone=$dsp_gone"
alive=no
dsp_check
echo "gone=$dsp_gone"
cat "$STATE/scans"
""")
        self.assertEqual(result.split(), ['seen=1','gone=0','gone=500','scan','scan','scan'])

    def test_dsp_recovery_bounds(self):
        # Only after it was seen this session, after a 12 s grace, 300 s cooldown, max three tries.
        result = self.run_sh("""
local_usb=1; EVLOG=%s/ev.log
alive=no
pidof() { [ "$alive" = yes ] && echo 77; }
am() { echo "am $*" >>%s/am.log; return 0; }
sleep() { :; }
audio=1; dsp_seen=0; dsp_gone=0; dsp_next=0; dsp_tries=0
seconds=100; dsp_check; echo "never-seen tries=$dsp_tries"
alive=yes; dsp_check; alive=no
seconds=110; dsp_check; echo "gone=$dsp_gone tries=$dsp_tries"
seconds=115; dsp_check; echo "grace tries=$dsp_tries"
seconds=122; dsp_check; echo "first tries=$dsp_tries next=$dsp_next"
seconds=200; dsp_check; echo "cooldown tries=$dsp_tries"
seconds=422; dsp_check; seconds=722; dsp_check; seconds=1022; dsp_check; echo "capped tries=$dsp_tries"
audio=0; dsp_tries=0; seconds=2000; dsp_check; echo "unvalidated tries=$dsp_tries"
grep -c START_ENHANCED %s/am.log
""" % ((self.base.as_posix(),)*3))
        self.assertEqual(result.splitlines(), ['never-seen tries=0', 'gone=110 tries=0', 'grace tries=0',
                                               'first tries=1 next=422', 'cooldown tries=1', 'capped tries=3',
                                               'unvalidated tries=0', '3'])

    def test_guard_protected_only_with_stremio(self):
        result = self.run_sh("""
maintain() { echo "hold $1"; }
service() { echo "$3 $1"; }
audio=0; guard=1; dependency=0
player=$ST; services
player=$KO; touch %s/io.github.cbkii.stremioguard; services
""" % self.base.as_posix())
        self.assertIn('hold io.github.cbkii.stremioguard', result.splitlines()[:5])
        self.assertIn('release io.github.cbkii.stremioguard', result.splitlines())

    def moon_proc(self, score=200):
        proc = self.base/'proc/321'
        proc.mkdir()
        (proc/'stat').write_text('321 (service) S '+'0 '*18+'9876 0\n')
        (proc/'cmdline').write_bytes(b'com.cbkii.redmoontv\x00')
        (proc/'oom_score_adj').write_text(str(score)+'\n')
        return proc

    moon_setup = """
local_usb=1; EVLOG=/dev/null; previous=''; moon_due=0
now() { :; }
stat() { echo 11203; }
cmd() { echo '3 (FOREGROUND_SERVICE)'; }
"""

    def test_only_active_moon_is_protected_until_exit(self):
        proc = self.moon_proc()
        result = self.run_sh(self.moon_setup + """
moon_only || exit 1
cmd() { echo unexpected-binder >&2; exit 1; }
seconds=506; moon_only || exit 1
service com.cbkii.redmoontv 11203 release
""")
        self.assertEqual(result.splitlines(), ['held=com.cbkii.redmoontv:200',
                                               'restored=com.cbkii.redmoontv:200'])
        self.assertEqual((proc/'oom_score_adj').read_text(), '200\n')

    def test_no_cached_wrong_variant_or_failed_read_promotion(self):
        proc = self.moon_proc()
        for value in [0, 50, 99, 100, 500, 900]:
            (proc/'oom_score_adj').write_text(str(value)+'\n')
            self.assertEqual(self.run_sh(self.moon_setup + 'moon_only || echo skip'), 'skip')
        (proc/'oom_score_adj').write_text('200\n')
        for guard in ['local_usb=0', 'cmd() { echo "9 (SERVICE)"; }', 'cmd() { return 1; }',
                      'stat() { echo 11202; }']:
            self.assertEqual(self.run_sh(self.moon_setup + guard + '\nmoon_only || echo skip'), 'skip')
        (proc/'cmdline').write_bytes(b'com.cbkii.redmoontv.debug\x00')
        self.assertEqual(self.run_sh(self.moon_setup + 'moon_only || echo skip'), 'skip')
        self.assertEqual((proc/'oom_score_adj').read_text(), '200\n')

    def test_moon_release_respects_android_and_pid_reuse(self):
        proc = self.moon_proc()
        for replacement in ['echo 500 >oom_score_adj', "sed -i 's/9876/8888/' stat"]:
            (proc/'oom_score_adj').write_text('200\n')
            result = self.run_sh(self.moon_setup + f"""
moon_only || exit 1
(cd {proc} && {replacement})
service com.cbkii.redmoontv 11203 release
""")
            self.assertEqual(result, 'held=com.cbkii.redmoontv:200')
            self.assertFalse((self.base/'com.cbkii.redmoontv').exists())
            self.assertNotEqual((proc/'oom_score_adj').read_text(), '200\n')

    def test_idle_to_player_hints_do_not_poll_binder(self):
        self.assertEqual(self.run_sh('previous=moon; top() { echo queried; return 1; }; foreground || echo idle'), 'idle')
        (self.base/'acct/uid_11202/pid_321').mkdir(parents=True)
        self.moon_proc(0)
        result = self.run_sh("""
previous=moon
top() { [ "$1" = 11202 ]; }
foreground && echo "$player"
""")
        self.assertEqual(result, 'org.xbmc.kodi')

    def test_moon_leaves_foreground_and_stops_protection(self):
        proc = self.moon_proc()
        out = self.run_sh(self.moon_setup + """
moon_only || exit 1
seconds=560
cmd() { echo '9 (SERVICE)'; }
moon_only && exit 1
release
""")
        self.assertEqual(out.splitlines(), ['held=com.cbkii.redmoontv:200',
                                            'restored=com.cbkii.redmoontv:200'])
        self.assertEqual((proc/'oom_score_adj').read_text(), '200\n')

    def handoff(self, first_focus='return 0', user='0'):
        proc = self.moon_proc()
        result = self.run_sh(self.moon_setup + """
profile() { return 0; }
map_packages() { audio=0; guard=0; }
open_timer() { timer_ready=0; }
stat() { if [ "$2" = '%u:%a' ]; then echo 0:700; else echo 11203; fi; }
flock() { return 0; }
pidof() { [ "$1" = com.cbkii.redmoontv ] && echo 321; }
now() { seconds=$((seconds+6)); }
local_ready() { [ "$seconds" -lt 536 ]; }
cmd() {
    if [ "$2" = get-current-user ]; then echo 'USER_STUB'; else echo '3 (FOREGROUND_SERVICE)'; fi
}
foreground() {
    case "$seconds" in 518|524) player=$KO; winner=11202;; *) return 1;; esac
}
focused() { if [ "$seconds" = 518 ];then FOCUS_STUB;else return 0;fi; }
switch_player() { echo "peer-check $seconds"; }
reclaim() { echo "cleanup $seconds"; }
memory() { return 0; }
dsp_check() { echo "audio $seconds"; }
sleep() { :; }
ev() { :; }
session || :
""".replace('USER_STUB',user).replace('FOCUS_STUB',first_focus))
        self.assertEqual((proc/'oom_score_adj').read_text(), '200\n')
        self.assertFalse((self.base/'status').exists())
        return result.splitlines()

    def test_player_handoff_keeps_one_moon_lease_without_peer_actions(self):
        self.assertEqual(self.handoff(), ['ready', 'held=com.cbkii.redmoontv:200',
            'audio 518', 'peer-check 518', 'cleanup 518', 'audio 524', 'peer-check 524',
            'restored=com.cbkii.redmoontv:200'])

    def test_unsettled_focus_keeps_only_moon_until_confirmed(self):
        self.assertEqual(self.handoff('return 1'), ['ready','held=com.cbkii.redmoontv:200',
            'audio 524','peer-check 524','cleanup 524','restored=com.cbkii.redmoontv:200'])

    def test_wrong_user_during_handoff_closes_the_session(self):
        self.assertEqual(self.handoff('return 1', '10'), ['ready','held=com.cbkii.redmoontv:200',
            'restored=com.cbkii.redmoontv:200'])
