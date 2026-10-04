#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/argon-image-test.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
PROFILE=armv7-neon-gnueabihf-glibc217
mkdir -p "$TMP/source/common/system" "$TMP/source/profiles/$PROFILE/cores" "$TMP/source/.tmp_update" "$TMP/source/Saves"
printf themes > "$TMP/source/common/system/themes.toml"
printf launcher > "$TMP/source/profiles/$PROFILE/argon"
chmod 755 "$TMP/source/profiles/$PROFILE/argon"
printf core > "$TMP/source/profiles/$PROFILE/cores/core_libretro.so"
printf updater > "$TMP/source/profiles/$PROFILE/argon-update"
printf module > "$TMP/source/.tmp_update/argon-miyoo-loop.ko"
printf registry > "$TMP/source/devices.toml"
printf save > "$TMP/source/Saves/game.sav"
sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/one.sqfs" 1.2.3
find "$TMP/source" -type f -exec touch -t 202001010000 {} +
sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/two.sqfs" 1.2.3
cmp "$TMP/one.sqfs" "$TMP/two.sqfs"
unsquashfs -no-progress -d "$TMP/extracted" "$TMP/one.sqfs" > /dev/null
cmp "$TMP/source/common/system/themes.toml" "$TMP/extracted/common/system/themes.toml"
cmp "$TMP/source/profiles/$PROFILE/argon" "$TMP/extracted/profiles/$PROFILE/argon"
[ -x "$TMP/extracted/profiles/$PROFILE/argon" ]
printf 'version = "1.2.3"\nprofile = "%s"\n' "$PROFILE" > "$TMP/marker"
cmp "$TMP/marker" "$TMP/extracted/release.toml"
[ ! -e "$TMP/extracted/.tmp_update" ]
[ ! -e "$TMP/extracted/devices.toml" ]
[ ! -e "$TMP/extracted/Saves" ]
[ ! -e "$TMP/extracted/profiles/$PROFILE/argon-update" ]
unsquashfs -s "$TMP/one.sqfs" | grep 'Compression gzip' > /dev/null
unsquashfs -lln "$TMP/one.sqfs" | grep '0/0' > /dev/null
ln -s /tmp "$TMP/source/common/link"
if sh "$ROOT/tools/make_runtime_image.sh" "$TMP/source" "$TMP/unsafe.sqfs" 1.2.3; then
    printf 'FAIL: symlink accepted\n' >&2; exit 1
fi
printf 'runtime image tests: PASS\n'
