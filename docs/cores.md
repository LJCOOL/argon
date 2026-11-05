# Cores

The libretro cores, their forks and their build live in the public `argon`
repository, checked out at `vendor/argon`. See `vendor/argon/docs/cores.md`
for how the forks are maintained and bumped.

`zig build dist` and `zig build package` build cores by running
`make -C vendor/argon dist`; `make -C vendor/argon cores` builds them alone.
DSperate's ThinLTO and PGO settings are the `DS_*` make variables in argon.

After bumping a core in `argon`, push it, then commit the new `vendor/argon`
pointer here. `zig build dist` refuses a `vendor/argon` commit that has
uncommitted changes or is not pushed (`-Dallow-unpushed-argon` skips the
pushed check for local testing).
