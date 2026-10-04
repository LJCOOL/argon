# Argon bootstrap supervisor

`bootstrap/updater` is the Mini Flip entrypoint at `/.tmp_update/updater` on the SD card. It selects the active release from `/.updates/active-version`, starts the launcher at `/.argon/releases/<version>/profiles/armv7-neon-gnueabihf-glibc217/argon`, and writes diagnostics to `/.logs/argon-supervisor.log`. Every successful update replaces this entrypoint and the card-root bootstrap helper from the verified archive.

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

For later updates, replace `/argon.zip` and reboot. The shell runs the active profile's native updater. That updater verifies the complete archive, stages every payload including `.tmp_update/` under `/.argon/releases/<version>/`, publishes the card-root `.tmp_update` files, and selects the new version. The launcher receives `ARGON_COMMON_ROOT`, `ARGON_PROFILE_ROOT`, and `ARGON_RELEASE_VERSION`.

The update journal completes an interrupted publication on the next run. If a different `argon.zip` is present, the helper then processes it in the same run.

One prior complete release is retained for a future manual restore mechanism. There is no after-boot health check or automatic rollback. This phase packages only the Flip profile.

ROMs, BIOS, saves, save states, settings, and logs stay at `/Roms`, `/Bios`, `/Saves`, `/.data`, and `/.logs`. The updater never owns these paths.

## Supervisor statuses

- Launcher exit `0` ends the supervisor successfully.
- Launcher exit `75` indicates another launcher instance and ends with `75`.
- Other exits use bounded backoff (`1, 2, 4, 8, 16, 30` seconds by default).
- Five rapid failures create `/.config/argon-disable-autostart`.
- `TERM`, `INT`, and `HUP` are forwarded to the child, with a five-second grace period before `KILL`.

The native helper returns `0` for a successful update, rejected archive, or no update. An unrecoverable helper failure returns `1` and is recorded in the supervisor log.
