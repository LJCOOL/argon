# Argon bootstrap supervisor

Stock Miyoo Linux loads `/boot/00-argon-miyoo-loop.ko` followed by `/boot/10-argon-early.ko`. The early module starts `/boot/argon-early-start`, which executes `/boot/argon-supervisor`. The supervisor mounts the selected runtime image read-only beneath `/tmp`, launches Argon, and logs to `/.logs/argon-supervisor.log`. A permanent `/.tmp_update/runtime.sh` blocks the stock frontend.

All Argon startup machinery lives in `/boot`; `.tmp_update` contains only the stock blocker. Runtime commands poll every 50 ms with a default two-second timeout. There is no stock-launch fallback or loop-driver availability check.

## Fresh card

Install SquashFS tools 4.7.5 and put `mksquashfs` and `unsquashfs` on PATH. Build the ARM launcher, then assemble the distribution and archive:

```sh
zig build -Doptimize=ReleaseFast
zig build package -Doptimize=ReleaseFast -Dversion=1.2.3
```

`zig build dist` runs `make -C vendor/argon dist` into `zig-out/argon` to build cores, system metadata and the `Roms/<system>` layout, stages runtime files and creates `dist/runtime.sqfs`. Both commands validate launcher/core compatibility before image creation. `zig build package` creates `dist/argon.zip`, `dist/argon-seed.zip`, and `dist/argon-release.json`. The image uses SquashFS 4.0 with gzip, root ownership, fixed timestamps, and no extended attributes.

Extract `dist/argon-seed.zip` into the card root, then copy `dist/argon.zip` to `/argon.zip`. The seed installs both numbered modules, `boot/argon-early-start`, `boot/argon-supervisor`, `boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update`, and `.tmp_update/runtime.sh`, plus empty `Bios/` and `Roms/<system>/` folders for every system. Preserve the helpers' executable modes. Format 3 requires a clean installation with these matching bootstrap files; the old directory updater cannot install it.

The archive contains `runtime.sqfs`, `devices.toml`, and the complete boot payload from the seed. The image contains Argon, cores, libraries, common system metadata, themes, and `release.toml`. The module and update helpers remain outside the image. Packaging validates the checked-in early module and loop digests; the separate `argon-miyoo-modules` repository builds modules with pinned inputs documented in [early boot](early-boot.md). This release supports only the Mini Flip profile `armv7-neon-gnueabihf-glibc217`.

## GitHub Actions and local act runs

Pull requests and branch pushes run the host, package, runtime-image, and bootstrap checks. Pushing a version tag such as `v1.2.3` runs those checks, builds the launcher, and packages the three installer assets. Tags accept three unsigned decimal components and an optional uppercase beta suffix, such as `v1.2.3B1`. Hosted beta releases are marked as prereleases.

The workflows install Zig 0.16.0 and SquashFS tools 4.7.5 from verified upstream archives. Build and check jobs have read-only repository permission. After checks and packaging succeed, a separate job creates a GitHub Release with individually downloadable `argon.zip`, `argon-seed.zip`, and `argon-release.json` assets. An existing release causes publication to fail rather than replace its assets.

