# A4 Magisk modules

Three independently installable modules for the Toshiba / Hisense HiSmartTV A4, Android TV 9 (API 28). This repository retains the TVD Dropbear name and its existing module ID. Each ZIP has its own purpose, permissions and rollback procedure.

| Module | Choose this for | Important before installation |
| --- | --- | --- |
| [TVD Dropbear](docs/TVD-ENGINEERING.md) | Key-only SSH, SFTP and rsync | Select one ABI. Disabled until provisioned. Each authorized key grants root access. |
| [A4 Always-On ADB + Playback](modules/a4_adb_early/README.md) | Authenticated ADB recovery and local playback priority management | Maintains TCP 5555, can re-enable debugging and stop an idle competing player. Use an isolated, trusted network. |
| [A4 Media Reliability + RAM Guard](modules/a4_media_rm_compat/README.md) | MStar media compatibility, monitoring and guarded ZRAM experiments | Makes the vendor `mt_mtk_rm` domain permissive. Review [all policy changes](modules/a4_media_rm_compat/sepolicy.rule). |

## Choosing an asset

Use a [release](https://github.com/cbkii/TVD-dropbear/releases) that actually lists the desired module. Older releases contain Dropbear only. Use the individual ZIP and its matching SHA-256 sidecar. GitHub's repository source archive cannot be installed as a module. The two companion modules contain shell scripts and are each built once. Dropbear has separate native builds for `armeabi-v7a` and `arm64-v8a`. The primary A4 uses the former.

Testing builds need physical qualification. Keep an independent recovery route. Install one module at a time with the Magisk app, reboot when safe, and check that module before enabling another. No module requires a second ZIP. The playback policy can read RAM Guard's health summary if present.

## Development

Start with the [A4 developer and release guide](docs/A4-MODULES.md). It covers source layout, local tests, packaging, physical checks, redaction and versioning. See the [host toolkit](docs/TVD-HOST-TOOLS.md) for bounded Dropbear diagnostics. No live key, enrolment record or device log belongs in Git.

Dropbear is a fork of [VD Dropbear](https://github.com/VD171/VD-dropbear) by VD171. The upstream translations and historical documents describe that project. Use the A4 instructions above for this fork. See [licence](LICENSE), [notice](NOTICE) and [third-party notices](THIRD-PARTY-NOTICES.md).
