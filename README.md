<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/logo/argon-logo-white.svg">
    <img src="docs/logo/argon-logo-black.svg" alt="Argon" height="96">
  </picture>
</p>

# Argon

Argon is a frontend for handheld retro gaming devices.

![Argon](docs/videos/hero.webp)

This repository holds the launcher, the core runner, the updater and boot
files, the system packages with their libretro cores, and the theme list.

Argon takes its name from the noble gas. Its full outer electron shell leaves it
with almost nothing to react with, so it stays stable by nature. Stability is the aim here too. The Argon themes take their colours from argon's emission spectrum. Excited argon glows violet-blue and red.

## Features

- Eight systems: GB/GBC, GBA, NES, SNES, Mega Drive, Master System, Game Gear
  and PS1.
- Written from scratch in Zig.
- Intentionally simple and fast.
- One installation supports multiple devices. Pause a game one device and continue on another.
- Three different game view styles with cover art support: game list, game list with covers and horizontal cover flow.
- Flat library view for when there are 10 or less roms on the SD card.
- Seamless transition between launcher and game.
- Colour theme and font selection preferences.
- Saves games on exit and shutdown and resumes them seamlessly.
- Shutdown on lid close on supported devices.
- Deep sleep on supported devices.
- Auto shutdown after two minutes of inactivity.
- Fast boot.
- In-game save state list with previews and a special "restore" state that protects against accidental state loads and game resets.
- Rewind states: the last three automatic states, one for every 30 seconds of play, in the same list.
- Supports `.cht` cheat files.
- Alternate PlayStation button layout and glyph support.
- Built in LCD effect for supported systems.
- Overlay support, with overrides on the SD card.
- Runs from a read-only image. Updates are atomic and roll back on failure.
- Add or override systems by dropping a folder into `Systems/` on the card.

## Screenshots

![Game views](docs/videos/views.webp)
![Systems](docs/videos/systems.webp)
![Save states](docs/videos/states.webp)
![In game](docs/videos/in-game.webp)
![Themes and fonts](docs/videos/ui.webp)

## Supported devices

