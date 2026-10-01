//! Exercises atlas behavior and regression cases.

const subject = @import("atlas.zig");
const FontStyle = subject.FontStyle;
const PixelPosition = subject.PixelPosition;
const PixelTarget = subject.PixelTarget;
const findAtlas = subject.findAtlas;
const getAtlas = subject.getAtlas;
const pixelTarget = subject.pixelTarget;
const setPixelTarget = subject.setPixelTarget;
const sourcePixelPosition = subject.sourcePixelPosition;
const sourceRectOrigin = subject.sourceRectOrigin;
const std = @import("std");

test "font roles select native atlas sizes at each offered scale" {
    const roles = [_]struct { style: FontStyle, units: u32 }{
        .{ .style = .regular, .units = 14 },
        .{ .style = .regular, .units = 16 },
        .{ .style = .bold, .units = 15 },
        .{ .style = .bold, .units = 16 },
        .{ .style = .bold, .units = 18 },
    };
    for ([_]u8{ 1, 2, 3 }) |scale| {
        for (roles) |role| {
            const pixels = role.units * @as(u32, scale);
            const selected = getAtlas(role.style, @floatFromInt(pixels));
            try std.testing.expectEqual(@as(u8, @intCast(pixels)), selected.header.font_size);
            try std.testing.expectEqual(@as(u16, 191), selected.header.glyph_count);
            try std.testing.expectEqual(@as(usize, selected.header.atlas_width) * selected.header.atlas_height, selected.pixels.len);
        }
    }
}

test "unsupported and fractional sizes have no atlas" {
    try std.testing.expect(findAtlas(.regular, 54) == null);
    try std.testing.expect(findAtlas(.bold, 42) == null);
    try std.testing.expect(findAtlas(.regular, 36.5) == null);
    try std.testing.expect(findAtlas(.bold, std.math.nan(f64)) == null);
}

test "logical pixel coordinates reach the same output in both presentation paths" {
    const width: u32 = 752;
    const height: u32 = 560;
    const logical = PixelPosition{ .x = 17, .y = 23 };

    const software_source = sourcePixelPosition(.software, width, height, logical.x, logical.y);
    const hardware_source = sourcePixelPosition(.hardware, width, height, logical.x, logical.y);

    try std.testing.expectEqual(PixelPosition{ .x = 734, .y = 536 }, software_source);
    try std.testing.expectEqual(logical, hardware_source);
    try std.testing.expectEqual(software_source, PixelPosition{
        .x = @as(i32, width) - hardware_source.x - 1,
        .y = @as(i32, height) - hardware_source.y - 1,
    });
    try std.testing.expectEqual(PixelPosition{ .x = 502, .y = 180 }, sourceRectOrigin(.software, width, height, 10, 20, 240, 360));
    try std.testing.expectEqual(PixelPosition{ .x = 10, .y = 20 }, sourceRectOrigin(.hardware, width, height, 10, 20, 240, 360));
}

test "active pixel target controls direct atlas placement" {
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);

    try std.testing.expectEqual(PixelTarget.software, previous_target);
    setPixelTarget(.hardware);
    try std.testing.expectEqual(PixelTarget.hardware, pixelTarget());
}

test "text preserves glyph coverage on a transparent foreground" {
    var pixels = [_]u32{0} ** (96 * 48);
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);
    setPixelTarget(.foreground);
    subject.drawText(getAtlas(.bold, 32), &pixels, 96, "Title", 0, 32, 0xffffffff);
    var antialiased = false;
    for (pixels) |pixel| {
        const alpha = pixel >> 24;
        if (alpha > 0 and alpha < 255) {
            antialiased = true;
            try std.testing.expectEqual(alpha * 0x00010101, pixel & 0x00ffffff);
        }
    }
    try std.testing.expect(antialiased);
}
