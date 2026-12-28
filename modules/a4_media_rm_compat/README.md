# A4 Media Reliability + RAM Guard

Testing package for the MStar A4, Magisk 26+ and Android 9. The installer checks the hardware and media device label. **The policy makes the vendor mt_mtk_rm domain permissive** and grants additional media access. Global SELinux remains enforcing. Review the entire `sepolicy.rule` before deciding to install. Avoid other media policy modules and memory managers.

The boot service deploys the 1.6.1 CLI and daemon to `/data/adb/a4-ram-guard`. The daemon monitors memory. A fresh install leaves VM tuning and automatic ZRAM resizing off. Existing runtime settings can opt into boot actions. Review them before upgrading. The separate 1.7 module uses a different configuration location and cannot be installed alongside this one. This installer refuses a module-managed configuration.

After reboot use the Magisk Action button for doctor and ZRAM health, or run the private CLI with `doctor` and `zram-health`. Check the actual swap size, boot result and transaction state. Missing kernel counters are unknown, even if the log prints zero. Never discard a pending transaction. Stop playback and investigate the CLI's recovery diagnostics before changing memory ownership.

To roll back, preserve configuration and recovery records privately, disable this module in Magisk and reboot. Verify swap, policy and playback again. Uninstall removes runtime data and can preserve a pending transaction separately. Resolve it first. No device qualification is implied by a successful build.
