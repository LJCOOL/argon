#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/argon-patch-state-test.XXXXXX")
fixture="$tmp_root/dsperate"

cleanup() {
    rm -rf "$tmp_root"
}
trap cleanup EXIT HUP INT TERM

make_fixture_repo() {
    fixture_repo=$1
    mkdir -p "$fixture_repo"
    git init -q "$fixture_repo"
    git -C "$fixture_repo" config user.name "Argon patch-state test"
    git -C "$fixture_repo" config user.email "argon-patch-state-test@example.invalid"
}

copy_head_file() {
    source_repo=$1
    source_path=$2
    fixture_repo=$3
    fixture_path=$4
    mkdir -p "$(dirname "$fixture_repo/$fixture_path")"
    git -C "$source_repo" show "HEAD:$source_path" > "$fixture_repo/$fixture_path"
}

source_repo="$root/vendor/cores/dsperate"
make_fixture_repo "$fixture"
copy_head_file "$source_repo" CMakeLists.txt "$fixture" CMakeLists.txt
copy_head_file "$source_repo" src/core/CMakeLists.txt "$fixture" src/core/CMakeLists.txt
copy_head_file "$source_repo" src/core/gpu/gpu.cpp "$fixture" src/core/gpu/gpu.cpp
copy_head_file "$source_repo" src/core/gpu/kernels_neon.cpp "$fixture" src/core/gpu/kernels_neon.cpp
copy_head_file "$source_repo" src/core/gpu/render3d.cpp "$fixture" src/core/gpu/render3d.cpp
copy_head_file "$source_repo" tests/kernels_test.cpp "$fixture" tests/kernels_test.cpp
git -C "$fixture" add .
git -C "$fixture" commit -qm initial

patch --batch -N -d "$fixture" -p1 < "$root/vendor/patches/dsperate/0001-zig-clang-compat.patch" >/dev/null
patch --batch -N -d "$fixture" -p1 < "$root/vendor/patches/dsperate/0002-armv7-neon-depth-unaligned.patch" >/dev/null
mkdir -p "$fixture/src/core/gpu"
: > "$fixture/src/core/gpu/worker_config.cpp"
: > "$fixture/src/core/gpu/worker_config.h"

test -f "$root/tools/apply_patch.sh"
if sh "$root/tools/apply_patch.sh" "$fixture" "$root/vendor/patches/dsperate/0003-fixed-worker-defaults.patch" >/dev/null 2>&1; then
    echo "incomplete patch state was accepted" >&2
    exit 1
fi