For local runs, install [act](https://nektosact.com/installation/index.html) and start a Docker-compatible engine. Run commands from the root of a normal checkout. Linked worktrees can contain Git pointers that resolve outside act's container, preventing patch checks. Initialize recursive submodules and ensure core submodules are clean before running:

```sh
git submodule update --init --recursive
git submodule foreach --recursive 'git status --short'
act pull_request -W .github/workflows/checks.yml
act push -W .github/workflows/package.yml -e .github/act/tag-push.json
```

With Podman on macOS, start its machine and point act at the forwarded socket:

```sh
podman machine start
export DOCKER_HOST="unix://$(podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}')"
act pull_request -W .github/workflows/checks.yml --container-daemon-socket=-
act push -W .github/workflows/package.yml -e .github/act/tag-push.json --container-daemon-socket=-
```

The socket mount is disabled because these jobs do not invoke Docker inside their runners. Add the machine name to `podman machine start` and `podman machine inspect` if using a nondefault machine.

If artifact uploads time out at `CreateArtifact`, check the address in act's `Start server on` message. A VPN can make act select an address that the Podman runner cannot reach. Pass the Mac's LAN address explicitly, using the active network interface in place of `en0` when necessary:

```sh
act push -W .github/workflows/package.yml -e .github/act/tag-push.json \
  --container-daemon-socket=- --artifact-server-addr "$(ipconfig getifaddr en0)"
```

The address must belong to the Mac and be reachable from the runner. `localhost` and `0.0.0.0` do not solve this: act also advertises the binding address as the runner's artifact endpoint, while Podman runs inside a separate VM. A connection failure before `CreateArtifact` completes occurs before bundle bytes upload; changing compression or increasing upload timeouts does not fix the unreachable address.

Change `ref` in `.github/act/tag-push.json` to test another version. Keep its `"act": true` field: it skips the publishing job locally. The job also rejects an `ACT` environment marker before any Release mutation. Local packaging needs no publishing token.

`.actrc` maps Ubuntu 22.04 to `catthehacker/ubuntu:act-22.04` and enables the artifact server at `.act/artifacts/`. On Apple Silicon, add `--container-architecture linux/amd64` if the selected image or tool requires it. The package command writes all three files into `dist/` inside the runner. act uploads a wrapper bundle containing those files under `.act/artifacts/`; extract that wrapper once to retrieve them. There is no separate `.act/argon.zip` output. A native `zig build package` leaves the three files directly in the local `dist/` directory.

act uses local working files, so it includes uncommitted changes. It does not guarantee a clean checkout. Patched cores build from fork branches, so builds leave submodules clean. Keep unrelated edits out of core submodules before running.

If using act's downloaded wrapper, replace the `dist/` source paths with the extracted files. The schema 2 JSON records the complete ZIP SHA-256 checksums, the bare package version, and seed write roots `.tmp_update`, `boot`, `Roms` and `Bios`. The browser verifies both archives, installs seed files first, and writes `/argon.zip` last. Its production source reads GitHub Release assets and selects stable published releases; Actions artifact uploads alone do not supply that source.

## Update and recovery

For later updates, replace `/argon.zip` and reboot. The card-root native helper verifies manifest sizes and SHA-256 digests, stages the complete release under `/.updates/staging-release/`, syncs it, and renames it to `/.argon/releases/<version>/`. It atomically replaces the native helper, supervisor, early helper, loop module, stock blocker, and early module in that order, then atomically updates `/.updates/active-version`. The prior release remains selected by `/.updates/previous-version`; older releases are pruned.

The numbered boot modules load loop before dispatching the supervisor. Before launch, the supervisor creates missing loop device nodes, mounts the image read-only, and checks its version/profile marker. Argon receives `ARGON_COMMON_ROOT`, `ARGON_PROFILE_ROOT`, and `ARGON_RELEASE_VERSION` from the mounted image.

The update journal completes interrupted publication on the next run. A different `argon.zip` can then be processed in the same run. To request manual rollback, create an empty `/.updates/rollback` file and reboot. The rollback journal records a fixed source and target so interruption cannot swap the versions twice. Rollback leaves the card-root bootstrap installed; its format 3 contract supports the retained image.

If the active release cannot mount, validate, or launch successfully, bootstrap tries the distinct previous release once. An abnormal launcher exit before the default 60-second stability threshold counts as an early launch failure. If neither release launches, bootstrap logs the failure, syncs the card, and requests BusyBox poweroff. A failed orderly request triggers `busybox poweroff -f`. If a shutdown request returns control, bootstrap waits without relaunching Argon.

ROMs, BIOS, saves, save states, settings, and logs stay at `/Roms`, `/Bios`, `/Saves`, `/.data`, and `/.logs`. The updater never owns these paths.

## Supervisor statuses

- Launcher exit `0` ends the supervisor successfully.
- Launcher exit `75` indicates another launcher instance and ends with `75`.
- After a stable launch, abnormal exits retain bounded backoff and safe mode. Five rapid failures create `/.config/argon-disable-autostart`.
- `TERM`, `INT`, and `HUP` reach the child, with a five-second grace period before `KILL`. Completed runtime mounts are cleaned up on exit.
- An existing disable-autostart marker skips ordinary runtime mounting and launch.

The native helper returns `0` for an update, rollback, rejected archive, or no work. Unrecoverable errors return `1`. It accepts `--rollback` to request and complete a rollback directly.

## Verification

```sh
zig build test
zig build runtime-image-tests
zig build updater-integration-tests
sh bootstrap/updater_test.sh
```

Host tests mock mount, module, node, and poweroff commands. On the Mini Flip, verify a clean image install, launcher/core startup, writable saves/settings/logs, a second-image update, manual rollback, invalid-active fallback, and early launcher failure. Deliberately make both retained releases unlaunchable and confirm real device poweroff. Record boot latency, peak update storage, and game/core load behavior. Host checks cannot establish hardware shutdown behavior.

## Temporary filesystem-image probe

This optional diagnostic tests the firmware mount capability independently of the normal runtime image.

Copy `bootstrap/updater` to `/.tmp_update/updater` and `bootstrap/argon-filesystem-probe.sqfs` to `/.tmp_update/argon-filesystem-probe.sqfs` on the card. Preserve the updater's executable mode. Boot once, then read `/.logs/argon-filesystem-probe.log` from the card.

The probe runs before update handling. It records kernel identity, filesystems, loop devices, mounts, tools, and kernel configuration when available. It attempts `mount -t squashfs -o ro,loop` at a temporary directory, checks `probe.txt`, and unmounts it. A `mount-test: PASS` confirms mounting and reading a gzip SquashFS 4.0 image. A failure includes the mount command's diagnostic output. Mount and unmount commands have a two-second deadline. A timeout logs the process status and wait channel, sends KILL, and continues startup without waiting for termination. A timed-out mount leaves its temporary directory for inspection; reboot clears it. Normal startup continues either way.

An existing nonempty report prevents repeat probes. Empty reports are retried. The header appears before probe execution, and shell tracing records each probe command. Delete the report to run again. The inventory runs only when its fixture image is present. Updates may replace the temporary bootstrap. The probe records loaded modules, searches `/lib/modules`, `/usr/lib/modules`, `/config`, `/customer`, and `/vendor` for `loop.ko*` and module indexes, and runs `modinfo loop` when available. It records kernel messages and skips mounting if block major 7 has no registered loop driver. Timed-out commands also record the process stack when accessible. This inventory probe does not load modules or create device nodes.

## Temporary loop-module probe

This one-shot experiment loads a candidate `loop.ko` from the SD card. A kernel-module ABI mismatch can hang or crash the device. The module and SquashFS image are read from the card. Module state and `/dev` nodes disappear at reboot. A forced restart should restore the stock firmware, though an abrupt power-off can risk the card's FAT filesystem.

Copy the candidate module from the feasibility report to `/.tmp_update/argon-miyoo-loop.ko`. Keep `/.tmp_update/argon-filesystem-probe.sqfs` beside it, and install the updated `bootstrap/updater` as `/.tmp_update/updater`, preserving its executable mode. Boot once, then read `/.logs/argon-loop-probe.log` from the card. The probe requests one loop device, creates missing `/dev/loop-control` and `/dev/loop0` nodes on the temporary `/dev`, attempts a read-only SquashFS mount, reads `probe.txt`, and unmounts it. It leaves the module loaded until reboot and continues normal startup after reported command failures or timeouts. It runs before the autostart marker check so the explicitly supplied module can be tested with Argon autostart disabled.

The separate report avoids changing the earlier inventory log. A nonempty `argon-loop-probe.log` prevents another attempt. To retry, reboot the device, delete that report, and boot again with both files present. A `mount-test: PASS` confirms that this module loaded, the image mounted, and its marker was read on that boot. It does not test updates or rollback behavior.

The tested Mini Flip boot loaded the module, registered loop block major 7, mounted the fixture read-only, and read its marker. The boot log also reported that the SD card FAT volume was not cleanly unmounted. Back up the card and run a filesystem check before further experiments. The module hash is `5b885d465a00ebb4a56ac9d3dff50a685848d66d41c9e35199244fcfb9ab37c3`; its kernel banner matches the device, though installed-kernel byte identity remains unverified.

Build a development overlay with the module and fixture at the card-root paths expected by the probe:

```sh
zig build loop-probe-dist
```

Copy the contents of `dist/loop-probe/.tmp_update/` to the card's `/.tmp_update/`, then boot once. The overlay includes the tested module, fixture, and probe-enabled updater. It leaves the module loaded until reboot and writes `/.logs/argon-loop-probe.log`. The report suppresses repeat loads; delete it after reboot to try again. This overlay is an experimental diagnostic, not a production update mechanism.

The tested 4 KiB fixture was built with SquashFS tools 4.7.4. It contains `probe.txt` with `argon-squashfs-probe-v1` and a trailing newline. Recreate it with the current pinned SquashFS tools 4.7.5:

```sh
mkdir -p /tmp/argon-probe-source
printf 'argon-squashfs-probe-v1\n' > /tmp/argon-probe-source/probe.txt
mksquashfs /tmp/argon-probe-source bootstrap/argon-filesystem-probe.sqfs \
  -noappend -comp gzip -all-root -mkfs-time 0 -all-time 0 -no-xattrs -no-progress
```