- Miyoo Mini Flip
- TrimUI Brick
- Magicx XU Mini M (needs an [extra install step](#magicx-xu-mini-m))

## Installation

1. Download `argon-seed.zip` and `argon.zip` from the latest
   [release](../../releases/latest).
2. Extract `argon-seed.zip` into the root of a FAT32 SD card.
3. Copy `argon.zip` to the root of the card without extracting it.
4. Copy games into `Roms/<TAG>/`, for example `Roms/GBA/`. The seed creates a
   folder for every system.
5. Copy BIOS files into `Bios/`. PS1 requires one.
6. Insert the card and power on the device. The first boot installs
   `argon.zip`. On the Magicx XU Mini M, follow the steps below instead.

> [!NOTE]
> Updating does not need `argon-seed.zip`. Copy the new `argon.zip` to the
> root of the card.

### Magicx XU Mini M

The XU Mini M starts its stock firmware from the card in TF1, so Argon needs a
small boot hook there. Install it once per device, from the stock firmware:

1. Prepare the Argon card with steps 1 to 5 above. Use a separate card and
   leave the stock card in TF1.
2. Insert the Argon card into TF2 and power on. The stock firmware starts.
3. In the stock system settings, enable Rom management for TF2. This makes
   `Install Argon` on the Argon card appear in Ports.
4. Open Ports and run `Install Argon`. It adds `post-sysroot.sh` to the stock
   card and reboots.
5. Argon starts and installs `argon.zip`.

From then on the device starts Argon whenever the Argon card is in TF2, and the
stock firmware when it is not. Repeat steps 2 to 5 if you reflash or
replace the stock card. To remove the hook, delete `post-sysroot.sh` from the stock card's
boot partition.

If the install fails, see `.logs/argon-xu-install.log` on the Argon card.

## Building

Argon builds, tests and packages on Linux only, inside a container that `./dev` manages. CI uses the
same one. You edit files and use git on your own machine.

Requirements:

- An arm64 machine, such as an Apple silicon Mac; x86 is not supported
- git and GNU make
- Docker: [OrbStack](https://orbstack.dev/) or Docker Desktop on a Mac, Docker Engine on Linux, or
  Docker inside WSL2 on Windows

```sh
git clone https://github.com/LJCOOL/argon.git
cd argon
make init                                              # check out the core sources
./dev zig build test                                   # host tests
./dev zig build -Doptimize=ReleaseFast -Ddevice=<id>   # launcher and updater for one device
./dev sh tools/ci/package.sh vX.Y.Z                    # installer files for every device, in dist/
```

Device ids are `flip` (default), `brick` and `xu_mini_m`. The first package
build compiles every core for every device and takes several minutes.

`./dev <command>` runs any command in a fresh container, with the checkout at its usual path:

- The first run builds the image, which takes a few minutes. It is rebuilt only when `tools/dev` changes.
- `./dev` alone opens a shell.
- `./dev clean` deletes the Zig caches of every checkout. They are Docker volumes of about 2 GB for
  each checkout, and the next build recreates them.
- The container sees only the checkout. Copy files it needs from elsewhere into `inputs/`, which git ignores.
- Set variables with `./dev env NAME=value <command>`.
- On Linux and in WSL2, your user must be allowed to use Docker, usually by being in the `docker`
  group. Running `./dev` with `sudo` is refused, because it would leave files owned by root.
- Only git and `make init` run outside it. On a Mac, `zig build` and `make` stop and point to `./dev`.

### Windows

Use WSL2, with Docker available inside it. Clone into the WSL2 filesystem (such as `~/argon`), not onto
the Windows drive, and run git and `./dev` from the WSL2 shell. Nobody has tested this yet.

### Linux without the container

Install Zig 0.16.0, GNU make, Python 3 with Pillow, [SquashFS tools](https://github.com/plougher/squashfs-tools)
4.7.5 and ffmpeg, then run the same commands without `./dev`. `tools/dev/Dockerfile` has the exact
versions and packages.

### Systems and cores only

```sh
./dev make             # build every system into out/Systems
./dev make GBA         # build one system
./dev make dist        # out/Systems and out/Roms, ready to copy to the SD card
```

Options:

- `PROFILES=<names>` builds for some device profiles only (default: all).
- `OUT=<dir>` writes somewhere other than `out/`. It must be inside the checkout.
- `./dev make cores` builds only the cores, into `out/cores/<profile>/`.

Each `systems/<TAG>.system/Makefile` names its core and includes `system.mk`, so adding a
system takes only a `system.toml` and a two-line Makefile. The core
builds and their compiler flags live in `cores/Makefile`; device profiles live
in `cores/common.mk`.

## Themes

`themes.toml` lists the colour themes offered in Argon's settings:

```toml
[[theme]]
name = "Argon Dark"
background = "#12101A"
foreground = "#C5A8FF"
accent = "#E14B58"
```

A `themes.toml` in the root of the SD card adds themes in the same format. A
theme with the same name as a built-in one replaces it.

## Overlays

Each system has at most one overlay per screen-size mode, found by filename:

```
<width>x<height>.fit.png          # Fit
<width>x<height>.integer.png      # Integer
<width>x<height>.overscale.png    # Overscale
```

Width and height are the device's rendering size (Miyoo Mini Flip: `752x560`, TrimUI Brick: `1024x768`,
Magicx XU Mini M: `640x480`) and must match exactly.

Argon's built-in overlays contain no logos or other copyrighted artwork.

Argon looks in two places, per file:

1. `Overlays/<TAG>/` in the root of the SD card. The tag matches
   case-insensitively.
2. `systems/<TAG>.system/overlays/` in the system package.

The in-game Overlay setting turns them on or off.

## Cover art

Argon shows a PNG named after the ROM, from an `Imgs` folder beside it:

```
Roms/GBA/Game.gba
Roms/GBA/Imgs/Game.png
```

A PNG beside the ROM itself also works. For a multi-disc game kept in its own
folder with an `.m3u` playlist, the cover is named after the folder:

```
Roms/PS/Game/Game.m3u
Roms/PS/Imgs/Game.png
```

## Cheats

Argon reads standard libretro `.cht` files from a `Cheats` folder beside the
ROM, named after the ROM:

```
Roms/GBA/Game.gba
Roms/GBA/Cheats/Game.cht
```

In game, hold MENU and press B to open Cheats. A toggles the selected cheat,
X shows only the cheats that are on, and Y resets the game. Enabled cheats are
remembered per game, and each save state keeps the cheats that were on when it
was saved.

## Libretro extensions

Argon loads standard libretro cores. Its one extension is documented in
[docs/libretro-extensions.md](docs/libretro-extensions.md).

## Contributing

Bug reports are welcome as [GitHub issues](https://github.com/LJCOOL/argon/issues).
Pull requests are welcome. Contributions are accepted under this repository's
license.

## AI disclosure

Argon has been developed with the assistance of AI tools.

## Credits

- The authors of the libretro cores listed under [Licenses](#licenses).
- [libretro](https://www.libretro.com/) for the core API and libretro-common.
- [z2d](https://github.com/vancluever/z2d) for 2D drawing.
- [stb](https://github.com/nothings/stb) for image loading.
- [Exo 2](https://fonts.google.com/specimen/Exo+2), [Iosevka](https://github.com/be5invis/Iosevka)
  and [Roboto](https://fonts.google.com/specimen/Roboto) fonts.
- [Zig](https://ziglang.org/).

Thanks also to the [spruceOS](https://github.com/spruceUI/spruceOS) team,
[goweiwen](https://github.com/goweiwen), creator of
[Allium](https://github.com/goweiwen/Allium), and
[Shaun Inman](https://github.com/shauninman), creator of
[MinUI](https://github.com/shauninman/MinUI), for inspiration and for their
examples of high-quality handheld experiences.

## Licenses

Argon's own files are under the [GNU GPL, version 3](LICENSE), with an
[exception](LICENSE-EXCEPTION.md) that allows loading libretro cores under any
license.

### Core licenses

| Core | Systems | License | Source |
|------|---------|---------|--------|
| Gambatte | GB | GPL-2.0-only | [LJCOOL/gambatte-libretro](https://github.com/LJCOOL/gambatte-libretro) |
| gpSP | GBA | GPL-2.0 | [libretro/gpsp](https://github.com/libretro/gpsp) |
| FCEUmm | NES | GPL-2.0 | [LJCOOL/libretro-fceumm](https://github.com/LJCOOL/libretro-fceumm) |
| Supafaust | SNES | GPL-2.0 | [LJCOOL/supafaust](https://github.com/LJCOOL/supafaust) |
| PicoDrive | MD, SMS, GG | PicoDrive license, **non-commercial** | [libretro/picodrive](https://github.com/libretro/picodrive) |
| PCSX ReARMed | PS1 | GPL-2.0 | [LJCOOL/pcsx_rearmed](https://github.com/LJCOOL/pcsx_rearmed) |
| libretro-common | all | MIT | [libretro/libretro-common](https://github.com/libretro/libretro-common) |

### Other licenses

| Part | License |
|------|---------|
| [z2d](https://github.com/vancluever/z2d) | MPL-2.0 |
| [stb](https://github.com/nothings/stb) | MIT or public domain |
| Exo 2, Iosevka | OFL-1.1 |
| Roboto | Apache-2.0 |
| [Kernel modules](https://github.com/LJCOOL/argon-miyoo-modules) | GPL |
| Flip clock code, adapted from the Miyoo SDL port | zlib |
