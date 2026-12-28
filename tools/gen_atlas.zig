//! Generates glyph atlases from bundled fonts.
const std = @import("std");
const z2d = @import("z2d");

const GLYPH_COUNT = 191;
const REGULAR_SIZES = [_]u8{ 14, 16, 28, 32, 36, 42, 48 };
const BOLD_SIZES = [_]u8{ 15, 16, 18, 28, 30, 32, 36, 45, 48, 54 };
const TEMP_SIZE = 256;
const TEMP_PAD = 64;

const FontStyle = struct {
    name: []const u8,
    file_path: []const u8,
    prefix: []const u8,
    sizes: []const u8,
};

const FONT_STYLES = [_]FontStyle{
    .{ .name = "Iosevka Regular", .file_path = "src/ui/assets/Iosevka-Regular.ttf", .prefix = "atlas_iosevka_regular_", .sizes = &REGULAR_SIZES },
    .{ .name = "Iosevka Bold Italic", .file_path = "src/ui/assets/Iosevka-BoldItalic.ttf", .prefix = "atlas_iosevka_bold_", .sizes = &BOLD_SIZES },
    .{ .name = "Roboto Regular", .file_path = "src/ui/assets/Roboto-Regular.ttf", .prefix = "atlas_roboto_regular_", .sizes = &REGULAR_SIZES },
    .{ .name = "Roboto Bold Italic", .file_path = "src/ui/assets/Roboto-BoldItalic.ttf", .prefix = "atlas_roboto_bold_", .sizes = &BOLD_SIZES },
    .{ .name = "Regular", .file_path = "src/ui/assets/Exo2-Regular.ttf", .prefix = "atlas_regular_", .sizes = &REGULAR_SIZES },
    .{ .name = "BoldItalic", .file_path = "src/ui/assets/Exo2-BoldItalic.ttf", .prefix = "atlas_bold_", .sizes = &BOLD_SIZES },
};

const GlyphMetrics = struct {
    codepoint: u32,
    glyph_index: u32,
    advance_width: f32,
    bearing_x: f32,
    bearing_y: f32,
    bitmap_w: u8,
    bitmap_h: u8,
};

const AtlasGlyphMetrics = struct {
    codepoint: u32,
    advance_width: f32,
    bearing_x: f32,
    bearing_y: f32,
    bitmap_x: u16,
    bitmap_y: u16,
    bitmap_w: u8,
    bitmap_h: u8,
};

const METRICS_ENTRY_SIZE = 4 + 4 + 4 + 4 + 2 + 2 + 1 + 1;

const KerningPair = struct {
    left: u16,
    right: u16,
    x_advance: f32,
};

const Bounds = struct {
    min_x: i32,
    min_y: i32,
    max_x: i32,
    max_y: i32,
};

/// Reads fonts and writes configured files.
pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.gpa;
    const args = init.minimal.args.vector;

    const output_dir = if (args.len > 1) args[1] else "src/ui/assets/";

    std.debug.print("argon font atlas generator\n", .{});
    std.debug.print("output directory: {s}\n\n", .{output_dir});

    var total_size: usize = 0;
    var total_glyphs: usize = 0;
    var total_files: usize = 0;

    for (FONT_STYLES) |style| {
        const font_data = try std.Io.Dir.cwd().readFileAlloc(io, style.file_path, gpa, .unlimited);
        defer gpa.free(font_data);

        var ttf = try TtfFont.init(font_data);

        for (style.sizes) |font_size| {
            const filename = try std.fmt.allocPrint(gpa, "{s}{s}{d}.atlas", .{
                output_dir,
                style.prefix,
                font_size,
            });
            defer gpa.free(filename);

            std.debug.print("generating {s}{s}{d}.atlas ... ", .{ output_dir, style.prefix, font_size });

            const result = try generateAtlas(io, gpa, font_data, &ttf, font_size, filename);
            total_files += 1;
            total_size += result.file_size;
            total_glyphs += result.glyph_count;

            std.debug.print("{} bytes, {} glyphs\n", .{ result.file_size, result.glyph_count });
        }
    }

    std.debug.print("\nDone. Total: {} bytes ({d:.1} KB) across {} glyphs in {} files.\n", .{
        total_size,
        @as(f64, @floatFromInt(total_size)) / 1024.0,
        total_glyphs,
        total_files,
    });
}

