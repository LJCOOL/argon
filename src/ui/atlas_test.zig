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

const PanelOrientation = subject.TestAccess.device.PanelOrientation;

test "source positions follow panel order for every orientation" {
    inline for ([_]PanelOrientation{ .rotated_180, .upright }) |panel| {
        const rotated = panel == .rotated_180;
        const software = subject.sourcePixelPositionFor(panel, .software, 752, 560, 17, 23);
        try std.testing.expectEqual(if (rotated) PixelPosition{ .x = 734, .y = 536 } else PixelPosition{ .x = 17, .y = 23 }, software);
        try std.testing.expectEqual(PixelPosition{ .x = 17, .y = 23 }, subject.sourcePixelPositionFor(panel, .hardware, 752, 560, 17, 23));
        try std.testing.expectEqual(PixelPosition{ .x = 17, .y = 23 }, subject.sourcePixelPositionFor(panel, .foreground, 752, 560, 17, 23));
        const origin = subject.sourceRectOriginFor(panel, .software, 752, 560, 10, 20, 240, 360);
        try std.testing.expectEqual(if (rotated) PixelPosition{ .x = 502, .y = 180 } else PixelPosition{ .x = 10, .y = 20 }, origin);
        try std.testing.expectEqual(PixelPosition{ .x = 10, .y = 20 }, subject.sourceRectOriginFor(panel, .hardware, 752, 560, 10, 20, 240, 360));
    }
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

test "text lands on the panel side that matches each orientation" {
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);
    inline for ([_]PanelOrientation{ .rotated_180, .upright }) |panel| {
        const rotated = panel == .rotated_180;
        var pixels = [_]u32{0} ** (96 * 48);
        setPixelTarget(.software);
        subject.TestAccess.drawTextRouted(panel, getAtlas(.bold, 32), &pixels, 96, "Ti", 4, 32, 0xffffffff, null, null, null, null, 255);
        const bounds = drawnBounds(&pixels, 96).?;
        if (rotated) try std.testing.expect(bounds.min_x >= 48) else try std.testing.expect(bounds.max_x < 48);

        var hardware = [_]u32{0} ** (96 * 48);
        setPixelTarget(.hardware);
        subject.TestAccess.drawTextRouted(panel, getAtlas(.bold, 32), &hardware, 96, "Ti", 4, 32, 0xffffffff, null, null, null, null, 255);
        try std.testing.expect(drawnBounds(&hardware, 96).?.max_x < 48);
    }
}

test "clipped text keeps its logical bounds in every orientation" {
    const previous_target = pixelTarget();
    defer setPixelTarget(previous_target);
    setPixelTarget(.software);
    inline for ([_]PanelOrientation{ .rotated_180, .upright }) |panel| {
        var pixels = [_]u32{0} ** (96 * 48);
        subject.TestAccess.drawTextRouted(panel, getAtlas(.bold, 32), &pixels, 96, "Title", 4, 32, 0xffffffff, 0, 20, 0, 48, 255);
        const bounds = drawnBounds(&pixels, 96).?;
        if (panel == .rotated_180) try std.testing.expect(bounds.min_x >= 76) else try std.testing.expect(bounds.max_x < 20);
    }
}

test "panel transform maps drawing coordinates only for a reversed panel" {
    const z2d = subject.TestAccess.z2d;
    var surface = try z2d.Surface.init(.image_surface_argb, std.testing.allocator, 16, 8);
    defer surface.deinit(std.testing.allocator);
    inline for ([_]PanelOrientation{ .rotated_180, .upright }) |panel| {
        var ctx = z2d.Context.init(std.testing.io, std.testing.allocator, &surface);
        defer ctx.deinit();
        subject.applyPanelTransformFor(panel, &ctx, 16, 8);
        var x: f64 = 3;
        var y: f64 = 2;
        ctx.getTransformation().userToDevice(&x, &y);
        try std.testing.expectApproxEqAbs(if (panel == .rotated_180) 13.0 else 3.0, x, 1e-9);
        try std.testing.expectApproxEqAbs(if (panel == .rotated_180) 6.0 else 2.0, y, 1e-9);
    }
}
