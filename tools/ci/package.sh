#!/bin/sh
set -eu
[ "$#" -eq 1 ] || { echo 'usage: package.sh vMAJOR.MINOR.PATCH[-beta.NUMBER]' >&2; exit 1; }
ci_dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
metadata=$(sh "$ci_dir/version.sh" "$1")
version=$(printf '%s\n' "$metadata" | sed -n 's/^version=//p')
zig build -Doptimize=ReleaseFast
zig build package -Doptimize=ReleaseFast -Dversion="$version"
python3 -I "$ci_dir/verify_bundle.py" dist "$version"
if [ -n "${GITHUB_OUTPUT:-}" ]; then printf '%s\n' "$metadata" >> "$GITHUB_OUTPUT"; fi
