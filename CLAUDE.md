# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Argon is a Zig (0.16.0) libretro frontend for three handhelds, all built against glibc 2.17:

| Device | `-Ddevice` | CPU |
| --- | --- | --- |
| Miyoo Mini Flip | `flip` (default) | ARMv7 NEON, Cortex-A7 |
| TrimUI Brick | `brick` | AArch64, Cortex-A53 |
| Magicx XU Mini M | `xu_mini_m` | AArch64, Cortex-A35 |

It runs only on the devices: development happens through host tests with simulated devices, then cross-compiled builds packaged for an SD card. "Host" means the Linux container that `./dev` runs, never the Mac. A release bundle carries all three devices, whichever one `-Ddevice` selects.

## Commands

```sh
./dev zig build -Doptimize=ReleaseFast     # launcher + updater for one device (-Ddevice=flip|brick|xu_mini_m)
./dev zig build test                       # all host-side tests
./dev zig build run-<suite>_tests          # one suite, e.g. run-renderer_tests, run-scheduler_tests
./dev zig build -l                         # list every step (many targeted test steps exist)
./dev sh tools/ci/check.sh                 # what CI runs (also bootstrap shell tests)
./dev sh tools/ci/package.sh vX.Y.Z        # release bundle in dist/ for every device (also builds the cores)
```

`./dev <command>` runs the command in the Linux container defined by `tools/dev/`, which CI also uses. Builds and tests never run directly on the Mac; git and `make init` do, because git data is read-only in the container. The container sees only this checkout: copy outside files into `inputs/` (ignored by git), and set variables with `./dev env NAME=value <command>`.

Bump the version on every package.

## Layout

- `build.zig` is a thin coordinator; real logic is in `build/`: `modules.zig` (production module graph), `tests.zig` (host test graph), `package.zig`, `boot.zig`, `devices.zig` (each device's compile profile and private modules).
- `src/launcher` is the frontend UI; `src/runner` hosts a libretro core (video, audio, savestates, in-game menu); `src/ui` is shared drawing/OSD; `src/shared` holds cross-process utilities; `src/updater` and `src/boot` are startup and update helpers.
- `src/devices/` abstracts hardware. `device.zig` selects one device folder (`flip/`, `brick/`, `xu_mini_m/`) and checks it against `contract.zig`; `common/`, `framebuffer/`, `linux_input/`, `alsa/` and `display/` are shared and never name a device. Code imports a `device` module, which is `test_device.zig`/`test_backend.zig`/`test_fb.zig` in tests.
- Tests are `*_test.zig` beside their subject. They are **not** discovered automatically: each test file is wired into `build/tests.zig` with explicit simulated module imports. Register new test files there; a device's own tests go in its root, `src/devices/<id>_tests.zig`.
- `bootstrap/` is the on-card shell supervisor, stock blocker and prebuilt kernel modules (tested by `bootstrap/*_test.*`).
- `cores/` holds the libretro core submodules, their build (`Makefile`) and device profiles (`common.mk`). `systems/<TAG>.system/` is one system package each: `system.toml`, a Makefile naming its core, and overlays. `themes.toml` lists the built-in themes. `./dev make` builds the systems alone.
- `tests/` are shell tests for the systems and core builds; run them with `./dev sh tests/<name>.sh`.
- `vendor/libretro-common` and `vendor/stb` are third-party.

## Rules

- After changing a core fork, push the fork first, then commit its new submodule pointer here. Packaging refuses cores with uncommitted changes (`-Dallow-dirty-cores` for local testing only).
- Pushing a `v*` tag publishes a release.
- Argon is GPLv3 with a libretro core exception (`LICENSE-EXCEPTION.md`). Third-party code needs a compatible licence, and its text in `tools/stage_licenses.sh`.
- Optimisations in the N64 soft renderer must be general; never add fast paths tuned to individual games.

## Further docs

Read these when the task touches the area:

- `docs/argon-bootstrap.md`: supervisor, card layout, packaging outputs, GitHub Actions.
- `docs/early-boot.md`: kernel-module boot chain, deployment, update publication.
- `docs/cores.md`: core forks and bumping them.
- `docs/adding-a-device.md`: device folders, the contract, shared parts and registration.
- `docs/overlay-sets.md`: overlay filenames, locations and SD card overrides.
