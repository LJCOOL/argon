#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/argon-clean-test.XXXXXX")
root_sentinel="$root/vendor/cores/dsperate/argon-clean-test-unrelated.$$"
cleanup() {
    rm -f "$root_sentinel"
    rm -rf "$tmp_root"
}
trap cleanup EXIT HUP INT TERM

make_fixture_repo() {
    fixture_repo=$1
    mkdir -p "$fixture_repo"
    git init -q "$fixture_repo"
    git -C "$fixture_repo" config user.name "Argon clean test"
    git -C "$fixture_repo" config user.email "argon-clean-test@example.invalid"
}

copy_head_file() {
    source_repo=$1
    source_path=$2
    fixture_repo=$3
    fixture_path=$4
    mkdir -p "$(dirname "$fixture_repo/$fixture_path")"
    git -C "$source_repo" show "HEAD:$source_path" > "$fixture_repo/$fixture_path"
}

capture_core_state() {
    core_path=$1
    state_name=$2
    git -C "$core_path" diff --binary > "$tmp_root/$state_name.diff"
    git -C "$core_path" status --porcelain --untracked-files=all > "$tmp_root/$state_name.status"
}

assert_core_state() {
    core_path=$1
    state_name=$2
    git -C "$core_path" diff --binary > "$tmp_root/$state_name.actual.diff"
    git -C "$core_path" status --porcelain --untracked-files=all > "$tmp_root/$state_name.actual.status"
    cmp "$tmp_root/$state_name.diff" "$tmp_root/$state_name.actual.diff"
    cmp "$tmp_root/$state_name.status" "$tmp_root/$state_name.actual.status"
}

source_supafaust="$root/vendor/cores/beetle_supafaust"
source_dsperate="$root/vendor/cores/dsperate"
source_fceumm="$root/vendor/cores/fceumm"
fixture_supafaust="$tmp_root/vendor/cores/beetle_supafaust"
fixture_dsperate="$tmp_root/vendor/cores/dsperate"
fixture_fceumm="$tmp_root/vendor/cores/fceumm"

mkdir -p "$tmp_root/vendor/patches/supafaust" "$tmp_root/vendor/patches/dsperate" "$tmp_root/vendor/patches/fceumm"
cp "$root/vendor/patches/supafaust/0001-drop-lto-flags.patch" "$tmp_root/vendor/patches/supafaust/"
cp "$root/vendor/patches/supafaust/0002-honor-renderer-option.patch" "$tmp_root/vendor/patches/supafaust/"
cp "$root/vendor/patches/dsperate/0001-zig-clang-compat.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/dsperate/0003-fixed-worker-defaults.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/dsperate/0004-jit-per-cpu-entries.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/dsperate/0005-session-profiler.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/dsperate/0006-raster-edge-refresh.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/dsperate/0007-raster-substage-profiler.patch" "$tmp_root/vendor/patches/dsperate/"
cp "$root/vendor/patches/fceumm/0001-zig-no-undefined.patch" "$tmp_root/vendor/patches/fceumm/"

make_fixture_repo "$fixture_supafaust"
copy_head_file "$source_supafaust" Makefile "$fixture_supafaust" Makefile
copy_head_file "$source_supafaust" libretro.cpp "$fixture_supafaust" libretro.cpp
git -C "$fixture_supafaust" add .
git -C "$fixture_supafaust" commit -qm initial

make_fixture_repo "$fixture_dsperate"
copy_head_file "$source_dsperate" src/core/crypto/aes.c "$fixture_dsperate" src/core/crypto/aes.c
copy_head_file "$source_dsperate" src/core/io/dsi_font.cpp "$fixture_dsperate" src/core/io/dsi_font.cpp
copy_head_file "$source_dsperate" CMakeLists.txt "$fixture_dsperate" CMakeLists.txt
copy_head_file "$source_dsperate" src/core/CMakeLists.txt "$fixture_dsperate" src/core/CMakeLists.txt
copy_head_file "$source_dsperate" src/core/gpu/gpu.cpp "$fixture_dsperate" src/core/gpu/gpu.cpp
copy_head_file "$source_dsperate" src/core/gpu/kernels_neon.cpp "$fixture_dsperate" src/core/gpu/kernels_neon.cpp
copy_head_file "$source_dsperate" src/core/gpu/kernels_ref.cpp "$fixture_dsperate" src/core/gpu/kernels_ref.cpp
copy_head_file "$source_dsperate" src/core/gpu/kernels.h "$fixture_dsperate" src/core/gpu/kernels.h
copy_head_file "$source_dsperate" src/core/gpu/render3d.cpp "$fixture_dsperate" src/core/gpu/render3d.cpp
copy_head_file "$source_dsperate" src/core/gpu/render3d.h "$fixture_dsperate" src/core/gpu/render3d.h
copy_head_file "$source_dsperate" src/core/cpu/jit/jit.h "$fixture_dsperate" src/core/cpu/jit/jit.h
copy_head_file "$source_dsperate" src/core/cpu/jit/runtime.cpp "$fixture_dsperate" src/core/cpu/jit/runtime.cpp
copy_head_file "$source_dsperate" tests/kernels_test.cpp "$fixture_dsperate" tests/kernels_test.cpp
copy_head_file "$source_dsperate" src/core/profile.h "$fixture_dsperate" src/core/profile.h
copy_head_file "$source_dsperate" src/core/profile.cpp "$fixture_dsperate" src/core/profile.cpp
copy_head_file "$source_dsperate" src/core/cpu/idle_loop.h "$fixture_dsperate" src/core/cpu/idle_loop.h
copy_head_file "$source_dsperate" src/core/cpu/idle_loop.cpp "$fixture_dsperate" src/core/cpu/idle_loop.cpp
git -C "$fixture_dsperate" add .
git -C "$fixture_dsperate" commit -qm initial

