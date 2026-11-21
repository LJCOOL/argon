#!/bin/sh
# Converts a recorded take folder (frame-NNNNNN.raw + take.json) into a looping animated WebP.
set -eu

usage() {
    printf 'usage: %s <take-dir> <out.webp> [--fps 60] [--scale 0.5] [--quality 80] [--trim-start N] [--trim-end N] [--drop-black]\n' "$0" >&2
    exit 2
}

[ $# -ge 2 ] || usage
TAKE=$1
OUT=$2
shift 2
FPS=60
SCALE=0.5
QUALITY=80
TRIM_START=0
TRIM_END=0
DROP_BLACK=0
while [ $# -gt 0 ]; do
    case $1 in
        --fps) [ $# -ge 2 ] || usage; FPS=$2; shift 2 ;;
        --scale) [ $# -ge 2 ] || usage; SCALE=$2; shift 2 ;;
        --quality) [ $# -ge 2 ] || usage; QUALITY=$2; shift 2 ;;
        --trim-start) [ $# -ge 2 ] || usage; TRIM_START=$2; shift 2 ;;
        --trim-end) [ $# -ge 2 ] || usage; TRIM_END=$2; shift 2 ;;
        --drop-black) DROP_BLACK=1; shift ;;
        *) usage ;;
    esac
done

die() { printf 'make_webp: %s\n' "$1" >&2; exit 1; }
command -v ffmpeg > /dev/null 2>&1 || die "ffmpeg not found"
[ -f "$TAKE/take.json" ] || die "$TAKE/take.json not found"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/argon-webp.XXXXXX")
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

# Emits "W H" then one "start fps orientation" line per segment.
parse_take() {
    if command -v jq > /dev/null 2>&1; then
        jq -r '"\(.width) \(.height)", (.segments[] | "\(.start) \(.fps) \(.orientation)")' "$TAKE/take.json"
    else
        { tr -d '\n ' < "$TAKE/take.json"; echo; } > "$TMP/flat.json"
        sed -n 's/.*"width":\([0-9]*\).*"height":\([0-9]*\).*/\1 \2/p' "$TMP/flat.json"
        sed 's/.*"segments":\[//; s/\]}*$//; s/},{/}\
{/g' "$TMP/flat.json" |
            sed -n 's/.*"start":\([0-9]*\).*"fps":\([0-9.eE+-]*\).*"orientation":"\([a-z_]*\)".*/\1 \2 \3/p'
    fi
}
parse_take > "$TMP/take.txt"
read -r W H < "$TMP/take.txt"
tail -n +2 "$TMP/take.txt" > "$TMP/segs.txt"
[ -n "${W:-}" ] && [ -n "${H:-}" ] || die "bad take.json"
[ -s "$TMP/segs.txt" ] || die "take.json has no segments"

TOTAL=0
for f in "$TAKE"/frame-[0-9][0-9][0-9][0-9][0-9][0-9].raw; do
    [ -e "$f" ] && TOTAL=$((TOTAL + 1))
done
[ "$TOTAL" -gt 0 ] || die "no frames in $TAKE"
FIRST=$TRIM_START
LAST=$((TOTAL - 1 - TRIM_END))
[ "$FIRST" -le "$LAST" ] || die "trim leaves no frames"

OW=$(awk -v w="$W" -v s="$SCALE" 'BEGIN { v = int(w * s); print (v < 1 ? 1 : v) }')
OH=$(awk -v h="$H" -v s="$SCALE" 'BEGIN { v = int(h * s); print (v < 1 ? 1 : v) }')
head -c $((W * H * 2)) /dev/zero > "$TMP/black.raw"

# Streams one segment's kept frames through ffmpeg as rgb24 at the output size and rate.
emit_segment() {
    seg_start=$1; seg_end=$2; seg_fps=$3; orient=$4
    [ "$seg_start" -lt "$FIRST" ] && seg_start=$FIRST
    [ "$seg_end" -gt "$LAST" ] && seg_end=$LAST
    [ "$seg_start" -le "$seg_end" ] || return 0
    vf=
    [ "$orient" = panel_reversed ] && vf="hflip,vflip,"
    vf="${vf}fps=$FPS,scale=$OW:$OH:flags=neighbor"
    n=$seg_start
    while [ "$n" -le "$seg_end" ]; do
        f=$(printf '%s/frame-%06d.raw' "$TAKE" "$n")
        if [ "$DROP_BLACK" -eq 1 ] && cmp -s "$f" "$TMP/black.raw"; then :; else cat "$f"; fi
        n=$((n + 1))
    done |
        ffmpeg -v error -f rawvideo -pixel_format rgb565le -video_size "${W}x${H}" -framerate "$seg_fps" \
            -i - -vf "$vf" -f rawvideo -pix_fmt rgb24 -
}

{
    while read -r start fps orient; do
        printf '%s %s %s\n' "$start" "$fps" "$orient"
    done < "$TMP/segs.txt" |
        {
            have=0
            while read -r start fps orient; do
                if [ "$have" -eq 1 ]; then
                    emit_segment "$p_start" $((start - 1)) "$p_fps" "$p_orient" < /dev/null
                fi
                have=1; p_start=$start; p_fps=$fps; p_orient=$orient
            done
            emit_segment "$p_start" "$LAST" "$p_fps" "$p_orient" < /dev/null
        }
} |
    ffmpeg -v error -y -f rawvideo -pixel_format rgb24 -video_size "${OW}x${OH}" -framerate "$FPS" -i - \
        -c:v libwebp_anim -loop 0 -quality "$QUALITY" -f webp "$OUT"
