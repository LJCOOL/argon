#!/bin/sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
if ! command -v ffmpeg > /dev/null 2>&1 || ! command -v ffprobe > /dev/null 2>&1; then
    printf 'SKIP: ffmpeg/ffprobe not available\n'
    exit 0
fi
if ! ffmpeg -hide_banner -encoders 2> /dev/null | grep libwebp_anim > /dev/null; then
    printf 'SKIP: ffmpeg lacks libwebp_anim\n'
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

# Failure handling: gaps, truncated frames, bad take.json and bad options must fail without output.
expect_fail() {
    label=$1; shift
    rm -f "$TMP/bad.webp"
    if sh "$HERE/make_webp.sh" "$@" "$TMP/bad.webp" > /dev/null 2>&1; then fail "$label accepted"; fi
    [ ! -e "$TMP/bad.webp" ] || fail "$label left output"
}
cp -R "$TAKE" "$TMP/gap"
rm "$TMP/gap/frame-000001.raw"
rm -f "$TMP/bad.webp"
if sh "$HERE/make_webp.sh" "$TMP/gap" "$TMP/bad.webp" 2> /dev/null; then fail "missing frame accepted"; fi
[ ! -e "$TMP/bad.webp" ] || fail "missing frame left output"
cp -R "$TAKE" "$TMP/trunc"
head -c 30 /dev/zero > "$TMP/trunc/frame-000002.raw"
if sh "$HERE/make_webp.sh" "$TMP/trunc" "$TMP/bad.webp" 2> /dev/null; then fail "truncated frame accepted"; fi
mkdir "$TMP/empty"
: > "$TMP/empty/take.json"
head -c 64 /dev/zero > "$TMP/empty/frame-000000.raw"
msg=$(sh "$HERE/make_webp.sh" "$TMP/empty" "$TMP/bad.webp" 2>&1) && fail "empty take.json accepted"
case $msg in *make_webp:*) ;; *) fail "empty take.json gave no clean message: $msg" ;; esac
for opt in "--fps abc" "--scale 0" "--quality 101" "--trim-start -1" "--trim-end x"; do
    # shellcheck disable=SC2086
    if sh "$HERE/make_webp.sh" "$TAKE" "$TMP/bad.webp" $opt 2> /dev/null; then fail "option '$opt' accepted"; fi
done

# Frame timing: 6 frames at 60 fps (100 ms) then 4 frames at 30 fps (133 ms).
TIM="$TMP/timing"
mkdir "$TIM"
i=0
while [ "$i" -lt 10 ]; do
    head -c 64 /dev/urandom > "$(printf '%s/frame-%06d.raw' "$TIM" "$i")"
    i=$((i + 1))
done
printf '{"width":8,"height":4,"format":"rgb565le","segments":[{"start":0,"producer":"launcher","fps":60,"orientation":"upright"},{"start":6,"producer":"runner_core","fps":30,"orientation":"upright"}]}' > "$TIM/take.json"
sh "$HERE/make_webp.sh" "$TIM" "$TMP/timing.webp" --scale 1
total=0
for off in $(grep -a -b -o ANMF "$TMP/timing.webp" | cut -d: -f1); do
    d=$(dd if="$TMP/timing.webp" bs=1 skip=$((off + 20)) count=3 2> /dev/null | od -An -tu1 | awk 'NF { print $1 + $2 * 256 + $3 * 65536 }')
    total=$((total + d))
done
{ [ "$total" -ge 215 ] && [ "$total" -le 250 ]; } || fail "expected ~233 ms total duration, got $total"

# Orientation: a red pixel at (0,0) lands at (7,3) for panel_reversed. Raw rgb24 via --raw-out.
for orient in upright panel_reversed; do
    mkdir "$TMP/$orient"
    { printf '\000\370'; head -c 62 /dev/zero; } > "$TMP/$orient/frame-000000.raw"
    printf '{"width":8,"height":4,"format":"rgb565le","segments":[{"start":0,"producer":"launcher","fps":60,"orientation":"%s"}]}' "$orient" > "$TMP/$orient/take.json"
    sh "$HERE/make_webp.sh" "$TMP/$orient" "$TMP/unused.webp" --scale 1 --raw-out "$TMP/$orient.rgb"
    [ "$(wc -c < "$TMP/$orient.rgb" | tr -d ' ')" -eq 96 ] || fail "$orient raw size"
done
red=$(od -An -tu1 -j0 -N3 "$TMP/upright.rgb" | awk 'NF { print ($1 >= 248 && $2 == 0 && $3 == 0) }')
[ "$red" = 1 ] || fail "upright red pixel not at (0,0)"
red=$(od -An -tu1 -j93 -N3 "$TMP/panel_reversed.rgb" | awk 'NF { print ($1 >= 248 && $2 == 0 && $3 == 0) }')
[ "$red" = 1 ] || fail "panel_reversed red pixel not at (7,3)"
first=$(od -An -tu1 -j0 -N3 "$TMP/panel_reversed.rgb" | awk 'NF { print $1 + $2 + $3 }')
[ "$first" -eq 0 ] || fail "panel_reversed pixel (0,0) should be black"

# A panel_reversed segment after a logical one (launcher into game) is still flipped.
MIX="$TMP/mixed"
mkdir "$MIX"
for i in 0 1; do
    { printf '\000\370'; head -c 62 /dev/zero; } > "$(printf '%s/frame-%06d.raw' "$MIX" "$i")"
done
printf '{"width":8,"height":4,"format":"rgb565le","segments":[{"start":0,"producer":"launcher","fps":60,"orientation":"logical"},{"start":1,"producer":"runner_core","fps":60,"orientation":"panel_reversed"}]}' > "$MIX/take.json"
sh "$HERE/make_webp.sh" "$MIX" "$TMP/unused.webp" --scale 1 --raw-out "$TMP/mixed.rgb"
[ "$(wc -c < "$TMP/mixed.rgb" | tr -d ' ')" -eq 192 ] || fail "mixed raw size"
red=$(od -An -tu1 -j0 -N3 "$TMP/mixed.rgb" | awk 'NF { print ($1 >= 248 && $2 == 0 && $3 == 0) }')
[ "$red" = 1 ] || fail "mixed logical frame red pixel not at (0,0)"
red=$(od -An -tu1 -j189 -N3 "$TMP/mixed.rgb" | awk 'NF { print ($1 >= 248 && $2 == 0 && $3 == 0) }')
[ "$red" = 1 ] || fail "mixed panel_reversed frame red pixel not at (7,3)"

if sh "$HERE/make_webp.sh" "$TMP/nonexistent" "$TMP/x.webp" 2> /dev/null; then fail "missing take accepted"; fi
printf 'make_webp_test: ok\n'
