//! Tests the Flip MI GFX display rotator against a recording fake blitter.

const std = @import("std");
const display = @import("../display/display.zig");
const subject = @import("flip_display_rotator.zig");

const W: u32 = 752;
const H: u32 = 560;
const screen: subject.Screen = .{ .width = W, .height = H, .stride_px = W };

const Fake = struct {
    var open = true;
    var blits: u32 = 0;
    var flushed: u32 = 0;
    var waits: u32 = 0;
    var last: struct { src: u64 = 0, dst: u64 = 0, w: u32 = 0, h: u32 = 0, stride: u32 = 0 } = .{};
    var blit_rc: i32 = 0;
    var wait_rc: i32 = 0;

    fn reset() void {
        open = true;
        blits = 0;
        flushed = 0;
        waits = 0;
        last = .{};
        blit_rc = 0;
        wait_rc = 0;
    }
    fn isOpen() bool {
        return open;
    }
    fn flush(_: [*]const u8, bytes: u32) void {
        flushed += bytes;
    }
    fn blit(src: u64, dst: u64, w: u32, h: u32, stride: u32, fence: *u16) i32 {
        blits += 1;
        last = .{ .src = src, .dst = dst, .w = w, .h = h, .stride = stride };
        fence.* = 7;
        return blit_rc;
    }
    fn wait(fence: u16) i32 {
        waits += 1;
        return if (fence == 7) wait_rc else -1;
    }
    const gfx: subject.Gfx = .{ .isOpen = isOpen, .flush = flush, .blitRotate180 = blit, .waitFence = wait };
};

fn job(src: []const u32, dst: []u32, o: @import("../config.zig").PanelOrientation, offset: usize) display.Copy {
    return .{ .orientation = o, .src = src, .width = W, .height = H, .dst = dst, .dst_stride_px = W, .dst_offset_bytes = offset };
}

test "flip rotator requests rotate_180 once" {
    Fake.reset();
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, W * H);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    var rot: subject.FlipRotator = .{ .gfx = Fake.gfx, .screen = screen, .fb_padd = 0x2000_0000 };
    try std.testing.expect(rot.register(.{ .padd = 0x1000_0000, .vadd = @ptrCast(src.ptr), .bytes = src.len * 4 }));
    const r = rot.rotator();
    const page_bytes: usize = W * H * 4;
    const j = job(src, dst, .rotated_180, page_bytes);
    try std.testing.expect(r.copyFn(r.ctx, &j));
    try std.testing.expectEqual(@as(u32, 1), Fake.blits);
    try std.testing.expectEqual(@as(u32, 1), Fake.waits);
    try std.testing.expectEqual(@as(u32, W * H * 4), Fake.flushed);
    try std.testing.expectEqual(@as(u64, 0x1000_0000), Fake.last.src);
    try std.testing.expectEqual(@as(u64, 0x2000_0000) + page_bytes, Fake.last.dst);
    try std.testing.expectEqual(W, Fake.last.w);
    try std.testing.expectEqual(H, Fake.last.h);
    try std.testing.expectEqual(W * 4, Fake.last.stride);
}

test "flip rotator falls back without a registered source, fb base, open GFX or 180 turn" {
    Fake.reset();
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, W * H);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    var rot: subject.FlipRotator = .{ .gfx = Fake.gfx, .screen = screen, .fb_padd = 0x2000_0000 };
    const r = rot.rotator();
    const j = job(src, dst, .rotated_180, 0);
    try std.testing.expect(!r.copyFn(r.ctx, &j)); // heap source has no physical address
    try std.testing.expect(rot.register(.{ .padd = 0x1000_0000, .vadd = @ptrCast(src.ptr), .bytes = src.len * 4 - 4 }));
    try std.testing.expect(!r.copyFn(r.ctx, &j)); // region too short for the frame
    rot.unregister(@ptrCast(src.ptr));
    try std.testing.expect(rot.register(.{ .padd = 0x1000_0000, .vadd = @ptrCast(src.ptr), .bytes = src.len * 4 }));
    const upright = job(src, dst, .upright, 0);
    try std.testing.expect(!r.copyFn(r.ctx, &upright));
    Fake.open = false;
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    Fake.open = true;
    rot.fb_padd = null;
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    rot.fb_padd = 0x2000_0000;
    Fake.blit_rc = -1;
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    try std.testing.expectEqual(@as(u32, 1), Fake.blits);
}

fn registered(rot: *subject.FlipRotator, src: []u32) !void {
    try std.testing.expect(rot.register(.{ .padd = 0x1000_0000, .vadd = @ptrCast(src.ptr), .bytes = src.len * 4 }));
}

test "wait fails after submit, then no CPU fallback" {
    Fake.reset();
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, W * H);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    var rot: subject.FlipRotator = .{ .gfx = Fake.gfx, .screen = screen, .fb_padd = 0x2000_0000 };
    try registered(&rot, src);
    const r = rot.rotator();
    const j = job(src, dst, .rotated_180, 0);
    Fake.wait_rc = -1;
    try std.testing.expect(r.copyFn(r.ctx, &j)); // blit in flight: CPU must not touch the page
    try std.testing.expect(rot.disabled);
    Fake.wait_rc = 0;
    try std.testing.expect(!r.copyFn(r.ctx, &j)); // later frames use the CPU
    try std.testing.expectEqual(@as(u32, 1), Fake.blits);
}

test "flip rotator refuses geometry other than the backend's fixed screen" {
    Fake.reset();
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, W * H);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, (W + 16) * H);
    defer allocator.free(dst);
    var rot: subject.FlipRotator = .{ .gfx = Fake.gfx, .screen = screen, .fb_padd = 0x2000_0000 };
    try registered(&rot, src);
    const r = rot.rotator();
    var j = job(src, dst, .rotated_180, 0);
    j.dst_stride_px = W + 16;
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    j = job(src, dst, .rotated_180, 0);
    j.width = W - 2;
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    j = job(src, dst, .rotated_180, 0);
    j.height = H - 2;
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    try std.testing.expectEqual(@as(u32, 0), Fake.blits);
}
