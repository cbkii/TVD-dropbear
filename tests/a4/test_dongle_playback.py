"""A4 local playback policy. Test without touching USB, ADB or real procfs."""
from pathlib import Path
import subprocess
import tempfile
import unittest

from fixtures import bound


class Dongle(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.usb = bound('dongle.sh')
        self.supervisor = bound('service.sh').split(
            '# Only the existing late_start')[1].split('while :; do')[0].split('\n', 1)[1]

    def run_shell(self, functions, body):
        source = functions.replace('/sys/', self.root.as_posix()+'/sys/')
        for prefix in ('/dev/', '/data/', '/proc/', '/acct/'):
            source = source.replace(prefix, self.root.as_posix()+prefix)
        source = source.replace(str(self.root)+'/dev/null','/dev/null')
        source = source.replace(str(self.root)+'/proc/$PPID','/proc/$PPID')
        p = subprocess.run(['busybox','sh','-c',source+'\n'+body],
                           text=True,capture_output=True,timeout=5)
        self.assertEqual(p.returncode,0,p.stderr)
        return p.stdout.strip()

    def test_reports(self):
        result = self.run_shell(self.usb, """
for b in 0 208 17; do
    classify_report 4 164 1 0 "$b" 2 1 0 0 && echo "$usb_status" || echo reject
done
classify_report 4 164 1 0 0 3 1 0 0 || echo wrong-firmware
classify_report 4 164 1 41 0 2 1 0 0 && echo "$usb_status"
classify_report && echo "$usb_status"
""")
        self.assertEqual(result.splitlines(),['fw2','fw2','reject','wrong-firmware','bound','bound'])

    def test_owner_and_removal(self):
        result = self.run_shell(self.usb, """
MOD=/no-such-directory
timeout() { echo mWakefulness=Awake; }
discover() { usb_node=hidraw7; }
attached() { [ "$plugged" = yes ]; }
value_is() { [ "$owned" = yes ]; }
status_report() { echo 4 164 1 0 0 2 1 0 0; }
seconds=100; owned=yes; plugged=yes
local_ready && echo "$usb_status $usb_due"
owned=no
local_ready || echo orphan
owned=yes; plugged=no; seconds=131
discover() { return 1; }
local_ready && echo "unplugged-still-ready $usb_status $usb_due"
plugged=yes; seconds=162
timeout() { echo mWakefulness=Asleep; }
local_ready || echo sleep
""")
        # v1.2.0: the dongle is telemetry; only owner, opt-out and wakefulness gate.
        self.assertEqual(result.splitlines(),['attached 130','orphan','unplugged-still-ready absent 161','sleep'])

    def test_changed_generation_and_identity(self):
        # Use a fixture for the sysfs content and replace only the device-type check.
        usb = self.usb.replace('[ -c ', '[ -f ')
        d = self.root/'sys/bus/usb/devices/1-1'
        (d/'power').mkdir(parents=True)
        for k,v in [('serial','sample-dongle'),('idVendor','303a'),('idProduct','4004'),
                    ('authorized','1'),('bConfigurationValue','1'),('devnum','8'),
                    ('power/runtime_status','active')]:
            (d/k).write_text(v+'\n')
        (self.root/'dev').mkdir()
        (self.root/'dev/hidraw2').touch()
        (self.root/'sys/class/hidraw/hidraw2/device/driver').mkdir(parents=True)
        out = self.run_shell(usb, """
mkdir -p "$MOD"; echo sample-dongle >"$MOD/dongle.serial"
usb_node=hidraw2; usb_generation=8
attached && echo present
usb_generation=9; attached || echo reattached
usb_generation=8; echo other >"$USB/serial"; attached || echo wrong
""")
        self.assertEqual(out.splitlines(),['present','reattached','wrong'])

    def test_idle_hint(self):
        (self.root/'acct/uid_11201/pid_71').mkdir(parents=True)
        p = self.root/'proc/71'
        p.mkdir(parents=True)
        for score, expected in [('0','yes'),('100','no'),('900','no')]:
            (p/'oom_score_adj').write_text(score+'\n')
            result = self.run_shell(self.supervisor,'player_hint && echo yes || echo no')
            self.assertEqual(result,expected)

    def test_supervisor_single_owner_and_opt_out(self):
        (self.root/'proc').mkdir()
        (self.root/'proc/uptime').write_text('128.60 3.00\n')
        result = self.run_shell(self.supervisor.replace('/system/bin/sh "$MOD/playback.sh"', 'fake_launch'), """
fake_launch() { echo launch >>"$MOD/calls"; }
mkdir -p "$MOD"; touch "$MOD/playback.sh" "$MOD/dongle.sh"
boot_ready=1
mkdir -p "${MOD%/data/*}/sys/bus/usb/devices/1-1"
echo sample-dongle >"${MOD%/data/*}/sys/bus/usb/devices/1-1/serial"
player_hint() { return 0; }
touch "$MOD/playback.off"; playback_tick; test -z "$child" || exit 1
rm "$MOD/playback.off"; playback_tick; wait "$child"
cat "$MOD/calls"
""")
        self.assertEqual(result, 'launch')

    def test_restart_period_counts_from_launch_and_respects_opt_out(self):
        (self.root/'proc').mkdir()
        (self.root/'proc/uptime').write_text('128.60 3.00\n')
        src=self.supervisor.replace('/system/bin/sh "$MOD/playback.sh"', 'fake_launch')
        result=self.run_shell(src, """
fake_launch() { :; }
player_hint() { return 0; }
kill() { return 1; }
wait() { return 1; }
mkdir -p "$MOD"; touch "$MOD/playback.sh" "$MOD/dongle.sh"
boot_ready=1
tick() {
    echo "$1.00 0" >"${MOD%/data/*}/proc/uptime"
    playback_tick
    if [ -n "$child" ];then echo "$1 launch";else echo "$1 idle";fi
}
tick 130
tick 136
tick 159
tick 160
tick 250
touch "$MOD/playback.off"
tick 320
rm "$MOD/playback.off"
tick 326
""")
        self.assertEqual(result.splitlines(), ['130 launch','136 idle','159 idle','160 launch',
                                               '250 launch','320 idle','326 launch'])

    def test_guard_only_undo_runs_even_if_no_player_is_top(self):
        (self.root/'proc').mkdir()
        (self.root/'proc/uptime').write_text('128.60 3.00\n')
        state=self.root/'dev/a4play'
        state.mkdir(parents=True)
        (state/'io.github.cbkii.stremioguard').write_text('456 1000 200\n')
        result=self.run_shell(self.supervisor.replace('/system/bin/sh "$MOD/playback.sh"', 'fake_launch'), """
fake_launch() { echo undo >"$MOD/calls"; }
mkdir -p "$MOD"; touch "$MOD/playback.sh" "$MOD/dongle.sh" "$MOD/playback.off"
boot_ready=1
player_hint() { return 1; }
playback_tick; test -n "$child" || exit 1
wait "$child"; cat "$MOD/calls"
""")
        self.assertEqual(result,'undo')

    def test_supervisor_starts_without_dongle(self):
        (self.root/'proc').mkdir()
        (self.root/'proc/uptime').write_text('128.60 3.00\n')
        result = self.run_shell(self.supervisor.replace('/system/bin/sh "$MOD/playback.sh"', 'fake_launch'), """
fake_launch() { echo launch >>"$MOD/calls"; }
mkdir -p "$MOD"; touch "$MOD/playback.sh" "$MOD/dongle.sh"
boot_ready=1
player_hint() { return 0; }
playback_tick; wait "$child"
cat "$MOD/calls"
""")
        self.assertEqual(result, 'launch')

    def test_only_release_service_score_is_an_idle_hint(self):
        (self.root/'acct/uid_11203/pid_72').mkdir(parents=True)
        p = self.root/'proc/72'
        p.mkdir(parents=True)
        for score in [0, 99, 100, 200, 500, 900]:
            (p/'oom_score_adj').write_text(str(score)+'\n')
            result = self.run_shell(self.supervisor, 'player_hint && echo yes || echo no')
            self.assertEqual(result, 'yes' if score == 200 else 'no')
