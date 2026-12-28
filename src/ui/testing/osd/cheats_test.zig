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

const flip_width: u32 = 752;
const brick_width: u32 = 1024;
const xu_width: u32 = 640;

fn render(pixels: []u32, view: subject.CheatsCardView) void {
    renderAt(pixels, 2, flip_width, view);
}

fn renderAt(pixels: []u32, scale: u8, screen_width: u32, view: subject.CheatsCardView) void {
    const source: Source = .{
        .descs = &.{ "Infinite lives", "Max money and a very long description that cannot fit on one row", "Moon jump", "All items", "Debug menu", "Invincible", "Level select", "Walk through walls" },
        .on = &.{ true, false, true, false, false, false, false, false },
    };
    subject.renderCheatsCard(std.testing.io, std.testing.allocator, pixels, scale, screen_width, &source, view, bg, fg, accent, .nintendo);
}

test "cheats card fills the selected row with the accent" {
    const w = subject.cheatsCardWidth(2, flip_width);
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
    try std.testing.expect(subject.cheatsCardWidth(2, flip_width) <= 752);
}

test "cheats card fits the Flip hardware OSD layer" {
    // flip_gfx.osdLayerDimensions(752, 2).height; a taller card falls back to the CPU blend.
    try std.testing.expect(subject.cheatsCardHeight(2) <= 444);
}

test "cheats card fits the XU Mini M screen" {
    // The runner drops a card larger than the screen, leaving only the dimmed game.
    try std.testing.expect(subject.cheatsCardWidth(1, xu_width) <= xu_width);
    try std.testing.expect(subject.cheatsCardWidth(2, xu_width) <= xu_width);
    try std.testing.expect(subject.cheatsCardHeight(2) <= 480);
}

test "cheats card keeps its full width where the screen has room" {
    try std.testing.expectEqual(@as(u32, 680), subject.cheatsCardWidth(2, flip_width));
    try std.testing.expectEqual(@as(u32, 1020), subject.cheatsCardWidth(3, brick_width));
}

