# Patched cores

Cores that need local changes build from forks. Each fork's `argon` branch is
upstream plus our patches as ordinary commits, and the submodule pins that branch.
Builds apply nothing, so submodules stay clean.

| Submodule | Fork | Upstream |
|---|---|---|
| `cores/gambatte` | `LJCOOL/gambatte-libretro` | `libretro/gambatte-libretro` (`master`) |
| `cores/fceumm` | `LJCOOL/libretro-fceumm` | `libretro/libretro-fceumm` (`master`) |
| `cores/pcsx_rearmed` | `LJCOOL/pcsx_rearmed` | `notaz/pcsx_rearmed` (`master`) |
| `cores/beetle_supafaust` | `LJCOOL/supafaust` | `libretro/supafaust` (`master`) |

Unpatched cores track upstream directly.

## Building

`./dev zig build dist` and `./dev zig build package` build every core for every device by
running `make dist` into `zig-out/argon`. `./dev make cores` builds the cores alone.
A core is cleaned first when its sources were last built for another profile or by another
container image; `cores/.stamps/` records that.
DSperate's ThinLTO and PGO settings are the `DS_*` make variables.

Packaging refuses cores built from uncommitted sources.
`-Dallow-dirty-cores` lifts that for local testing, and the bundle's
`licenses/SOURCE.txt` then says `with uncommitted changes`.

## One-time setup per submodule

```sh
cd cores/fceumm
git remote add upstream https://github.com/libretro/libretro-fceumm.git
git config rerere.enabled true   # remember conflict resolutions across bumps
git switch argon
```

## Bumping a core

```sh
cd cores/fceumm
git fetch upstream
git rebase upstream/master        # resolve conflicts like any rebase
git push --force-with-lease origin argon
cd ../..
./dev make cores
git add cores/fceumm
git commit -m "chore(fceumm): update core"
```

## Adding or changing a patch

Commit on `argon` inside the submodule, push, then commit the new submodule
pointer in this repo. Use `git commit --fixup` plus `git rebase -i --autosquash`
to amend an existing patch commit.

## Per-device patches

All device profiles share `argon` today. When a device needs changes that conflict with
another device's:

1. In the fork, branch `argon-<device>` from `argon` and commit the device changes.
2. Add a submodule pinned to it:
   `git submodule add -b argon-<device> https://github.com/LJCOOL/<fork>.git cores/<core>-<device>`
3. In `cores/Makefile`, make that core's `_DIR` depend on `PROFILE`.

Bump order then becomes: rebase `argon` onto upstream, then rebase each
`argon-<device>` onto `argon`, and commit every affected submodule pointer.
