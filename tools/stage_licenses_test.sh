#!/bin/sh
# Checks the licence files and SOURCE.txt that stage_licenses.sh puts in a release.
set -eu
script=$(CDPATH= cd -- "$(dirname "$0")" && pwd)/stage_licenses.sh
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT HUP INT TERM
fail() { echo "stage_licenses: $*" >&2; exit 1; }
has_line() { grep -qx "$1" out/SOURCE.txt || fail "SOURCE.txt lacks: $1"; }

cd "$fixture"
mkdir -p cores/demo/deps/lib/tests cores/libretro-common/include licenses src/ui/assets
for f in LICENSE LICENSE-EXCEPTION.md tracked cores/demo/COPYING cores/demo/deps/lib/LICENSE.txt \
    cores/demo/deps/lib/tests/LICENSE cores/libretro-common/include/libretro.h \
    licenses/z2d-MPL-2.0.txt licenses/stb.txt licenses/miniz.txt src/ui/assets/Exo2-LICENSE.txt \
    src/ui/assets/Iosevka-LICENSE.md src/ui/assets/Roboto-LICENSE.txt; do
    echo "$f" > "$f"
done
echo 'out/' > .gitignore
git init -q shared
echo shared > shared/file.c
git -C shared add .
git -C shared -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm shared
git init -q
echo '/shared/' >> .gitignore
git -c protocol.file.allow=always submodule --quiet add "$fixture/shared" vendor/shared
git add .
git -c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false commit -qm fixture
url=https://github.com/LJCOOL/argon/tree/$(git rev-parse HEAD)

mkdir -p out/stale
sh "$script" out
[ ! -e out/stale ] || fail 'kept a stale directory'
has_line "Source: $url"
has_line 'Kernel modules: https://github.com/LJCOOL/argon-miyoo-modules'
for f in argon/LICENSE argon/LICENSE-EXCEPTION.md demo/COPYING demo/deps_lib_LICENSE.txt miniz/miniz.txt z2d/z2d-MPL-2.0.txt stb/stb.txt \
    fonts/Exo2-LICENSE.txt fonts/Iosevka-LICENSE.md fonts/Roboto-LICENSE.txt libretro-common/libretro.h; do
    [ -s "out/$f" ] || fail "missing $f"
done

[ ! -e out/demo/deps_lib_tests_LICENSE ] || fail 'copied a licence for test-only code'

sh "$script" out --dirty
has_line "Source: $url with uncommitted changes"
echo x >> tracked
sh "$script" out
has_line "Source: $url with uncommitted changes"
git checkout -q tracked
touch untracked.zig
sh "$script" out
has_line "Source: $url with uncommitted changes"
git config status.showUntrackedFiles no
sh "$script" out
has_line "Source: $url with uncommitted changes"
rm untracked.zig
touch vendor/shared/build.o
sh "$script" out
has_line "Source: $url"
echo x >> vendor/shared/file.c
sh "$script" out
has_line "Source: $url with uncommitted changes"
rm cores/demo/COPYING
if sh "$script" out 2>/dev/null; then fail 'accepted a core without a licence'; fi
echo 'stage licenses: ok'
