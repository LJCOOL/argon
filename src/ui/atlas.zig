//! Provides glyph atlases and text rendering.

const std = @import("std");
const z2d = @import("z2d");
const device = @import("device");
const panel_order = device.panel_order;

/// Selects whether launcher pixels are prepared for software or hardware presentation.
pub const PixelTarget = enum {
    /// Stores pixels in panel scan order for direct software presentation.
    software,
    /// Stores logical pixels for hardware presentation to reorder.
    hardware,
    /// Stores unrotated premultiplied pixels for foreground composition.
    foreground,
};

/// Identifies one pixel position in a launcher surface.
pub const PixelPosition = struct {
    /// Gives the horizontal pixel coordinate.
    x: i32,
    /// Gives the vertical pixel coordinate.
    y: i32,
};

var active_pixel_target: PixelTarget = .software;

/// Selects the target orientation used by direct launcher pixel helpers.
pub fn setPixelTarget(target: PixelTarget) void {
    active_pixel_target = target;
}

/// Reports the target orientation used by direct launcher pixel helpers.
pub fn pixelTarget() PixelTarget {
    return active_pixel_target;
}

/// Maps a logical pixel to its source position for the selected presentation target.
pub fn sourcePixelPosition(target: PixelTarget, screen_width: u32, screen_height: u32, logical_x: i32, logical_y: i32) PixelPosition {
    return sourcePixelPositionFor(device.config.panel_orientation, target, screen_width, screen_height, logical_x, logical_y);
}

/// Maps a logical pixel to its source position on a panel with the given orientation.
pub fn sourcePixelPositionFor(comptime panel: device.PanelOrientation, target: PixelTarget, screen_width: u32, screen_height: u32, logical_x: i32, logical_y: i32) PixelPosition {
    return sourceRectOriginFor(panel, target, screen_width, screen_height, logical_x, logical_y, 1, 1);
}

/// Maps a logical rectangle's top-left origin to its source position.
pub fn sourceRectOrigin(target: PixelTarget, screen_width: u32, screen_height: u32, logical_x: i32, logical_y: i32, rect_width: u32, rect_height: u32) PixelPosition {
    return sourceRectOriginFor(device.config.panel_orientation, target, screen_width, screen_height, logical_x, logical_y, rect_width, rect_height);
}

/// Maps a logical rectangle's top-left origin on a panel with the given orientation.
pub fn sourceRectOriginFor(comptime panel: device.PanelOrientation, target: PixelTarget, screen_width: u32, screen_height: u32, logical_x: i32, logical_y: i32, rect_width: u32, rect_height: u32) PixelPosition {
    if (target != .software) return .{ .x = logical_x, .y = logical_y };
    return .{
        .x = panel_order.spanStart(panel, logical_x, rect_width, screen_width),
        .y = panel_order.spanStart(panel, logical_y, rect_height, screen_height),
    };
}

/// Transforms a drawing context so software targets draw in panel order.
pub fn applyPanelTransform(ctx: *z2d.Context, screen_width: u32, screen_height: u32) void {
    applyPanelTransformFor(device.config.panel_orientation, ctx, screen_width, screen_height);
}

/// Transforms a drawing context for a panel with the given orientation.
pub fn applyPanelTransformFor(comptime panel: device.PanelOrientation, ctx: *z2d.Context, screen_width: u32, screen_height: u32) void {
    if (comptime panel_order.reversesRows(panel)) {
        ctx.translate(@floatFromInt(screen_width), @floatFromInt(screen_height));
        ctx.rotate(std.math.pi);
    }
}

/// Describes an atlas asset's binary header.
pub const AtlasHeader = extern struct {
    /// Identifies an atlas with `ATLS`.
    magic: [4]u8,
    /// Identifies the supported atlas format version.
    version: u8,
    /// Records source font size in pixels.
    font_size: u8,
    /// Gives the atlas pixel width.
    atlas_width: u16,
    /// Gives the atlas pixel height.
    atlas_height: u16,
    /// Counts glyph metrics in the table.
    glyph_count: u16,
    /// Gives each glyph cell width.
    cell_width: u16,
    /// Gives each glyph cell height.
    cell_height: u16,
    /// Counts columns in the glyph grid.
    grid_cols: u16,
    /// Counts rows in the glyph grid.
    grid_rows: u16,
    /// Gives the glyph metrics byte offset.
    metrics_offset: u32,
    /// Gives the grayscale pixel byte offset.
    pixel_offset: u32,
};

