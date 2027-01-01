# Argon bootstrap supervisor

Stock Miyoo Linux loads `/boot/00-argon-miyoo-loop.ko` followed by `/boot/10-argon-early.ko`. The early module starts `/boot/argon-early-start`, which executes `/boot/argon-supervisor`. The supervisor mounts the selected runtime image read-only beneath `/tmp`, launches Argon, and logs to `/.logs/argon-supervisor.log`. A permanent `/.tmp_update/runtime.sh` blocks the stock frontend.

On the TrimUI Brick (TG3040), stock firmware runs `/System/starts/00-argon.sh` before any stock service. The hook returns at once on any other device. On a Brick it starts stock `trimui_inputd`, waits up to five seconds for the "TRIMUI Player1" gamepad, runs `/boot/argon-supervisor` with `ARGON_PROFILE=aarch64-gnu-glibc217`, and never returns, so stock MainUI never starts. It logs to `/.logs/argon-brick-boot.log`. Without a supervisor it returns to stock. The supervisor defaults to the Mini Flip profile, exports `ARGON_PROFILE` so its post-update restart keeps it, and refuses an unknown profile by powering off. Library paths follow the profile: `/lib:/config/lib:/customer/lib` on the Flip, `/lib:/usr/lib` on the Brick and the XU Mini M (`aarch64-a35-gnu-glibc217`), each after the image's own `lib`.

On the Brick, the launcher merges "TRIMUI Player1", "sunxi-keyboard" and "axp2202-pek" into one uinput device, "Argon Input", published at `/tmp/argon-input`. The d-pad hats and analog triggers become key presses there. The launcher, power daemon and runner read only that device. The two light-up buttons, L3 and R3, lower and raise the screen brightness and are never passed to games.

On the Brick, the runner shows game frames, settings images, dual screens, the LCD effect, the overlay, the OSD and the fast-forward badge on display-engine layers beneath fbdev's own layer. For those frames fb0 pans to a transparent page reserved past the runner's pages. Frames drawn in software pan fb0 to an opaque page that covers the layers. `ARGON_DE_LAYERS=0` turns the layers off, and every frame is then drawn in software. The launcher always draws in software.

The Brick keeps its own levels on a shared card: brightness in `/.data/brightness-brick`, volume in `/.data/volume-brick`, and the UI scale under the `ui_scale_brick` key of `/.data/settings.toml`. The XU Mini M uses `/.data/brightness-xu_mini_m`, `/.data/volume-xu_mini_m` and `ui_scale_xu_mini_m`. The Flip keeps `/.data/brightness`, `/.data/volume` and `ui_scale`.

The Flip and the Brick detect headphones. They keep separate speaker and headphone volumes, add 9 dB for headphones, show the volume OSD when headphones go in or out, label it "HEADPHONE VOLUME" and show a headphone icon in the launcher. The XU Mini M cannot detect headphones: neither the kernel's jack switch nor its detect pin (gpio2 pin 22) changes on insertion. Headphones still play there, but share the speaker's volume, with no boost, OSD, label or icon.

A Brick card must not carry `/.tmp_update/updater` from another frontend install; stock firmware would run that launcher instead. Rename it aside before the first Argon boot.

All Argon startup machinery lives in `/boot`; `.tmp_update` contains only the stock blocker. Runtime commands poll every 50 ms with a default two-second timeout. There is no stock-launch fallback or loop-driver availability check.

## Fresh card

Build the launcher and cores, then assemble the distribution and archive:

```sh
./dev sh tools/ci/package.sh v1.2.3
```

`./dev zig build dist` builds the launcher and helper for every device, runs `make dist` for every profile into `zig-out/argon` to build cores, system metadata and the `Roms/<system>` layout, stages runtime files and creates `dist/runtime.sqfs`. Staged binaries come from the build graph, never from `zig-out/bin`. Both commands validate launcher/core compatibility before image creation. `./dev zig build package` creates `dist/argon.zip`, `dist/argon-seed.zip`, and `dist/argon-release.json`. The image uses SquashFS 4.0 with gzip, root ownership, fixed timestamps, and no extended attributes.

