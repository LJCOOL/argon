//! Rotates the GPU presenter's three output buffers so none is rendered while it may still be
//! scanned out: a replaced buffer stays retiring until the vblank after its replacement.

/// Names where one output buffer is in its cycle.
pub const State = enum { free, rendering, shown, retiring };

/// Tracks the three output buffers.
pub const Rotation = struct {
    states: [3]State = @splat(.free),

    /// Hands out a free buffer for rendering, or null when none is safe to write.
    pub fn next(self: *Rotation) ?u2 {
        for (&self.states, 0..) |*s, i| if (s.* == .free) {
            s.* = .rendering;
            return @intCast(i);
        };
        return null;
    }

    /// Returns an unshown buffer to the free set.
    pub fn cancel(self: *Rotation, idx: u2) void {
        self.states[idx] = .free;
    }

    /// Records that `idx` is now on screen; the buffer it replaced starts retiring.
    pub fn committed(self: *Rotation, idx: u2) void {
        for (&self.states) |*s| if (s.* == .shown) {
            s.* = .retiring;
        };
        self.states[idx] = .shown;
    }

    /// Frees every retiring buffer once a vblank has latched its replacement.
    pub fn vblank(self: *Rotation) void {
        for (&self.states) |*s| if (s.* == .retiring) {
            s.* = .free;
        };
    }
};
