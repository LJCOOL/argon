//! Tracks quiet debounce for rapid launcher navigation.

/// Sets the quiet interval used to leave rapid-navigation mode.
pub const QUIET_DEBOUNCE_NS: i64 = 200_000_000;

/// Identifies the most recent rapid-navigation direction.
pub const Direction = enum { up, right, down, left };

/// Owns fast-mode state without clocks, allocation, or event dispatch.
pub const State = struct {
    active: bool = false,
    quiet_deadline_ns: i64 = 0,
    direction: ?Direction = null,

    /// Enters or rearms fast mode at a monotonic timestamp.
    pub fn enter(self: *State, now_ns: i64, direction: Direction) void {
        self.active = true;
        self.quiet_deadline_ns = now_ns + QUIET_DEBOUNCE_NS;
        self.direction = direction;
    }

    /// Returns true once, when quiet time has elapsed.
    pub fn settle(self: *State, now_ns: i64) bool {
        if (!self.active or now_ns < self.quiet_deadline_ns) return false;
        self.active = false;
        self.direction = null;
        return true;
    }

    /// Reports whether artwork may load now or must remain satisfied by cache.
    pub fn allowsArtLoad(self: State, already_cached: bool) bool {
        return already_cached or !self.active;
    }

    /// Clears rapid-navigation state after screen or input transitions.
    pub fn reset(self: *State) void {
        self.* = .{};
    }
};

/// Reports whether a changed artwork window may be requested during current scroll state.
pub fn shouldRequestArt(
    state: State,
    already_cached: bool,
    roms_ptr: usize,
    selected: usize,
    last_roms_ptr: usize,
    last_selected: usize,
) bool {
    return state.allowsArtLoad(already_cached) and
        (roms_ptr != last_roms_ptr or selected != last_selected);
}
