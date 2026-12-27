const std = @import("std");
const fb_mod = @import("fb");
const contract = @import("../contract.zig");
const panel_order = @import("../panel_order.zig");
const frame_request = @import("../frame_request.zig");
const launcher_presenter = @import("../framebuffer/launcher_presenter.zig");
const frame_presenter = @import("../framebuffer/frame_presenter.zig");
const heap_memory = @import("../framebuffer/heap_memory.zig");
const xu_screen = @import("screen.zig");
const display = @import("../display/display.zig");
const xu = @import("device.zig");

const LauncherPresenter = launcher_presenter.Presenter(xu_screen);
const fb_frame_presenter = frame_presenter.FramePresenter(xu_screen);

const W = xu.config.screen_width;
const H = xu.config.screen_height;
const O = xu.config.panel_orientation;
const PHYS = panel_order.physicalSize(O, W, H);
const PAGE_BYTES: usize = @as(usize, PHYS.w) * 4 * PHYS.h;

const FakeFb = struct {
    var_info: fb_mod.FbVarScreenInfo,
    mapped: []u8,
    pans: u32 = 0,
    last_yoffset: u32 = 0,
    fail_pan: bool = false,

    fn create(allocator: std.mem.Allocator, pages: u32) !FakeFb {
        return createSized(allocator, pages, PHYS.w, PHYS.h);
    }

    /// Makes a framebuffer of any panel size; `width` and `height` are in panel order.
    fn createSized(allocator: std.mem.Allocator, pages: u32, width: u32, height: u32) !FakeFb {
        var info = std.mem.zeroes(fb_mod.FbVarScreenInfo);
        info.xres = width;
        info.yres = height;
        info.xres_virtual = width;
        info.yres_virtual = height * pages;
        info.bits_per_pixel = 32;
        const mapped = try allocator.alloc(u8, @as(usize, width) * 4 * height * pages);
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

    fn fb(self: *FakeFb) display.Fb {
        return .{ .context = self, .getVarFn = getVar, .panFn = pan, .mapped = self.mapped, .line_length = self.var_info.xres * 4 };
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

fn submitInfo() launcher_presenter.SubmitInfo {
    return .{ .frame_start_ns = 1, .acquire_wait_ns = 0, .render_done_ns = 2, .screen_kind = null };
}

test "presenter falls back to single buffer" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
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

    var completions: [4]launcher_presenter.Completion = undefined;
    try std.testing.expectEqual(@as(usize, 2), presenter.drainCompletions(&completions));
    try std.testing.expectEqual(@as(u64, 0), completions[0].fence_ns);
    try std.testing.expectEqual(@as(u32, 0), presenter.takeCounters().failed);
}

test "presenter pans alternate pages" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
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
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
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
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();
    try std.testing.expect(!presenter.enabled());
    try std.testing.expect(presenter.acquire() == null);
}

test "cancelled lease can be acquired again" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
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
    launcher_presenter.blendStraight(&dst[0], 0xffffffff, 128, 255);
    try std.testing.expectEqual(@as(u32, 0xff808080), dst[0]);
    // White at full alpha and opacity, drawn at zero brightness.
    launcher_presenter.blendStraight(&dst[1], 0xffffffff, 255, 0);
    try std.testing.expectEqual(@as(u32, 0xff000000), dst[1]);
}

test "premultiplied foreground composites over primary" {
    var dst: u32 = 0xff0000ff;
    launcher_presenter.blendPremultiplied(&dst, 0x80800000);
    try std.testing.expectEqual(@as(u32, 0xff80007f), dst);
}

test "layered submit composes background, layers and foreground, then releases the plan" {
    const art_frame_plan = @import("art_frame_plan");
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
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
}

test "heap display memory allocates and frees" {
    const DM = heap_memory.DisplayMemory;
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
    comptime contract.requireAll(
        LauncherPresenter,
        launcher_presenter.Lease,
        launcher_presenter.SubmitInfo,
        launcher_presenter.Completion,
        fb_frame_presenter,
        StubAudio,
        heap_memory.DisplayMemory,
    );
    try std.testing.expect(fb_frame_presenter.composes_pages);
}

