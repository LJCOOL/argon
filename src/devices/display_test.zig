const std = @import("std");
const fb_mod = @import("fb");
const display = @import("display/display.zig");
const panel_order = @import("panel_order.zig");
const PanelOrientation = @import("config.zig").PanelOrientation;

const W: u32 = 640;
const H: u32 = 480;
const orientations = [_]PanelOrientation{ .upright, .rotated_180, .rotated_90, .rotated_270 };

const FakeFb = struct {
    var_info: fb_mod.FbVarScreenInfo,
    mapped: []u8,
    phys_w: u32,
    page_bytes: usize,
    pans: u32 = 0,

    fn create(allocator: std.mem.Allocator, comptime o: PanelOrientation, page_count: u32) !FakeFb {
        const phys = panel_order.physicalSize(o, W, H);
        var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
        info.xres = phys.w;
        info.yres = phys.h;
        info.xres_virtual = phys.w;
        info.yres_virtual = phys.h * page_count;
        info.bits_per_pixel = 32;
        const page_bytes = @as(usize, phys.w) * 4 * phys.h;
        const mapped = try allocator.alloc(u8, page_bytes * page_count);
        @memset(mapped, 0x11);
        return .{ .var_info = info, .mapped = mapped, .phys_w = phys.w, .page_bytes = page_bytes };
    }

    fn destroy(self: *FakeFb, allocator: std.mem.Allocator) void {
        allocator.free(self.mapped);
    }

    fn getVar(context: *anyopaque, out: *fb_mod.FbVarScreenInfo) bool {
        const self: *FakeFb = @ptrCast(@alignCast(context));
        out.* = self.var_info;
        return true;
    }

    fn pan(context: *anyopaque, info: *const fb_mod.FbVarScreenInfo) bool {
        const self: *FakeFb = @ptrCast(@alignCast(context));
        self.pans += 1;
        self.var_info.yoffset = info.yoffset;
        return true;
    }

    fn fb(self: *FakeFb) display.Fb {
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped, .line_length = self.phys_w * 4 };
    }

    fn page(self: *const FakeFb, index: u32) []const u32 {
        const bytes = self.mapped[@as(usize, index) * self.page_bytes ..][0..self.page_bytes];
        return @alignCast(std.mem.bytesAsSlice(u32, bytes));
    }

    fn shownPage(self: *const FakeFb) u32 {
        return if (self.var_info.yoffset == self.var_info.yres) 1 else 0;
    }
};

fn pattern(allocator: std.mem.Allocator, salt: u32) ![]u32 {
    const src = try allocator.alloc(u32, W * H);
    for (src, 0..) |*p, i| p.* = 0xff000000 | (@as(u32, @intCast(i)) +% salt);
    return src;
}

fn expectRotated(comptime o: PanelOrientation, fake: *const FakeFb, index: u32, src: []const u32) !void {
    const dst = fake.page(index);
    for (0..H) |y| for (0..W) |x| {
        const p = panel_order.point(o, @intCast(x), @intCast(y), W, H);
        try std.testing.expectEqual(src[y * W + x], dst[@as(usize, p.y) * fake.phys_w + p.x]);
    };
    // Upright and 180 must match today's 1-D panel_order.index mapping byte for byte.
    if (comptime o == .upright or o == .rotated_180) {
        for (src, 0..) |v, i| try std.testing.expectEqual(v, dst[panel_order.index(o, i, src.len)]);
    }
}

test "present lands rotated" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 1);
        defer fake.destroy(allocator);
        var d = try display.Display(o).openFb(fake.fb(), null);
        defer d.close();
        try std.testing.expectEqual(W, d.width);
        try std.testing.expectEqual(H, d.height);
        const src = try pattern(allocator, 7);
        defer allocator.free(src);
        try d.present(src);
        try expectRotated(o, &fake, 0, src);
    }
}

test "readShown round-trips" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 2);
        defer fake.destroy(allocator);
        var d = try display.Display(o).openFb(fake.fb(), null);
        defer d.close();
        const src = try pattern(allocator, 99);
        defer allocator.free(src);
        try d.present(src);
        const back = try allocator.alloc(u32, W * H);
        defer allocator.free(back);
        try d.readShown(back);
        try std.testing.expectEqualSlices(u32, src, back);
        try std.testing.expectError(error.FrameSize, d.readShown(back[1..]));
    }
}

