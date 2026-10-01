//! Exercises ff behavior and regression cases.

const subject = @import("ff.zig");
const FF_FRAME_CAP = subject.FF_FRAME_CAP;
const FfMode = subject.FfMode;
const endHold = subject.endHold;
const engageHold = subject.engageHold;
const ffBadgeGlyph = subject.ffBadgeGlyph;
const resetState = subject.resetState;
const tapToggle = subject.tapToggle;

const testing = @import("std").testing;

test "resetState clears all FF state" {
    engageHold();
    tapToggle();
    resetState();
    try testing.expectEqual(false, (&subject.ff_active).*);
    try testing.expectEqual(FfMode.sticky, (&subject.ff_mode).*);
}

test "tap toggle flips sticky on" {
    resetState();
    tapToggle();
    try testing.expectEqual(true, (&subject.ff_active).*);
    try testing.expectEqual(FfMode.sticky, (&subject.ff_mode).*);
}

test "tap toggle flips sticky off" {
    resetState();
    tapToggle();
    tapToggle();
    try testing.expectEqual(false, (&subject.ff_active).*);
}

test "engageHold activates momentary" {
    resetState();
    engageHold();
    try testing.expectEqual(true, (&subject.ff_active).*);
    try testing.expectEqual(FfMode.momentary, (&subject.ff_mode).*);
}

test "endHold ends momentary" {
    resetState();
    engageHold();
    endHold();
    try testing.expectEqual(false, (&subject.ff_active).*);
}

test "sticky survives hold engage (OR-composition)" {
    resetState();
    tapToggle();
    engageHold();
    try testing.expectEqual(true, (&subject.ff_active).*);
    try testing.expectEqual(FfMode.momentary, (&subject.ff_mode).*);
    endHold();
    try testing.expectEqual(true, (&subject.ff_active).*);
    try testing.expectEqual(FfMode.sticky, (&subject.ff_mode).*);
}

test "FF_FRAME_CAP is the locked 4x cap" {
    try testing.expectEqual(@as(u32, 4), FF_FRAME_CAP);
}

test "ffBadgeGlyph distinguishes sticky from momentary" {
    try testing.expectEqualStrings("FF", ffBadgeGlyph(.sticky));
    try testing.expectEqualStrings("FF »", ffBadgeGlyph(.momentary));
}