test "launcher presenter turns frames onto the panel and pans" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    var presenter = LauncherPresenter.initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();
    try std.testing.expect(presenter.enabled());

    const lease = presenter.acquire() orelse return error.NoLease;
    fillPattern(lease.pixels, 0);
    try std.testing.expect(presenter.submit(lease, submitInfo()));
    try std.testing.expectEqual(@as(u32, 0xff000000) | (479 * W + 639), fake.pixel(1, 639, 479));
    try std.testing.expectEqual(@as(u32, 0xff000000) | (2 * W + 3), fake.pixel(1, 3, 2));
    try std.testing.expectEqual(PHYS.h, fake.last_yoffset);
}

test "XU config turns the logical screen a quarter turn onto the panel" {
    try std.testing.expectEqual(.rotated_90, O);
    try std.testing.expectEqual(@as(u32, 480), PHYS.w);
    try std.testing.expectEqual(@as(u32, 640), PHYS.h);
}

fn scaledRequest(page: u32, staged_w: u32, staged_h: u32, rect: frame_request.Rect) frame_request.FrameRequest {
    return .{ .content = .{ .core = .{
        .source_width = staged_w,
        .source_height = staged_h,
        .source_format = .xrgb8888,
        .staged = .{ .width = staged_w, .height = staged_h, .stride_bytes = staged_w * 4 },
        .staging = .device_scaled,
        .viewport = .{ .x_offset = rect.x, .y_offset = rect.y, .draw_width = rect.width, .draw_height = rect.height, .safe_width = rect.width, .safe_height = rect.height },
        .effect = .none,
    } }, .page = page };
}

test "frame presenter scales a device-scaled core frame into its viewport on black" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    @memset(fake.mapped, 0x55);
    fb_frame_presenter.withFb(fake.fb());
    defer fb_frame_presenter.withFb(null);
    try std.testing.expect(fb_frame_presenter.init(.{ .fd = -1, .page_count = 2, .line_length_bytes = PHYS.w * 4, .rows = PHYS.h, .virtual_rows = PHYS.h * 2, .mapped = true, .buffered = true }));
    defer fb_frame_presenter.deinit();

    // A 4x2 image stretched 2x into a 8x4 rect at (100, 50).
    const rect: frame_request.Rect = .{ .x = 100, .y = 50, .width = 8, .height = 4 };
    const request = scaledRequest(0, 4, 2, rect);
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    for (0..8) |i| staging[i] = 0xff000000 | @as(u32, @intCast(i + 1));
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));

    try std.testing.expectEqual(@as(u32, 0xff000001), fake.pixel(0, 100, 50));
    try std.testing.expectEqual(@as(u32, 0xff000001), fake.pixel(0, 101, 51));
    try std.testing.expectEqual(@as(u32, 0xff000004), fake.pixel(0, 107, 50));
    try std.testing.expectEqual(@as(u32, 0xff000008), fake.pixel(0, 107, 53));
    // Borders are cleared to black; the other page is untouched.
    try std.testing.expectEqual(@as(u32, 0xff000000), fake.pixel(0, 0, 0));
    try std.testing.expectEqual(@as(u32, 0xff000000), fake.pixel(0, 108, 50));
    try std.testing.expectEqual(@as(u32, 0x55555555), fake.pixel(1, 0, 0));

    // Software recovery rebuilds the same logical image.
    const page = try allocator.alloc(u8, W * H * 4);
    defer allocator.free(page);
    try std.testing.expect(fb_frame_presenter.recoverFrame(frame, page));
    const logical: []align(1) const u32 = std.mem.bytesAsSlice(u32, page);
    try std.testing.expectEqual(@as(u32, 0xff000008), logical[53 * W + 107]);
    try std.testing.expectEqual(@as(u32, 0xff000000), logical[0]);
}

test "frame presenter leaves clipped or effected device-scaled frames to software" {
    var clipped = scaledRequest(0, 4, 2, .{ .x = 0, .y = 0, .width = 8, .height = 4 });
    clipped.content.core.viewport.safe_width = 6;
    try std.testing.expect(fb_frame_presenter.deviceScaled(clipped.content.core) == null);
    const outside = scaledRequest(0, 4, 2, .{ .x = W - 4, .y = 0, .width = 8, .height = 4 });
    try std.testing.expect(fb_frame_presenter.deviceScaled(outside.content.core) == null);
    var padded = scaledRequest(0, 4, 2, .{ .x = 0, .y = 0, .width = 8, .height = 4 });
    padded.content.core.staged.stride_bytes = 32;
    try std.testing.expect(fb_frame_presenter.deviceScaled(padded.content.core) == null);
    const fits = scaledRequest(0, 4, 2, .{ .x = 0, .y = 0, .width = W, .height = H });
    try std.testing.expect(fb_frame_presenter.deviceScaled(fits.content.core) != null);
}

