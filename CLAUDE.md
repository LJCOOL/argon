# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Argon is a Zig (0.16.0) libretro frontend for the Miyoo Mini Flip (ARMv7 NEON, glibc 2.17). It cannot run on the host: development happens through host tests with simulated devices, then cross-compiled builds packaged for an SD card.

## Commands

```sh
zig build                                  # ARM launcher + updater (-Ddevice=flip default)
zig build cores -Doptimize=ReleaseFast     # cross-compile libretro cores from vendor/argon
zig build test                             # all host-side tests
zig build run-<suite>_tests                # one suite, e.g. run-renderer_tests, run-scheduler_tests
zig build -l                               # list every step (many targeted test steps exist)
sh tools/ci/check.sh                       # what CI runs (also bootstrap shell tests)
zig build package -Doptimize=ReleaseFast -Dversion=X.Y.Z   # release bundle in dist/
```

Bump `-Dversion` on every package. Local CI runs use `act` (see `.actrc`).

## Layout

- `build.zig` is a thin coordinator; real logic is in `build/`: `modules.zig` (production module graph), `tests.zig` (host test graph), `cores.zig`, `package.zig`, `boot.zig`, `device_profiles.zig`.
- `src/launcher` is the frontend UI; `src/runner` hosts a libretro core (video, audio, savestates, in-game menu); `src/ui` is shared drawing/OSD; `src/shared` holds cross-process utilities; `src/updater` and `src/boot` are startup and update helpers.
- `src/devices/` abstracts hardware. Code imports a `device` module that is `flip` on target and `test_device.zig`/`test_backend.zig`/`test_fb.zig` in tests. `TEMPLATE.zig` is the starting point for a new device.
- Tests are `*_test.zig` beside their subject. They are **not** discovered automatically: each test file is wired into `build/tests.zig` with explicit simulated module imports. Register new test files there.
- `bootstrap/` is the on-card shell supervisor, stock blocker and prebuilt kernel modules (tested by `bootstrap/*_test.*`).
- `vendor/argon` is the public `argon` submodule (cores, system packages, themes). `vendor/libretro-common` and `vendor/stb` are third-party.

## Rules

- argon-core is closed source; `vendor/argon` is public. After a change in `vendor/argon`, push it first, then commit the new pointer here. `zig build dist` refuses an unpushed or dirty `vendor/argon` (`-Dallow-unpushed-argon` for local testing only).
- Optimisations in the N64 soft renderer must be general; never add fast paths tuned to individual games.

## Further docs

Read these when the task touches the area:

- `docs/argon-bootstrap.md`: supervisor, card layout, packaging outputs, GitHub Actions and `act`.
- `docs/early-boot.md`: kernel-module boot chain, deployment, update publication.
- `docs/cores.md` and `vendor/argon/docs/cores.md`: core forks and bumping them.
- `docs/overlay-sets.md`: per-resolution bezel overlays in `system.toml`.
