const std = @import("std");
const fb_mod = @import("fb");
const output_contract = @import("output_contract.zig");
const panel_order = @import("panel_order.zig");
const frame_request = @import("frame_request.zig");
const fb_presenter = @import("xu_mini_m/fb_presenter.zig");
const fb_frame_presenter = @import("xu_mini_m/fb_frame_presenter.zig");
const heap_display_memory = @import("xu_mini_m/heap_display_memory.zig");
const rotate_blit = @import("xu_mini_m/rotate_blit.zig");
const fb_seam = @import("xu_mini_m/fb_seam.zig");

const W = rotate_blit.logical_width;
const H = rotate_blit.logical_height;
const O = rotate_blit.panel_orientation;
const PHYS = panel_order.physicalSize(O, W, H);
const PAGE_BYTES: usize = @as(usize, PHYS.w) * 4 * PHYS.h;

const FakeFb = struct {
    var_info: fb_mod.FbVarScreenInfo,
    mapped: []u8,
    pans: u32 = 0,
    last_yoffset: u32 = 0,
    fail_pan: bool = false,

    fn create(allocator: std.mem.Allocator, pages: u32) !FakeFb {
        var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
        info.xres = PHYS.w;
        info.yres = PHYS.h;
        info.xres_virtual = PHYS.w;
        info.yres_virtual = PHYS.h * pages;
        info.bits_per_pixel = 32;
        const mapped = try allocator.alloc(u8, PAGE_BYTES * pages);
        @memset(mapped, 0);
        return .{ .var_info = info, .mapped = mapped };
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
        if (self.fail_pan) return false;
        self.last_yoffset = info.yoffset;
        self.var_info.yoffset = info.yoffset;
        return true;
    }

    fn fb(self: *FakeFb) fb_seam.Fb {
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped, .line_length = PHYS.w * 4 };
    }

    fn pixel(self: *const FakeFb, page: u32, x: u32, y: u32) u32 {
        const p = panel_order.point(O, x, y, W, H);
        const offset = @as(usize, page) * PAGE_BYTES + (@as(usize, p.y) * PHYS.w + p.x) * 4;
        return std.mem.readInt(u32, self.mapped[offset..][0..4], .little);
    }
};

fn fillPattern(pixels: []u32, salt: u32) void {
    for (pixels, 0..) |*p, i| p.* = 0xff000000 | (@as(u32, @intCast(i)) +% salt);
}

fn submitInfo() fb_presenter.SubmitInfo {
    return .{ .frame_start_ns = 1, .acquire_wait_ns = 0, .render_done_ns = 2, .screen_kind = null };
}

test "presenter falls back to single buffer" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    var presenter = fb_presenter.Presenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();
    try std.testing.expect(presenter.enabled());

    for (0..2) |round| {
        const lease = presenter.acquire() orelse return error.NoLease;
        fillPattern(lease.pixels, @intCast(round));
        try std.testing.expect(presenter.submit(lease, submitInfo()));
        try std.testing.expectEqual(@as(u32, 0xff000000) | (5 * W + 7 + @as(u32, @intCast(round))), fake.pixel(0, 7, 5));
    }
    try std.testing.expectEqual(@as(u32, 0), fake.pans);

    var completions: [4]fb_presenter.Completion = undefined;
    try std.testing.expectEqual(@as(usize, 2), presenter.drainCompletions(&completions));
    try std.testing.expectEqual(@as(u64, 0), completions[0].fence_ns);
    try std.testing.expectEqual(@as(u32, 0), presenter.takeCounters().failed);
}

test "presenter pans alternate pages" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    var presenter = fb_presenter.Presenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();

    var lease = presenter.acquire() orelse return error.NoLease;
    fillPattern(lease.pixels, 0);
    try std.testing.expect(presenter.submit(lease, submitInfo()));
    try std.testing.expectEqual(@as(u32, 1), fake.pans);
    try std.testing.expectEqual(PHYS.h, fake.last_yoffset);
    try std.testing.expectEqual(@as(u32, 0xff000000) | (3 * W + 9), fake.pixel(1, 9, 3));
    try std.testing.expectEqual(@as(u32, 0), fake.pixel(0, 9, 3));

    lease = presenter.acquire() orelse return error.NoLease;
    fillPattern(lease.pixels, 100);
    try std.testing.expect(presenter.submit(lease, submitInfo()));
    try std.testing.expectEqual(@as(u32, 2), fake.pans);
    try std.testing.expectEqual(@as(u32, 0), fake.last_yoffset);
    try std.testing.expectEqual(@as(u32, 0xff000000) | (3 * W + 9 + 100), fake.pixel(0, 9, 3));
}