/// Describes one glyph's metrics and bounds.
pub const GlyphMetric = struct {
    /// Identifies the glyph's Unicode codepoint.
    codepoint: u32,
    /// Advances the pen after drawing.
    advance_width: f32,
    /// Offsets bitmap horizontally from pen.
    bearing_x: f32,
    /// Offsets the bitmap vertically from baseline.
    bearing_y: f32,
    /// Locates bitmap's left edge in pixels.
    bitmap_x: u16,
    /// Locates bitmap's top edge in pixels.
    bitmap_y: u16,
    /// Gives the bitmap width in pixels.
    bitmap_w: u8,
    /// Gives the bitmap height in pixels.
    bitmap_h: u8,
};

/// Stores kerning adjustment for two codepoints.
pub const KerningPair = struct {
    /// Identifies the preceding codepoint.
    left: u16,
    /// Identifies the following codepoint.
    right: u16,
    /// Adjusts horizontal advance in font pixels.
    x_advance: f32,
};

/// Views one compile-time embedded atlas asset.
pub const Atlas = struct {
    /// Stores the validated binary header.
    header: AtlasHeader,
    /// References immutable glyph metrics.
    metrics: []const GlyphMetric,
    /// References immutable kerning pairs.
    kerning: []const KerningPair,
    /// References immutable alpha pixels.
    pixels: []const u8,
};

const metrics_entry_size = 22;

fn readU16(data: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, data[offset..][0..2], .little);
}

fn readU32(data: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, data[offset..][0..4], .little);
}

fn readF32(data: []const u8, offset: usize) f32 {
    return @as(f32, @bitCast(readU32(data, offset)));
}

/// Validates atlas data at compile time.
pub fn loadAtlas(comptime data: []const u8) Atlas {
    @setEvalBranchQuota(100000);
    if (data.len < 32) @compileError("atlas file is too small for header");
    if (!std.mem.eql(u8, data[0..4], "ATLS")) @compileError("atlas magic bytes must be 'ATLS'");
    if (data[4] != 1) @compileError("unsupported atlas version");

    const header = AtlasHeader{
        .magic = data[0..4].*,
        .version = data[4],
        .font_size = data[5],
        .atlas_width = readU16(data, 6),
        .atlas_height = readU16(data, 8),
        .glyph_count = readU16(data, 10),
        .cell_width = readU16(data, 12),
        .cell_height = readU16(data, 14),
        .grid_cols = readU16(data, 16),
        .grid_rows = readU16(data, 18),
        .metrics_offset = readU32(data, 20),
        .pixel_offset = readU32(data, 24),
    };

    const metrics_offset = header.metrics_offset;
    const pixel_offset = header.pixel_offset;
    const glyph_count = header.glyph_count;

    if (metrics_offset < 32) @compileError("atlas metrics offset is too small");
    if (pixel_offset < metrics_offset) @compileError("atlas pixel offset precedes metrics offset");

    const metrics_size = @as(usize, glyph_count) * metrics_entry_size;
    const kerning_offset = @as(usize, metrics_offset) + metrics_size;
    if (kerning_offset + 4 > data.len) @compileError("atlas kerning count is out of bounds");

    const pair_count = readU32(data, kerning_offset);
    const expected_pixel_offset = kerning_offset + 4 + (@as(usize, pair_count) * 8);
    if (pixel_offset != expected_pixel_offset) @compileError("atlas pixel offset does not match kerning table size");

    const pixel_len = @as(usize, header.atlas_width) * @as(usize, header.atlas_height);
    if (data.len - pixel_offset != pixel_len) @compileError("atlas pixel data size does not match atlas dimensions");

    const metrics: [glyph_count]GlyphMetric = blk: {
        var tmp: [glyph_count]GlyphMetric = undefined;
        for (0..glyph_count) |i| {
            const off = metrics_offset + @as(usize, i) * metrics_entry_size;
            tmp[i] = .{
                .codepoint = readU32(data, off),
                .advance_width = readF32(data, off + 4),
                .bearing_x = readF32(data, off + 8),
                .bearing_y = readF32(data, off + 12),
                .bitmap_x = readU16(data, off + 16),
                .bitmap_y = readU16(data, off + 18),
                .bitmap_w = data[off + 20],
                .bitmap_h = data[off + 21],
            };
        }
        break :blk tmp;
    };

    const kerning: [pair_count]KerningPair = blk: {
        var tmp: [pair_count]KerningPair = undefined;
        for (0..pair_count) |i| {
            const off = kerning_offset + 4 + @as(usize, i) * 8;
            tmp[i] = .{
                .left = readU16(data, off),
                .right = readU16(data, off + 2),
                .x_advance = readF32(data, off + 4),
            };
        }
        break :blk tmp;
    };

    return .{
        .header = header,
        .metrics = &metrics,
        .kerning = &kerning,
        .pixels = data[pixel_offset..][0..pixel_len],
    };
}