test "pans when room" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 2);
        defer fake.destroy(allocator);
        var d = try display.Display(o).openFb(fake.fb(), null);
        defer d.close();
        const a = try pattern(allocator, 1);
        defer allocator.free(a);
        const b = try pattern(allocator, 2);
        defer allocator.free(b);
        try d.present(a);
        try std.testing.expectEqual(@as(u32, 1), fake.pans);
        try std.testing.expectEqual(@as(u32, 1), fake.shownPage());
        try expectRotated(o, &fake, 1, a);
        try d.present(b);
        try std.testing.expectEqual(@as(u32, 2), fake.pans);
        try std.testing.expectEqual(@as(u32, 0), fake.shownPage());
        try expectRotated(o, &fake, 0, b);
        try expectRotated(o, &fake, 1, a);
    }
}

test "presentShared writes the page a co-owner left hidden and reports the new one" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, .rotated_180, 3);
    defer fake.destroy(allocator);
    var d = try display.Display(.rotated_180).openFb(fake.fb(), null);
    defer d.close();
    const a = try pattern(allocator, 5);
    defer allocator.free(a);
    // A GPU presenter panned to page 1 behind the display's back.
    var shown: u1 = 1;
    try d.presentShared(a, &shown);
    try std.testing.expectEqual(@as(u1, 0), shown);
    try std.testing.expectEqual(@as(u32, 0), fake.var_info.yoffset);
    try expectRotated(.rotated_180, &fake, 0, a);
}

test "single buffer never pans" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 1);
        defer fake.destroy(allocator);
        try std.testing.expectEqual(fake.var_info.yres, fake.var_info.yres_virtual);
        var d = try display.Display(o).openFb(fake.fb(), null);
        defer d.close();
        const src = try pattern(allocator, 3);
        defer allocator.free(src);
        try d.present(src);
        try d.present(src);
        try std.testing.expectEqual(@as(u32, 0), fake.pans);
        try expectRotated(o, &fake, 0, src);
        try d.presentBlack();
        for (fake.page(0)) |v| try std.testing.expectEqual(@as(u32, 0xff000000), v);
    }
}

test "in-place presents rewrite the shown page without panning" {
    const allocator = std.testing.allocator;
    for ([_]u32{ 0, 1 }) |shown| {
        var fake = try FakeFb.create(allocator, .upright, 2);
        defer fake.destroy(allocator);
        fake.var_info.yoffset = shown * fake.var_info.yres;
        var d = try display.Display(.upright).openFb(fake.fb(), null);
        defer d.close();
        d.writeInPlace();
        const src = try pattern(allocator, 11);
        defer allocator.free(src);
        try d.present(src);
        try d.present(src);
        try std.testing.expectEqual(@as(u32, 0), fake.pans);
        try expectRotated(.upright, &fake, shown, src);
    }
}

test "a third shown page is read back, rewritten in place, and flipped away from" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, .upright, 3);
    defer fake.destroy(allocator);
    fake.var_info.yoffset = 2 * fake.var_info.yres;
    const shown = try pattern(allocator, 12);
    defer allocator.free(shown);
    @memcpy(fake.mapped[2 * fake.page_bytes ..], std.mem.sliceAsBytes(shown));
    var d = try display.Display(.upright).openFb(fake.fb(), null);
    defer d.close();
    const back = try allocator.alloc(u32, W * H);
    defer allocator.free(back);
    try d.readShown(back);
    try std.testing.expectEqualSlices(u32, shown, back);

    const src = try pattern(allocator, 13);
    defer allocator.free(src);
    try d.present(src);
    try std.testing.expectEqual(@as(u32, 0), fake.var_info.yoffset);
    try expectRotated(.upright, &fake, 0, src);

    fake.var_info.yoffset = 2 * fake.var_info.yres;
    var in_place = try display.Display(.upright).openFb(fake.fb(), null);
    defer in_place.close();
    in_place.writeInPlace();
    fake.pans = 0;
    try in_place.present(src);
    try std.testing.expectEqual(@as(u32, 0), fake.pans);
    try expectRotated(.upright, &fake, 2, src);
}

