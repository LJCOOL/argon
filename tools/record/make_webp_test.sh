#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
if ! command -v ffmpeg > /dev/null 2>&1 || ! command -v ffprobe > /dev/null 2>&1; then
    printf 'SKIP: ffmpeg/ffprobe not available\n'
    exit 0
fi
TMP=$(mktemp -d "${TMPDIR:-/tmp}/argon-webp-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM
TAKE="$TMP/take"
mkdir -p "$TAKE"
# Four 8x4 RGB565 frames (64 bytes each) with distinct content; frame 3 is all black.
for i in 0 1 2; do
    head -c 64 /dev/urandom > "$(printf '%s/frame-%06d.raw' "$TAKE" "$i")"
done
head -c 64 /dev/zero > "$TAKE/frame-000003.raw"
printf '{"width":8,"height":4,"format":"rgb565le","segments":[{"start":0,"producer":"launcher","fps":60,"orientation":"upright"},{"start":2,"producer":"runner_core","fps":59.73,"orientation":"panel_reversed"}]}' > "$TAKE/take.json"

# ffprobe cannot demux animated WebP frames, so count ANMF chunks in the RIFF container.
frames() { grep -a -o ANMF "$1" | wc -l | tr -d ' '; }
fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }

sh "$HERE/make_webp.sh" "$TAKE" "$TMP/out.webp" --scale 1
[ -s "$TMP/out.webp" ] || fail "output missing"
[ "$(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name -of default=nw=1:nk=1 "$TMP/out.webp" 2> /dev/null)" = webp ] || fail "not webp"
n=$(frames "$TMP/out.webp")
[ "$n" -ge 3 ] || fail "expected >=3 frames, got $n"

sh "$HERE/make_webp.sh" "$TAKE" "$TMP/trim.webp" --scale 1 --trim-start 1
t=$(frames "$TMP/trim.webp")
[ "$t" -eq $((n - 1)) ] || fail "trim-start 1 expected $((n - 1)) frames, got $t"

sh "$HERE/make_webp.sh" "$TAKE" "$TMP/black.webp" --scale 1 --drop-black
b=$(frames "$TMP/black.webp")
[ "$b" -eq $((n - 1)) ] || fail "drop-black expected $((n - 1)) frames, got $b"

# sed fallback parser must work without jq
mkdir "$TMP/nojq"
for tool in sh sed awk cat ls head tail tr cmp mktemp rm sort wc grep ffmpeg dirname printf; do
    p=$(command -v "$tool") && ln -s "$p" "$TMP/nojq/$tool"
done
PATH="$TMP/nojq" sh "$HERE/make_webp.sh" "$TAKE" "$TMP/nojq.webp" --scale 1 || fail "no-jq run failed"
[ "$(frames "$TMP/nojq.webp")" -eq "$n" ] || fail "no-jq frame count differs"

if sh "$HERE/make_webp.sh" "$TMP/nonexistent" "$TMP/x.webp" 2> /dev/null; then fail "missing take accepted"; fi
printf 'make_webp_test: ok\n'
