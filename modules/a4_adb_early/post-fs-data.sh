#!/system/bin/sh
[ "$(getprop ro.adb.secure)" = 1 ] || exit 0
# BLOCKING stage: only one property write; no waits, framework, or adbd restart.
# -n avoids init/property-service callbacks during early boot. This property
# is transient: uninstalling/disabling the module and rebooting clears it.
resetprop -n service.adb.tcp.port 5555
