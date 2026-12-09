#!/bin/sh
# Fails when code outside the display owner opens config.fb_device or issues FBIOPAN_DISPLAY / FBIOPUT_VSCREENINFO.
# Usage: display_owner_check.sh [repo-root]
set -eu
root=${1:-$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)}
cd "$root"

allowed() {
    case "$1" in
        # The display owner and the low-level fb helpers it is built on.
        src/devices/display/*|src/platform/fb.zig) return 0 ;;
        # Device GPU presenters and Brick display-engine sessions pan the same fb they composite into.
        src/devices/flip/flip_gfx_*|src/devices/brick/brick_gles_presenter.zig|src/devices/brick/de_session.zig) return 0 ;;
        # The device module hands config.fb_device to the display owner and reads the Flip fb physical base for the rotator.
        src/devices/device.zig|src/devices/flip.zig) return 0 ;;
        # XU presenters keep a private display-owner mapping of the fb (open through Display.open).
        src/devices/xu_mini_m/fb_presenter.zig|src/devices/xu_mini_m/fb_frame_presenter.zig) return 0 ;;
        # Launcher: multi-page setup and vsync/GPU-presenter fd must exist before openDisplay sees the page layout.
        src/launcher/main.zig) return 0 ;;
        # Daemon: read-only yoffset poll for the presenter hand-back handshake, and the lid-open unblank ioctl.
        src/launcher/power/power.zig|src/launcher/power/daemon.zig) return 0 ;;
        # Runner: owns the fb fd for the blit worker, mmap and the non-double-buffer pan fallback.
        src/runner/video/video_display.zig) return 0 ;;
        # Updater: passes the path straight to Display.open.
        src/updater/ui.zig) return 0 ;;
    esac
    return 1
}

status=0
hits=$(grep -rnE 'config\.fb_device|FBIOPAN_DISPLAY|FBIOPUT_VSCREENINFO' src --include='*.zig' \
    | grep -vE '^[^:]*(_test|/test_[^/]*)\.zig:' \
    | grep -vE '^[^:]*:[0-9]+:[[:space:]]*//' || true)
[ -z "$hits" ] || while IFS= read -r line; do
    file=${line%%:*}
    allowed "$file" || printf '%s\n' "$line"
done <<HITS > "${TMPDIR:-/tmp}/display_owner_check.$$"
$hits
HITS
out="${TMPDIR:-/tmp}/display_owner_check.$$"
if [ -s "$out" ]; then
    echo "display owner check: framebuffer access outside the display owner:" >&2
    cat "$out" >&2
    status=1
fi
rm -f "$out"
exit "$status"
