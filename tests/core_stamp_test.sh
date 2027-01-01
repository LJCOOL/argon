#!/bin/sh
# Checks when a core's source tree is cleaned, and that macOS cannot build, using a fake core.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

mkdir -p "$tmp/cores/fake"
cp "$root/cores/Makefile" "$root/cores/common.mk" "$root"/cores/*.sh "$tmp/cores/"
cat > "$tmp/cores/fake/Makefile" <<'MK'
all:
	@echo build >> $(LOG)
	@[ -z "$$FAIL_BUILD" ]
	@touch fake_libretro.so
clean:
	@echo clean >> $(LOG)
MK
git -C "$tmp/cores/fake" init -q
git -C "$tmp/cores/fake" add Makefile
git -C "$tmp/cores/fake" -c user.name=test -c user.email=test@invalid -c commit.gpgsign=false commit -qm fixture
export LOG="$tmp/log"

# build <profile> <toolchain> <out>: reports the distinct actions taken, in order.
build() {
    : > "$LOG"
    status=0
    ARGON_DEV_IMAGE=$2 make -C "$tmp/cores" CORES=fake fake_DIR=fake fake_MK=Makefile \
        fake PROFILE="$1" OUT="$tmp/$3" > "$tmp/make.log" 2>&1 || status=$?
    actions=$(uniq "$LOG" | tr '\n' ' ')
}
expect() { [ "$actions" = "$1" ] || { cat "$tmp/make.log"; fail "$2: got '$actions', expected '$1'"; }; }

arm=armv7-neon-gnueabihf-glibc217
a53=aarch64-gnu-glibc217

build $arm one out
expect 'clean build ' 'a tree of unknown origin is cleaned'
[ "$status" -eq 0 ] && [ -f "$tmp/out/cores/$arm/fake_libretro.so" ] || fail 'the core was not delivered'
build $arm one out
expect 'build ' 'the same build again keeps its objects'
build $arm one other
expect 'build ' 'another OUT keeps the objects'
build $a53 one out
expect 'clean build ' 'another profile cleans, whichever OUT the last one used'
build $a53 two out
expect 'clean build ' 'another toolchain cleans'
FAIL_BUILD=1
export FAIL_BUILD
build $a53 two out
expect 'build ' 'the failing build itself'
[ "$status" -ne 0 ] || fail 'a failed core build was reported as a success'
unset FAIL_BUILD
build $a53 two out
expect 'clean build ' 'a tree left by a failed build is cleaned'
build $a53 '' out
expect 'clean build ' 'a build without the container cleans'
[ "$(cat "$tmp/cores/.stamps/fake")" = "$a53 native" ] || fail 'wrong stamp for a build without the container'

# macOS may check out sources but not build.
message='Argon builds on Linux. Run this through ./dev, for example: ./dev zig build test'
on_mac() { make -C "$tmp/cores" HOST_OS=Darwin CORES=fake fake_DIR=fake fake_MK=Makefile "$@" > "$tmp/make.log" 2>&1; }
: > "$LOG"
if on_mac fake; then fail 'macOS built a core'; fi
grep -qF "$message" "$tmp/make.log" || fail 'macOS was not pointed to ./dev'
if on_mac; then fail 'macOS built the default goal'; fi
if on_mac init fake; then fail 'macOS built a core after init'; fi
on_mac -n init || fail 'macOS could not run make init'
[ ! -s "$LOG" ] || fail 'macOS ran a core build'

echo 'core stamps: ok'
