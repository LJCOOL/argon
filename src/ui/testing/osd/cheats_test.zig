//! Exercises the Cheats card drawing.

const fixtures = @import("fixtures.zig");
const std = fixtures.std;
const subject = fixtures.subject;

const Source = struct {
    descs: []const []const u8,
    on: []const bool,
    pub fn count(self: *const Source) usize {
        return self.descs.len;
    }
    pub fn desc(self: *const Source, i: usize) []const u8 {
        return self.descs[i];
    }
    pub fn isOn(self: *const Source, i: usize) bool {
        return self.on[i];
    }
};

const bg: u32 = 0xff202020;
const fg: u32 = 0xffe0e0e0;
const accent: u32 = 0xff3080f0;

fn render(pixels: []u32, view: subject.CheatsCardView) void {
    renderAt(pixels, 2, view);
}

fn renderAt(pixels: []u32, scale: u8, view: subject.CheatsCardView) void {
    const source: Source = .{
        .descs = &.{ "Infinite lives", "Max money and a very long description that cannot fit on one row", "Moon jump", "All items", "Debug menu", "Invincible", "Level select", "Walk through walls" },
        .on = &.{ true, false, true, false, false, false, false, false },
    };
    subject.renderCheatsCard(std.testing.io, std.testing.allocator, pixels, scale, &source, view, bg, fg, accent, .nintendo);
}

test "cheats card fills the selected row with the accent" {
    const w = subject.cheatsCardWidth(2);
    const h = subject.cheatsCardHeight(2);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, w) * h);
    defer std.testing.allocator.free(pixels);
    render(pixels, .{ .selected = 0, .scroll_top = 0 });
    var accent_pixels: usize = 0;
    var opaque_pixels: usize = 0;
    for (pixels) |p| {
        if (p == accent) accent_pixels += 1;
        if (p >> 24 != 0) opaque_pixels += 1;
    }
    try std.testing.expect(accent_pixels > 1000);
    try std.testing.expect(opaque_pixels > pixels.len / 2);
}

test "cheats card fits six rows on the Flip" {
    try std.testing.expectEqual(@as(usize, 6), subject.CHEATS_VISIBLE_ROWS);
    try std.testing.expect(subject.cheatsCardHeight(2) <= 560);
    try std.testing.expect(subject.cheatsCardWidth(2) <= 752);
}

test "cheats marquee holds, scrolls, then holds at the end" {
    try std.testing.expectEqual(@as(f64, 0), subject.cheatsMarqueeOffset(100, 200, 0, 5_000_000_000, 2));
    try std.testing.expectEqual(@as(f64, 0), subject.cheatsMarqueeOffset(300, 200, 0, 500_000_000, 2));
    const mid = subject.cheatsMarqueeOffset(300, 200, 0, 1_500_000_000, 2);
    try std.testing.expect(mid > 0 and mid < 100);
}

test "cheats bar slides between rows and jumps when motion is off" {
    subject.setAnimationsEnabled(true);
    try std.testing.expectEqual(@as(f64, 0), subject.cheatsBarRow(0, 3, 0, 0));
    const mid = subject.cheatsBarRow(0, 3, 0, 60_000_000);
    try std.testing.expect(mid > 0 and mid < 3);
    try std.testing.expectEqual(@as(f64, 3), subject.cheatsBarRow(0, 3, 0, 200_000_000));
    subject.setAnimationsEnabled(false);
    defer subject.setAnimationsEnabled(true);
    try std.testing.expectEqual(@as(f64, 3), subject.cheatsBarRow(0, 3, 0, 0));
}

test "cheats bar draws at its row, not the selected row" {
    const w = subject.cheatsCardWidth(2);
    const h = subject.cheatsCardHeight(2);
    const pixels = try std.testing.allocator.alloc(u32, @as(usize, w) * h);
    defer std.testing.allocator.free(pixels);
    render(pixels, .{ .selected = 0, .scroll_top = 0, .bar_row = 2 });
    const x = w / 2;
    const row2_mid: usize = 12 + 48 + 2 * 48 + 22;
    try std.testing.expectEqual(accent, pixels[row2_mid * w + x]);
    const row0_mid: usize = 12 + 48 + 22;
    try std.testing.expect(pixels[row0_mid * w + x] != accent);
}

fn bandDiffers(a: []const u32, b: []const u32, w: usize, y0: usize, y1: usize) bool {
    return !std.mem.eql(u32, a[y0 * w .. y1 * w], b[y0 * w .. y1 * w]);
}

/// Leftmost column in [y0, y1) whose pixel differs from the card fill at x = w / 2 of the same row's top line.
fn leftmostInk(p: []const u32, w: usize, y0: usize, y1: usize) usize {
    const fill = p[y0 * w + w / 2];
    var best: usize = w;
    for (y0..y1) |y| {
        for (24..w) |x| {
            if (p[y * w + x] != fill) {
                best = @min(best, x);
                break;
            }
        }
    }
    return best;
}

const CardPair = struct {
    a: []u32,
    b: []u32,
    w: usize,
    h: usize,
    fn init(va: subject.CheatsCardView, vb: subject.CheatsCardView) !CardPair {
        const w: usize = subject.cheatsCardWidth(2);
        const h: usize = subject.cheatsCardHeight(2);
        const a = try std.testing.allocator.alloc(u32, w * h);
        const b = try std.testing.allocator.alloc(u32, w * h);
        render(a, va);
        render(b, vb);
        return .{ .a = a, .b = b, .w = w, .h = h };
    }
    fn deinit(self: CardPair) void {
        std.testing.allocator.free(self.a);
        std.testing.allocator.free(self.b);
    }
};

test "filtered title differs from full title" {
    const pair = try CardPair.init(.{ .selected = 0, .scroll_top = 0, .filtered = true }, .{ .selected = 0, .scroll_top = 0 });
    defer pair.deinit();
    try std.testing.expect(bandDiffers(pair.a, pair.b, pair.w, 0, pair.h / 8));
}

test "filter hint hidden when nothing is on" {
    const pair = try CardPair.init(.{ .selected = 0, .scroll_top = 0, .show_filter_hint = false }, .{ .selected = 0, .scroll_top = 0 });
    defer pair.deinit();
    const y0 = pair.h - pair.h / 10;
    const y1 = pair.h - 8;
    try std.testing.expect(bandDiffers(pair.a, pair.b, pair.w, y0, y1));
    try std.testing.expect(leftmostInk(pair.a, pair.w, y0, y1) > leftmostInk(pair.b, pair.w, y0, y1));
}

test "filter hint label follows the view" {
    const pair = try CardPair.init(.{ .selected = 0, .scroll_top = 0, .filtered = true }, .{ .selected = 0, .scroll_top = 0 });
    defer pair.deinit();
    try std.testing.expect(bandDiffers(pair.a, pair.b, pair.w, pair.h - pair.h / 10, pair.h - 8));
}

test "bold title atlas has the middle dot" {
    try std.testing.expect(subject.cheatsTitleHasDot(2));
}