/// Provides the regular 36-pixel atlas.
pub const regular_36 = loadAtlas(@embedFile("assets/atlas_regular_36.atlas"));
/// Provides the regular 14-pixel atlas.
pub const regular_14 = loadAtlas(@embedFile("assets/atlas_regular_14.atlas"));
/// Provides the regular 16-pixel atlas.
pub const regular_16 = loadAtlas(@embedFile("assets/atlas_regular_16.atlas"));
/// Provides the regular 42-pixel atlas.
pub const regular_42 = loadAtlas(@embedFile("assets/atlas_regular_42.atlas"));
/// Provides the regular 48-pixel atlas.
pub const regular_48 = loadAtlas(@embedFile("assets/atlas_regular_48.atlas"));
/// Provides the regular 32-pixel atlas.
pub const regular_32 = loadAtlas(@embedFile("assets/atlas_regular_32.atlas"));
/// Provides the regular 28-pixel atlas.
pub const regular_28 = loadAtlas(@embedFile("assets/atlas_regular_28.atlas"));
/// Provides the bold 36-pixel atlas.
pub const bold_36 = loadAtlas(@embedFile("assets/atlas_bold_36.atlas"));
/// Provides the bold 32-pixel atlas.
pub const bold_32 = loadAtlas(@embedFile("assets/atlas_bold_32.atlas"));
/// Provides the bold 28-pixel atlas.
pub const bold_28 = loadAtlas(@embedFile("assets/atlas_bold_28.atlas"));
/// Provides the bold 15-pixel atlas.
pub const bold_15 = loadAtlas(@embedFile("assets/atlas_bold_15.atlas"));
/// Provides the bold 16-pixel atlas.
pub const bold_16 = loadAtlas(@embedFile("assets/atlas_bold_16.atlas"));
/// Provides the bold 18-pixel atlas.
pub const bold_18 = loadAtlas(@embedFile("assets/atlas_bold_18.atlas"));
/// Provides the bold 30-pixel atlas.
pub const bold_30 = loadAtlas(@embedFile("assets/atlas_bold_30.atlas"));
/// Provides the bold 45-pixel atlas.
pub const bold_45 = loadAtlas(@embedFile("assets/atlas_bold_45.atlas"));
/// Provides the bold 48-pixel atlas.
pub const bold_48 = loadAtlas(@embedFile("assets/atlas_bold_48.atlas"));
/// Provides the bold 54-pixel atlas.
pub const bold_54 = loadAtlas(@embedFile("assets/atlas_bold_54.atlas"));

/// Selects a regular or bold family.
pub const FontStyle = enum {
    /// Selects the regular glyph family.
    regular,
    /// Selects the bold glyph family.
    bold,
};

/// Selects a bundled interface font.
pub const Font = enum {
    /// Uses Exo 2 regular and bold italic faces.
    exo2,
    /// Uses Roboto regular and bold italic faces.
    roboto,
    /// Uses Iosevka regular and bold italic faces.
    iosevka,
};