test "cheats hints fit on the XU Mini M card" {
    const w: usize = subject.cheatsCardWidth(2, xu_width);
    const h: usize = subject.cheatsCardHeight(2);
    const pixels = try std.testing.allocator.alloc(u32, w * h);
    defer std.testing.allocator.free(pixels);
    renderAt(pixels, 2, xu_width, .{ .selected = 0, .scroll_top = 0 });
    // The hint row's left margin, inside the card's straight edges, holds only card fill.
    const fill = pixels[(h - 50) * w + w / 2];
    for (h - 45..h - 15) |y| {
        for (2..12) |x| try std.testing.expectEqual(fill, pixels[y * w + x]);
    }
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
    const w = subject.cheatsCardWidth(2, flip_width);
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
        const w: usize = subject.cheatsCardWidth(2, flip_width);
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

const long_source: Source = .{
    .descs = &.{ "Infinite lives", "Max money and a very long description that cannot fit on one row", "Moon jump", "All items", "Debug menu", "Invincible", "Level select", "Walk through walls" },
    .on = &.{ true, false, true, false, false, false, false, false },
};

fn expectNear(want: []const u32, got: []const u32) !void {
    for (want, got, 0..) |a, b, i| {
        inline for ([_]u5{ 0, 8, 16, 24 }) |sh| {
            const ca: i32 = @intCast((a >> sh) & 0xFF);
            const cb: i32 = @intCast((b >> sh) & 0xFF);
            if (@abs(ca - cb) > 2) {
                std.debug.print("pixel {d}: want {x:0>8} got {x:0>8}\n", .{ i, a, b });
                return error.TestExpectedEqual;
            }
        }
    }
}

const Rig = struct {
    retained: subject.CheatsRetained,
    tile: []u32,
    want: []u32,
    scale: u8,
    screen_width: u32,
    fn init(scale: u8, screen_width: u32) !Rig {
        const n = @as(usize, subject.cheatsCardWidth(scale, screen_width)) * subject.cheatsCardHeight(scale);
        const tile = try std.testing.allocator.alloc(u32, n);
        errdefer std.testing.allocator.free(tile);
        const want = try std.testing.allocator.alloc(u32, n);
        errdefer std.testing.allocator.free(want);
        return .{ .retained = try subject.CheatsRetained.init(std.testing.allocator, scale, screen_width), .tile = tile, .want = want, .scale = scale, .screen_width = screen_width };
    }
    fn deinit(self: *Rig) void {
        self.retained.deinit(std.testing.allocator);
        std.testing.allocator.free(self.tile);
        std.testing.allocator.free(self.want);
    }
    fn draw(self: *Rig, source: *const Source, view: subject.CheatsCardView) bool {
        return self.retained.render(std.testing.io, std.testing.allocator, self.tile, self.scale, source, view, bg, fg, accent, .nintendo);
    }
    fn check(self: *Rig, source: *const Source, view: subject.CheatsCardView) !void {
        subject.renderCheatsCard(std.testing.io, std.testing.allocator, self.want, self.scale, self.screen_width, source, view, bg, fg, accent, .nintendo);
        try expectNear(self.want, self.tile);
    }
};

test "retained matches reference" {
    const views = [_]subject.CheatsCardView{
        .{ .selected = 99, .scroll_top = 0 },
        .{ .selected = 0, .scroll_top = 0 },
        .{ .selected = 4, .scroll_top = 2 },
        .{ .selected = 1, .scroll_top = 0, .marquee_elapsed_ns = 1_700_000_000 },
        .{ .selected = 0, .scroll_top = 0, .filtered = true },
        .{ .selected = 0, .scroll_top = 0, .show_filter_hint = false },
        .{ .selected = 0, .scroll_top = 0, .message = "Reset failed" },
        .{ .selected = 2, .scroll_top = 0, .bar_row = 2.5 },
        .{ .selected = 2, .scroll_top = 0, .bar_row = 2.3 },
    };
    for ([_]u8{ 1, 2, 3, 2 }, [_]u32{ flip_width, flip_width, brick_width, xu_width }) |scale, screen_width| {
        var rig = try Rig.init(scale, screen_width);
        defer rig.deinit();
        for (views) |view| {
            _ = rig.draw(&long_source, view);
            rig.check(&long_source, view) catch |e| {
                std.debug.print("scale {d} screen {d} view {any}\n", .{ scale, screen_width, view });
                return e;
            };
        }
    }
}

test "steady frame redraws nothing" {
    var rig = try Rig.init(2, flip_width);
    defer rig.deinit();
    const view: subject.CheatsCardView = .{ .selected = 2, .scroll_top = 0 };
    try std.testing.expect(rig.draw(&long_source, view));
    rig.retained.card.resetCounters();
    try std.testing.expect(!rig.draw(&long_source, view));
    try std.testing.expectEqual(@as(u32, 0), rig.retained.card.redraws);
}

test "toggle redraws only that row" {
    var rig = try Rig.init(2, flip_width);
    defer rig.deinit();
    var on = [_]bool{ true, false, true, false, false, false, false, false };
    var source: Source = .{ .descs = long_source.descs, .on = &on };
    const view: subject.CheatsCardView = .{ .selected = 0, .scroll_top = 0 };
    _ = rig.draw(&source, view);
    rig.retained.card.resetCounters();
    on[3] = true;
    source.on = &on;
    try std.testing.expect(rig.draw(&source, view));
    try std.testing.expectEqual(@as(u32, 1), rig.retained.card.redraws);
    try rig.check(&source, view);
}

test "scroll remaps rows by content" {
    var rig = try Rig.init(2, flip_width);
    defer rig.deinit();
    _ = rig.draw(&long_source, .{ .selected = 5, .scroll_top = 0 });
    rig.retained.card.resetCounters();
    const next: subject.CheatsCardView = .{ .selected = 6, .scroll_top = 1 };
    try std.testing.expect(rig.draw(&long_source, next));
    try std.testing.expect(rig.retained.card.redraws <= 3);
    try rig.check(&long_source, next);
}

test "marquee redraws only the selected row" {
    var rig = try Rig.init(2, flip_width);
    defer rig.deinit();
    _ = rig.draw(&long_source, .{ .selected = 1, .scroll_top = 0, .marquee_elapsed_ns = 1_200_000_000 });
    rig.retained.card.resetCounters();
    const next: subject.CheatsCardView = .{ .selected = 1, .scroll_top = 0, .marquee_elapsed_ns = 1_600_000_000 };
    try std.testing.expect(rig.draw(&long_source, next));
    try std.testing.expectEqual(@as(u32, 1), rig.retained.card.redraws);
    try rig.check(&long_source, next);
}

test "bar slide redraws nothing" {
    var rig = try Rig.init(2, flip_width);
    defer rig.deinit();
    _ = rig.draw(&long_source, .{ .selected = 3, .scroll_top = 0, .bar_row = 2 });
    rig.retained.card.resetCounters();
    const next: subject.CheatsCardView = .{ .selected = 3, .scroll_top = 0, .bar_row = 2.3 };
    try std.testing.expect(rig.draw(&long_source, next));
    try std.testing.expect(rig.retained.card.redraws <= 1);
    try rig.check(&long_source, next);
}
