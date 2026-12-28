#!/system/bin/sh
CLI=/data/adb/a4-ram-guard/a4-ram-guard.sh
if [ -x "$CLI" ]; then
    "$CLI" doctor
    echo
    "$CLI" zram-health
else
    echo "A4 RAM Guard runtime is not deployed yet; reboot once."
fi
