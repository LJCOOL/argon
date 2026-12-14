//! Reads a headphone jack that reports through an evdev switch.

/// Returns a reader for the input device named `opts.name`, whose switch clears on insertion when `opts.inverted`.
pub fn Jack(comptime Ops: type, comptime opts: struct { name: []const u8, inverted: bool }) type {
    return struct {
        var path_buf: [32]u8 = undefined;
        var path: ?[:0]const u8 = null;

        /// Decodes the switch bitmap; `SW_HEADPHONE_INSERT` is bit 2.
        pub fn inserted(bits: [8]u8) bool {
            return (bits[0] & (1 << 2) != 0) != opts.inverted;
        }

        /// Reports whether headphones are in; null when the device or its switch state is unreadable.
        pub fn read() ?bool {
            if (path == null) path = Ops.findByName(opts.name, &path_buf);
            const fd = Ops.open(path orelse return null) orelse {
                // The node moved or vanished; look it up again next time.
                path = null;
                return null;
            };
            defer Ops.close(fd);
            return inserted(Ops.switchBits(fd) orelse return null);
        }
    };
}
