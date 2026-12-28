# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Argon is a Zig (0.16.0) libretro frontend for three handhelds, all built against glibc 2.17:

| Device | `-Ddevice` | CPU |
| --- | --- | --- |
| Miyoo Mini Flip | `flip` (default) | ARMv7 NEON, Cortex-A7 |
| TrimUI Brick | `brick` | AArch64, Cortex-A53 |
| Magicx XU Mini M | `xu_mini_m` | AArch64, Cortex-A35 |

It cannot run on the host: development happens through host tests with simulated devices, then cross-compiled builds packaged for an SD card. A release bundle carries all three devices, whichever one `-Ddevice` selects.

## Commands

```sh
zig build -Doptimize=ReleaseFast           # launcher + updater for one device (-Ddevice=flip|brick|xu_mini_m)
zig build test                             # all host-side tests
zig build run-<suite>_tests                # one suite, e.g. run-renderer_tests, run-scheduler_tests
zig build -l                               # list every step (many targeted test steps exist)
sh tools/ci/check.sh                       # what CI runs (also bootstrap shell tests)
zig build package -Doptimize=ReleaseFast -Dversion=X.Y.Z   # release bundle in dist/ (runs make -C vendor/argon dist for cores)
```

Bump `-Dversion` on every package.

## Layout

- `build.zig` is a thin coordinator; real logic is in `build/`: `modules.zig` (production module graph), `tests.zig` (host test graph), `package.zig`, `boot.zig`, `devices.zig` (each device's compile profile and private modules).
- `src/launcher` is the frontend UI; `src/runner` hosts a libretro core (video, audio, savestates, in-game menu); `src/ui` is shared drawing/OSD; `src/shared` holds cross-process utilities; `src/updater` and `src/boot` are startup and update helpers.
- `src/devices/` abstracts hardware. `device.zig` selects one device folder (`flip/`, `brick/`, `xu_mini_m/`) and checks it against `contract.zig`; `common/`, `framebuffer/`, `linux_input/`, `alsa/` and `display/` are shared and never name a device. Code imports a `device` module, which is `test_device.zig`/`test_backend.zig`/`test_fb.zig` in tests.
- Tests are `*_test.zig` beside their subject. They are **not** discovered automatically: each test file is wired into `build/tests.zig` with explicit simulated module imports. Register new test files there; a device's own tests go in its root, `src/devices/<id>_tests.zig`.
- `bootstrap/` is the on-card shell supervisor, stock blocker and prebuilt kernel modules (tested by `bootstrap/*_test.*`).
- `vendor/argon` is the public `argon` submodule (cores, system packages, themes). `vendor/libretro-common` and `vendor/stb` are third-party.

## Rules

- argon-core is closed source; `vendor/argon` is public. After a change in `vendor/argon`, push it first, then commit the new pointer here. `zig build dist` refuses an unpushed or dirty `vendor/argon` (`-Dallow-unpushed-argon` for local testing only).
- Optimisations in the N64 soft renderer must be general; never add fast paths tuned to individual games.

## Further docs

Read these when the task touches the area:

- `docs/argon-bootstrap.md`: supervisor, card layout, packaging outputs, GitHub Actions.
- `docs/early-boot.md`: kernel-module boot chain, deployment, update publication.
- `docs/cores.md` and `vendor/argon/docs/cores.md`: core forks and bumping them.
- `docs/adding-a-device.md`: device folders, the contract, shared parts and registration.
- `docs/overlay-sets.md`: overlay filenames, locations and SD card overrides.