var active_font: Font = .exo2;

/// Changes the font used for subsequent atlas requests.
pub fn setFont(font: Font) void {
    active_font = font;
}

/// Reports the active interface font.
pub fn currentFont() Font {
    return active_font;
}

/// Resolves saved identifiers, defaulting unknown values to Exo 2.
pub fn fontFromName(name: []const u8) Font {
    return std.meta.stringToEnum(Font, name) orelse .exo2;
}

const roboto_regular_14 = loadAtlas(@embedFile("assets/atlas_roboto_regular_14.atlas"));
const roboto_regular_16 = loadAtlas(@embedFile("assets/atlas_roboto_regular_16.atlas"));
const roboto_regular_28 = loadAtlas(@embedFile("assets/atlas_roboto_regular_28.atlas"));
const roboto_regular_32 = loadAtlas(@embedFile("assets/atlas_roboto_regular_32.atlas"));
const roboto_regular_36 = loadAtlas(@embedFile("assets/atlas_roboto_regular_36.atlas"));
const roboto_regular_42 = loadAtlas(@embedFile("assets/atlas_roboto_regular_42.atlas"));
const roboto_regular_48 = loadAtlas(@embedFile("assets/atlas_roboto_regular_48.atlas"));
const roboto_bold_15 = loadAtlas(@embedFile("assets/atlas_roboto_bold_15.atlas"));
const roboto_bold_16 = loadAtlas(@embedFile("assets/atlas_roboto_bold_16.atlas"));
const roboto_bold_18 = loadAtlas(@embedFile("assets/atlas_roboto_bold_18.atlas"));
const roboto_bold_28 = loadAtlas(@embedFile("assets/atlas_roboto_bold_28.atlas"));
const roboto_bold_30 = loadAtlas(@embedFile("assets/atlas_roboto_bold_30.atlas"));
const roboto_bold_32 = loadAtlas(@embedFile("assets/atlas_roboto_bold_32.atlas"));
const roboto_bold_36 = loadAtlas(@embedFile("assets/atlas_roboto_bold_36.atlas"));
const roboto_bold_45 = loadAtlas(@embedFile("assets/atlas_roboto_bold_45.atlas"));
const roboto_bold_48 = loadAtlas(@embedFile("assets/atlas_roboto_bold_48.atlas"));
const roboto_bold_54 = loadAtlas(@embedFile("assets/atlas_roboto_bold_54.atlas"));

const iosevka_regular_14 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_14.atlas"));
const iosevka_regular_16 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_16.atlas"));
const iosevka_regular_28 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_28.atlas"));
const iosevka_regular_32 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_32.atlas"));
const iosevka_regular_36 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_36.atlas"));
const iosevka_regular_42 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_42.atlas"));
const iosevka_regular_48 = loadAtlas(@embedFile("assets/atlas_iosevka_regular_48.atlas"));
const iosevka_bold_15 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_15.atlas"));
const iosevka_bold_16 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_16.atlas"));
const iosevka_bold_18 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_18.atlas"));
const iosevka_bold_28 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_28.atlas"));
const iosevka_bold_30 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_30.atlas"));
const iosevka_bold_32 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_32.atlas"));
const iosevka_bold_36 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_36.atlas"));
const iosevka_bold_45 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_45.atlas"));
const iosevka_bold_48 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_48.atlas"));
const iosevka_bold_54 = loadAtlas(@embedFile("assets/atlas_iosevka_bold_54.atlas"));