test "short frame is FrameSize and writes nothing" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 2);
        defer fake.destroy(allocator);
        var d = try display.Display(o).openFb(fake.fb(), null);
        defer d.close();
        const src = try pattern(allocator, 5);
        defer allocator.free(src);
        try std.testing.expectError(error.FrameSize, d.present(src[0 .. src.len - 1]));
        try std.testing.expectEqual(@as(u32, 0), fake.pans);
        for (fake.mapped) |byte| try std.testing.expectEqual(@as(u8, 0x11), byte);
    }
}

const FakeRotator = struct {
    calls: u32 = 0,
    accept: bool,
    seen: ?PanelOrientation = null,
    last_offset: usize = 0,
    last_size: [2]u32 = .{ 0, 0 },

    fn copy(ctx: *anyopaque, job: *const display.Copy) bool {
        const self: *FakeRotator = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        self.seen = job.orientation;
        self.last_offset = job.dst_offset_bytes;
        self.last_size = .{ job.width, job.height };
        if (!self.accept) return false;
        @memset(job.dst, 0xabcdef01);
        return true;
    }

    fn rotator(self: *FakeRotator) display.Rotator {
        return .{ .ctx = self, .copyFn = copy };
    }
};

test "hardware rotator used once and CPU skipped" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 1);
        defer fake.destroy(allocator);
        var hw: FakeRotator = .{ .accept = true };
        var d = try display.Display(o).openFb(fake.fb(), hw.rotator());
        defer d.close();
        const src = try pattern(allocator, 11);
        defer allocator.free(src);
        try d.present(src);
        try std.testing.expectEqual(@as(u32, 1), hw.calls);
        try std.testing.expectEqual(o, hw.seen.?);
        // The CPU copy would have overwritten the rotator's fill.
        for (fake.page(0)) |v| try std.testing.expectEqual(@as(u32, 0xabcdef01), v);
    }
}

test "hardware rotator false falls back to CPU" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 2);
        defer fake.destroy(allocator);
        var hw: FakeRotator = .{ .accept = false };
        var d = try display.Display(o).openFb(fake.fb(), hw.rotator());
        defer d.close();
        const src = try pattern(allocator, 13);
        defer allocator.free(src);
        try d.present(src);
        try std.testing.expectEqual(@as(u32, 1), hw.calls);
        try expectRotated(o, &fake, 1, src);
    }
}

test "hardware rotator receives the logical size and the back page offset" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 2);
        defer fake.destroy(allocator);
        var hw: FakeRotator = .{ .accept = true };
        var d = try display.Display(o).openFb(fake.fb(), hw.rotator());
        defer d.close();
        const src = try allocator.alloc(u32, W * H);
        defer allocator.free(src);
        try d.present(src);
        try std.testing.expectEqual(fake.page_bytes, hw.last_offset);
        try std.testing.expectEqual([2]u32{ W, H }, hw.last_size);
        try d.present(src);
        try std.testing.expectEqual(@as(usize, 0), hw.last_offset);
    }
}

test "fillPage turns a frame into the named page without panning" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 3);
        defer fake.destroy(allocator);
        var d = try display.Display(o).openFb(fake.fb(), null);
        defer d.close();
        try std.testing.expectEqual(@as(u32, 3), d.pageCount());
        const src = try pattern(allocator, 17);
        defer allocator.free(src);
        try d.fillPage(2, src);
        try expectRotated(o, &fake, 2, src);
        try std.testing.expectEqual(@as(u32, 0), fake.pans);
        try std.testing.expectError(error.WriteFailed, d.fillPage(3, src));
        try std.testing.expectError(error.FrameSize, d.fillPage(0, src[1..]));
    }
}

test "writePage prefers the rotator and falls back to one CPU pass" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 2);
        defer fake.destroy(allocator);
        const src = try pattern(allocator, 19);
        defer allocator.free(src);
        const page: []u32 = @alignCast(std.mem.bytesAsSlice(u32, fake.mapped[fake.page_bytes..][0..fake.page_bytes]));
        var hw: FakeRotator = .{ .accept = true };
        display.writePage(o, hw.rotator(), src, W, H, page, fake.phys_w, fake.page_bytes);
        try std.testing.expectEqual(@as(u32, 1), hw.calls);
        try std.testing.expectEqual(fake.page_bytes, hw.last_offset);
        for (fake.page(1)) |v| try std.testing.expectEqual(@as(u32, 0xabcdef01), v);
        var refusing: FakeRotator = .{ .accept = false };
        display.writePage(o, refusing.rotator(), src, W, H, page, fake.phys_w, fake.page_bytes);
        try expectRotated(o, &fake, 1, src);
    }
}

