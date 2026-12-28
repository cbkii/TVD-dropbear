# Developing the A4 modules

The reference platform is a Toshiba 50C350KP / HiSmartTV A4 with Android 9, API 28 and 32-bit ARM userspace. Hardware names are compatibility checks. Unit-specific identifiers belong on the device. All three modules run with elevated privileges. Review the matching module before testing a ZIP.

| ID | Source and entry points | Ownership boundary |
| --- | --- | --- |
| `tvddropbear` | [module](../module), `service.sh`, `tvddctl`, [native patches](../patches) | Owns the SSH listener and on-demand tools. Does not change ADB or playback. |
| `a4_adb_early` | [module](../modules/a4_adb_early), `post-fs-data.sh`, `service.sh`, `playback.sh`, `dongle.sh` | Maintains authenticated ADB and owns the player policy. No VM or global low-memory-killer tuning. |
| `a4_media_rm_compat` | [module](../modules/a4_media_rm_compat), `sepolicy.rule`, `service.sh`, `a4-ram-guard.sh`, `a4rg-daemon.sh`, `action.sh` | Owns the media policy, monitoring and conditional boot memory actions. Its monitor does not kill apps. |

## What the public sources contain

The companion code was compared by SHA-256 with the A4 installations before preparing these packages. The original installation is **not** qualification of the new ZIPs.

- **ADB + Playback** derives from 1.2.0-a4b with the paging, timer, supervisor restart, Guard undo and focus changes. The public installer checks authentication, resolves synthetic UID placeholders from the local package manager and pauses playback management when required packages are missing. A worker also checks the actual UID, third-party status, unique ownership, PID start time and score. The public policy omits unrelated personal companion apps and narrows cached-app cleanup to SmartTube. USB telemetry requires a local identifier. No private mapping is supplied.
- **RAM Guard** carries the 1.6.1 runtime and boot-retry fix, including its original policy digest. The installer was reconstructed for that runtime. Its configuration is generated or migrated in the private runtime directory. It never imports a developer's live profile. The [separate 1.7 line](https://github.com/cbkii/tvRAMguard) shares the module ID but has different configuration ownership. Do not mix files or use this ZIP to downgrade it.
- **Dropbear** retains its existing build, notices, key handling, module directory and native ABI checks. This release changes the testing version metadata. See [TVD engineering](TVD-ENGINEERING.md) for the native dependency pins and transport qualification.

## Working locally

Use a Linux host with Python 3.10+, Bash, BusyBox, ShellCheck, Git, jq and unzip. Work from a clean committed checkout for release candidates. Use the versions and NDK pinned in [CI](../.github/workflows/ci.yml) for native builds.

```sh
bash scripts/preflight.sh
bash scripts/check-a4.sh
python3 scripts/package_a4.py --verify
(cd dist && sha256sum -c a4_*.sha256)
```

The first command exercises the existing Dropbear host tests. The second runs isolated shell, installer, recovery, packaging and promotion tests for both companions, then writes their ZIPs to `dist/`. The last two check the resulting bytes and checksum sidecars. The companion builder rejects unexpected files, symlinks, update feeds, duplicate metadata and changes to the reviewed media policy digest. It writes a flat Magisk layout with a root-level `module.prop`, fixed timestamps and a `PROVENANCE.json` containing the commit and payload hashes. Magisk binds ADB script UIDs on installation, so compare provenance against the downloaded ZIP before installation.

For Dropbear, set `NDK` to the installed toolchain, then build one ABI at a time.

```sh
export ABIS=armeabi-v7a
bash scripts/build.sh
bash scripts/build-bundles.sh
python3 scripts/package.py --abi "$ABIS"
```

The native ZIP keeps provenance in `bin/PROVENANCE.json`. Preserve the corresponding rsync source archive, build recipe and licences. The native build fetches pinned sources. The companion build runs offline.

## Reviewing a change

1. **Transport.** Verify the selected ABI, key-only access, disabled default, one listener, strict host verification, SFTP/rsync and rollback. Use a dedicated key and a protected management network. Follow [the host guide](TVD-HOST-TOOLS.md) and keep recovery access independent.
2. **ADB + Playback.** Verify the target firmware, existing ADB authentication and authorized recovery host first. Confirm boot produces a single supervisor. Check player launch, pause, handoff, shared local streaming dependencies, foreground ambiguity, opt-out and idle recovery. A score of 99 reduces exposure to some kill thresholds and may shift memory pressure elsewhere. Test actual kernel scores and picture continuity separately. A missing USB device must never stop the policy.
3. **Media + RAM Guard.** Confirm the media label, global enforcement, vendor domain policy and absence of competing boot owners. Check `doctor`, `zram-health`, boot outcome, swap size and the absence of an unresolved transaction. Test failure paths with fixtures. Never remove a live journal or resize swap during playback. See [the module guide](../modules/a4_media_rm_compat/README.md) before upgrading or removing.

Playback reads only the RAM Guard health summary. The file updates on transitions and heartbeats. Stale or invalid status is unknown. Some A4 kernels omit PSI and paging counters. The worker samples ZRAM sector deltas and uses separate entry and exit rates to shorten priority checks. Paging alone never authorizes cleanup. A steady target should not cause repeated native display writes. Compare the same content, scene and player settings before drawing conclusions about quality.

## Releases

The [manual release workflow](../.github/workflows/release.yml) has two channels. Normal CI only uploads test artifacts.

- **Testing** builds both Dropbear ABIs and both script modules. The workflow checks provenance, SHA-256 sidecars and the expected ZIPs before publishing one immutable prerelease with separate assets. Increment Dropbear's testing version and code in `module/module.prop` and add the matching `docs/release-notes/<version>.md` before a new tag. Bump each changed companion's version and code independently. Never reuse an existing tag.
- **Stable** runs only from the default branch. Review the physical evidence for each selected archive. Set a stable suite version, provide the testing tag, qualified ABI and exact Dropbear hash, and confirm physical acceptance. An optional SHA-256 field selects each individually approved companion. Leaving a field blank omits that companion. Keep the selected companion versions unchanged during promotion. The workflow downloads the exact prerelease bytes without rebuilding. Stable still includes corresponding rsync source.

## Sharing results safely

Keep full evidence locally, tied to the source commit, artifact digest and test method. In a public issue use a synthetic fixture or an aggregate. Report the module, public firmware family, ABI, elapsed times, before/after counts, observed outcome and remaining uncertainty. Replace identifiers consistently with examples such as `TV_A`, `PLAYER_A` and `UID_A`. Exclude keys, serials, hostnames, network addresses, package inventories, actual UID assignments, media titles, URLs, paths, screenshots, dumps, raw logs and recovery records. Never stage a copy of a running module tree.
