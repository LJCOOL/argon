#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/argon-image-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
FLIP=armv7-neon-gnueabihf-glibc217
BRICK=aarch64-gnu-glibc217
mkdir -p "$TMP/source/common/system" "$TMP/source/.tmp_update" "$TMP/source/Saves"
printf themes > "$TMP/source/common/system/themes.toml"
for PROFILE in "$FLIP" "$BRICK"; do
    mkdir -p "$TMP/source/profiles/$PROFILE/cores"
    printf "launcher $PROFILE" > "$TMP/source/profiles/$PROFILE/argon"
    chmod 755 "$TMP/source/profiles/$PROFILE/argon"
    printf core > "$TMP/source/profiles/$PROFILE/cores/core_libretro.so"
    printf updater > "$TMP/source/profiles/$PROFILE/argon-update"
done
printf module > "$TMP/source/.tmp_update/argon-miyoo-loop.ko"
printf registry > "$TMP/source/devices.toml"
printf save > "$TMP/source/Saves/game.sav"
sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/one.sqfs" 1.2.3 "$FLIP" "$BRICK"
find "$TMP/source" -type f -exec touch -t 202001010000 {} +
sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/two.sqfs" 1.2.3 "$FLIP" "$BRICK"
cmp "$TMP/one.sqfs" "$TMP/two.sqfs"
unsquashfs -no-progress -d "$TMP/extracted" "$TMP/one.sqfs" > /dev/null
cmp "$TMP/source/common/system/themes.toml" "$TMP/extracted/common/system/themes.toml"
for PROFILE in "$FLIP" "$BRICK"; do
    cmp "$TMP/source/profiles/$PROFILE/argon" "$TMP/extracted/profiles/$PROFILE/argon"
    [ -x "$TMP/extracted/profiles/$PROFILE/argon" ]
    [ -f "$TMP/extracted/profiles/$PROFILE/cores/core_libretro.so" ]
    [ ! -e "$TMP/extracted/profiles/$PROFILE/argon-update" ]
done
printf 'version = "1.2.3"\nprofiles = ["%s", "%s"]\n' "$FLIP" "$BRICK" > "$TMP/marker"
cmp "$TMP/marker" "$TMP/extracted/release.toml"
[ ! -e "$TMP/extracted/.tmp_update" ]
[ ! -e "$TMP/extracted/devices.toml" ]
[ ! -e "$TMP/extracted/Saves" ]
unsquashfs -s "$TMP/one.sqfs" | grep 'Compression gzip' > /dev/null
unsquashfs -lln "$TMP/one.sqfs" | grep '0/0' > /dev/null
if sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/missing.sqfs" 1.2.3 "$FLIP" "$BRICK" "absent-profile" 2> /dev/null; then
    printf 'FAIL: missing profile directory accepted\n' >&2; exit 1
fi
if sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/none.sqfs" 1.2.3 2> /dev/null; then
    printf 'FAIL: image without profiles accepted\n' >&2; exit 1
fi
ln -s /tmp "$TMP/source/common/link"
if sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/unsafe.sqfs" 1.2.3 "$FLIP" "$BRICK" 2> /dev/null; then
    printf 'FAIL: symlink accepted\n' >&2; exit 1
fi
printf 'runtime image tests: PASS\n'
