//! Reads the analog sticks' positions straight from the gamepad, beside the merged key events.

const config = @import("../config.zig");
const translate = @import("input_translate.zig");
const sticks = @import("sticks.zig");

/// Spaces lookups of a missing gamepad, in milliseconds.
pub const retry_ms = 1000;

/// Returns a reader for the sticks `layout` names on its player device.
pub fn StickReader(comptime Ops: type, comptime layout: translate.Layout) type {
    const axes = layout.sticks.?.axes();
    const gamepad = for (layout.sources) |s| {
        if (s.source == .player) break s.name;
    } else unreachable;
    return struct {
        var fd: ?i32 = null;
        var retry_at_ms: i64 = 0;

        /// Reads both sticks from the gamepad, which stays open until `close`.
        /// Null when the gamepad is missing; a lookup repeats at most once every `retry_ms`.
        pub fn read() ?config.StickPositions {
            const pad = fd orelse open() orelse return null;
            var positions: [4]i16 = undefined;
            for (axes, &positions) |axis, *position| {
                const state = Ops.readAxis(pad, axis.code) orelse {
                    close();
                    return null;
                };
                position.* = sticks.scale(state, axis.invert);
            }
            return .{ .left_x = positions[0], .left_y = positions[1], .right_x = positions[2], .right_y = positions[3] };
        }

        /// Closes the gamepad `read` opened.
        pub fn close() void {
            if (fd) |open_fd| Ops.close(open_fd);
            fd = null;
        }

        fn open() ?i32 {
            const now_ms = Ops.nowMs();
            if (now_ms < retry_at_ms) return null;
            retry_at_ms = now_ms + retry_ms;
            var path_buf: [32]u8 = undefined;
            fd = Ops.open(Ops.findByName(gamepad, &path_buf) orelse return null);
            return fd;
        }
    };
}