test "frame presenter blends the LCD grid over a CPU-scaled core frame" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    fb_frame_presenter.withFb(fake.fb());
    defer fb_frame_presenter.withFb(null);
    try std.testing.expect(fb_frame_presenter.init(.{ .fd = -1, .page_count = 2, .line_length_bytes = PHYS.w * 4, .rows = PHYS.h, .virtual_rows = PHYS.h * 2, .mapped = true, .buffered = true }));
    defer fb_frame_presenter.deinit();

    // A 160x144 source at 3x in a 480x432 viewport at (80, 24).
    var cols: [480]u32 = undefined;
    var rows: [432]u32 = undefined;
    for (&cols, 0..) |*c, i| c.* = @intCast(i / 3);
    for (&rows, 0..) |*r, i| r.* = @intCast(i / 3);
    const request = frame_request.FrameRequest{ .content = .{ .core = .{
        .source_width = 160,
        .source_height = 144,
        .source_format = .xrgb8888,
        .staged = .{ .width = W, .height = H, .stride_bytes = W * 4 },
        .staging = .cpu_scaled,
        .viewport = .{ .x_offset = 80, .y_offset = 24, .draw_width = 480, .draw_height = 432, .safe_width = 480, .safe_height = 432 },
        .effect = .{ .lcd = .{ .source_columns = &cols, .source_rows = &rows } },
    } }, .page = 1 };

    for (0..2) |_| {
        const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
        const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
        @memset(staging, 0xffffffff);
        try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
        // The grid darkens the viewport's first row and column; the border keeps its pixels.
        try std.testing.expect(fake.pixel(1, 80, 24) != 0xffffffff);
        try std.testing.expect(fake.pixel(1, 100, 24) != 0xffffffff);
        try std.testing.expectEqual(@as(u32, 0xffffffff), fake.pixel(1, 79, 24));
        try std.testing.expectEqual(@as(u32, 0xffffffff), fake.pixel(1, 80, 23));
        try std.testing.expectEqual(@as(u32, 0xff000000) | 0xffffff, fake.pixel(1, 560, 456));
    }
}

fn initFramePresenter(fake: *FakeFb) !void {
    fb_frame_presenter.withFb(fake.fb());
    if (!fb_frame_presenter.init(.{ .fd = -1, .page_count = 2, .line_length_bytes = PHYS.w * 4, .rows = PHYS.h, .virtual_rows = PHYS.h * 2, .mapped = true, .buffered = true })) return error.InitFailed;
}

fn cpuScaledRequest(page: u32) frame_request.FrameRequest {
    return .{ .content = .{ .core = .{
        .source_width = W,
        .source_height = H,
        .source_format = .xrgb8888,
        .staged = .{ .width = W, .height = H, .stride_bytes = W * 4 },
        .staging = .cpu_scaled,
        .viewport = .{ .x_offset = 0, .y_offset = 0, .draw_width = W, .draw_height = H, .safe_width = W, .safe_height = H },
        .effect = .none,
    } }, .page = page };
}

fn layerPixels(layer: fb_frame_presenter.Layer) ![]align(1) u32 {
    const bytes = fb_frame_presenter.layerBytes(layer) orelse return error.NoLayer;
    return std.mem.bytesAsSlice(u32, bytes);
}

fn fillTile(layer: fb_frame_presenter.Layer, width: u32, height: u32, color: u32) !void {
    const pixels = try layerPixels(layer);
    const stride = (fb_frame_presenter.layerStrideBytes(layer) orelse return error.NoLayer) / 4;
    for (0..height) |y| for (0..width) |x| {
        pixels[y * stride + x] = color;
    };
}

test "frame presenter accepts an overlay frame and blends each rect" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    const a: frame_request.Rect = .{ .x = 0, .y = 0, .width = 40, .height = H };
    const b: frame_request.Rect = .{ .x = 600, .y = 0, .width = 40, .height = H };
    var request = cpuScaledRequest(1);
    request.overlay = .{ .rects = .{ a, b, undefined, undefined, undefined }, .len = 2 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    const overlay = try layerPixels(.overlay);
    @memset(overlay, 0);
    for (0..H) |y| for ([_]u32{ 0, 39, 600, 639 }) |x| {
        overlay[y * W + x] = 0xff00ff00;
    };
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging, 0xff123456);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(1, 0, 0));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(1, 39, 200));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(1, 639, 479));
    try std.testing.expectEqual(@as(u32, 0xff123456), fake.pixel(1, 20, 20));
    try std.testing.expectEqual(@as(u32, 0xff123456), fake.pixel(1, 320, 240));
}

