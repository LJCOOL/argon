#!/bin/sh
# Checks the licence files and SOURCE.txt that stage_licenses.sh puts in a release.
set -eu
script=$(CDPATH= cd -- "$(dirname "$0")" && pwd)/stage_licenses.sh
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT HUP INT TERM
fail() { echo "stage_licenses: $*" >&2; exit 1; }
has_line() { grep -qx "$1" out/SOURCE.txt || fail "SOURCE.txt lacks: $1"; }

cd "$fixture"
mkdir -p cores/demo cores/libretro-common/include licenses src/ui/assets
for f in LICENSE LICENSE-EXCEPTION.md tracked cores/demo/COPYING cores/libretro-common/include/libretro.h \
    licenses/z2d-MPL-2.0.txt licenses/stb.txt src/ui/assets/Exo2-LICENSE.txt \
    src/ui/assets/Iosevka-LICENSE.md src/ui/assets/Roboto-LICENSE.txt; do
    echo "$f" > "$f"
done
echo 'out/' > .gitignore
git init -q
git add .
git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm fixture
url=https://github.com/LJCOOL/argon/tree/$(git rev-parse HEAD)

mkdir -p out/stale
sh "$script" out
[ ! -e out/stale ] || fail 'kept a stale directory'
has_line "Source: $url"
has_line 'Kernel modules: https://github.com/LJCOOL/argon-miyoo-modules'
for f in argon/LICENSE argon/LICENSE-EXCEPTION.md demo/COPYING z2d/z2d-MPL-2.0.txt stb/stb.txt \
    fonts/Exo2-LICENSE.txt fonts/Iosevka-LICENSE.md fonts/Roboto-LICENSE.txt libretro-common/libretro.h; do
    [ -s "out/$f" ] || fail "missing $f"
done

sh "$script" out --dirty
has_line "Source: $url with uncommitted changes"
echo x >> tracked
sh "$script" out
has_line "Source: $url with uncommitted changes"
git checkout -q tracked
touch untracked.zig
sh "$script" out
has_line "Source: $url with uncommitted changes"
rm untracked.zig cores/demo/COPYING
if sh "$script" out 2>/dev/null; then fail 'accepted a core without a licence'; fi
echo 'stage licenses: ok'
