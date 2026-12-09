#!/bin/sh
# Fails when code outside the display owner touches the framebuffer: opening the fb device, sizing or panning its
# pages, or issuing the raw fb ioctls. A line may opt out with `// display-owner-exception: <reason>` on that line
# or the line directly above it.
# Usage: display_owner_check.sh [repo-root]
set -eu
root=${1:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
cd "$root"

# Whole files that are the display owner or a device GPU presenter composing into the fb it pans.
whole_file_allowed() {
    case "$1" in
        src/devices/display/*|src/platform/fb.zig) return 0 ;;
        src/devices/flip/flip_gfx_*|src/devices/brick/brick_gles_presenter.zig|src/devices/brick/de_session.zig) return 0 ;;
    esac
    return 1
}

pattern='\bfb_device\b|/dev/fb|FBIOPAN_DISPLAY|FBIOPUT_VSCREENINFO|setup(Multi|Double)Buffer|panToPage|\.pan\(|0x4601|0x4606'
test_files='(^|/)(test_[^/]*|[^/]*_test)\.zig:'
# Config field declarations and initialisers only name the path.
declarations='^[^:]*:[0-9]+:[[:space:]]*(\.fb_device = |fb_device: |(pub )?const fb_device = )'
comments='^[^:]*:[0-9]+:[[:space:]]*//'

status=0
hits=$(grep -rnE "$pattern" src --include='*.zig' | grep -vE "$test_files" | grep -vE "$comments" | grep -vE "$declarations" || true)
while IFS= read -r line; do
    [ -n "$line" ] || continue
    file=${line%%:*}
    rest=${line#*:}
    num=${rest%%:*}
    whole_file_allowed "$file" && continue
    case "$line" in *'// display-owner-exception:'*) continue ;; esac
    if [ "$num" -gt 1 ] && sed -n "$((num - 1))p" "$file" | grep -q '// display-owner-exception:'; then continue; fi
    printf '%s\n' "$line" >&2
    status=1
done <<HITS
$hits
HITS
[ "$status" -eq 0 ] || echo "display owner check: framebuffer access outside the display owner (add a display-owner-exception marker with a reason only for a tracked exception)" >&2
exit "$status"
