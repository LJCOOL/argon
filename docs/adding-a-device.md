# Adding a device

A device is one folder under `src/devices/` plus a few registration lines. Its folder holds only what differs about the hardware.

## Steps

1. Create `src/devices/<id>/` with:
   - `identity.zig`: id, release profile, display name and storage tag. No imports.
   - `device.zig`: every member listed in `contract.hardware`.
   - `outputs.zig`: the launcher presenter, runner frame presenter, audio sink and artwork memory.
   - `backend.zig`: `brightness`, `volume`, `audio` (mute routing) and `lights`. See `xu_mini_m/backend.zig` for the members.
   - `device_test.zig` and tests for any new hardware code.
2. Register it:
   - one line in the switch in `src/devices/device.zig`
   - in `build/devices.zig`: the `Device` enum, the identity list, a compile profile with its `start_script`, and private modules in `wire`
   - its name in the device loop in `tools/ci/check.sh` and the expected list in `tools/ci/helpers_test.sh`
3. Create the test root `src/devices/<id>_tests.zig` and register it, and `<id>/backend_test.zig`, in `build/tests.zig`.
4. Add the profile name to the copies that cannot import Zig. `zig build run-device_registry_tests` names each one missed, but checks a start script only when the profile sets `start_script`:
   - `bootstrap/devices.toml`, `bootstrap/argon-supervisor` and the device's start script
   - `tools/release_layout.zig`
   - `tools/ci/verify_bundle.py` and `tools/ci/dist_layout_test.sh`
5. Add the profile to the cores in `vendor/argon`, which no test here checks. Push `vendor/argon` first, then commit its new pointer:
   - `cores/common.mk`: `PROFILES_ALL` and the `CORE_TARGET_`, `SIMD_CFLAGS_` and `CPU_CFLAG_` values, equal to those in `build/devices.zig`
   - `cores/Makefile`: `<core>_ARGS_<profile>` for each core that needs its own
6. Write the boot hook, and add any extra files it ships to `build/package.zig` and `tools/release_layout.zig`.

A missing member stops the build with its name. `src/devices/contract.zig` lists the members of `device.zig` and `outputs.zig`. It does not cover `backend.zig`, which the compiler checks where `src/shared/vol_brt.zig`, `src/shared/lights.zig` and `src/runner/audio/audio_ctl.zig` use it.

## Shared parts

| Part | Use |
|---|---|
| `framebuffer/launcher_presenter.zig`, `framebuffer/frame_presenter.zig` | CPU presenters for any framebuffer, given a `Screen` such as `xu_mini_m/screen.zig` |
| `framebuffer/heap_memory.zig` | Artwork memory for those presenters |
| `alsa/sink.zig`, `alsa/ctl.zig` | ALSA playback and mixer controls |
| `linux_input/input_merger.zig` | Several input devices merged into one, from an `input_layout.zig` |
| `linux_input/jack.zig`, `linux_input/stick_reader.zig` | Headphone switch and analog sticks |
| `common/level_store.zig` | Live and saved volume and brightness |
| `common/no_*.zig` | Stand-ins for hardware the device lacks |

Shared parts never ask which device they run on. They take what differs as a parameter.

## Headphones

Set `capabilities.headphone_jack` only after the jack state is seen to change on the device; a jack switch in the kernel is not proof. When it is false, the power daemon publishes headphones out once, which routes audio to the speaker path, and one volume serves both outputs. The XU Mini M works this way.

## Module paths

Zig allows a file in one module per binary, and a relative import cannot leave its module root's folder. So:

- `backend.zig` is its own module and uses only named imports: `device`, `level_store`, `alsa_ctl`, `no_lights`.
- Test roots sit beside the device folders, not inside them.
- `presenter_types` is a named module, because presenters in several modules use it.

## Saved settings

`storage_tag` names the device's saved volume, brightness and UI scale. Changing it on a released device resets them. Only the Flip has none.
