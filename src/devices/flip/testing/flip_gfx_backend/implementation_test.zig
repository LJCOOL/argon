//! Exercises mi gfx behavior and regression cases.

const subject = @import("flip_gfx_backend");
const GfxOpt = subject.TestAccess.GfxOpt;
const MmaBuffer = subject.MmaBuffer;
const allocationBytes = subject.allocationBytes;
const flushMma = subject.flushMma;
const primaryArgb8888SubmitOptions = subject.TestAccess.primaryArgb8888SubmitOptions;
const primaryArgb8888SubmitOptionsForDisplay = subject.TestAccess.primaryArgb8888SubmitOptionsForDisplay;
const scanlineBlendOptions = subject.TestAccess.scanlineBlendOptions;
const scanlineBlendOptionsForDisplay = subject.TestAccess.scanlineBlendOptionsForDisplay;
const std = @import("std");

var observed_flush_bytes: u32 = 0;

fn recordFlush(_: *anyopaque, bytes: u32) callconv(.c) i32 {
    observed_flush_bytes = bytes;
    return 0;
}

test "MI_GFX flushes the full aligned allocation extent" {
    var marker: u8 = 0;
    var buffer = MmaBuffer{
        .padd = 0x1000,
        .vadd = @ptrCast(&marker),
        .alloc_bytes = allocationBytes(842240).?,
    };
    const old_flush = subject.TestAccess.f_flush_inv_cache.*;
    defer subject.TestAccess.f_flush_inv_cache.* = old_flush;

    subject.TestAccess.f_flush_inv_cache.* = recordFlush;
    observed_flush_bytes = 0;
    flushMma(&buffer, 842240);

    try std.testing.expectEqual(@as(u32, 843776), observed_flush_bytes);
}

test "linked Mini Flip MI_GFX options retain the 84-byte ABI" {
    try std.testing.expectEqual(@as(usize, 84), @sizeOf(GfxOpt));
    try std.testing.expectEqual(@as(usize, 0x4c), @offsetOf(GfxOpt, "u32GlobalSrcConstColor"));
    try std.testing.expectEqual(@as(usize, 0x50), @offsetOf(GfxOpt, "u32GlobalDstConstColor"));

    const options = primaryArgb8888SubmitOptions(.rotate_180);
    try std.testing.expectEqual(@as(usize, 84), @sizeOf(@TypeOf(options)));
    try std.testing.expectEqual(@as(i32, 2), options.eRotate);
}

test "primary ARGB8888 submit options use the linked library ABI" {
    const options = primaryArgb8888SubmitOptions(.rotate_180);

    try std.testing.expectEqual(@as(usize, 84), @sizeOf(@TypeOf(options)));
    try std.testing.expectEqual(@as(i32, 2), options.eRotate);
    try std.testing.expectEqual(@as(i32, 1), options.eSrcDfbBldOp);
    try std.testing.expectEqual(@as(u32, 0), options.u32GlobalSrcConstColor);
}

test "primary ARGB8888 options preserve the requested rotation" {
    const none = primaryArgb8888SubmitOptions(.none);
    const rotated = primaryArgb8888SubmitOptions(.rotate_180);

    try std.testing.expectEqual(@as(i32, 0), none.eRotate);
    try std.testing.expectEqual(@as(i32, 2), rotated.eRotate);
}

test "MI_GFX scanline blend options use source alpha" {
    const options = scanlineBlendOptions(.rotate_180);

    try std.testing.expectEqual(@as(i32, 4), options.eSrcDfbBldOp);
    try std.testing.expectEqual(@as(i32, 5), options.eDstDfbBldOp);
    try std.testing.expectEqual(@as(i32, 2), options.eDFBBlendFlag);
    try std.testing.expectEqual(@as(i32, 2), options.eRotate);
    try std.testing.expectEqual(@as(u32, 0xFFFFFFFF), options.u32GlobalSrcConstColor);
}

test "1024x768 layout submit options clip physical destination and preserve orientation" {
    const primary = primaryArgb8888SubmitOptionsForDisplay(.rotate_180, 1024, 768);
    try std.testing.expectEqual(@as(u32, 1024), primary.clip_rect.u32Width);
    try std.testing.expectEqual(@as(u32, 768), primary.clip_rect.u32Height);
    try std.testing.expectEqual(@as(i32, 2), primary.eRotate);
    const blend = scanlineBlendOptionsForDisplay(.none, 1024, 768);
    try std.testing.expectEqual(@as(u32, 1024), blend.clip_rect.u32Width);
    try std.testing.expectEqual(@as(u32, 768), blend.clip_rect.u32Height);
    try std.testing.expectEqual(@as(i32, 0), blend.eRotate);
}

test "cover brightness colorizes with a grey constant colour" {
    const cases = [_]struct { opacity: u8, brightness: u8, flags: i32, color: u32 }{
        .{ .opacity = 255, .brightness = 255, .flags = 2, .color = 0xFFFFFFFF },
        .{ .opacity = 255, .brightness = 217, .flags = 2 | 4, .color = 0xFFD9D9D9 },
        .{ .opacity = 128, .brightness = 179, .flags = 1 | 2 | 4, .color = 0x80B3B3B3 },
    };
    for (cases) |case| {
        const options = subject.TestAccess.opacityBlendOptions(.rotate_180, case.opacity, case.brightness);
        try std.testing.expectEqual(case.flags, options.eDFBBlendFlag);
        try std.testing.expectEqual(case.color, options.u32GlobalSrcConstColor);
    }
}

test "premultiplied foreground keeps antialiased edges over artwork" {
    const options = subject.TestAccess.foregroundBlendOptions(.rotate_180);
    const source_factor: u32 = switch (options.eSrcDfbBldOp) {
        1 => 255,
        4 => 128,
        else => return error.TestUnexpectedResult,
    };
    const blended_red = (128 * source_factor + 32 * 127) / 255;
    try std.testing.expectEqual(@as(u32, 143), blended_red);
}

test "cover opacity enables constant and pixel alpha for partial transparency" {
    for ([_]u8{ 0, 128, 255 }, [_]u32{ 0x00ffffff, 0x80ffffff, 0xffffffff }) |opacity, color| {
        const options = subject.TestAccess.opacityBlendOptions(.rotate_180, opacity, 255);
        try std.testing.expectEqual(color, options.u32GlobalSrcConstColor);
        try std.testing.expectEqual(@as(i32, if (opacity == 255) 2 else 3), options.eDFBBlendFlag);
        try std.testing.expectEqual(@as(i32, 4), options.eSrcDfbBldOp);
        try std.testing.expectEqual(@as(i32, 5), options.eDstDfbBldOp);
        try std.testing.expectEqual(@as(i32, 2), options.eRotate);
        try std.testing.expectEqual(@as(u32, 752), options.clip_rect.u32Width);
        try std.testing.expectEqual(@as(u32, 560), options.clip_rect.u32Height);
    }
}