const BlendStub = struct {
    calls: u32 = 0,

    fn copy(_: *anyopaque, _: *const display.Copy) bool {
        return false;
    }

    fn blend(ctx: *anyopaque, _: *const display.Blend) bool {
        const self: *BlendStub = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        return false;
    }

    fn rotator(self: *BlendStub) display.Rotator {
        return .{ .ctx = self, .copyFn = copy, .blendFn = blend };
    }
};

/// Opens a one-page display over `fake` and fills it with opaque blue.
fn bluePage(comptime o: PanelOrientation, allocator: std.mem.Allocator, fake: *FakeFb, rotator: ?display.Rotator) !display.Display(o) {
    var d = try display.Display(o).openFb(fake.fb(), rotator);
    const blue = try allocator.alloc(u32, W * H);
    defer allocator.free(blue);
    @memset(blue, 0xff0000ff);
    try d.present(blue);
    return d;
}

test "blendPage blends a straight layer on the CPU when no rotator takes it" {
    const allocator = std.testing.allocator;
    inline for (orientations) |o| {
        var fake = try FakeFb.create(allocator, o, 1);
        defer fake.destroy(allocator);
        var d = try bluePage(o, allocator, &fake, null);
        defer d.close();
        const layer = [_]u32{ 0x80ff0000, 0x00000000 };
        try d.blendPage(0, &layer, 2, .straight, .{ .x = 0, .y = 0, .width = 2, .height = 1 });
        const out = try allocator.alloc(u32, W * H);
        defer allocator.free(out);
        try d.readShown(out);
        try std.testing.expectEqual(@as(u32, 0xff80007f), out[0]);
        try std.testing.expectEqual(@as(u32, 0xff0000ff), out[1]);
    }
}

test "blendPage blends a premultiplied layer" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, .rotated_90, 1);
    defer fake.destroy(allocator);
    var d = try bluePage(.rotated_90, allocator, &fake, null);
    defer d.close();
    const layer = [_]u32{0x80800000};
    try d.blendPage(0, &layer, 1, .premultiplied, .{ .x = 5, .y = 7, .width = 1, .height = 1 });
    const out = try allocator.alloc(u32, W * H);
    defer allocator.free(out);
    try d.readShown(out);
    try std.testing.expectEqual(@as(u32, 0xff80007f), out[7 * W + 5]);
}

test "blendPage falls back to the CPU when blendFn declines" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, .rotated_90, 1);
    defer fake.destroy(allocator);
    var stub: BlendStub = .{};
    var d = try bluePage(.rotated_90, allocator, &fake, stub.rotator());
    defer d.close();
    const layer = [_]u32{0x80ff0000};
    try d.blendPage(0, &layer, 1, .straight, .{ .x = 0, .y = 0, .width = 1, .height = 1 });
    try std.testing.expectEqual(@as(u32, 1), stub.calls);
    const out = try allocator.alloc(u32, W * H);
    defer allocator.free(out);
    try d.readShown(out);
    try std.testing.expectEqual(@as(u32, 0xff80007f), out[0]);
}

test "blendPage at the bottom-right edge stays inside the page" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, .rotated_90, 1);
    defer fake.destroy(allocator);
    var d = try bluePage(.rotated_90, allocator, &fake, null);
    defer d.close();
    var layer: [100]u32 = @splat(0xffffffff);
    try d.blendPage(0, &layer, 10, .straight, .{ .x = 630, .y = 470, .width = 10, .height = 10 });
    const out = try allocator.alloc(u32, W * H);
    defer allocator.free(out);
    try d.readShown(out);
    for (0..H) |y| for (0..W) |x| {
        const inside = x >= 630 and y >= 470;
        try std.testing.expectEqual(@as(u32, if (inside) 0xffffffff else 0xff0000ff), out[y * W + x]);
    };
}

test "blendPage rejects a rect off the screen" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, .rotated_90, 1);
    defer fake.destroy(allocator);
    var d = try bluePage(.rotated_90, allocator, &fake, null);
    defer d.close();
    var layer: [10]u32 = @splat(0);
    try std.testing.expectError(error.FrameSize, d.blendPage(0, &layer, 10, .straight, .{ .x = 635, .y = 0, .width = 10, .height = 1 }));
}
