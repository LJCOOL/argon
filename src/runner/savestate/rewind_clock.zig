//! Counts a game's play time, which orders and ages its rewind states without the device clock.

const std = @import("std");

/// Identifies one rewind state by its play time in milliseconds; 0 is invalid.
pub const RewindId = u64;

/// Play time between two rewind states.
const interval_ns: u64 = 30 * std.time.ns_per_s;

/// Counts real time while the game runs, and reports when the next rewind state is due.
pub const PlayClock = struct {
    /// Play time from earlier sessions.
    base_ms: u64,
    /// Play time counted in this session.
    played_ns: u64 = 0,
    /// Play time since the last due state or interval restart.
    since_due_ns: u64 = 0,
    /// Monotonic time of the last tick; null while paused.
    last_tick_ns: ?u64 = null,

    /// Starts at the larger value, so a missing or stale saved time never puts a state in the future.
    pub fn init(saved_ms: ?u64, newest: ?RewindId) PlayClock {
        return .{ .base_ms = @max(saved_ms orelse 0, newest orelse 0) };
    }

    /// Counts the time since the previous tick and reports whether a state is due.
    pub fn tick(self: *PlayClock, now_ns: u64) bool {
        const elapsed_ns = now_ns -| (self.last_tick_ns orelse now_ns);
        self.last_tick_ns = now_ns;
        self.played_ns += elapsed_ns;
        self.since_due_ns += elapsed_ns;
        if (self.since_due_ns < interval_ns) return false;
        self.since_due_ns = 0;
        return true;
    }

    /// Stops counting until the next tick.
    pub fn pause(self: *PlayClock) void {
        self.last_tick_ns = null;
    }

    /// Makes the next state due a full interval from the last tick.
    pub fn restartInterval(self: *PlayClock) void {
        self.since_due_ns = 0;
    }

    /// Reports the game's total play time.
    pub fn playMs(self: *const PlayClock) u64 {
        return self.base_ms +| self.played_ns / std.time.ns_per_ms;
    }
};

/// Words a rewind state's age, rounded down to whole seconds.
pub fn ageText(buf: []u8, age_ms: u64) []const u8 {
    const seconds = age_ms / std.time.ms_per_s;
    const text = if (seconds == 0)
        "JUST NOW"
    else if (seconds == 1)
        "1 SECOND AGO"
    else if (seconds < 60)
        std.fmt.bufPrint(buf, "{d} SECONDS AGO", .{seconds})
    else
        std.fmt.bufPrint(buf, "{d} MIN {d} SEC AGO", .{ seconds / 60, seconds % 60 });
    return text catch "REWIND";
}