/// Returns an atlas only for an exact supported pixel size.
pub fn findAtlas(style: FontStyle, font_size: f64) ?*const Atlas {
    if (!std.math.isFinite(font_size) or font_size < 0 or font_size > 255 or @floor(font_size) != font_size) return null;
    const size: u8 = @intFromFloat(font_size);
    if (active_font == .roboto) return switch (style) {
        .regular => switch (size) {
            14 => &roboto_regular_14,
            16 => &roboto_regular_16,
            28 => &roboto_regular_28,
            32 => &roboto_regular_32,
            36 => &roboto_regular_36,
            42 => &roboto_regular_42,
            48 => &roboto_regular_48,
            else => null,
        },
        .bold => switch (size) {
            15 => &roboto_bold_15,
            16 => &roboto_bold_16,
            18 => &roboto_bold_18,
            28 => &roboto_bold_28,
            30 => &roboto_bold_30,
            32 => &roboto_bold_32,
            36 => &roboto_bold_36,
            45 => &roboto_bold_45,
            48 => &roboto_bold_48,
            54 => &roboto_bold_54,
            else => null,
        },
    };
    if (active_font == .iosevka) return switch (style) {
        .regular => switch (size) {
            14 => &iosevka_regular_14,
            16 => &iosevka_regular_16,
            28 => &iosevka_regular_28,
            32 => &iosevka_regular_32,
            36 => &iosevka_regular_36,
            42 => &iosevka_regular_42,
            48 => &iosevka_regular_48,
            else => null,
        },
        .bold => switch (size) {
            15 => &iosevka_bold_15,
            16 => &iosevka_bold_16,
            18 => &iosevka_bold_18,
            28 => &iosevka_bold_28,
            30 => &iosevka_bold_30,
            32 => &iosevka_bold_32,
            36 => &iosevka_bold_36,
            45 => &iosevka_bold_45,
            48 => &iosevka_bold_48,
            54 => &iosevka_bold_54,
            else => null,
        },
    };
    return switch (style) {
        .regular => switch (size) {
            14 => &regular_14,
            16 => &regular_16,
            28 => &regular_28,
            32 => &regular_32,
            36 => &regular_36,
            42 => &regular_42,
            48 => &regular_48,
            else => null,
        },
        .bold => switch (size) {
            15 => &bold_15,
            16 => &bold_16,
            18 => &bold_18,
            28 => &bold_28,
            30 => &bold_30,
            32 => &bold_32,
            36 => &bold_36,
            45 => &bold_45,
            48 => &bold_48,
            54 => &bold_54,
            else => null,
        },
    };
}

/// Selects an exact atlas or fails for an unsupported pixel size.
pub fn getAtlas(style: FontStyle, font_size: f64) *const Atlas {
    return findAtlas(style, font_size) orelse @panic("unsupported font atlas size");
}

/// Finds a glyph or returns null.
pub fn getGlyph(atlas: *const Atlas, codepoint: u21) ?GlyphMetric {
    const cp: u32 = codepoint;
    for (atlas.metrics) |m| {
        if (m.codepoint == cp) return m;
    }
    return null;
}

/// Returns pair kerning or zero.
pub fn getKerning(atlas: *const Atlas, left: u21, right: u21) f32 {
    const l: u16 = @intCast(left);
    const r: u16 = @intCast(right);
    for (atlas.kerning) |p| {
        if (p.left == l and p.right == r) return p.x_advance;
    }
    return 0.0;
}