const GenerateResult = struct {
    file_size: usize,
    glyph_count: usize,
};

fn generateAtlas(
    io: std.Io,
    gpa: std.mem.Allocator,
    font_data: []const u8,
    ttf: *const TtfFont,
    font_size: u8,
    output_path: []const u8,
) !GenerateResult {
    const scale = @as(f64, @floatFromInt(font_size)) / @as(f64, @floatFromInt(ttf.units_per_em));

    var codepoints: [GLYPH_COUNT]u32 = undefined;
    var idx: usize = 0;
    var cp: u32 = 32;
    while (cp <= 126) : (cp += 1) {
        codepoints[idx] = cp;
        idx += 1;
    }
    cp = 0xA0;
    while (cp <= 0xFF) : (cp += 1) {
        codepoints[idx] = cp;
        idx += 1;
    }
    std.debug.assert(idx == GLYPH_COUNT);

    var metrics: [GLYPH_COUNT]GlyphMetrics = undefined;

    {
        var temp_sfc = try z2d.Surface.init(.image_surface_rgba, gpa, TEMP_SIZE, TEMP_SIZE);
        defer temp_sfc.deinit(gpa);

        var ctx = z2d.Context.init(io, gpa, &temp_sfc);
        defer ctx.deinit();

        try ctx.setFontToBuffer(font_data);
        ctx.setFontSize(@floatFromInt(font_size));
        ctx.setSourceToPixel(.{ .rgba = .{ .r = 255, .g = 255, .b = 255, .a = 255 } });
        ctx.setAntiAliasingMode(.default);

        var utf8_buf: [4]u8 = undefined;

        for (codepoints, 0..) |codepoint, i| {
            temp_sfc.paintPixel(.{ .rgba = .{ .r = 0, .g = 0, .b = 0, .a = 0 } });

            const cp_str = try codepointToUtf8(codepoint, &utf8_buf);
            try ctx.showText(cp_str, TEMP_PAD, TEMP_PAD);

            const glyph_index = try ttf.glyphIndex(codepoint);
            const hmetrics = try ttf.horizontalMetrics(glyph_index);
            const advance_width = @as(f64, @floatFromInt(hmetrics.advance)) * scale;

            if (measureBounds(&temp_sfc)) |bounds| {
                metrics[i] = .{
                    .codepoint = codepoint,
                    .glyph_index = glyph_index,
                    .advance_width = @floatCast(advance_width),
                    .bearing_x = @floatFromInt(bounds.min_x - TEMP_PAD),
                    .bearing_y = @floatFromInt(TEMP_PAD - bounds.min_y),
                    .bitmap_w = @intCast(bounds.max_x - bounds.min_x + 1),
                    .bitmap_h = @intCast(bounds.max_y - bounds.min_y + 1),
                };
            } else {
                metrics[i] = .{
                    .codepoint = codepoint,
                    .glyph_index = glyph_index,
                    .advance_width = @floatCast(advance_width),
                    .bearing_x = 0,
                    .bearing_y = 0,
                    .bitmap_w = 0,
                    .bitmap_h = 0,
                };
            }
        }
    }

    var max_w: u16 = 0;
    var max_h: u16 = 0;
    for (metrics) |m| {
        max_w = @max(max_w, m.bitmap_w);
        max_h = @max(max_h, m.bitmap_h);
    }

    const cell_width = max_w + 2;
    const cell_height = max_h + 2;

    const cols: u16 = @as(u16, @intFromFloat(@ceil(@sqrt(@as(f64, @floatFromInt(GLYPH_COUNT))))));
    const rows: u16 = @as(u16, @intFromFloat(@ceil(@as(f64, @floatFromInt(GLYPH_COUNT)) / @as(f64, @floatFromInt(cols)))));

    const atlas_width = cols * cell_width;
    const atlas_height = rows * cell_height;

    if (atlas_width > 4096 or atlas_height > 4096) {
        return error.AtlasDimensionsTooLarge;
    }

    var atlas_sfc = try z2d.Surface.init(.image_surface_rgba, gpa, atlas_width, atlas_height);
    defer atlas_sfc.deinit(gpa);

    var atlas_ctx = z2d.Context.init(io, gpa, &atlas_sfc);
    defer atlas_ctx.deinit();

    try atlas_ctx.setFontToBuffer(font_data);
    atlas_ctx.setFontSize(@floatFromInt(font_size));
    atlas_ctx.setSourceToPixel(.{ .rgba = .{ .r = 255, .g = 255, .b = 255, .a = 255 } });
    atlas_ctx.setAntiAliasingMode(.default);

    var atlas_metrics: [GLYPH_COUNT]AtlasGlyphMetrics = undefined;
    var utf8_buf: [4]u8 = undefined;

    for (codepoints, metrics, 0..) |codepoint, m, i| {
        const col = @as(u16, @intCast(i % cols));
        const row = @as(u16, @intCast(i / cols));
        const cell_x = col * cell_width;
        const cell_y = row * cell_height;

        const rx: f64 = @as(f64, @floatFromInt(cell_x + 1)) - m.bearing_x;
        const ry: f64 = @as(f64, @floatFromInt(cell_y + 1)) + m.bearing_y;

        const cp_str = try codepointToUtf8(codepoint, &utf8_buf);
        try atlas_ctx.showText(cp_str, rx, ry);

        if (measureBoundsInRegion(&atlas_sfc, cell_x, cell_y, cell_width, cell_height)) |bounds| {
            atlas_metrics[i] = .{
                .codepoint = codepoint,
                .advance_width = m.advance_width,
                .bearing_x = m.bearing_x,
                .bearing_y = m.bearing_y,
                .bitmap_x = @intCast(bounds.min_x),
                .bitmap_y = @intCast(bounds.min_y),
                .bitmap_w = @intCast(bounds.max_x - bounds.min_x + 1),
                .bitmap_h = @intCast(bounds.max_y - bounds.min_y + 1),
            };
        } else {
            atlas_metrics[i] = .{
                .codepoint = codepoint,
                .advance_width = m.advance_width,
                .bearing_x = m.bearing_x,
                .bearing_y = m.bearing_y,
                .bitmap_x = cell_x + 1,
                .bitmap_y = cell_y + 1,
                .bitmap_w = 0,
                .bitmap_h = 0,
            };
        }
    }

    var kerning = std.ArrayList(KerningPair).empty;
    defer kerning.deinit(gpa);

    for (metrics) |left| {
        for (metrics) |right| {
            const kern = try ttf.kernAdvance(left.glyph_index, right.glyph_index);
            if (kern != 0) {
                const kern_f = @as(f64, @floatFromInt(kern)) * scale;
                try kerning.append(gpa, .{
                    .left = @intCast(left.codepoint),
                    .right = @intCast(right.codepoint),
                    .x_advance = @floatCast(kern_f),
                });
            }
        }
    }

    const pixel_len = @as(usize, atlas_width) * @as(usize, atlas_height);
    const alpha8 = try gpa.alloc(u8, pixel_len);
    defer gpa.free(alpha8);

    const src = atlas_sfc.image_surface_rgba.buf;
    const w = atlas_width;
    const h = atlas_height;

    var y: u16 = 0;
    while (y < h) : (y += 1) {
        var x: u16 = 0;
        while (x < w) : (x += 1) {
            const src_idx = @as(usize, y) * @as(usize, w) + @as(usize, x);
            alpha8[src_idx] = src[src_idx].a;
        }
    }

    const file = try std.Io.Dir.cwd().createFile(io, output_path, .{});
    defer file.close(io);

    var out = std.ArrayList(u8).empty;
    defer out.deinit(gpa);

    try out.appendSlice(gpa, &[_]u8{0} ** 32);
    std.mem.writeInt(u32, out.items[20..24], 32, .little);

    for (atlas_metrics) |m| {
        try appendInt(u32, &out, gpa, m.codepoint, .little);
        try appendInt(u32, &out, gpa, @as(u32, @bitCast(m.advance_width)), .little);
        try appendInt(u32, &out, gpa, @as(u32, @bitCast(m.bearing_x)), .little);
        try appendInt(u32, &out, gpa, @as(u32, @bitCast(m.bearing_y)), .little);
        try appendInt(u16, &out, gpa, m.bitmap_x, .little);
        try appendInt(u16, &out, gpa, m.bitmap_y, .little);
        try appendInt(u8, &out, gpa, m.bitmap_w, .little);
        try appendInt(u8, &out, gpa, m.bitmap_h, .little);
    }

    try appendInt(u32, &out, gpa, @intCast(kerning.items.len), .little);
    for (kerning.items) |pair| {
        try appendInt(u16, &out, gpa, pair.left, .little);
        try appendInt(u16, &out, gpa, pair.right, .little);
        try appendInt(u32, &out, gpa, @as(u32, @bitCast(pair.x_advance)), .little);
    }

    const actual_pixel_offset: u32 = @intCast(out.items.len);

    std.mem.copyForwards(u8, out.items[0..4], "ATLS");
    out.items[4] = 1;
    out.items[5] = font_size;
    std.mem.writeInt(u16, out.items[6..8], atlas_width, .little);
    std.mem.writeInt(u16, out.items[8..10], atlas_height, .little);
    std.mem.writeInt(u16, out.items[10..12], GLYPH_COUNT, .little);
    std.mem.writeInt(u16, out.items[12..14], cell_width, .little);
    std.mem.writeInt(u16, out.items[14..16], cell_height, .little);
    std.mem.writeInt(u16, out.items[16..18], cols, .little);
    std.mem.writeInt(u16, out.items[18..20], rows, .little);
    std.mem.writeInt(u32, out.items[24..28], actual_pixel_offset, .little);

    try out.appendSlice(gpa, alpha8);

    try file.writeStreamingAll(io, out.items);

    return .{
        .file_size = out.items.len,
        .glyph_count = GLYPH_COUNT,
    };
}

