//! Exercises power behavior and regression cases.

const subject = @import("power.zig");
const OwnerHold = subject.OwnerHold;
const builtin = subject.TestAccess.builtin;
const device = subject.TestAccess.device;
const fb_size = subject.fb_size;
const linux = subject.TestAccess.linux;
const renderCrtFadeFrame = subject.renderCrtFadeFrame;
const renderCrtSqueezeFrame = subject.renderCrtSqueezeFrame;
const runCaptureOutput = subject.runCaptureOutput;
const std = @import("std");

test "inactive owner hold release is idempotent" {
    var hold = OwnerHold{ .pid = 0, .active = false };
    hold.release();
    try std.testing.expect(!hold.active);
}

/// Returns one row of opaque black BGRA pixels.
fn opaqueBlackRow() [device.config.screen_width * 4]u8 {
    var row: [device.config.screen_width * 4]u8 = [_]u8{0} ** (device.config.screen_width * 4);
    var i: usize = 3;
    while (i < row.len) : (i += 4) row[i] = 0xFF;
    return row;
}

fn fillGradient(buf: *[fb_size]u8, v: u8) void {
    @memset(buf, v);

    var i: usize = 3;
    while (i < buf.len) : (i += 4) buf[i] = 0xFF;
}

test "squeeze t=0 renders the source frame unchanged (scale 1.0)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtSqueezeFrame(0.0, &src, &dest);

    const center_y = device.config.screen_height / 2;
    const row_stride = device.config.screen_width * 4;
    const row = center_y * row_stride;
    try std.testing.expectEqualSlices(u8, src[row .. row + row_stride], dest[row .. row + row_stride]);
}

test "squeeze t=1 renders top and bottom rows black" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtSqueezeFrame(1.0, &src, &dest);
    const row_stride = device.config.screen_width * 4;
    const top = dest[0..row_stride];
    const bottom = dest[(device.config.screen_height - 1) * row_stride .. device.config.screen_height * row_stride];
    const black = opaqueBlackRow();
    try std.testing.expectEqualSlices(u8, &black, top);
    try std.testing.expectEqualSlices(u8, &black, bottom);
}

test "squeeze renders opaque pixels from a transparent source" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    @memset(&src, 0);
    renderCrtSqueezeFrame(0.5, &src, &dest);
    var i: usize = 3;
    while (i < dest.len) : (i += 4) try std.testing.expectEqual(@as(u8, 0xFF), dest[i]);
}

test "the final shutdown frame is opaque black" {
    var i: usize = 0;
    while (i < fb_size) : (i += 4) {
        try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0xFF }, subject.fb_black_buf[i..][0..4]);
    }
}

test "fade t=0 renders the source center row unchanged (brightness 1.0)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtFadeFrame(0.0, &src, &dest);
    const center_y = device.config.screen_height / 2;
    const row_stride = device.config.screen_width * 4;
    const row = center_y * row_stride;

    try std.testing.expectEqualSlices(u8, src[row .. row + row_stride], dest[row .. row + row_stride]);
}

test "fade t=1 renders all rows black (brightness 0)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 42);
    renderCrtFadeFrame(1.0, &src, &dest);
    var y: u32 = 0;
    const row_stride = device.config.screen_width * 4;
    const black = opaqueBlackRow();
    while (y < device.config.screen_height) : (y += 1) {
        try std.testing.expectEqualSlices(u8, &black, dest[y * row_stride .. (y + 1) * row_stride]);
    }
}

test "capture rejects output when command fails" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var buf: [128]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), runCaptureOutput(&.{ "/bin/sh", "-c", "printf '{\"battery\":0,\"charging\":0}'; exit 1" }, &buf));
    const n = runCaptureOutput(&.{ "/bin/sh", "-c", "printf ok" }, &buf);
    try std.testing.expectEqualStrings("ok", buf[0..n]);
}

test "shutdown asks the launcher for its frame only when fb0 shows a page past its two" {
    const handBackWanted = subject.TestAccess.handBackWanted;
    try std.testing.expect(handBackWanted(true, 2 * 768, 768));
    try std.testing.expect(!handBackWanted(true, 768, 768));
    try std.testing.expect(!handBackWanted(true, 0, 768));
    // A presenter without a handler must never get the signal: its default action kills.
    try std.testing.expect(!handBackWanted(false, 2 * 768, 768));
}

test "wake frame t runs from 1 to 0 over the duration" {
    try std.testing.expectEqual(@as(f32, 1.0), subject.wakeFrameT(0, 300));
    try std.testing.expectEqual(@as(f32, 0.5), subject.wakeFrameT(150, 300));
    try std.testing.expectEqual(@as(f32, 0.0), subject.wakeFrameT(400, 300));
}