`licenses/SOURCE.txt` in the image names the commit the bundle was built from, and adds `with uncommitted changes` when the tree or a core differed from it. `tools/ci/dist_layout_test.sh` rejects such a bundle.

Extract `dist/argon-seed.zip` into the card root, then copy `dist/argon.zip` to `/argon.zip`. The seed installs the thirteen bootstrap files in format 4 publication order: the Flip helper `boot/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update`, the Brick helper `boot/bootstrap/aarch64-gnu-glibc217/argon-update`, the XU helper `boot/bootstrap/aarch64-a35-gnu-glibc217/argon-update`, `boot/argon-supervisor`, `boot/argon-early-start`, the four XU Mini M files `boot/argon-xu-init`, `boot/argon-xu-start`, `boot/xu/post-sysroot.sh` and `ports/Install Argon.sh`, then `boot/00-argon-miyoo-loop.ko`, `.tmp_update/runtime.sh`, `System/starts/00-argon.sh` and `boot/10-argon-early.ko`. The XU files are inert on Flip and Brick cards. It adds empty `Bios/` and `Roms/<system>/` folders for every system. Modules and `boot/xu/post-sysroot.sh` are 0644 and everything else 0755; preserve those modes. No seed or archive ever contains `.tmp_update/updater`.

The format 4 archive (`minimum_updater = "1.1.0"`, `profiles = ["armv7-neon-gnueabihf-glibc217", "aarch64-gnu-glibc217", "aarch64-a35-gnu-glibc217"]`) contains `runtime.sqfs`, `devices.toml` with `[flip]`, `[brick]` and `[xu_mini_m]` sections, and the complete boot payload from the seed, XU files included. The updater refreshes only the TF2 copy of the XU hook; the TF1 copy changes only when Install Argon runs again. The image contains common system metadata, themes, `release.toml`, and one `profiles/<id>/` tree per device with Argon, cores and libraries. The module and update helpers remain outside the image. Packaging validates the checked-in early module and loop digests; the separate `argon-miyoo-modules` repository builds modules with pinned inputs documented in [early boot](early-boot.md). Packaging refuses a release missing any profile, a binary of the wrong ELF class or machine for its profile, or one needing glibc newer than 2.17.

## GitHub Actions

Pull requests and branch pushes run the host, package, runtime-image, and bootstrap checks. Pushing a version tag such as `v1.2.3` runs `tools/ci/package.sh`, which validates the tag, builds the launcher, packages the three installer assets and verifies the bundle. The workflow then checks that the bundle matches the tagged commit. Tags accept three unsigned decimal components and an optional uppercase beta suffix, such as `v1.2.3B1`. Hosted beta releases are marked as prereleases.

Both workflows run their scripts through `./dev`, in the image built from `tools/dev/Dockerfile`, so CI and local builds use the same tools. That image holds Zig 0.16.0 and SquashFS tools 4.7.5 from verified upstream archives. `tools/ci/image.sh` builds it, and the workflows cache it until a file in `tools/dev` changes. Build and check jobs have read-only repository permission. After packaging succeeds, a separate job creates a GitHub Release for the tag in this repository with individually downloadable `argon.zip`, `argon-seed.zip`, and `argon-release.json` assets. Only that job has write access, through the workflow's built-in token. An existing release causes publication to fail rather than replace its assets.

The package workflow can also be run by hand, from the Actions tab or with `gh workflow run package.yml -f version=v1.3.1-beta.1`. That builds, checks and uploads the same bundle as an artifact but never publishes a release. GitHub offers manual runs only for workflows on `master`.

Both scripts run locally: `./dev sh tools/ci/check.sh`, then `./dev sh tools/ci/package.sh v1.2.3`, which leaves the three files in `dist/`. CI runs on arm64, the closest match to the devices, while `./dev` uses your machine's own processor. Only the workflow uploads the artifact and publishes the release.

The schema 2 JSON records the complete ZIP SHA-256 checksums, the bare package version, and seed write roots `.tmp_update`, `boot`, `System`, `Roms`, `Bios` and `ports`. The browser verifies both archives, installs seed files first, and writes `/argon.zip` last. Its production source reads GitHub Release assets and selects stable published releases; Actions artifact uploads alone do not supply that source.

