//! Tracks sticky and momentary fast-forward state.
const std = @import("std");

/// Caps fast-forward pacing at four times.
pub const FF_FRAME_CAP: u32 = 4;

/// Distinguishes persistent and held activation.
pub const FfMode = enum { sticky, momentary };

var ff_sticky: bool = false;

/// Tracks activation caused by holding.
pub var ff_momentary: bool = false;

/// Reports whether activation is active.
pub var ff_active: bool = false;

/// Reports the active badge mode.
pub var ff_mode: FfMode = .sticky;

/// Clears all activation and mode state.
pub fn resetState() void {
    ff_sticky = false;
    ff_momentary = false;
    ff_active = false;
    ff_mode = .sticky;
}

/// Toggles persistent fast-forward activation.
pub fn tapToggle() void {
    ff_sticky = !ff_sticky;
    sync();
}

/// Activates momentary fast-forward mode.
pub fn engageHold() void {
    ff_momentary = true;
    sync();
}

/// Releases momentary fast-forward mode.
pub fn endHold() void {
    ff_momentary = false;
    sync();
}

fn sync() void {
    ff_active = ff_sticky or ff_momentary;
    ff_mode = if (ff_momentary) .momentary else .sticky;
}

/// Returns badge text for a mode.
pub fn ffBadgeGlyph(mode: FfMode) []const u8 {
    return switch (mode) {
        .sticky => "FF",
        .momentary => "FF »",
    };
}

const testing = @import("std").testing;

test "resetState clears all FF state" {
    engageHold();
    tapToggle();
    resetState();
    try testing.expectEqual(false, ff_active);
    try testing.expectEqual(FfMode.sticky, ff_mode);
}

test "tap toggle flips sticky on" {
    resetState();
    tapToggle();
    try testing.expectEqual(true, ff_active);
    try testing.expectEqual(FfMode.sticky, ff_mode);
}

test "tap toggle flips sticky off" {
    resetState();
    tapToggle();
    tapToggle();
    try testing.expectEqual(false, ff_active);
}

test "engageHold activates momentary" {
    resetState();
    engageHold();
    try testing.expectEqual(true, ff_active);
    try testing.expectEqual(FfMode.momentary, ff_mode);
}

test "endHold ends momentary" {
    resetState();
    engageHold();
    endHold();
    try testing.expectEqual(false, ff_active);
}

test "sticky survives hold engage (OR-composition)" {
    resetState();
    tapToggle();
    engageHold();
    try testing.expectEqual(true, ff_active);
    try testing.expectEqual(FfMode.momentary, ff_mode);
    endHold();
    try testing.expectEqual(true, ff_active);
    try testing.expectEqual(FfMode.sticky, ff_mode);
}

test "FF_FRAME_CAP is the locked 4x cap" {
    try testing.expectEqual(@as(u32, 4), FF_FRAME_CAP);
}

test "ffBadgeGlyph distinguishes sticky from momentary" {
    try testing.expectEqualStrings("FF", ffBadgeGlyph(.sticky));
    try testing.expectEqualStrings("FF »", ffBadgeGlyph(.momentary));
}
