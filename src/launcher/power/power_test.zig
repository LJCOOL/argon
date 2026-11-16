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
    try std.testing.expectEqualSlices(u8, &[_]u8{0} ** row_stride, top);
    try std.testing.expectEqualSlices(u8, &[_]u8{0} ** row_stride, bottom);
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
    while (y < device.config.screen_height) : (y += 1) {
        try std.testing.expectEqualSlices(u8, &[_]u8{0} ** row_stride, dest[y * row_stride .. (y + 1) * row_stride]);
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

test "the animation source is the page fb0 shows" {
    const shownPageOffset = subject.TestAccess.shownPageOffset;
    try std.testing.expectEqual(@as(u64, 0), shownPageOffset(0, 4096));
    try std.testing.expectEqual(@as(u64, 768 * 4096), shownPageOffset(768, 4096));
}

test "wake frame t runs from 1 to 0 over the duration" {
    try std.testing.expectEqual(@as(f32, 1.0), subject.wakeFrameT(0, 300));
    try std.testing.expectEqual(@as(f32, 0.5), subject.wakeFrameT(150, 300));
    try std.testing.expectEqual(@as(f32, 0.0), subject.wakeFrameT(400, 300));
}
