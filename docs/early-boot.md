# Early boot

Argon uses the stock SD-module loader to load `/boot/00-argon-miyoo-loop.ko` before `/boot/10-argon-early.ko`. The early module asynchronously invokes `/bin/sh /mnt/SDCARD/boot/argon-early-start`, which executes `/boot/argon-supervisor`.

Stock `/customer/main` then runs `.tmp_update/runtime.sh`. This permanent blocker ignores HUP, INT and TERM and never returns, including when logging or sleep fails. It prevents stock frontend launch and the stock updater branch's deletion of `.tmp_update`.

The supervisor handles updates, runtime mounting, rollback, retries, and poweroff. It assumes loop loaded successfully and neither checks nor loads the driver. Commands poll every 50 ms with a default two-second timeout. Autostart disabling or supervisor exit leaves stock blocked.

## Deployment

Use `./dev zig build package` to create the installer seed, application archive, and release metadata. Extract `dist/argon-seed.zip` to a fresh SD card and copy `dist/argon.zip` to its root. The seed contains:

```text
boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update
boot/bootstrap/aarch64-gnu-glibc217/argon-update
boot/argon-supervisor
boot/argon-early-start
boot/00-argon-miyoo-loop.ko
.tmp_update/runtime.sh
System/starts/00-argon.sh
boot/10-argon-early.ko
```

The list is the format 4 publication order. `System/starts/00-argon.sh` is the TrimUI Brick hook; the Mini Flip ignores it, and the Brick ignores the numbered modules and the stock blocker.

Both numbered modules ship under their final names; no manual renaming is required. Native updates publish the same files before selecting the new active release. Publication replaces files atomically, preserving opened files used by the running supervisor and native helper. The early hook is published last. The update journal retries interrupted publication.

There is no migration from experimental layouts. For a trial on an experimental card, remove the previous Argon boot modules and `.tmp_update` helpers with the device powered off, then install the new seed. Keep the installed release and user data. Do not leave an unnumbered early module: it could start a second supervisor.

The optional `./dev zig build early-boot-overlay` emits `dist/early-boot/argon-early-only-boot.zip` for targeted trials. It includes the modules, scripts, stock blocker, and provenance manifest, but does not include the native helper or application release. Use the standard seed for fresh installs.

## Evidence and device trial

The previous module/helper layout is device-confirmed. The 50 ms supervisor polling reduced supervisor-to-launcher time from 1.09 seconds to 0.18–0.19 seconds across three boots. Launcher spawn occurred at 3.78–3.86 seconds of kernel uptime; it does not measure the first visible frame.

The module's new `/boot` helper path requires a device trial. Inspect `.logs/argon-early-boot.log`, `.logs/argon-supervisor.log`, and `.logs/argon-stock-block.log`. Verify a single launcher, display, input, audio, saves, orderly shutdown, and a subsequent update boot. This improves cold startup; it does not implement suspend.

## Module reproduction

`bootstrap/early-module/artifacts` stores the early module, effective kernel configuration, and build manifest. Packaging verifies their hashes, pinned source/compiler inputs, ARM ELF format, vermagic, helper path, and the tested loop digest.

The source, kernel-boundary test, pinned inputs, and container build live in the separate `argon-miyoo-modules` repository. Its `modules/early/` directory contains the early module; shared build tooling lives at the repository root.

The kernel revision remains `979122be45d470e959c2245c996fa93dea10069b` in linux-chenxing/linux-chenxing-vendor-slop. GCC 8.2.1 and the kernel archive are pinned in that repository's `inputs.json`; its Dockerfile pins Ubuntu. The rebuilt loop matches the device-tested binary exactly.

With both repositories checked out side by side:

```sh
podman build --platform linux/amd64 -t localhost/argon-miyoo-modules ../argon-miyoo-modules
mkdir -p ../argon-miyoo-modules/artifacts
podman run --rm --platform linux/amd64 \
  -v "$(cd ../argon-miyoo-modules && pwd)/artifacts:/out" \
  localhost/argon-miyoo-modules
python3 ../argon-miyoo-modules/modules/early/test.py
mkdir -p inputs/early-modules
cp ../argon-miyoo-modules/artifacts/* inputs/early-modules/
./dev zig build early-boot-overlay -Dearly-module-dir="$PWD/inputs/early-modules"
```

The modules build in their own container, not through `./dev`, which sees only this checkout; that is why the artifacts are copied into `inputs/`. Docker can replace Podman. Cached archives can be mounted under `/inputs` and selected with `ARGON_KERNEL_ARCHIVE` and `ARGON_TOOLCHAIN_ARCHIVE`; checksum validation remains mandatory. Use `-Ddeployment-module-dir="$PWD/inputs/<verified-output>"` to stage another build in the standard package.

## Verification

```sh
./dev sh tools/ci/check.sh
./dev zig build updater-integration-tests
```

Checks cover the permanent stock blocker, helper dispatch, archive paths/modes/hashes, atomic boot publication, and interrupted updates.

To return to stock startup, power off and remove `boot/10-argon-early.ko` and `.tmp_update/runtime.sh`. This does not flash internal firmware.
