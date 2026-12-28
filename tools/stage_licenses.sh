#!/bin/sh
# Collects every licence a release carries, plus a pointer to its exact source.
#
#   sh tools/stage_licenses.sh <out-dir> [--dirty]
#
# Run from the repository root. --dirty marks a build whose cores had
# uncommitted sources, which git status does not report here.
set -eu
[ -n "${1:-}" ] || { echo "usage: $0 <out-dir> [--dirty]" >&2; exit 2; }
out=$1
suffix=
case "${2:-}" in
    '') ;;
    --dirty) suffix=' with uncommitted changes' ;;
    *) echo "unknown option: $2" >&2; exit 2 ;;
esac
changes=$(git status --porcelain --ignore-submodules=dirty)
[ -z "$changes" ] || suffix=' with uncommitted changes'
commit=$(git rev-parse HEAD)

rm -rf "$out"
mkdir -p "$out/argon" "$out/z2d" "$out/stb" "$out/fonts"
cp -p LICENSE LICENSE-EXCEPTION.md "$out/argon/"
cp -p licenses/z2d-MPL-2.0.txt "$out/z2d/"
cp -p licenses/stb.txt "$out/stb/"
cp -p src/ui/assets/Exo2-LICENSE.txt src/ui/assets/Iosevka-LICENSE.md src/ui/assets/Roboto-LICENSE.txt "$out/fonts/"
for dir in cores/*/; do
    name=$(basename "$dir")
    mkdir -p "$out/$name"
    find "$dir" -maxdepth 1 -type f \( -iname 'copying*' -o -iname 'licen[cs]e*' -o -iname copyright \) \
        -exec cp -p {} "$out/$name/" \;
done
if [ -d cores/parallel_n64 ]; then
    cp -p cores/parallel_n64/mupen64plus-core/LICENSES "$out/parallel_n64/"
fi
cp -p cores/libretro-common/include/libretro.h "$out/libretro-common/"
for dir in "$out"/*/; do
    [ -n "$(ls "$dir")" ] || { echo "no license found for $dir" >&2; exit 1; }
done
{
    echo "Source: https://github.com/LJCOOL/argon/tree/$commit$suffix"
    echo 'Kernel modules: https://github.com/LJCOOL/argon-miyoo-modules'
} > "$out/SOURCE.txt"