/// Holds a quarter-turned panel's pages in memory for display tests.
const FakeFb = struct {
    const display = device.display;
    const W = device.config.screen_width;
    const H = device.config.screen_height;

    info: display.VarScreenInfo,
    mapped: []u8,

    fn create(allocator: std.mem.Allocator) !FakeFb {
        var info = std.mem.zeroes(display.VarScreenInfo);
        info.xres = H;
        info.yres = W;
        info.xres_virtual = H;
        info.yres_virtual = W * 2;
        info.bits_per_pixel = 32;
        const mapped = try allocator.alloc(u8, fb_size * 2);
        @memset(mapped, 0x11);
        return .{ .info = info, .mapped = mapped };
    }

    fn getVar(context: *anyopaque, out: *display.VarScreenInfo) bool {
        const self: *FakeFb = @ptrCast(@alignCast(context));
        out.* = self.info;
        return true;
    }

    fn pan(context: *anyopaque, info: *const display.VarScreenInfo) bool {
        const self: *FakeFb = @ptrCast(@alignCast(context));
        self.info.yoffset = info.yoffset;
        return true;
    }

    fn fb(self: *FakeFb) display.Fb {
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped, .line_length = H * 4 };
    }

    /// Returns the pixel at physical (px, py) of the shown page; rows are H pixels wide.
    fn physicalAt(self: *const FakeFb, px: u32, py: u32) u32 {
        const page: usize = if (self.info.yoffset == self.info.yres) 1 else 0;
        const words = std.mem.bytesAsSlice(u32, self.mapped[page * fb_size ..][0..fb_size]);
        return @as([]align(1) const u32, words)[@as(usize, py) * H + px];
    }

    /// Returns the physical pixel the panel shows for logical (x, y).
    fn shownAt(self: *const FakeFb, x: u32, y: u32) u32 {
        const page: usize = if (self.info.yoffset == self.info.yres) 1 else 0;
        const p = device.panel_order.point(.rotated_90, x, y, W, H);
        const words = std.mem.bytesAsSlice(u32, self.mapped[page * fb_size ..][0..fb_size]);
        return @as([]align(1) const u32, words)[@as(usize, p.y) * H + p.x];
    }
};

fn logicalPattern(out: []u32) void {
    for (out, 0..) |*p, i| p.* = 0xff000000 | @as(u32, @truncate(i *% 2654435761));
}

test "shutdown animation captures via readShown" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator);
    defer allocator.free(fake.mapped);
    var d = try FakeFb.display.Display(.rotated_90).openFb(fake.fb(), null);
    defer d.close();
    const frame = try allocator.alloc(u32, fb_size / 4);
    defer allocator.free(frame);
    logicalPattern(frame);
    try d.present(frame);

    try std.testing.expect(subject.TestAccess.playShutdown(&d, false));
    try std.testing.expect(subject.TestAccess.animSrcValid());
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(frame), &subject.fb_anim_src);
    // The animation ends on an opaque black panel.
    try std.testing.expectEqual(@as(u32, 0xff000000), fake.shownAt(0, 0));
    try std.testing.expectEqual(@as(u32, 0xff000000), fake.shownAt(FakeFb.W - 1, FakeFb.H - 1));
}

test "wake animation presents through display" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator);
    defer allocator.free(fake.mapped);
    var d = try FakeFb.display.Display(.rotated_90).openFb(fake.fb(), null);
    defer d.close();
    logicalPattern(@alignCast(std.mem.bytesAsSlice(u32, &subject.fb_anim_src)));
    const src = std.mem.bytesAsSlice(u32, &subject.fb_anim_src);

    subject.TestAccess.playWake(&d, true);
    // The last frame is the captured one, turned onto the quarter-turned panel.
    for ([_][2]u32{ .{ 0, 0 }, .{ FakeFb.W - 1, 0 }, .{ 0, FakeFb.H - 1 }, .{ 17, 23 } }) |at| {
        try std.testing.expectEqual(src[@as(usize, at[1]) * FakeFb.W + at[0]], fake.shownAt(at[0], at[1]));
    }
    // Fixed physical pixels, independent of panel_order: a clockwise quarter turn puts
    // logical (0, 0) at physical column H-1 of row 0, and logical (0, H-1) at physical (0, 0).
    try std.testing.expectEqual(src[0], fake.physicalAt(FakeFb.H - 1, 0));
    try std.testing.expectEqual(src[(FakeFb.H - 1) * FakeFb.W], fake.physicalAt(0, 0));
}
