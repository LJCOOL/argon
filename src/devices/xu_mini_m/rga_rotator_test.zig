//! Tests the XU Mini M RGA rotator request and its CPU fallback.

const std = @import("std");
const builtin = @import("builtin");
const display = @import("../display/display.zig");
const subject = @import("rga_rotator.zig");

const W: u32 = 640;
const H: u32 = 480;

var log_lines: u32 = 0;
fn countLog(_: []const u8) void {
    log_lines += 1;
}

fn job(src: []const u32, dst: []u32, o: @import("../config.zig").PanelOrientation) display.Copy {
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

test "rga scale request stretches into the rotated viewport" {
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, 480 * 432);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    var j: display.ScaledCopy = .{
        .orientation = .rotated_90,
        .src = src,
        .src_width = 480,
        .src_height = 432,
        .src_stride_px = 480,
        .rect = .{ .x = 53, .y = 0, .width = 533, .height = 480 },
        .screen_width = W,
        .screen_height = H,
        .dst = dst,
        .dst_stride_px = H,
        .dst_offset_bytes = 0,
    };
    const r = subject.scale90Request(&j) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 480), r.src.act_w);
    try std.testing.expectEqual(@as(u16, 432), r.src.act_h);
    try std.testing.expectEqual(@as(u16, 480), r.src.vir_w);
    try std.testing.expectEqual(@as(u16, 533), r.dst.act_w);
    try std.testing.expectEqual(@as(u16, 480), r.dst.act_h);
    try std.testing.expectEqual(@as(u16, 479), r.dst.x_offset);
    try std.testing.expectEqual(@as(u16, 53), r.dst.y_offset);
    try std.testing.expectEqual(@as(u16, 480), r.dst.vir_w);
    try std.testing.expectEqual(@as(u16, 640), r.dst.vir_h);
    try std.testing.expectEqual(@as(u8, 1), r.rotate_mode);
    try std.testing.expectEqual(@as(u32, 0x80000521), r.mmu_info.mmu_flag);

    // A rect lower on screen moves to an earlier physical column.
    j.rect = .{ .x = 0, .y = 24, .width = 640, .height = 432 };
    const lower = subject.scale90Request(&j) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(u16, 455), lower.dst.x_offset);
    try std.testing.expectEqual(@as(u16, 0), lower.dst.y_offset);

    // Beyond 16x is refused, as is a rect off the screen.
    j.src_width = 30;
    j.src_stride_px = 30;
    j.rect = .{ .x = 0, .y = 0, .width = 640, .height = 432 };
    try std.testing.expect(subject.scale90Request(&j) == null);
    j.src_width = 480;
    j.src_stride_px = 480;
    j.rect = .{ .x = 600, .y = 0, .width = 100, .height = 100 };
    try std.testing.expect(subject.scale90Request(&j) == null);
}

test "a failed scale keeps rotation on the rga" {
    log_lines = 0;
    var rga: subject.RgaRotator = .{ .path = "/nonexistent/argon-rga", .logFn = countLog };
    _ = rga.failScaleForTest();
    try std.testing.expect(rga.scale_disabled.load(.acquire));
    try std.testing.expect(!rga.disabled.load(.acquire));
}

fn blendJob(src: []const u32, dst: []u32, rect: display.Rect, alpha: display.Alpha) display.Blend {
    return .{
        .orientation = .rotated_90,
        .src = src,
        .src_stride_px = rect.width,
        .alpha = alpha,
        .rect = rect,
        .screen_width = W,
        .screen_height = H,
        .dst = dst,
        .dst_stride_px = H,
        .dst_offset_bytes = 0,
    };
}

