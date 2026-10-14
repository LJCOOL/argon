# Early-only boot

The device-confirmed `argon-early.ko` module asynchronously starts `.tmp_update/argon-early-start`, which executes the separate `.tmp_update/argon-supervisor`. The module and supervisor are the only launch path. There is no normal-entry fallback or startup coordinator.

Stock `/customer/main` prefers `.tmp_update/runtime.sh` over its updater branch. The package installs a permanent blocker as runtime.sh and updater. That blocker ignores HUP, INT and TERM, and never returns because supervision ends. Logging and sleep failures do not exit it. The runtime branch avoids the stock `rm -rf .tmp_update` entirely, even if an update replaces updater with a standard release script.

Runtime commands poll every 50 ms and retain the default two-second timeout. The existing supervisor still handles runtime mounting, updates, rollback, retries and poweroff. Standard native update publication replaces updater and its native helper, but leaves runtime.sh and argon-supervisor intact. Missing early components leave stock blocked; repair happens from your computer with the device powered off.

This experiment changes SD files only. It improves the available cold startup path and does not implement suspend. The earlier module load and asynchronous helper dispatch are confirmed on the device; the latest polling change requires a fresh device trial.

## Install

1. Power off and back up the installed `.tmp_update/updater` and any existing `.tmp_update/runtime.sh` to your computer.
2. Extract `argon-early-only-boot.zip` into the SD-card root. Explicitly replace existing files; do not skip collisions. Confirm `.tmp_update` contains runtime.sh, updater, argon-supervisor and argon-early-start.
3. Rename the already-tested `/boot/argon-miyoo-loop.ko` to `/boot/00-argon-miyoo-loop.ko` so it loads before the asynchronous hook. The early supervisor assumes loop is ready; it neither checks nor loads the driver. The package supplies the unchanged `/boot/argon-early.ko`.
4. Old `.config/argon-early-boot-mode` settings and `.tmp_update/argon-boot` are unused. They may be removed; neither is needed to enable this package.
5. Safely eject and boot. Early supervision runs immediately, including pending update or recovery work.
6. Return the latest entries from `.logs/argon-early-boot.log`, `.logs/argon-supervisor.log`, and `.logs/argon-stock-block.log`.

The new stock-block log records entry into the permanent blocker. Supervisor entry and launcher-spawn timestamps come from `/proc/uptime` and contain no signed fractional formatting. Compare fresh boots consistently; appended logs can contain records from earlier packages. Launcher spawn is not the first visible frame.

Verify a single launcher, display, input, speaker/headphone audio, timezone, saves and orderly shutdown. Follow with an update and recovery trial. Exiting Argon or disabling autostart does not release stock startup; its blocker remains active.

## Manual repair

With the device powered off, remove `/boot/argon-early.ko` and `.tmp_update/runtime.sh`, then restore your saved original updater. If a runtime.sh existed before this experiment, restore that saved file instead. The unused experimental argon-supervisor, argon-early-start and manifest can also be removed. Keep the early loop module if desired.

## Build

The kernel revision is `979122be45d470e959c2245c996fa93dea10069b` in linux-chenxing/linux-chenxing-vendor-slop. The recorded source revision originally ended in 69d; the corrected 69b archive exactly matches the recorded source checksum. Both kernel and GCC 8.2.1 archives are pinned in `bootstrap/early-module/inputs.json`, and the Dockerfile pins its Ubuntu image. The rebuilt out-of-tree loop matches the device-tested binary exactly.

```sh
podman build --platform linux/amd64 -t localhost/argon-early-module:experiment bootstrap/early-module
mkdir -p .zig-cache/early-module
podman run --rm --platform linux/amd64 \
  -v "$(pwd)/.zig-cache/early-module:/out" \
  localhost/argon-early-module:experiment
zig build early-boot-overlay
```

Docker can replace Podman. Existing archives can be mounted under `/inputs` and selected with `ARGON_KERNEL_ARCHIVE` and `ARGON_TOOLCHAIN_ARCHIVE`; checksum validation remains mandatory. Module outputs include the configuration, provenance manifest, early module and comparison loop.

The ZIP is `dist/early-boot/argon-early-only-boot.zip`. It contains the early module, runtime/updater blockers, separate supervisor, direct helper and manifest. It contains no coordinator or mode file. Standard release packaging remains separate.

Use `-Dearly-module-dir=/absolute/module/output` for another verified build directory and `-Dearly-supervisor=/absolute/reviewed/supervisor` to preserve local settings. The delivered package retains DS_R3D_BINS=2. A compatible kernel banner alone is weaker evidence than the recorded checksums and exact loop comparison; device trials remain necessary for changed module code.

## Host verification

```sh
zig build test early-only-tests early-runtime-tests early-helper-tests early-module-tests early-overlay-tests
sh bootstrap/updater_test.sh
ARGON_TEST_SUPERVISOR="$PWD/bootstrap/argon-supervisor" sh bootstrap/updater_test.sh
```

The stock-block tests run real shell processes through the verified runtime/updater branch. They test update replacement, supervisor exit, missing supervisor, signals and failed log/sleep operations. The module boundary test checks asynchronous dispatch and retained references. Run the process and supervisor suites on Linux as well when developing on macOS.
