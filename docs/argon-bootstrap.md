# Argon bootstrap supervisor

`bootstrap/updater` is the stable Mini Flip entrypoint at `/.tmp_update/updater` on the SD card. It selects the active release from `/.updates/active-version`, starts the launcher at `/.argon/releases/<version>/profiles/armv7-neon-gnueabihf-glibc217/argon`, and writes diagnostics to `/.logs/argon-supervisor.log`. The entrypoint is seeded on a fresh card and is not replaced by later updates.

## Fresh card

Build the ARM launcher and cores, then assemble the distribution:

```sh
zig build
zig build cores
zig build dist
zig build package -Dversion=1.2.3
```

Put `dist/argon.zip` at `/argon.zip` on the card. Copy `dist/.tmp_update/updater` to `/.tmp_update/updater` and `dist/.tmp_update/bootstrap/armv7-neon-gnueabihf-glibc217/argon-update` to the matching card path. Preserve executable modes. The archive contains the launcher, updater, common system metadata, themes, and deduplicated profile cores.

## Update and recovery

For later updates, replace `/argon.zip` and reboot. The shell runs the active profile's native updater. That updater verifies the complete archive, stages `common/` and `profiles/` under `/.argon/releases/<version>/`, and atomically selects the new version. The launcher receives `ARGON_COMMON_ROOT`, `ARGON_PROFILE_ROOT`, and `ARGON_RELEASE_VERSION` and writes that version to `/.updates/boot-ok` after initialization. The next helper run commits it.

If another `argon.zip` arrives while a release is waiting for its boot check, the helper completes that boot check first. It retains an archive for a different version and applies it in the same run. A failed pending release is rolled back before the replacement archive is validated.

One prior complete release is retained. If a pending launcher exits or fails to acknowledge within the boot timeout, the shell runs the prior profile's helper to roll back and then starts the prior launcher. The default boot timeout is 30 seconds; `ARGON_BOOT_TIMEOUT_SECONDS` can override it. An update from one device can be installed before another device has ever booted; this Flip-only phase packages only the Flip profile.

ROMs, BIOS, saves, save states, settings, and logs stay at `/Roms`, `/Bios`, `/Saves`, `/.data`, and `/.logs`. The updater never owns these paths.

## Supervisor statuses

- Launcher exit `0` ends the supervisor successfully.
- Launcher exit `75` indicates another launcher instance and ends with `75`.
- Other exits use bounded backoff (`1, 2, 4, 8, 16, 30` seconds by default).
- Five rapid failures create `/.config/argon-disable-autostart`.
- `TERM`, `INT`, and `HUP` are forwarded to the child, with a five-second grace period before `KILL`.

The native helper returns `2` when a release is pending and `0` for commit, rollback, rejection, or no update. An unrecoverable helper failure returns `1` and is recorded in the supervisor log.
