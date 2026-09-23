#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "usage: apply_patch.sh PATCH_BASE PATCH_PATH" >&2
    exit 2
fi

patch_base=$1
patch_path=$2
echo "[patch] $patch_path"

if patch --dry-run --batch -N -d "$patch_base" -p1 < "$patch_path" >/dev/null 2>&1; then
    patch --batch -N -d "$patch_base" -p1 < "$patch_path"
elif patch --dry-run --batch -R -N -d "$patch_base" -p1 < "$patch_path" >/dev/null 2>&1; then
    echo "[patch] already applied"
else
    echo "[patch] cannot apply" >&2
    exit 1
fi
