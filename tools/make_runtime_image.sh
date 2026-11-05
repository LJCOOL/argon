#!/bin/sh
set -eu
[ "$#" -eq 3 ] || { printf 'usage: %s SOURCE_ROOT OUTPUT_IMAGE VERSION\n' "$0" >&2; exit 1; }
SOURCE=$1
OUTPUT=$2
VERSION=$3
PROFILE=armv7-neon-gnueabihf-glibc217
case "$VERSION" in ''|*[!0-9.Bbeta-]*) printf 'invalid release version\n' >&2; exit 1 ;; esac
command -v mksquashfs > /dev/null || { printf 'Install SquashFS tools 4.7.5 and add mksquashfs to PATH\n' >&2; exit 1; }
mksquashfs -version 2>&1 | grep '^mksquashfs version 4\.7\.5 ' > /dev/null || { printf 'SquashFS tools 4.7.5 required\n' >&2; exit 1; }
[ -d "$SOURCE/common" ] && [ -d "$SOURCE/profiles/$PROFILE" ] || { printf 'runtime source roots missing\n' >&2; exit 1; }
unsafe=$(find "$SOURCE/common" "$SOURCE/profiles/$PROFILE" ! -type d ! -type f -print)
[ -z "$unsafe" ] || { printf 'runtime contains symlinks or special files\n' >&2; exit 1; }
TMP=$(mktemp -d /tmp/argon-runtime-image.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
mkdir -p "$TMP/tree/profiles"
cp -Rp "$SOURCE/common" "$TMP/tree/common"
cp -Rp "$SOURCE/profiles/$PROFILE" "$TMP/tree/profiles/$PROFILE"
rm -f "$TMP/tree/profiles/$PROFILE/argon-update"
printf 'version = "%s"\nprofile = "%s"\n' "$VERSION" "$PROFILE" > "$TMP/tree/release.toml"
mksquashfs "$TMP/tree" "$TMP/runtime.sqfs" -comp gzip -all-root -mkfs-time 0 -all-time 0 -no-xattrs -processors 1 -noappend -no-progress > /dev/null
cp "$TMP/runtime.sqfs" "$OUTPUT.tmp"
chmod 644 "$OUTPUT.tmp"
mv -f "$OUTPUT.tmp" "$OUTPUT"