test "frame presenter accepts an overlay with no rects" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    var request = cpuScaledRequest(0);
    request.overlay = .{ .rects = undefined, .len = 0 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    @memset(try layerPixels(.overlay), 0xffff0000);
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging, 0xff123456);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff123456), fake.pixel(0, 0, 0));
    try std.testing.expectEqual(@as(u32, 0xff123456), fake.pixel(0, 639, 479));
}

test "frame presenter blends the OSD tile over a device-scaled frame" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    var request = scaledRequest(0, 160, 144, .{ .x = 80, .y = 24, .width = 480, .height = 432 });
    request.osd = .{ .x = 16, .y = 16, .width = 64, .height = 32 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try fillTile(.osd, 64, 32, 0xffabcdef);
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging[0 .. 160 * 144], 0xff00ff00);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), fake.pixel(0, 16, 16));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), fake.pixel(0, 79, 47));
    try std.testing.expectEqual(@as(u32, 0xff000000), fake.pixel(0, 15, 16));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(0, 80, 48));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(0, 300, 200));
}

test "frame presenter blends the badge above the OSD" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    var request = cpuScaledRequest(0);
    request.osd = .{ .x = 100, .y = 100, .width = 64, .height = 32 };
    request.badge = .{ .x = 120, .y = 110, .width = 40, .height = 16 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try fillTile(.osd, 64, 32, 0xffff0000);
    try fillTile(.badge, 40, 16, 0xff0000ff);
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging, 0xff000000);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff0000ff), fake.pixel(0, 130, 115));
    try std.testing.expectEqual(@as(u32, 0xffff0000), fake.pixel(0, 101, 101));
}

test "dual-screen frames still fall back" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();
    const request = frame_request.FrameRequest{ .content = .{ .dual_screen = undefined } };
    try std.testing.expect(fb_frame_presenter.beginFrame(&request) == null);
}

var lcd_cols: [480]u32 = undefined;
var lcd_rows: [432]u32 = undefined;

fn lcdRequest() frame_request.FrameRequest {
    for (&lcd_cols, 0..) |*c, i| c.* = @intCast(i / 3);
    for (&lcd_rows, 0..) |*r, i| r.* = @intCast(i / 3);
    return .{ .content = .{ .core = .{
        .source_width = 160,
        .source_height = 144,
        .source_format = .xrgb8888,
        .staged = .{ .width = W, .height = H, .stride_bytes = W * 4 },
        .staging = .cpu_scaled,
        .viewport = .{ .x_offset = 80, .y_offset = 24, .draw_width = 480, .draw_height = 432, .safe_width = 480, .safe_height = 432 },
        .effect = .{ .lcd = .{ .source_columns = &lcd_cols, .source_rows = &lcd_rows } },
    } }, .page = 0 };
}

test "frame presenter blends LCD below the OSD" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    var request = lcdRequest();
    request.osd = .{ .x = 80, .y = 24, .width = 64, .height = 32 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try fillTile(.osd, 64, 32, 0xff336699);
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging, 0xffffffff);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff336699), fake.pixel(0, 80, 24));
    try std.testing.expectEqual(@as(u32, 0xff336699), fake.pixel(0, 100, 24));
    try std.testing.expect(fake.pixel(0, 200, 24) != 0xffffffff);
}

test "LCD no longer modifies staging" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    const request = lcdRequest();
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging, 0xffffffff);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    for (staging) |pixel| try std.testing.expectEqual(@as(u32, 0xffffffff), pixel);
}

test "device-scaled pages do not keep layers from earlier frames" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    const viewport: frame_request.Rect = .{ .x = 80, .y = 24, .width = 480, .height = 432 };
    const border: frame_request.Rect = .{ .x = 0, .y = 0, .width = 80, .height = H };
    for (0..2) |_| {
        var request = scaledRequest(0, 160, 144, viewport);
        request.overlay = .{ .rects = .{ border, undefined, undefined, undefined, undefined }, .len = 1 };
        const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
        @memset(try layerPixels(.overlay), 0x80ffffff);
        const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
        @memset(staging[0 .. 160 * 144], 0xff00ff00);
        try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
        // Half-white over black, every frame: the bezel does not build up.
        try std.testing.expectEqual(@as(u32, 0xff808080), fake.pixel(0, 10, 10));
    }
    var request = scaledRequest(0, 160, 144, viewport);
    request.osd = .{ .x = 0, .y = 0, .width = 64, .height = 32 };
    var frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try fillTile(.osd, 64, 32, 0xffabcdef);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), fake.pixel(0, 10, 10));
    // The OSD is dismissed: its border pixels go back to black.
    request.osd = null;
    frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff000000), fake.pixel(0, 10, 10));
}

