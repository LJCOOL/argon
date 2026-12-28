//! Names what asking the launcher for the screen at power-off came to.

/// Tells the power daemon who draws the power-off animation, and is logged by name.
pub const HandBack = enum {
    /// The launcher drew on fb0 all along; the daemon animates.
    not_needed,
    /// The launcher put its frame back into fb0; the daemon animates.
    frame_returned,
    /// The launcher played the animation on its own screen and released the panel.
    animation_played,
    /// The launcher kept the screen past the time allowed.
    no_answer,
    /// The screen or the launcher could not be reached.
    failed,
};

/// Writes one line to the power daemon's log.
pub const LogFn = *const fn (message: []const u8) void;
