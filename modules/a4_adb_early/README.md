# A4 Always-On ADB + Playback

Testing package for the A4 Android 9 firmware identified in `customize.sh`. Install this ZIP alone in the Magisk app. It requires working authenticated ADB. **TCP port 5555 will be reachable on the TV's network.** Only use a trusted, isolated LAN. Never forward this port. The service can re-enable debugging and restart adbd. Disabling the module and rebooting stops enforcement. Restore the previous Android debugging preference separately.

The optional playback worker runs locally. It binds the installed user-0 IDs for Kodi, Stremio, Red Moon TV and tvQuickActions during installation. Missing required packages pause the worker. JamesDSP and Stremio Guard are optional. After changing app installations, reinstall to refresh the bindings. The worker rechecks names, ownership, focus, active media and dependencies. It can stop the inactive rival player, request cached SmartTube cleanup, restore an interrupted audio service and temporarily protect eligible companions at adjustment 99. That can shift pressure to other apps. Avoid competing cleanup macros.

To pause this policy without changing ADB, create an empty `playback.off` file in this module's private directory as root. Remove it only after verifying package bindings. The installer preserves a pause across upgrades. A matching USB dongle is optional telemetry. Its serial must be supplied locally in a private, one-line `dongle.serial` after installation. Missing telemetry does not stop protection.

Check `/dev/a4play/status` during a session. Confirm one supervisor, the current player, the real kernel score and conditional restoration on exit. Never publish raw event logs, local UID maps or USB identifiers.