test "an OSD tile partly below the screen stays on the presenter" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.withFb(null);
    defer fb_frame_presenter.deinit();

    var request = cpuScaledRequest(0);
    request.osd = .{ .x = 100, .y = 470, .width = 64, .height = 32 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try fillTile(.osd, 64, 32, 0xff336699);
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging, 0xff000000);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff336699), fake.pixel(0, 100, 470));
    try std.testing.expectEqual(@as(u32, 0xff336699), fake.pixel(0, 163, 479));
}

test "frame presenter scales and blends onto a single-page framebuffer" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 1);
    defer fake.destroy(allocator);
    fb_frame_presenter.withFb(fake.fb());
    defer fb_frame_presenter.withFb(null);
    try std.testing.expect(fb_frame_presenter.init(.{ .fd = -1, .page_count = 3, .line_length_bytes = PHYS.w * 4, .rows = PHYS.h, .virtual_rows = PHYS.h, .mapped = true, .buffered = false }));
    defer fb_frame_presenter.deinit();
    try std.testing.expect(fb_frame_presenter.presents_single_page);

    var request = scaledRequest(0, 160, 144, .{ .x = 0, .y = 0, .width = W, .height = H });
    request.badge = .{ .x = 552, .y = 8, .width = 80, .height = 32 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try fillTile(.badge, 80, 32, 0xffff00ff);
    const staging = fb_frame_presenter.stagingPixels(frame) orelse return error.NoStaging;
    @memset(staging[0 .. 160 * 144], 0xff00ff00);
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff00ff00), fake.pixel(0, 300, 300));
    try std.testing.expectEqual(@as(u32, 0xffff00ff), fake.pixel(0, 600, 20));
}

test "shared screen stays off in processes that did not ask for it" {
    xu.screen_state = .untried;
    xu.screen_wanted = false;
    try std.testing.expect(xu.shared_screen.current() == null);
    try std.testing.expectEqual(xu.ScreenState.untried, xu.screen_state);
}

test "shared screen without DRM stays on fbdev and is tried once" {
    xu.screen_state = .untried;
    xu.shared_screen.use();
    try std.testing.expect(xu.shared_screen.current() == null);
    try std.testing.expectEqual(xu.ScreenState.unavailable, xu.screen_state);
    try std.testing.expect(xu.shared_screen.current() == null);
    xu.shared_screen.close();
    try std.testing.expectEqual(xu.ScreenState.unavailable, xu.screen_state);
}

test "content keys hold until something else writes staging or the layer" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    defer fb_frame_presenter.withFb(null);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.deinit();

    fb_frame_presenter.markStaging(7);
    fb_frame_presenter.markLayer(.osd, 9);
    try std.testing.expect(fb_frame_presenter.stagingHolds(7));
    try std.testing.expect(!fb_frame_presenter.stagingHolds(8));
    try std.testing.expect(fb_frame_presenter.layerHolds(.osd, 9));
    try std.testing.expect(!fb_frame_presenter.layerHolds(.badge, 9));

    const request = frame_request.FrameRequest{ .content = .display_image, .page = 1 };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    // Beginning a frame keeps the content; taking writable pixels drops it.
    try std.testing.expect(fb_frame_presenter.stagingHolds(7));
    _ = fb_frame_presenter.stagingPixels(frame);
    try std.testing.expect(!fb_frame_presenter.stagingHolds(7));
    fb_frame_presenter.cancelFrame(frame);
    _ = fb_frame_presenter.layerBytes(.osd);
    try std.testing.expect(!fb_frame_presenter.layerHolds(.osd, 9));
    fb_frame_presenter.markStaging(0);
    try std.testing.expect(!fb_frame_presenter.stagingHolds(0));

    fb_frame_presenter.markStaging(5);
    try initFramePresenter(&fake);
    try std.testing.expect(!fb_frame_presenter.stagingHolds(5));
}

