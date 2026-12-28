//! Exercises display effect behavior and regression cases.

const subject = @import("display_effect.zig");
const DisplayEffect = subject.DisplayEffect;
const fromString = subject.fromString;
const label = subject.label;
const lcdGridBoundary = subject.lcdGridBoundary;
const lcdGridCellsPerPeriod = subject.lcdGridCellsPerPeriod;
const lcdOverlayPixel = subject.lcdOverlayPixel;
const next = subject.next;
const previous = subject.previous;
const std = @import("std");
const toString = subject.toString;

test "display effect mode values match the scaler ABI" {
    try std.testing.expectEqual(@as(u32, 0), @intFromEnum(DisplayEffect.off));
    try std.testing.expectEqual(@as(u32, 1), @intFromEnum(DisplayEffect.crt));
    try std.testing.expectEqual(@as(u32, 2), @intFromEnum(DisplayEffect.lcd));
}

test "display effect strings expose only the supported modes" {
    try std.testing.expectEqual(DisplayEffect.off, fromString("off"));
    try std.testing.expectEqual(DisplayEffect.lcd, fromString("lcd"));
    try std.testing.expectEqual(DisplayEffect.crt, fromString("scanlines"));
    try std.testing.expectEqual(DisplayEffect.crt, fromString("crt"));
    try std.testing.expectEqual(DisplayEffect.off, fromString("unsupported"));
    try std.testing.expectEqual(DisplayEffect.off, fromString("unknown"));
    try std.testing.expectEqualStrings("off", toString(.off));
    try std.testing.expectEqualStrings("crt", toString(.crt));
    try std.testing.expectEqualStrings("lcd", toString(.lcd));
    try std.testing.expectEqualStrings("Off", label(.off));
    try std.testing.expectEqualStrings("CRT", label(.crt));
    try std.testing.expectEqualStrings("LCD", label(.lcd));
}

test "effect values cycle off CRT and LCD" {
    try std.testing.expectEqual(DisplayEffect.crt, next(.off));
    try std.testing.expectEqual(DisplayEffect.lcd, next(.crt));
    try std.testing.expectEqual(DisplayEffect.off, next(.lcd));
    try std.testing.expectEqual(DisplayEffect.lcd, previous(.off));
    try std.testing.expectEqual(DisplayEffect.off, previous(.crt));
    try std.testing.expectEqual(DisplayEffect.crt, previous(.lcd));
}

test "LCD overlay encodes RGB stripes and mesh attenuation" {
    try std.testing.expectEqual(@as(u32, 0x1600ff00), lcdOverlayPixel(1, 1, false, false));
    try std.testing.expectEqual(@as(u32, 0x160000ff), lcdOverlayPixel(2, 1, false, false));
    try std.testing.expectEqual(@as(u32, 0x16ff0000), lcdOverlayPixel(3, 1, false, false));
    try std.testing.expectEqual(@as(u32, 0x28000000), lcdOverlayPixel(3, 1, true, false));
    try std.testing.expectEqual(@as(u32, 0x38000000), lcdOverlayPixel(3, 1, true, true));
}

test "LCD grid periods follow source scale" {
    try std.testing.expectEqual(@as(u32, 3), lcdGridCellsPerPeriod(320, 320));
    try std.testing.expectEqual(@as(u32, 2), lcdGridCellsPerPeriod(320, 640));
    try std.testing.expectEqual(@as(u32, 1), lcdGridCellsPerPeriod(160, 640));
}

test "LCD grid boundaries follow mapped source groups" {
    const mapped = [_]u32{ 0, 0, 1, 1, 2, 2, 3, 3 };
    try std.testing.expect(lcdGridBoundary(mapped[0..], 0, 2));
    try std.testing.expect(!lcdGridBoundary(mapped[0..], 2, 2));
    try std.testing.expect(lcdGridBoundary(mapped[0..], 4, 2));
    try std.testing.expect(!lcdGridBoundary(mapped[0..], 6, 2));
}