## Update and recovery

For later updates, replace `/argon.zip` and reboot. The card-root native helper verifies manifest sizes and SHA-256 digests, stages the complete release under `/.updates/staging-release/`, syncs it, and renames it to `/.argon/releases/<version>/`. It atomically replaces the native helper, supervisor, early helper, loop module, stock blocker, and early module in that order, then atomically updates `/.updates/active-version`. The prior release remains selected by `/.updates/previous-version`; older releases are pruned.

Helper 1.1.0 also installs format 4 releases, which carry several device profiles. Every package is format 4; only a Flip helper installs a format 3 release. A format 4 manifest lists its card-root bootstrap files in publication order (`bootstrap = [...]`), so a release can add hooks for new devices, such as `System/starts/00-argon.sh`, without a new helper. The helper accepts the release only when it includes the helper's own profile, that profile's `boot/bootstrap/<profile>/argon-update`, and a `devices.toml` entry mapping some device to that profile. Bootstrap files may not touch `.argon`, `.updates`, `argon.zip`, `Roms`, `Saves`, `Bios`, `.data`, `.config`, or `.logs`. Other files must sit at the top level of the release directory. The release records its order in `.bootstrap-order`, so recovery republishes the same files. The helper writes one `stage: <stage> +<ms> ms` line to the supervisor log as each update stage starts, timed from the start of the run. After a successful helper run, the supervisor restarts once into the published `boot/argon-supervisor`, so the newly installed supervisor checks the new image.

The numbered boot modules load loop before dispatching the supervisor. Before launch, the supervisor creates missing loop device nodes, mounts the image read-only, and checks its marker. The marker is `version = "<v>"` followed by `profiles = [...]`, which must list the supervisor's profile as a whole element. The single-profile form `profile = "<id>"` of releases 1.0.1 and 1.0.2 is still accepted for the supervisor's own profile, so the Flip can roll back to them. Argon receives `ARGON_COMMON_ROOT`, `ARGON_PROFILE_ROOT`, and `ARGON_RELEASE_VERSION` from the mounted image.

The update journal completes interrupted publication on the next run. A different `argon.zip` can then be processed in the same run. To request manual rollback, create an empty `/.updates/rollback` file and reboot. The rollback journal records a fixed source and target so interruption cannot swap the versions twice. Rollback leaves the card-root bootstrap installed; its format 3 contract supports the retained image.

If the active release cannot mount, validate, or launch successfully, bootstrap tries the distinct previous release once. It first checks that release's `devices.toml` for its own profile; a previous release without it, such as a Flip-only 1.0.x on a Brick, would also downgrade the other device, so bootstrap powers off instead. An abnormal launcher exit before the default 60-second stability threshold counts as an early launch failure. If neither release launches, bootstrap logs the failure, syncs the card, and requests BusyBox poweroff. A failed orderly request triggers `busybox poweroff -f`. If a shutdown request returns control, bootstrap waits without relaunching Argon.

ROMs, BIOS, saves, save states, settings, and logs stay at `/Roms`, `/Bios`, `/Saves`, `/.data`, and `/.logs`. The updater never owns these paths.

Cheats live beside the ROMs and save states and are likewise never touched by the updater:

- `Roms/<System>/Cheats/<stem>.cht`: libretro cheat file for the ROM `<stem>`.
- `<slot-dir>/cheats.enabled`: the cheats switched on for the game; absent means all off.
- `<slot-dir>/*.cheats`: sidecar beside each save state (and `restore`) listing the cheats on when it was saved.

## Supervisor statuses

- Launcher exit `0` ends the supervisor successfully.
- Launcher exit `75` indicates another launcher instance and ends with `75`.
- After a stable launch, abnormal exits retain bounded backoff and safe mode. Five rapid failures create `/.config/argon-disable-autostart` on the Mini Flip and `/.config/argon-disable-autostart-aarch64-gnu-glibc217` on the Brick, so one device's safe mode leaves the other autostarting.
- `TERM`, `INT`, and `HUP` reach the child, with a five-second grace period before `KILL`. Completed runtime mounts are cleaned up on exit.
- An existing disable-autostart marker skips ordinary runtime mounting and launch.