test "the cheats card fits the OSD layer" {
    const allocator = std.testing.allocator;
    var fake = try FakeFb.create(allocator, 2);
    defer fake.destroy(allocator);
    defer fb_frame_presenter.withFb(null);
    try initFramePresenter(&fake);
    defer fb_frame_presenter.deinit();
    try fillTile(.osd, 560, 444, 0xffff0000);
    const request = frame_request.FrameRequest{ .content = .display_image, .page = 1, .osd = .{ .x = 40, .y = 18, .width = 560, .height = 444 } };
    const frame = fb_frame_presenter.beginFrame(&request) orelse return error.NoFrame;
    try std.testing.expectEqual(fb_frame_presenter.Status.presented, fb_frame_presenter.present(frame));
    try std.testing.expectEqual(@as(u32, 0xffff0000), fake.pixel(1, 320, 461));
}

test "presenters share one set of frame records" {
    const types = @import("presenter_types");
    try std.testing.expect(launcher_presenter.SubmitInfo == types.SubmitInfo);
    try std.testing.expect(launcher_presenter.Lease == types.Lease);
    try std.testing.expect(launcher_presenter.Completion == types.Completion);
    try std.testing.expect(fb_frame_presenter.DisplayLayout == types.DisplayLayout);
    try std.testing.expect(fb_frame_presenter.Status == types.Status);
    try std.testing.expect(fb_frame_presenter.Layer == types.Layer);
}

const Upright = struct {
    pub const width: u32 = 320;
    pub const height: u32 = 240;
    pub const ui_scale: u8 = 1;
    pub const log_name = "test";
    pub const Display = display.Display(.upright);
    pub const presents_single_page = false;
    pub fn open() display.Error!Display {
        return error.OpenFailed;
    }
    pub fn selfCheckBlend(_: []u32) void {}
};

test "framebuffer presenters work for an upright screen of another size" {
    const allocator = std.testing.allocator;
    const Frames = frame_presenter.FramePresenter(Upright);
    try std.testing.expect(!Frames.presents_single_page);
    try std.testing.expectEqual(@as(?u32, 320 * 4), Frames.stagingStrideBytes(320));
    try std.testing.expectEqual(@as(?u32, null), Frames.stagingStrideBytes(321));

    var fake = try FakeFb.createSized(allocator, 1, Upright.width, Upright.height);
    defer fake.destroy(allocator);
    var presenter = launcher_presenter.Presenter(Upright).initWithFb(allocator, std.testing.io, fake.fb());
    defer presenter.deinit();
    presenter.start();
    const lease = presenter.acquire() orelse return error.NoLease;
    try std.testing.expectEqual(@as(usize, 320 * 240), lease.pixels.len);
    fillPattern(lease.pixels, 0);
    try std.testing.expect(presenter.submit(lease, submitInfo()));
    // The panel is upright, so pixel (5, 2) sits at row 2, column 5.
    try std.testing.expectEqual(@as(u32, 0xff000000) | (2 * 320 + 5), std.mem.readInt(u32, fake.mapped[(2 * 320 + 5) * 4 ..][0..4], .little));

    Frames.withFb(fake.fb());
    defer Frames.withFb(null);
    try std.testing.expect(Frames.init(.{ .fd = -1, .page_count = 1, .line_length_bytes = 320 * 4, .rows = 240, .virtual_rows = 240, .mapped = true, .buffered = false }));
    defer Frames.deinit();
    const request = frame_request.FrameRequest{ .content = .display_image, .page = 0 };
    const frame = Frames.beginFrame(&request) orelse return error.NoFrame;
    @memset(Frames.stagingPixels(frame).?, 0xff123456);
    try std.testing.expectEqual(Frames.Status.presented, Frames.present(frame));
    try std.testing.expectEqual(@as(u32, 0xff123456), std.mem.readInt(u32, fake.mapped[fake.mapped.len - 4 ..][0..4], .little));
}

test "a screen that cannot open leaves the presenters disabled" {
    var presenter = launcher_presenter.Presenter(Upright).init(std.testing.allocator, std.testing.io, -1, false, undefined, undefined);
    defer presenter.deinit();
    presenter.start();
    try std.testing.expect(!presenter.enabled());
    const Frames = frame_presenter.FramePresenter(Upright);
    try std.testing.expect(!Frames.init(.{ .fd = -1, .page_count = 1, .line_length_bytes = 320 * 4, .rows = 240, .virtual_rows = 240, .mapped = true, .buffered = false }));
}
