# Experimental early boot handoff

The stock Mini Flip startup script loads `/boot/*.ko` after SD mounting and LCD initialization. `argon-early.ko` queues an asynchronous shell helper and returns. The module stays loaded until reboot to keep its helper arguments valid. Removing the file disables dispatch on the next boot; do not attempt to unload it during the current boot.

The first package defaults to diagnostics. It does not enable early Argon launch. The normal updater continues to start Argon through the coordinator, which owns updates and runtime mounting exclusively and stops stock `updateui`. Early launch is a separate card-side setting after the diagnostic succeeds.

This is a cold-boot experiment. It does not provide suspend, and it cannot skip kernel boot, SD mounting, or the preceding LCD delay.

## Build

The original recorded kernel revision had a final-character typo. The verified revision is `979122be45d470e959c2245c996fa93dea10069b` in `linux-chenxing/linux-chenxing-vendor-slop`. Its archive SHA-256 exactly matches the original loop build record. `bootstrap/early-module/inputs.json` pins both kernel and GCC 8.2.1 archives; the Dockerfile pins its Ubuntu image. Host tools use `-fcommon` for compatibility with the old vendor device-tree compiler.

```sh
podman build --platform linux/amd64 -t localhost/argon-early-module:experiment bootstrap/early-module
mkdir -p .zig-cache/early-module
podman run --rm --platform linux/amd64 \
  -v "$(pwd)/.zig-cache/early-module:/out" \
  localhost/argon-early-module:experiment
zig build early-boot-overlay -Doptimize=ReleaseSafe
```

Docker can replace Podman. The container downloads and verifies the archives. To use existing archives, mount their directory at `/inputs` and set `ARGON_KERNEL_ARCHIVE=/inputs/kernel.tar.gz` and `ARGON_TOOLCHAIN_ARCHIVE=/inputs/toolchain.tar.xz` in the container. It still checks their hashes.

The builder writes `argon-early.ko`, `rebuilt-loop.ko`, `kernel.config`, and `build-manifest.json`. The manifest records compiler, imported symbols, configuration digest, module digest, and whether the rebuilt loop matches the device-tested binary. Investigate any loop difference before offering a device package. Matching vermagic alone does not prove runtime ABI safety.

`zig build early-boot-overlay -Dearly-module-dir=/absolute/module/output` accepts another verified build directory. The ZIP is `dist/early-boot/argon-early-boot.zip`. It contains only the early module, coordinator, dispatch script, compatible updater, and build manifest. It leaves standard release packaging unchanged.

## First device trial

1. Back up the SD card and save its existing `.tmp_update/updater` on your computer.
2. Ensure the one-shot boot-inventory wrapper has restored the original updater. Do not install this overlay over an active wrapper with a renamed original.
3. Keep the tested `/boot/argon-miyoo-loop.ko` if already installed. Extract the experimental ZIP into the card root, merging `.tmp_update` and `boot`.
4. Remove any existing `.config/argon-early-boot-mode` file for a diagnostic-first trial.
5. Safely eject and boot the card. Normal Argon startup should continue.
6. Reconnect the card and inspect `.logs/argon-early-boot.log`, `.logs/argon-boot.log`, `.logs/argon-supervisor.log`, and `update.log`.

A `helper-entry` line followed by `diagnostic complete` establishes asynchronous userspace handoff. The helper records `/proc/uptime`; kernel dispatch acceptance alone does not establish helper execution. No `helper-entry` means dispatch is unproven: remove the early module and return the logs. The diagnostic is repeated each boot while its module is installed.

## Enable early launch

After reviewing a successful diagnostic, create a plain-text `.config/argon-early-boot-mode` containing exactly:

```text
launch
```

On the next boot, the early helper requests ownership and starts the existing supervisor. Normal updater entry waits instead of duplicating updates or mounting. Private supervisor status 125 means maintenance arrived before update processing; the coordinator publishes a pre-supervision deferral so normal entry can take over. If an update archive or recovery journal exists, early entry defers that boot entirely to normal entry, so publication cannot replace the waiting entry point before stock startup reaches it. A normal-entry winner remains supported. The existing `.config/argon-disable-autostart` marker disables early launch and preserves normal disabled-autostart behavior.

Verify display, input, speaker/headphone audio, timezone, saves and game startup. Check that no stock frontend appears. Measure several boots with the same power-on method; a `powerkey` command-line difference can distinguish boot conditions. Compare coordinator ownership time and launcher-spawn uptime. Launcher spawn is not the first visible frame.

Test normal startup with the early module removed, then disabled autostart, an update, rollback/recovery and orderly shutdown. Keep the supervisor's existing recovery paths available. Do not remove its update helpers or retained release images.

## Failure and rollback

The coordinator refuses to restart on ambiguous abandoned ownership. It holds the stock boot path and logs the reason, protecting surviving runtime or update operations. Persistent repeated black screens require removing the early module and restoring the saved updater before another trial.

To undo the experiment, power off, delete `/boot/argon-early.ko` and `.config/argon-early-boot-mode`, then restore your backed-up `.tmp_update/updater`. The dispatch script, coordinator, and manifest can also be removed. Leave the tested early loop module if desired. No internal flash contents are modified.

## Verification

```sh
zig build boot-coordination-tests boot-integration-tests early-helper-tests early-module-tests early-overlay-tests boot-coordinator
sh bootstrap/updater_test.sh
```

The integration step runs real host processes and Unix sockets. For Linux validation on a macOS host, cross-compile `src/boot/main.zig` for the Linux runner and execute `bootstrap/early_boot_test.py` and `bootstrap/early_helper_test.py` inside that runner. Run the updater suite with `ARGON_TEST_COORDINATOR` pointing to that binary, with and without `ARGON_TEST_EARLY=1`. The module's host boundary test checks dispatch arguments and retained references; it does not simulate device ABI or hardware timing.
