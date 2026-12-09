//! Tests the XU Mini M RGA rotator request and its CPU fallback.

const std = @import("std");
const display = @import("display/display.zig");
const subject = @import("xu_mini_m/rga_rotator.zig");

const W: u32 = 640;
const H: u32 = 480;

var log_lines: u32 = 0;
fn countLog(_: []const u8) void {
    log_lines += 1;
}

fn job(src: []const u32, dst: []u32, o: @import("config.zig").PanelOrientation) display.Copy {
    return .{ .orientation = o, .src = src, .width = W, .height = H, .dst = dst, .dst_stride_px = H, .dst_offset_bytes = 0 };
}

test "rga request copies the device-verified rot90 values" {
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, W * H);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    const j = job(src, dst, .rotated_90);
    const r = subject.rotate90Request(&j) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 640), r.src.act_w);
    try std.testing.expectEqual(@as(u16, 480), r.src.act_h);
    try std.testing.expectEqual(@as(u16, 640), r.dst.act_w);
    try std.testing.expectEqual(@as(u16, 480), r.dst.act_h);
    try std.testing.expectEqual(@as(u16, 479), r.dst.x_offset);
    try std.testing.expectEqual(@as(u16, 0), r.dst.y_offset);
    try std.testing.expectEqual(@as(u16, 480), r.dst.vir_w);
    try std.testing.expectEqual(@as(u16, 640), r.dst.vir_h);
    try std.testing.expectEqual(@as(c_ulong, 0), r.src.yrgb_addr);
    try std.testing.expectEqual(@as(c_ulong, @intCast(@intFromPtr(src.ptr))), r.src.uv_addr);
    try std.testing.expectEqual(@as(c_ulong, @intCast(@intFromPtr(dst.ptr))), r.dst.uv_addr);
    try std.testing.expectEqual(@as(u32, 3), r.src.format);
    try std.testing.expectEqual(@as(i32, 65536), r.sina);
    try std.testing.expectEqual(@as(i32, 0), r.cosa);
    try std.testing.expectEqual(@as(u8, 1), r.rotate_mode);
    try std.testing.expectEqual(@as(u8, 1), r.mmu_info.mmu_en);
    try std.testing.expectEqual(@as(u32, 0x80000521), r.mmu_info.mmu_flag);
    try std.testing.expectEqual(@as(u16, 479), r.clip.xmax);
    try std.testing.expectEqual(@as(u16, 639), r.clip.ymax);
    const upright = job(src, dst, .upright);
    try std.testing.expectEqual(@as(?subject.RgaReq, null), subject.rotate90Request(&upright));
}

test "rga rotator falls back when /dev/rga missing" {
    log_lines = 0;
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, W * H);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    var rga: subject.RgaRotator = .{ .path = "/nonexistent/argon-rga", .logFn = countLog };
    const r = rga.rotator();
    const j = job(src, dst, .rotated_90);
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    try std.testing.expect(!r.copyFn(r.ctx, &j));
    try std.testing.expect(rga.disabled.load(.acquire));
    try std.testing.expect(rga.opens.load(.acquire) <= 1);
    try std.testing.expectEqual(@as(u32, 1), log_lines);
}
