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

test "every pixel target stores logical coordinates" {
    const width: u32 = 752;
    const height: u32 = 560;
    const logical = PixelPosition{ .x = 17, .y = 23 };
    try std.testing.expectEqual(logical, sourcePixelPosition(.hardware, width, height, logical.x, logical.y));
    try std.testing.expectEqual(logical, sourcePixelPosition(.foreground, width, height, logical.x, logical.y));
    try std.testing.expectEqual(PixelPosition{ .x = 10, .y = 20 }, sourceRectOrigin(.hardware, width, height, 10, 20, 240, 360));
}

test "active pixel target controls direct atlas placement" {
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);

    try std.testing.expectEqual(PixelTarget.hardware, previous_target);
    setPixelTarget(.foreground);
    try std.testing.expectEqual(PixelTarget.foreground, pixelTarget());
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

test "saved Roboto selects readable regular and bold atlases at every interface size" {
    defer subject.setFont(.exo2);
    subject.setFont(subject.fontFromName("roboto"));
    try std.testing.expectEqual(subject.Font.roboto, subject.currentFont());
    for ([_]u8{ 14, 16, 28, 32, 36, 42, 48 }) |size| {
        const selected = getAtlas(.regular, @floatFromInt(size));
        const glyph = subject.getGlyph(selected, 'A').?;
        try std.testing.expect(glyph.bitmap_w > 0);
        try std.testing.expect(glyph.bitmap_h > 0);
        try std.testing.expect(subject.measureText(selected, "Preferences") > 0);
    }
    for ([_]u8{ 15, 16, 18, 28, 30, 32, 36, 45, 48, 54 }) |size| {
        const selected = getAtlas(.bold, @floatFromInt(size));
        try std.testing.expect(subject.getGlyph(selected, 'A').?.bitmap_w > 0);
    }
    try std.testing.expect(!std.mem.eql(u8, getAtlas(.regular, 32).pixels, getAtlas(.bold, 32).pixels));
    try std.testing.expect(findAtlas(.regular, 54) == null);
    try std.testing.expect(findAtlas(.bold, 42) == null);
}

test "Roboto titles use slanted bold glyphs" {
    defer subject.setFont(.exo2);
    subject.setFont(.roboto);
    const selected = getAtlas(.bold, 48);
    const glyph = subject.getGlyph(selected, 'I').?;
    var top_sum: usize = 0;
    var top_count: usize = 0;
    var bottom_sum: usize = 0;
    var bottom_count: usize = 0;
    for (0..glyph.bitmap_w) |x| {
        const top = (@as(usize, glyph.bitmap_y) * selected.header.atlas_width) + glyph.bitmap_x + x;
        const bottom = (@as(usize, glyph.bitmap_y + glyph.bitmap_h - 1) * selected.header.atlas_width) + glyph.bitmap_x + x;
        if (selected.pixels[top] > 32) {
            top_sum += x;
            top_count += 1;
        }
        if (selected.pixels[bottom] > 32) {
            bottom_sum += x;
            bottom_count += 1;
        }
    }
    try std.testing.expect(top_count > 0 and bottom_count > 0);
    try std.testing.expect(top_sum / top_count > bottom_sum / bottom_count + 2);
}

test "saved Iosevka selects readable regular and bold atlases at every interface size" {
    defer subject.setFont(.exo2);
    subject.setFont(subject.fontFromName("iosevka"));
    try std.testing.expectEqualStrings("iosevka", @tagName(subject.currentFont()));
    for ([_]u8{ 14, 16, 28, 32, 36, 42, 48 }) |size| {
        const selected = getAtlas(.regular, @floatFromInt(size));
        const glyph = subject.getGlyph(selected, 'A').?;
        try std.testing.expect(glyph.bitmap_w > 0);
        try std.testing.expect(glyph.bitmap_h > 0);
        try std.testing.expect(subject.measureText(selected, "Preferences") > 0);
    }
    for ([_]u8{ 15, 16, 18, 28, 30, 32, 36, 45, 48, 54 }) |size| {
        const selected = getAtlas(.bold, @floatFromInt(size));
        try std.testing.expect(subject.getGlyph(selected, 'A').?.bitmap_w > 0);
    }
    try std.testing.expect(!std.mem.eql(u8, getAtlas(.regular, 32).pixels, getAtlas(.bold, 32).pixels));
    try std.testing.expect(findAtlas(.regular, 54) == null);
    try std.testing.expect(findAtlas(.bold, 42) == null);
}

test "Iosevka uses equal advances for narrow and wide letters" {
    defer subject.setFont(.exo2);
    subject.setFont(subject.fontFromName("iosevka"));
    const selected = getAtlas(.regular, 32);
    try std.testing.expectApproxEqAbs(subject.measureText(selected, "iii"), subject.measureText(selected, "WWW"), 0.01);
}

const TextBounds = struct { min_x: usize, max_x: usize };

fn drawnBounds(pixels: []const u32, width: usize) ?TextBounds {
    var bounds: ?TextBounds = null;
    for (pixels, 0..) |pixel, index| {
        if (pixel == 0) continue;
        const x = index % width;
        if (bounds) |*b| {
            b.min_x = @min(b.min_x, x);
            b.max_x = @max(b.max_x, x);
        } else bounds = .{ .min_x = x, .max_x = x };
    }
    return bounds;
}

test "text lands upright on the left of the logical surface" {
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);
    var pixels = [_]u32{0} ** (96 * 48);
    setPixelTarget(.hardware);
    subject.TestAccess.drawTextRouted(getAtlas(.bold, 32), &pixels, 96, "Ti", 4, 32, 0xffffffff, null, null, null, null, 255);
    try std.testing.expect(drawnBounds(&pixels, 96).?.max_x < 48);
}

test "clipped text keeps its logical bounds" {
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);
    setPixelTarget(.hardware);
    var pixels = [_]u32{0} ** (96 * 48);
    subject.TestAccess.drawTextRouted(getAtlas(.bold, 32), &pixels, 96, "Title", 4, 32, 0xffffffff, 0, 20, 0, 48, 255);
    try std.testing.expect(drawnBounds(&pixels, 96).?.max_x < 20);
}