test "blend request rotates the layer rect into the physical page" {
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, 40 * 40);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    const rect: display.Rect = .{ .x = 600, .y = 440, .width = 40, .height = 40 };
    const j = blendJob(src, dst, rect, .premultiplied);
    const r = subject.blend90Request(&j) orelse return error.TestUnexpectedResult;
    const corner = @import("../panel_order.zig").point(.rotated_90, rect.x, rect.y, W, H);
    try std.testing.expectEqual(@as(u8, 1), r.rotate_mode);
    try std.testing.expectEqual(@as(u16, 40), r.src.act_w);
    try std.testing.expectEqual(@as(u16, 40), r.src.act_h);
    try std.testing.expectEqual(@as(u16, 40), r.src.vir_w);
    try std.testing.expectEqual(@as(u16, 40), r.dst.act_w);
    try std.testing.expectEqual(@as(u16, 40), r.dst.act_h);
    try std.testing.expectEqual(@as(u16, @intCast(corner.x)), r.dst.x_offset);
    try std.testing.expectEqual(@as(u16, @intCast(corner.y)), r.dst.y_offset);
    try std.testing.expectEqual(@as(u16, 480), r.dst.vir_w);
    try std.testing.expectEqual(@as(u16, 640), r.dst.vir_h);
    try std.testing.expectEqual(@as(c_ulong, @intCast(@intFromPtr(src.ptr))), r.src.uv_addr);
    try std.testing.expectEqual(@as(c_ulong, @intCast(@intFromPtr(dst.ptr))), r.dst.uv_addr);
    try std.testing.expectEqual(@as(u32, 0x80000521), r.mmu_info.mmu_flag);
}

test "blend request selects src-over for each alpha mode" {
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, 16);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    const rect: display.Rect = .{ .x = 0, .y = 0, .width = 4, .height = 4 };
    const pre = subject.blend90Request(&blendJob(src, dst, rect, .premultiplied)) orelse return error.TestUnexpectedResult;
    const straight = subject.blend90Request(&blendJob(src, dst, rect, .straight)) orelse return error.TestUnexpectedResult;
    try std.testing.expect(pre.alpha_rop_flag & 1 == 1);
    try std.testing.expect(straight.alpha_rop_flag & 1 == 1);
    try std.testing.expectEqual(@as(u16, 0x19), pre.alpha_rop_flag);
    try std.testing.expectEqual(@as(u8, 1), pre.alpha_rop_mode);
    try std.testing.expectEqual(@as(u8, 3), pre.PD_mode);
    try std.testing.expectEqual(@as(u16, 0x11), straight.alpha_rop_flag);
    try std.testing.expectEqual(@as(u8, 1), straight.alpha_rop_mode);
    try std.testing.expectEqual(@as(u8, 0), straight.PD_mode);
}

test "blend request rejects a rect outside the screen" {
    const allocator = std.testing.allocator;
    const src = try allocator.alloc(u32, 200);
    defer allocator.free(src);
    const dst = try allocator.alloc(u32, W * H);
    defer allocator.free(dst);
    const j = blendJob(src, dst, .{ .x = 630, .y = 0, .width = 20, .height = 10 }, .straight);
    try std.testing.expect(subject.blend90Request(&j) == null);
}

test "a failed blend keeps rotation on the rga" {
    log_lines = 0;
    var rga: subject.RgaRotator = .{ .path = "/nonexistent/argon-rga", .logFn = countLog };
    _ = rga.failBlendForTest();
    _ = rga.failBlendForTest();
    try std.testing.expect(rga.blend_disabled.load(.acquire));
    try std.testing.expect(!rga.disabled.load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), log_lines);
}

var last_log: [128]u8 = undefined;
var last_log_len: usize = 0;
fn keepLog(message: []const u8) void {
    log_lines += 1;
    last_log_len = @min(message.len, last_log.len);
    @memcpy(last_log[0..last_log_len], message[0..last_log_len]);
}

test "self-check reports unavailable on the host and leaves the CPU path" {
    log_lines = 0;
    const allocator = std.testing.allocator;
    const scratch = try allocator.alloc(u32, W * H);
    defer allocator.free(scratch);
    var rga: subject.RgaRotator = .{ .path = "/nonexistent/argon-rga", .logFn = keepLog };
    try std.testing.expect(!rga.selfCheckBlend(scratch));
    // Linux tries the device: one line for the failed open, then one per alpha mode.
    const expected: u32 = if (builtin.os.tag == .linux) 3 else 1;
    try std.testing.expectEqual(expected, log_lines);
    try std.testing.expect(std.mem.indexOf(u8, last_log[0..last_log_len], "unavailable") != null);
}
