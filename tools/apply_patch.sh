#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "usage: apply_patch.sh PATCH_BASE PATCH_PATH" >&2
    exit 2
fi

patch_base=$1
patch_path=$2
echo "[patch] $patch_path"

new_files_absent() {
    awk '
        $1 == "---" { new_file = ($2 == "/dev/null") }
        $1 == "+++" && new_file { print substr($2, index($2, "/") + 1) }
    ' "$patch_path" | while IFS= read -r created_path; do
        if [ -e "$patch_base/$created_path" ] || [ -L "$patch_base/$created_path" ]; then return 1; fi
    done
}

if new_files_absent && patch --dry-run --batch -N -d "$patch_base" -p1 < "$patch_path" >/dev/null 2>&1; then
    patch --batch -N -d "$patch_base" -p1 < "$patch_path"
elif patch --dry-run --batch -R -N -d "$patch_base" -p1 < "$patch_path" >/dev/null 2>&1; then
    echo "[patch] already applied"
else
    echo "[patch] cannot apply" >&2
    exit 1
fi