test "CRT beam gaps repeat within every enlarged source row" {
    const first = subject.crtBeamCoverage(2, 8, 0);
    const center = subject.crtBeamCoverage(2, 8, 1);
    try std.testing.expect(first > center);
    for (0..4) |row| {
        try std.testing.expectEqual(subject.crtBeamCoverage(2, 8, @intCast(row)), subject.crtBeamCoverage(2, 8, @intCast(row + 4)));
    }
    try std.testing.expectEqual(@as(u8, 0), subject.crtBeamCoverage(240, 240, 10));
    try std.testing.expectEqual(@as(u8, 0), subject.crtBeamCoverage(480, 240, 10));
}

test "CRT software attenuation doubles coverage into gain" {
    try std.testing.expectEqual(@as(u32, 0xff7f7f7f), subject.attenuatePixelCoverage(0xffffffff, 64));
    try std.testing.expectEqual(@as(u32, 0xff000000), subject.attenuatePixelCoverage(0xffff0000, 128));
    try std.testing.expectEqual(@as(u32, 0xff000000), subject.attenuatePixelCoverage(0xffffffff, 200));
    try std.testing.expectEqual(@as(u32, 0xff123456), subject.attenuatePixelCoverage(0xff123456, 0));
}

test "CRT coverage cache invalidates on source destination and visible row changes" {
    var cache: subject.CrtBeamCache(8) = .{};
    try std.testing.expectEqualSlices(u8, &.{ 75, 11, 11, 75 }, cache.prepare(1, 4, 4).?);
    try std.testing.expectEqualSlices(u8, &.{ 75, 11, 11, 75 }, cache.prepare(1, 4, 4).?);
    try std.testing.expectEqualSlices(u8, &.{ 43, 43, 43, 43 }, cache.prepare(2, 4, 4).?);
    try std.testing.expectEqualSlices(u8, &.{ 75, 11, 11, 75, 75, 11, 11, 75 }, cache.prepare(2, 8, 8).?);
    try std.testing.expectEqualSlices(u8, &.{ 75, 11 }, cache.prepare(2, 8, 2).?);
    try std.testing.expect(cache.prepare(2, 10, 10) == null);
    try std.testing.expect(cache.prepare(0, 4, 4) == null);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0 }, cache.prepare(4, 2, 2).?);
}

test "native effect comes from the system package name" {
    try std.testing.expectEqual(DisplayEffect.lcd, subject.nativeEffect("lcd"));
    try std.testing.expectEqual(DisplayEffect.off, subject.nativeEffect(null));
    try std.testing.expectEqual(DisplayEffect.off, subject.nativeEffect("crt"));
    try std.testing.expectEqual(DisplayEffect.off, subject.nativeEffect("unsupported"));
}

test "system effect cycling stays within the native effect" {
    try std.testing.expectEqual(DisplayEffect.lcd, subject.nextForSystem(.off, .lcd));
    try std.testing.expectEqual(DisplayEffect.off, subject.nextForSystem(.lcd, .lcd));
    try std.testing.expectEqual(DisplayEffect.lcd, subject.previousForSystem(.off, .lcd));
    try std.testing.expectEqual(DisplayEffect.off, subject.previousForSystem(.lcd, .lcd));
    try std.testing.expectEqual(DisplayEffect.off, subject.forSystem(.crt, .lcd));
    try std.testing.expectEqual(DisplayEffect.off, subject.nextForSystem(.off, .off));
    try std.testing.expectEqual(DisplayEffect.off, subject.forSystem(.lcd, .off));
}

test "LCD stripes split each source pixel into red, green, blue" {
    const four_x = [_]u32{ 0, 0, 0, 0, 1, 1, 1, 1 };
    const expected_four = [_]u32{ 0, 0, 1, 2, 0, 0, 1, 2 };
    for (expected_four, 0..) |stripe, index| try std.testing.expectEqual(stripe, subject.lcdStripeColumn(&four_x, index));
    const three_x = [_]u32{ 5, 5, 5, 6, 6, 6 };
    const expected_three = [_]u32{ 0, 1, 2, 0, 1, 2 };
    for (expected_three, 0..) |stripe, index| try std.testing.expectEqual(stripe, subject.lcdStripeColumn(&three_x, index));
}

test "scaled LCD stripes match lookup stripes for whole multiples" {
    const expected = [_]u32{ 0, 0, 1, 2, 0, 0, 1, 2 };
    for (expected, 0..) |stripe, index| try std.testing.expectEqual(stripe, subject.lcdStripeColumnScaled(160, 640, @intCast(index)));
}