fn drawTextCore(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    screen_height: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
    clip_min_x: ?f32,
    clip_max_x: ?f32,
    clip_min_y: ?f32,
    clip_max_y: ?f32,
    comptime rotate_coords_180: bool,
    premultiplied: bool,
    opacity: u8,
) void {
    if (screen_width == 0 or pixels.len == 0 or opacity == 0) return;

    const color_a: u32 = (color >> 24) & 0xFF;
    const color_r: u32 = (color >> 16) & 0xFF;
    const color_g: u32 = (color >> 8) & 0xFF;
    const color_b: u32 = color & 0xFF;

    var cursor_x = x;
    var prev_cp: ?u21 = null;
    var i: usize = 0;
    while (i < text.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[i]) catch break;
        if (i + seq_len > text.len) break;
        const codepoint = std.unicode.utf8Decode(text[i .. i + seq_len]) catch break;
        i += seq_len;

        if (codepoint > 0x10FFFF) continue;

        if (prev_cp) |prev| {
            cursor_x += getKerning(atlas, prev, codepoint);
        }
        prev_cp = codepoint;

        const glyph = getGlyph(atlas, codepoint) orelse continue;
        if (glyph.bitmap_w == 0 or glyph.bitmap_h == 0) {
            cursor_x += glyph.advance_width;
            continue;
        }

        const atlas_w = @as(u32, atlas.header.atlas_width);

        var gy: u32 = 0;
        while (gy < glyph.bitmap_h) : (gy += 1) {
            const src_y = @as(u32, glyph.bitmap_y) + gy;
            var gx: u32 = 0;
            while (gx < glyph.bitmap_w) : (gx += 1) {
                const src_x = @as(u32, glyph.bitmap_x) + gx;
                const alpha = atlas.pixels[@as(usize, src_y) * atlas_w + src_x];
                if (alpha == 0) continue;

                const logical_x = cursor_x + glyph.bearing_x + @as(f32, @floatFromInt(gx));
                if (clip_min_x) |min_x| {
                    if (logical_x < min_x or logical_x >= clip_max_x.?) continue;
                }

                const px, const py = if (rotate_coords_180) .{
                    @as(i32, @intFromFloat(@as(f32, @floatFromInt(screen_width)) - cursor_x)) -
                        @as(i32, @intFromFloat(glyph.bearing_x)) - @as(i32, @intCast(gx)),
                    @as(i32, @intFromFloat(@as(f32, @floatFromInt(screen_height)) - y)) +
                        @as(i32, @intFromFloat(glyph.bearing_y)) - @as(i32, @intCast(gy)),
                } else .{
                    @as(i32, @intFromFloat(cursor_x + glyph.bearing_x)) + @as(i32, @intCast(gx)),
                    @as(i32, @intFromFloat(y - glyph.bearing_y)) + @as(i32, @intCast(gy)),
                };
                if (clip_min_y) |min_y| {
                    const logical_y: f32 = @floatFromInt(panel_order.spanStart(if (rotate_coords_180) .rotated_180 else .upright, py, 1, screen_height));
                    if (logical_y < min_y or logical_y >= clip_max_y.?) continue;
                }
                if (px < 0 or py < 0) continue;
                const pu = @as(u32, @intCast(px));
                const pv = @as(u32, @intCast(py));
                if (pu >= screen_width or pv >= screen_height) continue;

                const dst_idx = @as(usize, pv) * screen_width + pu;
                if (dst_idx >= pixels.len) continue;

                const dst_pixel = pixels[dst_idx];
                const dst_a = (dst_pixel >> 24) & 0xFF;
                const dst_r = (dst_pixel >> 16) & 0xFF;
                const dst_g = (dst_pixel >> 8) & 0xFF;
                const dst_b = dst_pixel & 0xFF;

                if (premultiplied) {
                    const a: u32 = @as(u32, alpha) * color_a * opacity / (255 * 255);
                    const inverse_alpha = 255 - a;
                    const out_a = a + dst_a * inverse_alpha / 255;
                    const out_r = color_r * a / 255 + dst_r * inverse_alpha / 255;
                    const out_g = color_g * a / 255 + dst_g * inverse_alpha / 255;
                    const out_b = color_b * a / 255 + dst_b * inverse_alpha / 255;
                    pixels[dst_idx] = (out_a << 24) | (out_r << 16) | (out_g << 8) | out_b;
                } else {
                    const a: u32 = @as(u32, alpha) * opacity / 255;
                    const inv_a: u32 = 255 - a;
                    const out_a = @max(color_a, dst_a);
                    const out_r = (color_r * a + dst_r * inv_a) / 255;
                    const out_g = (color_g * a + dst_g * inv_a) / 255;
                    const out_b = (color_b * a + dst_b * inv_a) / 255;
                    pixels[dst_idx] = (out_a << 24) | (out_r << 16) | (out_g << 8) | out_b;
                }
            }
        }

        cursor_x += glyph.advance_width;
    }
}