fn codepointToUtf8(codepoint: u32, buf: []u8) ![]const u8 {
    const len = try std.unicode.utf8Encode(@intCast(codepoint), buf);
    return buf[0..len];
}

fn measureBounds(sfc: *const z2d.Surface) ?Bounds {
    return measureBoundsInRegion(sfc, 0, 0, sfc.getWidth(), sfc.getHeight());
}

fn measureBoundsInRegion(sfc: *const z2d.Surface, rx: i32, ry: i32, rw: i32, rh: i32) ?Bounds {
    const width = sfc.getWidth();
    const height = sfc.getHeight();
    const rgba = sfc.image_surface_rgba.buf;

    const start_x = @max(0, rx);
    const start_y = @max(0, ry);
    const end_x = @min(width, rx + rw);
    const end_y = @min(height, ry + rh);

    if (start_x >= end_x or start_y >= end_y) return null;

    var min_x: i32 = end_x;
    var min_y: i32 = end_y;
    var max_x: i32 = -1;
    var max_y: i32 = -1;

    var y = start_y;
    while (y < end_y) : (y += 1) {
        var x = start_x;
        while (x < end_x) : (x += 1) {
            const px = rgba[@intCast(@as(isize, y) * width + x)];
            if (px.a > 0) {
                if (x < min_x) min_x = x;
                if (y < min_y) min_y = y;
                if (x > max_x) max_x = x;
                if (y > max_y) max_y = y;
            }
        }
    }

    if (max_x < 0) return null;

    return .{
        .min_x = min_x,
        .min_y = min_y,
        .max_x = max_x,
        .max_y = max_y,
    };
}