make_fixture_repo "$fixture_fceumm"
copy_head_file "$source_fceumm" Makefile.libretro "$fixture_fceumm" Makefile.libretro
git -C "$fixture_fceumm" add .
git -C "$fixture_fceumm" commit -qm initial
awk 'NR == 161 { sub(/-Wl,-no-undefined/, "-Wl,--no-undefined") } { print }' \
    "$fixture_fceumm/Makefile.libretro" > "$tmp_root/Makefile.libretro"
mv "$tmp_root/Makefile.libretro" "$fixture_fceumm/Makefile.libretro"
git -C "$fixture_fceumm" diff --binary > "$tmp_root/fceumm.diff"

patch --batch -N -d "$fixture_supafaust" -p1 < "$tmp_root/vendor/patches/supafaust/0001-drop-lto-flags.patch" >/dev/null
patch --batch -N -d "$fixture_supafaust" -p1 < "$tmp_root/vendor/patches/supafaust/0002-honor-renderer-option.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0001-zig-clang-compat.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0003-fixed-worker-defaults.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0004-jit-per-cpu-entries.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0005-session-profiler.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0006-raster-edge-refresh.patch" >/dev/null
patch --batch -N -d "$fixture_dsperate" -p1 < "$tmp_root/vendor/patches/dsperate/0007-raster-substage-profiler.patch" >/dev/null
patch --batch -N -d "$fixture_fceumm" -p1 < "$tmp_root/vendor/patches/fceumm/0001-zig-no-undefined.patch" >/dev/null
cp "$fixture_dsperate/src/core/gpu/render3d.cpp" "$fixture_dsperate/src/core/gpu/render3d.cpp.orig"
printf '%s\n' keep > "$fixture_dsperate/unrelated.txt"

sh "$root/tools/clean_build.sh" "$tmp_root"
sh "$root/tools/clean_build.sh" "$tmp_root"

git -C "$fixture_supafaust" diff --quiet
git -C "$fixture_dsperate" diff --quiet
git -C "$fixture_fceumm" diff --binary > "$tmp_root/fceumm.actual.diff"
cmp "$tmp_root/fceumm.diff" "$tmp_root/fceumm.actual.diff"
test ! -e "$fixture_fceumm/Makefile.libretro.orig"
test ! -e "$fixture_dsperate/src/core/gpu/render3d.cpp.orig"
test ! -e "$fixture_dsperate/tests/kernels_test.cpp.orig"
test ! -e "$fixture_dsperate/src/core/gpu/worker_config.h"
test ! -e "$fixture_dsperate/src/core/gpu/worker_config.cpp"
git -C "$fixture_dsperate" diff --quiet -- src/core/cpu/jit/jit.h src/core/cpu/jit/runtime.cpp
test "$(git -C "$fixture_dsperate" status --porcelain)" = "?? unrelated.txt"
test "$(cat "$fixture_dsperate/unrelated.txt")" = keep

(cd "$root" && zig build clean)
capture_core_state "$root/vendor/cores/beetle_supafaust" root-supafaust
capture_core_state "$root/vendor/cores/dsperate" root-dsperate
capture_core_state "$root/vendor/cores/fceumm" root-fceumm

patch --batch -N -d "$root/vendor/cores/beetle_supafaust" -p1 < "$root/vendor/patches/supafaust/0001-drop-lto-flags.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/beetle_supafaust" -p1 < "$root/vendor/patches/supafaust/0002-honor-renderer-option.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0001-zig-clang-compat.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0003-fixed-worker-defaults.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0004-jit-per-cpu-entries.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0005-session-profiler.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0006-raster-edge-refresh.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/dsperate" -p1 < "$root/vendor/patches/dsperate/0007-raster-substage-profiler.patch" >/dev/null
patch --batch -N -d "$root/vendor/cores/fceumm" -p1 < "$root/vendor/patches/fceumm/0001-zig-no-undefined.patch" >/dev/null
cp "$root/vendor/cores/dsperate/src/core/gpu/render3d.cpp" "$root/vendor/cores/dsperate/src/core/gpu/render3d.cpp.orig"
printf '%s\n' keep > "$root_sentinel"

(cd "$root" && zig build clean)
test ! -e "$root/vendor/cores/dsperate/src/core/gpu/render3d.cpp.orig"
test ! -e "$root/vendor/cores/dsperate/tests/kernels_test.cpp.orig"
test ! -e "$root/vendor/cores/dsperate/src/core/gpu/worker_config.h"
test ! -e "$root/vendor/cores/dsperate/src/core/gpu/worker_config.cpp"
git -C "$root/vendor/cores/dsperate" diff --quiet -- src/core/cpu/jit/jit.h src/core/cpu/jit/runtime.cpp
test -f "$root_sentinel"
test "$(cat "$root_sentinel")" = keep
rm -f "$root_sentinel"
assert_core_state "$root/vendor/cores/beetle_supafaust" root-supafaust
assert_core_state "$root/vendor/cores/dsperate" root-dsperate
assert_core_state "$root/vendor/cores/fceumm" root-fceumm

(cd "$root" && zig build clean)
assert_core_state "$root/vendor/cores/beetle_supafaust" root-supafaust
assert_core_state "$root/vendor/cores/dsperate" root-dsperate
assert_core_state "$root/vendor/cores/fceumm" root-fceumm
