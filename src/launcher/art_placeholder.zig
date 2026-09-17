//! Renders allocation-free placeholder artwork for launcher cards.

const std = @import("std");
const atlas = @import("atlas");
const art_mod = @import("art");

const CARD_WIDTH: u32 = art_mod.CARD_SEL_W;
const CARD_HEIGHT: u32 = art_mod.CARD_SEL_H;
const BORDER: u32 = 3;
const TITLE_WIDTH: f32 = 214.0;
const LINE_HEIGHT: f32 = 32.0;
const MAX_LINES = 8;
const MAX_LINE_BYTES = 64;

/// Selects placeholder background, title, and border colors.
pub const Style = struct {
    /// Fills the card interior.
    background: u32,
    /// Colors rendered title glyphs.
    foreground: u32,
    /// Draws the card border.
    accent: u32,
};

fn previousUtf8Boundary(bytes: []const u8, end: usize) usize {
    var candidate = @min(end, bytes.len);
    while (candidate > 0 and !std.unicode.utf8ValidateSlice(bytes[0..candidate])) candidate -= 1;
    return candidate;
}

fn appendEllipsis(buffer: []u8, len: usize, font: *const atlas.Atlas) usize {
    const suffix = "...";
    var end = previousUtf8Boundary(buffer, len);
    while (true) {
        if (end + suffix.len <= buffer.len) {
            @memcpy(buffer[end .. end + suffix.len], suffix);
            const candidate_len = end + suffix.len;
            if (atlas.measureText(font, buffer[0..candidate_len]) <= TITLE_WIDTH) return candidate_len;
        }
        if (end == 0) break;
        end = previousUtf8Boundary(buffer, end - 1);
    }

    if (buffer.len < suffix.len) return buffer.len;
    @memcpy(buffer[0..suffix.len], suffix);
    return suffix.len;
}

fn copyTruncated(buffer: []u8, source: []const u8, font: *const atlas.Atlas) usize {
    if (@as(f32, atlas.measureText(font, source)) <= TITLE_WIDTH and source.len <= buffer.len) {
        @memcpy(buffer[0..source.len], source);
        return source.len;
    }

    var end = previousUtf8Boundary(source, @min(source.len, buffer.len -| 3));
    while (end > 0) {
        const candidate = source[0..end];
        var candidate_len = end;
        @memcpy(buffer[0..candidate_len], candidate);
        candidate_len = appendEllipsis(buffer, candidate_len, font);
        if (@as(f32, atlas.measureText(font, buffer[0..candidate_len])) <= TITLE_WIDTH) return candidate_len;
        if (end == 0) break;
        end = previousUtf8Boundary(source, end - 1);
    }

    return appendEllipsis(buffer, 0, font);
}

fn layoutTitle(
    source: []const u8,
    font: *const atlas.Atlas,
    lines: *[MAX_LINES][]const u8,
    line_buffers: *[MAX_LINES][MAX_LINE_BYTES]u8,
) usize {
    var line_count: usize = 0;
    var source_pos: usize = 0;
    while (source_pos < source.len and line_count < MAX_LINES) {
        while (source_pos < source.len and source[source_pos] == ' ') source_pos += 1;
        if (source_pos == source.len) break;

        var line_len: usize = 0;
        while (source_pos < source.len) {
            const word_start = source_pos;
            while (source_pos < source.len and source[source_pos] != ' ') source_pos += 1;
            const word = source[word_start..source_pos];
            const separator_width = if (line_len == 0) 0.0 else atlas.measureText(font, " ");
            const word_width = atlas.measureText(font, word);
            const current_width = if (line_len == 0) 0.0 else atlas.measureText(font, line_buffers[line_count][0..line_len]);
            const separator_len: usize = if (line_len == 0) 0 else 1;
            const candidate_len = line_len + separator_len + word.len;

            if (line_len == 0 and word_width > TITLE_WIDTH) {
                line_len = copyTruncated(&line_buffers[line_count], word, font);
                break;
            }
            if (candidate_len > MAX_LINE_BYTES or separator_width + current_width + word_width > TITLE_WIDTH) {
                if (line_len == 0) {
                    line_len = copyTruncated(&line_buffers[line_count], word, font);
                } else {
                    source_pos = word_start;
                }
                break;
            }

            if (line_len != 0) {
                line_buffers[line_count][line_len] = ' ';
                line_len += 1;
            }
            @memcpy(line_buffers[line_count][line_len .. line_len + word.len], word);
            line_len += word.len;
            while (source_pos < source.len and source[source_pos] == ' ') source_pos += 1;
            if (source_pos == source.len) break;
        }

        lines[line_count] = line_buffers[line_count][0..line_len];
        line_count += 1;
    }

    if (source_pos < source.len and line_count != 0) {
        var len = lines[line_count - 1].len;
        len = appendEllipsis(&line_buffers[line_count - 1], len, font);
        lines[line_count - 1] = line_buffers[line_count - 1][0..len];
    }
    return line_count;
}

