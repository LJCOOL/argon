#!/bin/sh
# Checks a built dist/ against the systems and cores in vendor/argon.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
dist=$root/dist
argon=$root/vendor/argon
profiles="armv7-neon-gnueabihf-glibc217 aarch64-gnu-glibc217 aarch64-a35-gnu-glibc217"
status=0

fail() { echo "FAIL: $*"; status=1; }

[ -n "$(ls -d "$argon"/systems/*.system 2>/dev/null)" ] || fail "no systems in vendor/argon/systems"
for system in "$argon"/systems/*.system; do
    tag=$(basename "$system")
    [ -f "$dist/common/systems/$tag/system.toml" ] || fail "missing common/systems/$tag/system.toml"
done
for dir in "$dist"/common/systems/*.system; do
    [ -d "$argon/systems/$(basename "$dir")" ] || fail "stale system $(basename "$dir")"
done
cores=" $(sed -n 's/^CORES := //p' "$argon/cores/Makefile") "
for profile in $profiles; do
    for system in "$argon"/systems/*.system; do
        core=$(sed -n 's/^CORE := //p' "$system/Makefile")
        [ -f "$dist/profiles/$profile/cores/${core}_libretro.so" ] || fail "missing $profile core $core for $(basename "$system")"
    done
    for core in $cores; do
        [ -f "$dist/profiles/$profile/cores/${core}_libretro.so" ] || fail "missing $profile core $core"
    done
    for so in "$dist/profiles/$profile/cores"/*_libretro.so; do
        core=$(basename "$so" _libretro.so)
        case "$cores" in *" $core "*) ;; *) fail "stale $profile core $core" ;; esac
    done
    for file in argon argon-update; do
        [ -x "$dist/profiles/$profile/$file" ] || fail "missing $profile $file"
    done
    [ -x "$dist/boot/bootstrap/$profile/argon-update" ] || fail "missing $profile bootstrap helper"
done
[ -x "$dist/System/starts/00-argon.sh" ] || fail "missing System/starts/00-argon.sh"
grep -qx 'profile = "aarch64-gnu-glibc217"' "$dist/devices.toml" 2>/dev/null || fail "devices.toml has no Brick profile"
grep -qx 'profile = "aarch64-a35-gnu-glibc217"' "$dist/devices.toml" 2>/dev/null || fail "devices.toml has no XU Mini M profile"
[ ! -e "$dist/.tmp_update/updater" ] || fail "dist carries .tmp_update/updater"
[ -f "$dist/common/system/themes.toml" ] || fail "missing common/system/themes.toml"
[ -f "$dist/common/licenses/SOURCE.txt" ] || fail "missing common/licenses/SOURCE.txt"
commit=$(git -C "$argon" rev-parse HEAD)
grep -qx "Source: https://github.com/LJCOOL/argon/tree/$commit" "$dist/common/licenses/SOURCE.txt" 2>/dev/null || fail "SOURCE.txt does not name $commit"

[ "$status" = 0 ] && echo "dist layout: ok"
exit "$status"