fn drawTextRouted(
    comptime panel: device.PanelOrientation,
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
    clip_min_x: ?f32,
    clip_max_x: ?f32,
    clip_min_y: ?f32,
    clip_max_y: ?f32,
    opacity: u8,
) void {
    if (screen_width == 0 or pixels.len == 0) return;
    const screen_height: u32 = @intCast(pixels.len / screen_width);
    const foreground = pixelTarget() == .foreground;
    if (pixelTarget() == .software and panel_order.reversesRows(panel)) {
        drawTextCore(atlas, pixels, screen_width, screen_height, text, x, y, color, clip_min_x, clip_max_x, clip_min_y, clip_max_y, true, foreground, opacity);
    } else {
        drawTextCore(atlas, pixels, screen_width, screen_height, text, x, y, color, clip_min_x, clip_max_x, clip_min_y, clip_max_y, false, foreground, opacity);
    }
}

/// Draws text in the active pixel target, reordered for the panel when targeting software.
pub fn drawText(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
) void {
    drawTextRouted(device.config.panel_orientation, atlas, pixels, screen_width, text, x, y, color, null, null, null, null, 255);
}

/// Draws text while limiting glyph pixels to logical horizontal bounds.
pub fn drawTextClipped(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
    min_x: f32,
    max_x: f32,
) void {
    drawTextClippedOpacity(atlas, pixels, screen_width, text, x, y, color, min_x, max_x, 255);
}

/// Draws horizontally clipped text with opacity multiplied by glyph coverage; zero opacity leaves destination pixels unchanged.
pub fn drawTextClippedOpacity(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
    min_x: f32,
    max_x: f32,
    opacity: u8,
) void {
    drawTextRouted(device.config.panel_orientation, atlas, pixels, screen_width, text, x, y, color, min_x, max_x, null, null, opacity);
}

/// Draws text upright in pixels.
pub fn drawTextUpright(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
) void {
    if (screen_width == 0 or pixels.len == 0) return;
    const screen_height = @as(u32, @intCast(pixels.len / screen_width));
    drawTextCore(atlas, pixels, screen_width, screen_height, text, x, y, color, null, null, null, null, false, false, 255);
}

/// Draws text upright with premultiplied source-over, for layers composited later.
pub fn drawTextUprightPremultiplied(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
) void {
    if (screen_width == 0 or pixels.len == 0) return;
    const screen_height = @as(u32, @intCast(pixels.len / screen_width));
    drawTextCore(atlas, pixels, screen_width, screen_height, text, x, y, color, null, null, null, null, false, true, 255);
}

/// Measures glyph advances and kerning.
pub fn measureText(atlas: *const Atlas, text: []const u8) f32 {
    var total: f32 = 0.0;
    var prev_cp: ?u21 = null;
    var i: usize = 0;
    while (i < text.len) {
        const seq_len = std.unicode.utf8ByteSequenceLength(text[i]) catch break;
        if (i + seq_len > text.len) break;
        const codepoint = std.unicode.utf8Decode(text[i .. i + seq_len]) catch break;
        i += seq_len;

        if (codepoint > 0x10FFFF) continue;

        if (prev_cp) |prev| {
            total += getKerning(atlas, prev, codepoint);
        }
        prev_cp = codepoint;

        const glyph = getGlyph(atlas, codepoint) orelse continue;
        total += glyph.advance_width;
    }
    return total;
}

/// Draws text while clipping glyph pixels to logical viewport bounds in either pixel orientation.
pub fn drawTextClippedRect(
    atlas: *const Atlas,
    pixels: []u32,
    screen_width: u32,
    text: []const u8,
    x: f32,
    y: f32,
    color: u32,
    min_x: f32,
    max_x: f32,
    min_y: f32,
    max_y: f32,
) void {
    drawTextRouted(device.config.panel_orientation, atlas, pixels, screen_width, text, x, y, color, min_x, max_x, min_y, max_y, 255);
}

const ModuleTestOwner = @This();

/// Exposes required internals only to regression test builds.
pub const TestAccess = if (@import("builtin").is_test) struct {
    /// Provides the original declaration for regression tests.
    pub const device = ModuleTestOwner.device;
    /// Provides the original declaration for regression tests.
    pub const z2d = ModuleTestOwner.z2d;
    /// Provides the original declaration for regression tests.
    pub const drawTextRouted = ModuleTestOwner.drawTextRouted;
} else struct {};