/// Renders one placeholder card into an unrotated card-local ARGB buffer.
pub fn renderCard(pixels: []u32, display_name: []const u8, style: Style) void {
    const expected_len = @as(usize, CARD_WIDTH) * CARD_HEIGHT;
    if (pixels.len < expected_len) return;

    var y: u32 = 0;
    while (y < CARD_HEIGHT) : (y += 1) {
        var x: u32 = 0;
        while (x < CARD_WIDTH) : (x += 1) {
            const border = x < BORDER or y < BORDER or x >= CARD_WIDTH - BORDER or y >= CARD_HEIGHT - BORDER;
            pixels[@as(usize, y) * CARD_WIDTH + x] = if (border) style.accent else style.background;
        }
    }

    const font = atlas.getAtlas(.bold, 28.0);
    var lines: [MAX_LINES][]const u8 = undefined;
    var line_buffers: [MAX_LINES][MAX_LINE_BYTES]u8 = undefined;
    const line_count = layoutTitle(display_name, font, &lines, &line_buffers);
    if (line_count == 0) return;

    const total_height = @as(f32, @floatFromInt(line_count)) * LINE_HEIGHT;
    const first_y = (@as(f32, @floatFromInt(CARD_HEIGHT)) - total_height) / 2.0 + 25.0;
    for (lines[0..line_count], 0..) |line, index| {
        const text_width = atlas.measureText(font, line);
        const text_x = (@as(f32, @floatFromInt(CARD_WIDTH)) - text_width) / 2.0;
        atlas.drawTextUpright(font, pixels, CARD_WIDTH, line, text_x, first_y + @as(f32, @floatFromInt(index)) * LINE_HEIGHT, style.foreground);
    }
}

/// Renders a bounded placeholder card directly into rotated launcher pixels.
pub fn render(
    pixels: []u32,
    screen_width: u32,
    screen_height: u32,
    display_name: []const u8,
    logical_x: i32,
    logical_y: i32,
    style: Style,
) void {
    if (screen_width == 0 or screen_height == 0) return;

    var card_pixels: [CARD_WIDTH * CARD_HEIGHT]u32 = undefined;
    renderCard(&card_pixels, display_name, style);

    const card_origin = atlas.sourceRectOrigin(atlas.pixelTarget(), screen_width, screen_height, logical_x, logical_y, CARD_WIDTH, CARD_HEIGHT);
    var y: u32 = 0;
    while (y < CARD_HEIGHT) : (y += 1) {
        var x: u32 = 0;
        while (x < CARD_WIDTH) : (x += 1) {
            const physical_x = if (atlas.pixelTarget() == .software) CARD_WIDTH - 1 - x else x;
            const physical_y = if (atlas.pixelTarget() == .software) CARD_HEIGHT - 1 - y else y;
            const px = @as(i64, card_origin.x) + physical_x;
            const py = @as(i64, card_origin.y) + physical_y;
            if (px < 0 or py < 0 or px >= screen_width or py >= screen_height) continue;
            pixels[@as(usize, @intCast(py)) * screen_width + @as(usize, @intCast(px))] = card_pixels[@as(usize, y) * CARD_WIDTH + x];
        }
    }
}

test "placeholder maps logical card bounds through device rotation" {
    const width: u32 = 752;
    const height: u32 = 560;
    const pixels = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0);

    render(pixels, width, height, "Game", 10, 20, .{
        .background = 0xff112233,
        .foreground = 0xffddeeff,
        .accent = 0xff445566,
    });

    try std.testing.expectEqual(@as(u32, 0xff445566), pixels[180 * width + 502]);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[185 * width + 507]);
    try std.testing.expectEqual(@as(u32, 0), pixels[179 * width + 502]);
    try std.testing.expectEqual(@as(u32, 0), pixels[180 * width + 501]);
}

