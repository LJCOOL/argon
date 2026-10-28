//! Exercises video state behavior and regression cases.

const subject = @import("video_state.zig");
const FramebufferState = subject.FramebufferState;
const RawCoreFormat = subject.RawCoreFormat;
const RawSnapshotState = subject.RawSnapshotState;
const display_effect = subject.TestAccess.display_effect;
const resetState = subject.resetState;
const std = @import("std");
const device = @import("device");
const scale = @import("scale.zig");

test "framebuffer state stores accent beside background and foreground" {
    const state: FramebufferState = .{
        .g_osd_bg = 0xff101010,
        .g_osd_fg = 0xfff0f0f0,
        .g_osd_accent = 0xffe94560,
    };

    try std.testing.expectEqual(@as(u32, 0xff101010), state.g_osd_bg);
    try std.testing.expectEqual(@as(u32, 0xfff0f0f0), state.g_osd_fg);
    try std.testing.expectEqual(@as(u32, 0xffe94560), state.g_osd_accent);
}

test "reset clears selected display effect and raw snapshot metadata" {
    const old_active = (&subject.test_state.effect).*.active;
    const old_raw_core_w = (&subject.test_state.osd_state).*.raw_core_w;
    const old_raw_core_h = (&subject.test_state.osd_state).*.raw_core_h;
    const old_raw_core_format = (&subject.test_state.osd_state).*.raw_core_format;
    const old_raw_core_pitch = (&subject.test_state.osd_state).*.raw_core_pitch;
    const old_raw_snapshot_state = (&subject.test_state.osd_state).*.raw_snapshot_state;
    defer {
        (&subject.test_state.effect).*.active = old_active;
        (&subject.test_state.osd_state).*.raw_core_w = old_raw_core_w;
        (&subject.test_state.osd_state).*.raw_core_h = old_raw_core_h;
        (&subject.test_state.osd_state).*.raw_core_format = old_raw_core_format;
        (&subject.test_state.osd_state).*.raw_core_pitch = old_raw_core_pitch;
        (&subject.test_state.osd_state).*.raw_snapshot_state = old_raw_snapshot_state;
    }

    (&subject.test_state.effect).*.active = .crt;
    (&subject.test_state.osd_state).*.raw_core_w = 320;
    (&subject.test_state.osd_state).*.raw_core_h = 240;
    (&subject.test_state.osd_state).*.raw_core_format = .rgb565;
    (&subject.test_state.osd_state).*.raw_core_pitch = 640;
    (&subject.test_state.osd_state).*.raw_snapshot_state = .ready;

    resetState(&subject.test_state);

    try std.testing.expectEqual(display_effect.DisplayEffect.off, (&subject.test_state.effect).*.active);
    try std.testing.expectEqual(@as(u32, 0), (&subject.test_state.osd_state).*.raw_core_w);
    try std.testing.expectEqual(@as(u32, 0), (&subject.test_state.osd_state).*.raw_core_h);
    try std.testing.expectEqual(RawCoreFormat.xrgb8888, (&subject.test_state.osd_state).*.raw_core_format);
    try std.testing.expectEqual(@as(usize, 0), (&subject.test_state.osd_state).*.raw_core_pitch);
    try std.testing.expectEqual(RawSnapshotState.empty, (&subject.test_state.osd_state).*.raw_snapshot_state);
}

test "reset clears a pending raw snapshot" {
    const old_state = (&subject.test_state.osd_state).*.raw_snapshot_state;
    defer (&subject.test_state.osd_state).*.raw_snapshot_state = old_state;

    (&subject.test_state.osd_state).*.raw_snapshot_state = .requested;
    resetState(&subject.test_state);

    try std.testing.expectEqual(RawSnapshotState.empty, (&subject.test_state.osd_state).*.raw_snapshot_state);
}

test "physical column lookup follows each orientation" {
    inline for (@typeInfo(device.PanelOrientation).@"enum".fields) |field| {
        const orientation: device.PanelOrientation = @enumFromInt(field.value);
        const logical = [_]u32{ 10, 20, 30, 40 };
        var physical: [4]u32 = undefined;
        scale.fillPhysicalColumnLut(orientation, &physical, &logical, 4);
        const expected = switch (orientation) {
            .rotated_180 => [_]u32{ 40, 30, 20, 10 },
            .upright => [_]u32{ 10, 20, 30, 40 },
        };
        try std.testing.expectEqualSlices(u32, &expected, &physical);
    }
}

test "video refresh callback without a bound state leaves state untouched" {
    const video = @import("video.zig");
    var state: subject.State = .{};
    state.osd_state.raw_snapshot_state = .requested;
    state.flags.skip_frame = true;
    subject.bind(&state);
    subject.unbind();
    defer subject.bind(&subject.test_state);
    var pixel = [_]u32{0xff112233};

    video.videoRefreshCallback(&pixel, 1, 1, 4);

    try std.testing.expect(subject.tryCurrent() == null);
    try std.testing.expectEqual(RawSnapshotState.requested, state.osd_state.raw_snapshot_state);
    try std.testing.expect(state.flags.skip_frame);
    try std.testing.expectEqual(@as(u32, 0), state.osd_state.raw_core_w);
    try std.testing.expectEqual(@as(u64, 0), state.perf.scale_ns_total);
    try std.testing.expectEqual(@as(u32, 0), state.perf.scale_frames);
}

test "drawn effect is off for non-nearest filters and keeps the saved effect" {
    var state: subject.State = .{};
    state.effect.active = .crt;
    state.scale.mode = .fit;
    state.scale.filter = .bilinear;
    try std.testing.expectEqual(display_effect.DisplayEffect.off, subject.drawnEffect(&state));
    try std.testing.expectEqual(display_effect.DisplayEffect.crt, state.effect.active);

    state.scale.filter = .nearest;
    try std.testing.expectEqual(display_effect.DisplayEffect.crt, subject.drawnEffect(&state));

    state.scale.mode = .integer;
    state.scale.filter = .bilinear;
    try std.testing.expectEqual(display_effect.DisplayEffect.crt, subject.drawnEffect(&state));
}
