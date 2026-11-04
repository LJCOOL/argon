#!/bin/sh
# Checks a built dist/ against the systems and cores in vendor/argon.
set -eu

root=$(cd "$(dirname "$0")/../.." && pwd)
dist=$root/dist
argon=$root/vendor/argon
profile=armv7-neon-gnueabihf-glibc217
status=0

fail() { echo "FAIL: $*"; status=1; }

[ -n "$(ls -d "$argon"/systems/*.system 2>/dev/null)" ] || fail "no systems in vendor/argon/systems"
for system in "$argon"/systems/*.system; do
    tag=$(basename "$system")
    [ -f "$dist/common/systems/$tag/system.toml" ] || fail "missing common/systems/$tag/system.toml"
    core=$(sed -n 's/^CORE := //p' "$system/Makefile")
    [ -f "$dist/profiles/$profile/cores/${core}_libretro.so" ] || fail "missing core $core for $tag"
done
for core in $(sed -n 's/^CORES := //p' "$argon/cores/Makefile"); do
    [ -f "$dist/profiles/$profile/cores/${core}_libretro.so" ] || fail "missing core $core"
done
for dir in "$dist"/common/systems/*.system; do
    [ -d "$argon/systems/$(basename "$dir")" ] || fail "stale system $(basename "$dir")"
done
cores=" $(sed -n 's/^CORES := //p' "$argon/cores/Makefile") "
for so in "$dist/profiles/$profile/cores"/*_libretro.so; do
    core=$(basename "$so" _libretro.so)
    case "$cores" in *" $core "*) ;; *) fail "stale core $core" ;; esac
done
[ -f "$dist/common/system/themes.toml" ] || fail "missing common/system/themes.toml"
[ -f "$dist/common/licenses/SOURCE.txt" ] || fail "missing common/licenses/SOURCE.txt"
commit=$(git -C "$argon" rev-parse HEAD)
grep -qx "Source: https://github.com/LJCOOL/argon/tree/$commit" "$dist/common/licenses/SOURCE.txt" 2>/dev/null || fail "SOURCE.txt does not name $commit"

[ "$status" = 0 ] && echo "dist layout: ok"
exit "$status"