test "placeholder card renders local border background and title" {
    const pixels = try std.testing.allocator.alloc(u32, CARD_WIDTH * CARD_HEIGHT);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0);

    renderCard(pixels, "Game", .{
        .background = 0xff112233,
        .foreground = 0xffddeeff,
        .accent = 0xff445566,
    });

    try std.testing.expectEqual(@as(u32, 0xff445566), pixels[0]);
    try std.testing.expectEqual(@as(u32, 0xff112233), pixels[4 * CARD_WIDTH + 4]);

    var title_pixels: usize = 0;
    for (pixels) |pixel| {
        if (pixel == 0xffddeeff) title_pixels += 1;
    }
    try std.testing.expect(title_pixels > 20);
}

test "placeholder draws centered title and wraps long names" {
    const width: u32 = 752;
    const height: u32 = 560;
    const pixels = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0);

    render(pixels, width, height, "A Very Long Placeholder Game Name", 10, 20, .{
        .background = 0xff101010,
        .foreground = 0xffffffff,
        .accent = 0xff4477aa,
    });

    var title_pixels: usize = 0;
    for (pixels, 0..) |pixel, i| {
        const x = i % width;
        const y = i / width;
        if (x >= 510 and x < 734 and y >= 190 and y < 530 and pixel == 0xffffffff) title_pixels += 1;
    }
    try std.testing.expect(title_pixels > 20);
}

test "placeholder wrapping preserves words moved to later lines" {
    const font = atlas.getAtlas(.bold, 28.0);
    var lines: [MAX_LINES][]const u8 = undefined;
    var line_buffers: [MAX_LINES][MAX_LINE_BYTES]u8 = undefined;
    const line_count = layoutTitle("One Two Three Four Five Six Seven Eight", font, &lines, &line_buffers);
    const words = [_][]const u8{ "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight" };

    try std.testing.expect(line_count > 1);
    for (words) |word| {
        var found = false;
        for (lines[0..line_count]) |line| {
            if (std.mem.indexOf(u8, line, word) != null) {
                found = true;
                break;
            }
        }
        try std.testing.expect(found);
    }
}

test "placeholder wrapping respects fixed line capacity" {
    const font = atlas.getAtlas(.bold, 28.0);
    var source: [65]u8 = undefined;
    @memset(source[0..63], 1);
    source[63] = ' ';
    source[64] = 'X';
    var lines: [MAX_LINES][]const u8 = undefined;
    var line_buffers: [MAX_LINES][MAX_LINE_BYTES]u8 = undefined;

    const line_count = layoutTitle(&source, font, &lines, &line_buffers);
    try std.testing.expect(line_count > 0);
}

test "placeholder truncation preserves UTF-8 boundaries" {
    var source: [80]u8 = undefined;
    var source_len: usize = 0;
    for (0..40) |_| {
        source[source_len] = 0xc3;
        source[source_len + 1] = 0xa9;
        source_len += 2;
    }

    const font = atlas.getAtlas(.bold, 28.0);
    var lines: [MAX_LINES][]const u8 = undefined;
    var line_buffers: [MAX_LINES][MAX_LINE_BYTES]u8 = undefined;
    const line_count = layoutTitle(source[0..source_len], font, &lines, &line_buffers);

    try std.testing.expect(line_count > 0);
    for (lines[0..line_count]) |line| {
        try std.testing.expect(std.unicode.utf8ValidateSlice(line));
    }
}

test "placeholder bounds oversized names within the card" {
    const width: u32 = 752;
    const height: u32 = 560;
    const pixels = try std.testing.allocator.alloc(u32, width * height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, 0);

    const name = "ABCDEFGHIJKLMNOPQRSTUVWXYZ 0123456789 placeholder title that keeps going";
    render(pixels, width, height, name, 10, 20, .{
        .background = 0xff202020,
        .foreground = 0xffeeeeee,
        .accent = 0xffaa5500,
    });

    for (pixels, 0..) |pixel, i| {
        const x = i % width;
        const y = i / width;
        if (x >= 502 and x < 742 and y >= 180 and y < 540) continue;
        try std.testing.expect(pixel == 0);
    }
}
