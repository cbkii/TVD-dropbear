#!/system/bin/sh
# Run against the CLI as a library in BusyBox sh or Android mksh. No device writes.
A4RG_LIBRARY_ONLY=1
A4RG_SKIP_IDENTITY=1
. "$1" || exit 1
need_root(){ return 0; }
need_a4(){ return 0; }
migrate_config(){ return 0; }
read_config(){ AUTO_TUNE_ZRAM=0; ZRAM_RESIZE_AT_BOOT_MB=512; HEAVY_PACKAGES=""; }
ZTX=/dev/null/no-file
mutation_conflict_guard(){ return 0; }
daemon_alive(){ return 1; }
sleep(){ [ "$1" = 5 ] || exit 2; }
any_heavy_running(){ probes=$((probes+1)); [ "$probes" -le "$busy" ]; }
zram_resize(){
    calls=$((calls+1))
    if [ "$calls" -le "$busy" ]; then zram_mutation_preflight_common; return $?; fi
    return "$result"
}
case_test(){
    busy=$1 result=$2 calls=0 probes=0
    boot_actions >/dev/null
    rc=$?
    [ "$rc:$calls:$probes" = "$3" ] || { echo "FAIL $rc:$calls:$probes vs $3"; exit 1; }
}
case_test 1 0 0:2:1
case_test 1 2 1:2:1
case_test 0 2 1:1:0
case_test 8 0 1:7:7
echo "PASS boot refusal, changed state, unrelated failure and retry limit"
