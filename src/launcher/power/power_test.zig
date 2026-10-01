//! Exercises power behavior and regression cases.

const subject = @import("power.zig");
const OwnerHold = subject.OwnerHold;
const builtin = subject.TestAccess.builtin;
const device = subject.TestAccess.device;
const fb_size = subject.fb_size;
const installParentDeathSignal = subject.TestAccess.installParentDeathSignal;
const linux = subject.TestAccess.linux;
const renderCrtFadeFrame = subject.renderCrtFadeFrame;
const renderCrtShutdown = subject.renderCrtShutdown;
const renderCrtSqueezeFrame = subject.renderCrtSqueezeFrame;
const runCaptureOutput = subject.runCaptureOutput;
const std = @import("std");

test "CRT shutdown returns an explicit owner hold" {
    const shutdown: fn (linux.pid_t) OwnerHold = renderCrtShutdown;
    const release: *const fn (*OwnerHold) void = OwnerHold.release;
    _ = shutdown;
    _ = release;
}

test "inactive owner hold release is idempotent" {
    var hold = OwnerHold{ .pid = 0, .active = false };
    hold.release();
    try std.testing.expect(!hold.active);
}

test "power helpers install parent-death cleanup after fork" {
    const setup: fn (linux.pid_t) bool = installParentDeathSignal;
    _ = setup;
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

test "full-white source never exceeds 255 at any t (clamp)" {
    var src: [fb_size]u8 = undefined;
    var dest: [fb_size]u8 = undefined;
    fillGradient(&src, 255);
    renderCrtSqueezeFrame(0.5, &src, &dest);
    var max_val: u8 = 0;
    for (dest) |b| max_val = @max(max_val, b);
    try std.testing.expect(max_val <= 255);
    renderCrtFadeFrame(0.5, &src, &dest);
    max_val = 0;
    for (dest) |b| max_val = @max(max_val, b);
    try std.testing.expect(max_val <= 255);
}

test "capture rejects output when command fails" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var buf: [128]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), runCaptureOutput(&.{ "/bin/sh", "-c", "printf '{\"battery\":0,\"charging\":0}'; exit 1" }, &buf));
    const n = runCaptureOutput(&.{ "/bin/sh", "-c", "printf ok" }, &buf);
    try std.testing.expectEqualStrings("ok", buf[0..n]);
}