test "presenter switches to single buffer after a failed pan" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    fake.fail_pan = true;
    var presenter = fb_presenter.Presenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();

    for (0..2) |round| {
        const lease = presenter.acquire() orelse return error.NoLease;
        fillPattern(lease.pixels, @intCast(round));
        try std.testing.expect(presenter.submit(lease, submitInfo()));
        try std.testing.expectEqual(@as(u32, 0xff000000) | (W + 1 + @as(u32, @intCast(round))), fake.pixel(0, 1, 1));
    }
    try std.testing.expectEqual(@as(u32, 1), fake.pans);
}

test "presenter stays disabled on unexpected geometry" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    fake.var_info.bits_per_pixel = 16;
    var presenter = fb_presenter.Presenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();
    try std.testing.expect(!presenter.enabled());
    try std.testing.expect(presenter.acquire() == null);
}

test "cancelled lease can be acquired again" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    var presenter = fb_presenter.Presenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();
    const lease = presenter.acquire() orelse return error.NoLease;
    try std.testing.expect(presenter.acquire() == null);
    presenter.cancel(lease);
    const again = presenter.acquire() orelse return error.NoLease;
    presenter.cancel(again);
}

test "straight alpha layer blends with opacity and brightness" {
    var dst = [_]u32{ 0xff000000, 0xff000000 };
    // White at full alpha, drawn at half opacity and full brightness.
    fb_presenter.blendStraight(&dst[0], 0xffffffff, 128, 255);
    try std.testing.expectEqual(@as(u32, 0xff808080), dst[0]);
    // White at full alpha and opacity, drawn at zero brightness.
    fb_presenter.blendStraight(&dst[1], 0xffffffff, 255, 0);
    try std.testing.expectEqual(@as(u32, 0xff000000), dst[1]);
}

test "premultiplied foreground composites over primary" {
    var dst: u32 = 0xff0000ff;
    fb_presenter.blendPremultiplied(&dst, 0x80800000);
    try std.testing.expectEqual(@as(u32, 0xff80007f), dst);
}

test "layered submit composes background, layers and foreground, then releases the plan" {
    const art_frame_plan = @import("art_frame_plan");
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    var presenter = fb_presenter.Presenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();

    const background = try allocator.alloc(u32, W * H);
    defer allocator.free(background);
    @memset(background, 0xff0000ff);
    var background_source = art_frame_plan.Source{ .pixels = std.mem.sliceAsBytes(background), .width = W, .height = H, .stride_bytes = W * 4 };
    // A 2x1 card scaled to 4x2 at (-1, 10): left half red, right half green; the first column is clipped.
    var card = [_]u32{ 0xffff0000, 0xff00ff00 };
    var card_source = art_frame_plan.Source{ .pixels = std.mem.sliceAsBytes(&card), .width = 2, .height = 1, .stride_bytes = 8 };
    var plan = art_frame_plan.Plan{ .background = &background_source };
    plan.ops[0] = .{ .source = &card_source, .logical_rect = .{ .x = -1, .y = 10, .width = 4, .height = 2 }, .source_orientation = .card_local };
    plan.ops[1] = .{ .source = &card_source, .logical_rect = .{ .x = 20, .y = 20, .width = 2, .height = 1 }, .source_orientation = .card_local, .phase = .after_foreground };
    plan.len = 2;

    const lease = presenter.acquire() orelse return error.NoLease;
    @memset(lease.pixels, 0xff123456);
    @memset(lease.foreground_pixels, 0);
    lease.foreground_pixels[11 * W + 2] = 0xffffffff; // Opaque foreground over the green half.
    lease.foreground_pixels[20 * W + 20] = 0xffffffff; // Covered by the after-foreground card.
    try std.testing.expect(presenter.submitLayered(lease, &plan, submitInfo()));
    try std.testing.expectEqual(@as(u32, 1), plan.releases);
    try std.testing.expectEqual(@as(u32, 0xffff0000), fake.pixel(0, 0, 10));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(0, 2, 10));
    try std.testing.expectEqual(@as(u32, 0xffffffff), fake.pixel(0, 2, 11));
    try std.testing.expectEqual(@as(u32, 0xff0000ff), fake.pixel(0, 3, 10));
    try std.testing.expectEqual(@as(u32, 0xffff0000), fake.pixel(0, 20, 20));
    try std.testing.expectEqual(@as(u32, 0xff0000ff), fake.pixel(0, 50, 50));
}