const TtfFont = struct {
    data: []const u8,
    units_per_em: u16,
    number_of_hmetrics: u16,
    cmap_offset: u32,
    cmap_format: u16,
    cmap_subtable_offset: u32,
    hmtx_offset: u32,
    GPOS_offset: u32,

    /// Borrows font bytes; parses required tables.
    pub fn init(data: []const u8) !TtfFont {
        if (data.len < 12) return error.FontTooSmall;

        const num_tables = readU16(data, 4);
        if (data.len < 12 + num_tables * 16) return error.FontTooSmall;

        var result = TtfFont{
            .data = data,
            .units_per_em = 0,
            .number_of_hmetrics = 0,
            .cmap_offset = 0,
            .cmap_format = 0,
            .cmap_subtable_offset = 0,
            .hmtx_offset = 0,
            .GPOS_offset = 0,
        };

        var head_offset: ?u32 = null;
        var hhea_offset: ?u32 = null;

        var i: u16 = 0;
        while (i < num_tables) : (i += 1) {
            const record_offset = 12 + @as(usize, i) * 16;
            const tag = data[record_offset..][0..4];
            const offset = readU32(data, record_offset + 8);

            if (std.mem.eql(u8, tag, "cmap")) {
                result.cmap_offset = offset;
            } else if (std.mem.eql(u8, tag, "head")) {
                head_offset = offset;
            } else if (std.mem.eql(u8, tag, "hhea")) {
                hhea_offset = offset;
            } else if (std.mem.eql(u8, tag, "hmtx")) {
                result.hmtx_offset = offset;
            } else if (std.mem.eql(u8, tag, "GPOS")) {
                result.GPOS_offset = offset;
            }
        }

        const head = head_offset orelse return error.MissingHeadTable;
        const hhea = hhea_offset orelse return error.MissingHheaTable;
        if (result.cmap_offset == 0) return error.MissingCmapTable;
        if (result.hmtx_offset == 0) return error.MissingHmtxTable;

        result.units_per_em = readU16(data, head + 18);
        result.number_of_hmetrics = readU16(data, hhea + 34);

        try result.initCmap();

        return result;
    }

    fn initCmap(self: *TtfFont) !void {
        const data = self.data;
        const cmap_offset = self.cmap_offset;
        if (data.len < cmap_offset + 4) return error.CmapTooSmall;

        const num_tables = readU16(data, cmap_offset + 2);
        if (data.len < cmap_offset + 4 + @as(usize, num_tables) * 8) return error.CmapTooSmall;

        var best_offset: u32 = 0;
        var best_format: u16 = 0;

        var i: u16 = 0;
        while (i < num_tables) : (i += 1) {
            const record_offset = cmap_offset + 4 + @as(usize, i) * 8;
            const platform_id = readU16(data, record_offset);
            const encoding_id = readU16(data, record_offset + 2);
            const subtable_offset = readU32(data, record_offset + 4) + cmap_offset;

            const format = readU16(data, subtable_offset);

            const score: u8 = score: {
                if (platform_id == 0 and encoding_id == 4 and format == 12) break :score 5;
                if (platform_id == 3 and encoding_id == 10 and format == 12) break :score 5;
                if (platform_id == 0 and encoding_id == 3 and format == 4) break :score 4;
                if (platform_id == 3 and encoding_id == 1 and format == 4) break :score 4;
                break :score 0;
            };

            if (score > 0 and (best_offset == 0 or score > best_format)) {
                best_offset = subtable_offset;
                best_format = format;
            }
        }

        if (best_offset == 0) return error.NoSuitableCmapSubtable;

        self.cmap_format = best_format;
        self.cmap_subtable_offset = best_offset;
    }

    /// Returns the glyph index for codepoint.
    pub fn glyphIndex(self: *const TtfFont, codepoint: u32) !u32 {
        return switch (self.cmap_format) {
            4 => try self.glyphIndexFormat4(codepoint),
            12 => try self.glyphIndexFormat12(codepoint),
            else => error.UnsupportedCmapFormat,
        };
    }

    fn glyphIndexFormat4(self: *const TtfFont, codepoint: u32) !u32 {
        if (codepoint > 0xFFFF) return 0;
        const data = self.data;
        const offset = self.cmap_subtable_offset;

        const seg_count = @as(u32, readU16(data, offset + 6)) >> 1;
        const end_count_offset = offset + 14;
        const start_count_offset = end_count_offset + 2 + seg_count * 2;
        const id_delta_offset = start_count_offset + seg_count * 2;
        const id_range_offset_offset = id_delta_offset + seg_count * 2;

        var low: u32 = 0;
        var high: u32 = seg_count;
        while (low < high) {
            const mid = (low + high) >> 1;
            const end = readU16(data, end_count_offset + mid * 2);
            if (codepoint > end) {
                low = mid + 1;
            } else {
                high = mid;
            }
        }

        if (low >= seg_count) return 0;
        const item = low;
        const start = readU16(data, start_count_offset + item * 2);
        if (codepoint < start) return 0;

        const id_range_offset = readU16(data, id_range_offset_offset + item * 2);
        const id_delta = readI16(data, id_delta_offset + item * 2);

        if (id_range_offset == 0) {
            return @as(u32, @intCast(@as(i32, @intCast(codepoint)) + id_delta)) & 0xFFFF;
        }

        const glyph_array_pos = id_range_offset_offset + item * 2 + id_range_offset;
        const glyph_index_offset = glyph_array_pos + (codepoint - start) * 2;
        if (glyph_index_offset + 2 > data.len) return 0;
        return readU16(data, glyph_index_offset);
    }

    fn glyphIndexFormat12(self: *const TtfFont, codepoint: u32) !u32 {
        const data = self.data;
        const offset = self.cmap_subtable_offset;

        const num_groups = readU32(data, offset + 12);
        const groups_offset = offset + 16;

        var low: u32 = 0;
        var high: u32 = num_groups;
        while (low < high) {
            const mid = (low + high) >> 1;
            const record_offset = groups_offset + @as(usize, mid) * 12;
            const start_char = readU32(data, record_offset);
            const end_char = readU32(data, record_offset + 4);
            if (codepoint < start_char) {
                high = mid;
            } else if (codepoint > end_char) {
                low = mid + 1;
            } else {
                const start_glyph = readU32(data, record_offset + 8);
                return start_glyph + codepoint - start_char;
            }
        }

        return 0;
    }

    /// Returns advance width and left-side bearing.
    pub fn horizontalMetrics(self: *const TtfFont, glyph_index: u32) !struct { advance: u16, lsb: i16 } {
        const data = self.data;
        const hmtx_offset = self.hmtx_offset;

        if (glyph_index < self.number_of_hmetrics) {
            const offset = hmtx_offset + @as(u32, glyph_index) * 4;
            if (offset + 4 > data.len) return error.HmtxOutOfBounds;
            return .{
                .advance = readU16(data, offset),
                .lsb = readI16(data, offset + 2),
            };
        } else {
            const advance_offset = hmtx_offset + (@as(u32, self.number_of_hmetrics) - 1) * 4;
            const lsb_offset = hmtx_offset + @as(u32, self.number_of_hmetrics) * 4 + (glyph_index - self.number_of_hmetrics) * 2;
            if (advance_offset + 4 > data.len or lsb_offset + 2 > data.len) return error.HmtxOutOfBounds;
            return .{
                .advance = readU16(data, advance_offset),
                .lsb = readI16(data, lsb_offset),
            };
        }
    }

    /// Returns kerning; missing tables yield zero.
    pub fn kernAdvance(self: *const TtfFont, left: u32, right: u32) !i16 {
        if (self.GPOS_offset == 0) return 0;
        return try self.kernAdvanceGPOS(left, right);
    }

    fn kernAdvanceGPOS(self: *const TtfFont, current: u32, next: u32) !i16 {
        const data = self.data;
        const GPOS = self.GPOS_offset;
        if (data.len < GPOS + 10) return 0;

        const major = readU16(data, GPOS);
        const minor = readU16(data, GPOS + 2);
        if (major != 1 or minor != 0) return 0;

        const lookup_list_offset = readU16(data, GPOS + 8);
        const lookup_list = GPOS + lookup_list_offset;
        if (lookup_list + 2 > data.len) return 0;
        const lookup_count = readU16(data, lookup_list);

        var i: u16 = 0;
        while (i < lookup_count) : (i += 1) {
            const lookup_offset_offset = lookup_list + 2 + @as(u32, i) * 2;
            if (lookup_offset_offset + 2 > data.len) return 0;
            const lookup_offset = readU16(data, lookup_offset_offset);
            const lookup_table = lookup_list + lookup_offset;
            if (lookup_table + 6 > data.len) continue;

            const lookup_type = readU16(data, lookup_table);
            const subtable_count = readU16(data, lookup_table + 4);
            const subtable_offsets = lookup_table + 6;

            if (lookup_type != 2 and lookup_type != 9) continue;

            var sti: u16 = 0;
            lookup_subtables: while (sti < subtable_count) : (sti += 1) {
                const st_offset_off = subtable_offsets + @as(u32, sti) * 2;
                if (st_offset_off + 2 > data.len) continue;
                const subtable_offset = readU16(data, st_offset_off);

                var table: u32 = undefined;
                switch (lookup_type) {
                    2 => {
                        table = lookup_table + subtable_offset;
                    },
                    9 => {
                        const ext_table = lookup_table + subtable_offset;
                        if (ext_table + 8 > data.len) continue;
                        const ext_format = readU16(data, ext_table);
                        if (ext_format != 1) continue;
                        const ext_lookup_type = readU16(data, ext_table + 2);
                        if (ext_lookup_type != 2) break :lookup_subtables;
                        const extension_offset = readU32(data, ext_table + 4);
                        table = ext_table + extension_offset;
                    },
                    else => unreachable,
                }

                if (table + 4 > data.len) continue;
                const pos_format = readU16(data, table);
                const coverage_offset = readU16(data, table + 2);
                const coverage_index = try self.getCoverageIndex(table + coverage_offset, current);
                if (coverage_index == -1) continue;

                switch (pos_format) {
                    1 => {
                        if (table + 10 > data.len) continue;
                        const value_format_1 = readU16(data, table + 4);
                        const value_format_2 = readU16(data, table + 6);
                        if (value_format_1 != 4 or value_format_2 != 0) continue;
                        const pair_set_count = readU16(data, table + 8);
                        if (coverage_index >= pair_set_count) return 0;

                        const pair_pos_offset_offset = table + 10 + @as(u32, @intCast(coverage_index)) * 2;
                        if (pair_pos_offset_offset + 2 > data.len) continue;
                        const pair_pos_offset = readU16(data, pair_pos_offset_offset);
                        const pair_value_table = table + pair_pos_offset;
                        if (pair_value_table + 2 > data.len) continue;
                        const pair_value_count = readU16(data, pair_value_table);
                        const pair_value_array = pair_value_table + 2;

                        var l: i32 = 0;
                        var r: i32 = pair_value_count - 1;
                        while (l <= r) {
                            const m = @as(u32, @intCast((l + r) >> 1));
                            const pair_value = pair_value_array + (2 + 2) * m;
                            if (pair_value + 4 > data.len) break;
                            const second_glyph = readU16(data, pair_value);
                            if (next < second_glyph) {
                                r = @as(i32, @intCast(m)) - 1;
                            } else if (next > second_glyph) {
                                l = @as(i32, @intCast(m)) + 1;
                            } else {
                                return readI16(data, pair_value + 2);
                            }
                        }
                    },
                    2 => {
                        if (table + 16 > data.len) continue;
                        const value_format_1 = readU16(data, table + 4);
                        const value_format_2 = readU16(data, table + 6);
                        if (value_format_1 != 4 or value_format_2 != 0) continue;
                        const class_def_1_offset = readU16(data, table + 8);
                        const class_def_2_offset = readU16(data, table + 10);
                        const glyph_1_class = try self.getGlyphClass(table + class_def_1_offset, current);
                        const glyph_2_class = try self.getGlyphClass(table + class_def_2_offset, next);
                        const class_1_count = readU16(data, table + 12);
                        const class_2_count = readU16(data, table + 14);

                        if (glyph_1_class < 0 or glyph_1_class >= class_1_count) continue;
                        if (glyph_2_class < 0 or glyph_2_class >= class_2_count) continue;

                        const class_1_records = table + 16;
                        const class_2_records = class_1_records + @as(u32, @intCast(glyph_1_class * class_2_count + glyph_2_class)) * 2;
                        if (class_2_records + 2 > data.len) continue;
                        return readI16(data, class_2_records);
                    },
                    else => continue,
                }
            }
        }

        return 0;
    }

    fn getCoverageIndex(self: *const TtfFont, coverage_offset: u32, glyph: u32) !i32 {
        const data = self.data;
        if (coverage_offset + 4 > data.len) return -1;
        const coverage_format = readU16(data, coverage_offset);

        switch (coverage_format) {
            1 => {
                const glyph_count = readU16(data, coverage_offset + 2);
                var l: i32 = 0;
                var r: i32 = @as(i32, @intCast(glyph_count)) - 1;
                const needle: i32 = @intCast(glyph);
                while (l <= r) {
                    const m = @as(u32, @intCast((l + r) >> 1));
                    const glyph_array_offset = coverage_offset + 4 + m * 2;
                    if (glyph_array_offset + 2 > data.len) return -1;
                    const glyph_id = readU16(data, glyph_array_offset);
                    if (needle < glyph_id) {
                        r = @as(i32, @intCast(m)) - 1;
                    } else if (needle > glyph_id) {
                        l = @as(i32, @intCast(m)) + 1;
                    } else {
                        return @intCast(m);
                    }
                }
            },
            2 => {
                const range_count = readU16(data, coverage_offset + 2);
                const range_array_offset = coverage_offset + 4;
                var l: i32 = 0;
                var r: i32 = @as(i32, @intCast(range_count)) - 1;
                const needle: i32 = @intCast(glyph);
                while (l <= r) {
                    const m = @as(u32, @intCast((l + r) >> 1));
                    const range_record_offset = range_array_offset + m * 6;
                    if (range_record_offset + 6 > data.len) return -1;
                    const start = readU16(data, range_record_offset);
                    const end = readU16(data, range_record_offset + 2);
                    if (needle < start) {
                        r = @as(i32, @intCast(m)) - 1;
                    } else if (needle > end) {
                        l = @as(i32, @intCast(m)) + 1;
                    } else {
                        const start_coverage_index = readU16(data, range_record_offset + 4);
                        return start_coverage_index + needle - start;
                    }
                }
            },
            else => return -1,
        }

        return -1;
    }

    fn getGlyphClass(self: *const TtfFont, class_def_offset: u32, glyph: u32) !i32 {
        const data = self.data;
        if (class_def_offset + 2 > data.len) return -1;
        const class_def_format = readU16(data, class_def_offset);

        switch (class_def_format) {
            1 => {
                if (class_def_offset + 6 > data.len) return -1;
                const start_glyph_id = readU16(data, class_def_offset + 2);
                const glyph_count = readU16(data, class_def_offset + 4);
                if (glyph >= start_glyph_id and glyph < start_glyph_id + glyph_count) {
                    const value_offset = class_def_offset + 6 + (glyph - start_glyph_id) * 2;
                    if (value_offset + 2 > data.len) return -1;
                    return readU16(data, value_offset);
                }
            },
            2 => {
                if (class_def_offset + 4 > data.len) return -1;
                const class_range_count = readU16(data, class_def_offset + 2);
                const class_range_records = class_def_offset + 4;
                var l: i32 = 0;
                var r: i32 = @as(i32, @intCast(class_range_count)) - 1;
                while (l <= r) {
                    const m = @as(u32, @intCast((l + r) >> 1));
                    const range_record = class_range_records + m * 6;
                    if (range_record + 6 > data.len) return -1;
                    const start = readU16(data, range_record);
                    const end = readU16(data, range_record + 2);
                    if (glyph < start) {
                        r = @as(i32, @intCast(m)) - 1;
                    } else if (glyph > end) {
                        l = @as(i32, @intCast(m)) + 1;
                    } else {
                        return readU16(data, range_record + 4);
                    }
                }
            },
            else => return -1,
        }

        return -1;
    }
};

fn readU16(data: []const u8, offset: usize) u16 {
    return std.mem.readInt(u16, data[offset..][0..2], .big);
}

fn readU32(data: []const u8, offset: usize) u32 {
    return std.mem.readInt(u32, data[offset..][0..4], .big);
}

fn readI16(data: []const u8, offset: usize) i16 {
    return std.mem.readInt(i16, data[offset..][0..2], .big);
}

fn appendBytes(out: *std.ArrayList(u8), gpa: std.mem.Allocator, bytes: []const u8) !void {
    try out.appendSlice(gpa, bytes);
}

fn appendInt(comptime T: type, out: *std.ArrayList(u8), gpa: std.mem.Allocator, value: T, endian: std.builtin.Endian) !void {
    var bytes: [@divExact(@typeInfo(T).int.bits, 8)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, endian);
    try out.appendSlice(gpa, &bytes);
}
