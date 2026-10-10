#!/bin/sh
set -eu

root=${1:-$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)}

clean_patch() {
    patch_base=$1
    patch_path=$2
    patch_root="$root/$patch_base"
    patch_file="$root/$patch_path"

    # The raster profiler now modifies code supplied by earlier patches.
    # After all patches are reversed, its forward check needs that base again.
    if [ "$patch_path" = vendor/patches/dsperate/0007-raster-substage-profiler.patch ] &&
        git -C "$patch_root" diff --quiet HEAD -- src/core/gpu/render3d.cpp src/core/gpu/render3d.h src/core/gpu/kernels_neon.cpp src/core/gpu/kernels_ref.cpp src/core/gpu/kernels.h tests/kernels_test.cpp; then
        return
    fi

    if git -C "$patch_root" apply --check --unidiff-zero "$patch_file" >/dev/null 2>&1; then
        :
    elif git -C "$patch_root" apply --reverse --check --unidiff-zero "$patch_file" >/dev/null 2>&1; then
        git -C "$patch_root" apply --reverse --unidiff-zero "$patch_file"
    else
        echo "[clean] cannot reverse $patch_path" >&2
        exit 1
    fi
}

clean_patch vendor/cores/beetle_supafaust vendor/patches/supafaust/0001-drop-lto-flags.patch
clean_patch vendor/cores/beetle_supafaust vendor/patches/supafaust/0002-honor-renderer-option.patch
clean_patch vendor/cores/fceumm vendor/patches/fceumm/0001-zig-no-undefined.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0007-raster-substage-profiler.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0006-raster-edge-refresh.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0005-session-profiler.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0004-jit-per-cpu-entries.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0003-fixed-worker-defaults.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch
clean_patch vendor/cores/dsperate vendor/patches/dsperate/0001-zig-clang-compat.patch

git -C "$root/vendor/cores/beetle_supafaust" clean -f -- Makefile.orig libretro.cpp.orig
git -C "$root/vendor/cores/fceumm" clean -f -- Makefile.libretro.orig
git -C "$root/vendor/cores/dsperate" clean -f -- src/core/cpu/jit/jit.h.orig src/core/cpu/jit/runtime.cpp.orig src/core/gpu/kernels_neon.cpp.orig src/core/gpu/render3d.cpp.orig tests/kernels_test.cpp.orig