The native helper returns `0` for an update, rollback, rejected archive, or no work. Unrecoverable errors return `1`. It accepts `--rollback` to request and complete a rollback directly.

## Verification

```sh
./dev zig build test
./dev zig build runtime-image-tests
./dev zig build updater-integration-tests
./dev sh bootstrap/updater_test.sh
./dev env ARGON_TEST_SUPERVISOR="$PWD/bootstrap/argon-supervisor" sh bootstrap/updater_test.sh
./dev sh bootstrap/brick_hook_test.sh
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
./dev zig build loop-probe-dist
```

Copy the contents of `dist/loop-probe/.tmp_update/` to the card's `/.tmp_update/`, then boot once. The overlay includes the tested module, fixture, and probe-enabled updater. It leaves the module loaded until reboot and writes `/.logs/argon-loop-probe.log`. The report suppresses repeat loads; delete it after reboot to try again. This overlay is an experimental diagnostic, not a production update mechanism.

The tested 4 KiB fixture was built with SquashFS tools 4.7.4. It contains `probe.txt` with `argon-squashfs-probe-v1` and a trailing newline. Recreate it with the current pinned SquashFS tools 4.7.5:

```sh
mkdir -p inputs/argon-probe-source
printf 'argon-squashfs-probe-v1\n' > inputs/argon-probe-source/probe.txt
./dev mksquashfs inputs/argon-probe-source bootstrap/argon-filesystem-probe.sqfs \
  -noappend -comp gzip -all-root -mkfs-time 0 -all-time 0 -no-xattrs -no-progress
```

## Device porting: display

`src/devices/display/` owns the framebuffer, reached through `device.openDisplay()`. Launcher, runner and updater draw upright logical frames; the display applies `config.panel_orientation` (`.upright`, `.rotated_180`, `.rotated_90` or `.rotated_270`) when it writes a page.

- A device sets `panel_orientation` to the panel's scan relative to the upright screen. Quarter turns report a physical fb of `screen_height` by `screen_width`.
- `displayRotator()` returns a hardware rotator (the Flip MMA/GFX path, the XU RGA) or null. A rotator that declines a copy falls back to the CPU pass in the display.
- Device GPU presenters may pan the fb they composite into. Launcher, runner and updater present through the display; the remaining direct fb sites carry a `display-owner-exception` marker and are tracked debt.
- `tools/ci/display_owner_check.sh` fails the build when code outside the display, `fb.zig` and the GPU presenters names `fb_device`, opens `/dev/fb*`, sets up or pans fb pages, or issues the raw fb ioctls. A line outside the allowlisted presenter files passes only with a `// display-owner-exception: <reason>` comment on it or the line above.

## Developer recording

Developer mode records the screen as numbered raw frames. It is enabled by an empty `dev_mode` file in the card's `.data` directory (`/mnt/SDCARD/.data/dev_mode` on the device). The marker is read once per process, so it takes effect on the next launcher or runner start.

Menu+L1 starts a take and stops the running one, in the launcher and in a game. A take follows the screen across launcher, core, and in-game menu. Recording makes the device run slowly because every presented frame is written to the card. Fast-forward and frameskip are off while a take runs, and idle sleep is held off.

Each take is written to `/mnt/SDCARD/.data/recordings/take-NNNN/` as `frame-NNNNNN.raw` (RGB565, little-endian) plus `take.json`, which lists the segments with start frame, frame rate, and orientation. A take does not resume after a reboot.

Copy the take folder from the card into `inputs/`, then convert it there:

```sh
./dev sh tools/record/make_webp.sh inputs/<take-dir> inputs/<out.webp> [--fps 60] [--scale 1] [--quality 95] [--trim-start N] [--trim-end N] [--drop-black]
```

Output is full size at quality 95, about 4 MB per second; `--scale 0.5 --quality 80` gives about a fifth of that. `--trim-start` and `--trim-end` cut that many frames from either end. `--drop-black` removes only frames whose every byte is zero, which shortens playback time.
