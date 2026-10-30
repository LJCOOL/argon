# Patched cores

Cores that need local changes build from forks. Each fork's `argon` branch is
upstream plus our patches as ordinary commits, and the submodule pins that branch.
Builds apply nothing, so submodules stay clean.

| Submodule | Fork | Upstream |
|---|---|---|
| `vendor/cores/fceumm` | `LJCOOL/libretro-fceumm` | `libretro/libretro-fceumm` (`master`) |
| `vendor/cores/beetle_supafaust` | `LJCOOL/supafaust` | `libretro/supafaust` (`master`) |
| `vendor/cores/dsperate` | `LJCOOL/DSperate` | `beebono/DSperate` (`main`) |
| `vendor/cores/parallel_n64` | `LJCOOL/parallel-n64` | `libretro/parallel-n64` (`master`) |

Unpatched cores track upstream directly.

## Migrating an existing checkout

Checkouts from before the forks may hold patches as uncommitted edits. Discard them, then re-sync:

```sh
for c in fceumm beetle_supafaust dsperate; do
  git -C vendor/cores/$c checkout -- . && git -C vendor/cores/$c clean -fd
done
git submodule sync && git submodule update --init vendor/cores/fceumm vendor/cores/beetle_supafaust vendor/cores/dsperate
```

## One-time setup per submodule

```sh
cd vendor/cores/dsperate
git remote add upstream https://github.com/beebono/DSperate.git
git config rerere.enabled true   # remember conflict resolutions across bumps
git switch argon
```

## Bumping a core

```sh
cd vendor/cores/dsperate
git fetch upstream
git rebase upstream/main          # resolve conflicts like any rebase
git push --force-with-lease origin argon
cd ../../..
zig build test && zig build cores -Doptimize=ReleaseFast
git add vendor/cores/dsperate
git commit -m "chore(dsperate): update core"
```

## Adding or changing a patch

Commit on `argon` inside the submodule, push, then commit the new submodule
pointer in this repo. Use `git commit --fixup` plus `git rebase -i --autosquash`
to amend an existing patch commit.

## Per-device patches

All devices share `argon` today. When a device needs changes that conflict with
another device's:

1. In the fork, branch `argon-<device>` from `argon` and commit the device changes.
2. Add a submodule pinned to it:
   `git submodule add -b argon-<device> https://github.com/LJCOOL/<fork>.git vendor/cores/<core>-<device>`
3. In `build/cores.zig`, make `coreDir` return the new dir for that device.

Bump order then becomes: rebase `argon` onto upstream, then rebase each
`argon-<device>` onto `argon`, and commit every affected submodule pointer.