test "frame presenter rotates a display image into its page" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    fb_frame_presenter.withFb(fake.fb());
    defer fb_frame_presenter.withFb(null);
    try std.testing.expect(fb_frame_presenter.init(.{
        .fd = -1,
        .page_count = 2,
        .line_length_bytes = PHYS.w * 4,
        .rows = PHYS.h,
        .virtual_rows = PHYS.h * 2,
        .mapped = true,
        .buffered = true,
    }));
    defer fb_frame_presenter.deinit();
    try std.testing.expect(fb_frame_presenter.displayReady());

    const image = try allocator.alloc(u32, W * H);
    defer allocator.free(image);
    fillPattern(image, 0);
    const request = frame_request.FrameRequest{ .content = .display_image, .page = 1 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try std.testing.expect(fb_frame_presenter.stageFullFrame(frame, std.mem.sliceAsBytes(image)));
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff000000) | (11 * W + 13), fake.pixel(1, 13, 11));
    try std.testing.expectEqual(@as(u32, 0), fake.pixel(0, 13, 11));

    const with_osd = frame_request.FrameRequest{ .content = .display_image, .osd = .{ .x = 0, .y = 0, .width = 8, .height = 8 } };
    try std.testing.expect(fb_frame_presenter.beginFrame(&with_osd) == null);
}

test "heap display memory allocates and frees" {
    const DM = heap_display_memory.DisplayMemory;
    try std.testing.expect(DM.isOpen());
    var a = DM.alloc(4096) orelse return error.NoBuffer;
    var b = DM.alloc(64) orelse return error.NoBuffer;
    try std.testing.expect(a.padd != 0 and a.padd != b.padd);
    a.vadd[4095] = 7;
    DM.flush(&a, 4096);
    DM.free(&a);
    DM.free(&b);
    try std.testing.expect(DM.alloc(0) == null);
}

const StubAudio = struct {
    pub const Channels = enum { mono, stereo };
    pub fn isLoaded() bool {
        return true;
    }
    pub fn prime() void {}
    pub fn beginSend() void {}
    pub fn sendAndLimit() void {}
    pub fn stopSend() void {}
};

test "contract satisfied" {
    comptime output_contract.requireAll(
        fb_presenter.Presenter,
        fb_presenter.Lease,
        fb_presenter.SubmitInfo,
        fb_presenter.Completion,
        fb_frame_presenter,
        StubAudio,
        heap_display_memory.DisplayMemory,
    );
    try std.testing.expect(fb_frame_presenter.composes_pages);
}

test "software path frame lands rotated and pans" {
    const software_present = @import("xu_mini_m/software_present.zig");
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    software_present.withFb(fake.fb());
    defer software_present.withFb(null);

    const logical = try allocator.alloc(u32, W * H);
    defer allocator.free(logical);
    fillPattern(logical, 0);
    try std.testing.expectEqual(@as(?u1, 1), software_present.presentLogicalFrame(-1, std.mem.sliceAsBytes(logical)));
    try std.testing.expectEqual(@as(u32, 0xff000000) | (479 * W + 639), fake.pixel(1, 639, 479));
    try std.testing.expectEqual(PHYS.h, fake.last_yoffset);

    fillPattern(logical, 5);
    try std.testing.expectEqual(@as(?u1, 0), software_present.presentLogicalFrame(-1, std.mem.sliceAsBytes(logical)));
    try std.testing.expectEqual(@as(u32, 0xff000000) | (2 * W + 3 + 5), fake.pixel(0, 3, 2));

    // Single-buffered framebuffer: no pan, writes land in the shown page.
    var flat = try FakeFb.create(allocator, 1);
    defer flat.destroy(allocator);
    software_present.withFb(flat.fb());
    try std.testing.expectEqual(@as(?u1, 0), software_present.presentLogicalFrame(-1, std.mem.sliceAsBytes(logical)));
    try std.testing.expectEqual(@as(u32, 0xff000000) | (W + 1 + 5), flat.pixel(0, 1, 1));
    try std.testing.expectEqual(@as(u32, 0), flat.pans);
    try std.testing.expect(software_present.presentLogicalFrame(-1, std.mem.sliceAsBytes(logical)[0..16]) == null);
}
