//! Exercises video frame behavior and regression cases.

const fixtures = @import("fixtures.zig");
const RawCaptureStats = fixtures.RawCaptureStats;
const SoftwareFrame = fixtures.SoftwareFrame;
const core_frame = fixtures.core_frame;
const device = fixtures.device;
const framebuffer = fixtures.framebuffer;
const libretro = fixtures.libretro;
const osd_state = fixtures.osd_state;
const rawCaptureStats = fixtures.rawCaptureStats;
const resetState = fixtures.resetState;
const std = fixtures.std;
const subject = fixtures.subject;
const videoRefreshCallback = fixtures.videoRefreshCallback;
const video_state = fixtures.video_state;

const benchmarkFrameHashes = subject.benchmarkFrameHashes;

const captureRawCoreFrame = subject.TestAccess.captureRawCoreFrame;

const clearRawSnapshot = subject.clearRawSnapshot;

const rawSnapshotReady = subject.rawSnapshotReady;

const requestBenchmarkFrameHash = subject.requestBenchmarkFrameHash;

const requestRawSnapshot = subject.requestRawSnapshot;

const requestSaveStateFrame = subject.requestSaveStateFrame;

const resetBenchmarkFrameHashes = subject.resetBenchmarkFrameHashes;

const resetRawCaptureWindow = subject.resetRawCaptureWindow;

const saveStateFrameView = subject.saveStateFrameView;

const takeBenchmarkHashCostNs = subject.takeBenchmarkHashCostNs;

test "ordinary software frames do not populate the raw snapshot" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u32{ 0x00112233, 0x00445566 };

    videoRefreshCallback(&source, 2, 1, 8);

    try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
    try std.testing.expectEqual(@as(u32, 0), osd_state.raw_core_w);
    try std.testing.expectEqual(@as(u64, 0), rawCaptureStats().count);
}

test "save-state frame tracking keeps the latest RGB565 callback" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const first = [_]u8{ 0x34, 0x12 };
    const latest = [_]u8{ 0x78, 0x56 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&first, 1, 1, first.len);
    videoRefreshCallback(&latest, 1, 1, latest.len);
    videoRefreshCallback(null, 1, 1, latest.len);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqual(core_frame.PixelFormat.rgb565, retained.format);
    try std.testing.expectEqual(@as(u32, 1), retained.width);
    try std.testing.expectEqual(@as(u32, 1), retained.height);
    try std.testing.expectEqualSlices(u8, &latest, retained.pixels);
}

test "thumbnail is upright on rotated_180" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    try std.testing.expectEqual(device.PanelOrientation.rotated_180, device.config.panel_orientation);
    // The thumbnail is the core's own frame, never the panel-order page.
    const source = [_]u32{ 0x00000001, 0x00000002, 0x00000003, 0x00000004 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&source, 2, 2, 8);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqual(@as(u32, 2), retained.width);
    try std.testing.expectEqual(@as(u32, 2), retained.height);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&source), retained.pixels);
}

test "save-state frame tracking packs unmodified XRGB rows" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const padded_source = [_]u8{
        0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00, 0xee, 0xee, 0xee, 0xee,
        0x99, 0x88, 0x77, 0x00, 0xcc, 0xbb, 0xaa, 0x00, 0xff, 0xff, 0xff, 0xff,
    };
    const expected = [_]u8{
        0x33, 0x22, 0x11, 0x00, 0x66, 0x55, 0x44, 0x00,
        0x99, 0x88, 0x77, 0x00, 0xcc, 0xbb, 0xaa, 0x00,
    };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&padded_source, 2, 2, 12);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqual(core_frame.PixelFormat.xrgb8888, retained.format);
    try std.testing.expectEqual(@as(u32, 2), retained.width);
    try std.testing.expectEqual(@as(u32, 2), retained.height);
    try std.testing.expectEqualSlices(u8, &expected, retained.pixels);
}

test "save-state frame request preserves a cached frame on a duplicate callback" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const latest = [_]u8{ 0x78, 0x56 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(&latest, 1, 1, latest.len);
    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(null, 1, 1, latest.len);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqualSlices(u8, &latest, retained.pixels);
}

test "save-state frame request survives a duplicate callback before first capture" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const first = [_]u8{ 0x34, 0x12 };

    requestSaveStateFrame(std.testing.allocator);
    videoRefreshCallback(null, 1, 1, first.len);
    videoRefreshCallback(&first, 1, 1, first.len);

    const retained = saveStateFrameView() orelse return error.ExpectedRetainedFrame;
    try std.testing.expectEqualSlices(u8, &first, retained.pixels);
}

test "one request captures one packed XRGB frame" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const first = [_]u8{
        1, 2, 3, 0, 4,  5,  6,  0, 99, 99, 99, 99,
        7, 8, 9, 0, 10, 11, 12, 0, 88, 88, 88, 88,
    };
    const later = [_]u8{0xaa} ** first.len;

    requestRawSnapshot();
    videoRefreshCallback(&first, 2, 2, 12);
    videoRefreshCallback(&later, 2, 2, 12);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(@as(usize, 8), osd_state.raw_core_pitch);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 0, 4, 5, 6, 0, 7, 8, 9, 0, 10, 11, 12, 0 }, osd_state.raw_core_buf[0..16]);
    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
}

test "benchmark hash mixes XRGB dimensions and active rows without padding" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u8{
        1, 2, 3, 0, 4,  5,  6,  0, 0xee, 0xee, 0xee, 0xee,
        7, 8, 9, 0, 10, 11, 12, 0, 0xdd, 0xdd, 0xdd, 0xdd,
    };

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 2, 2, 12);

    try std.testing.expectEqual(@as(?u64, 0x731eea4cda782e4b), benchmarkFrameHashes()[0]);
}

test "benchmark hash mixes RGB565 dimensions and active rows without padding" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const source = [_]u8{
        1, 2, 3, 4, 0xee, 0xee,
        5, 6, 7, 8, 0xdd, 0xdd,
    };

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 2, 2, 6);

    try std.testing.expectEqual(@as(?u64, 0x1387a3010464ba39), benchmarkFrameHashes()[0]);
}

test "benchmark hash request is one-shot and ignores invalid slots and frames" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00010203;

    videoRefreshCallback(&source, 1, 1, 4);
    try std.testing.expectEqual(@as([3]?u64, .{ null, null, null }), benchmarkFrameHashes());
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());

    requestBenchmarkFrameHash(3);
    videoRefreshCallback(&source, 1, 1, 4);
    try std.testing.expectEqual(@as([3]?u64, .{ null, null, null }), benchmarkFrameHashes());
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(null, 1, 1, 4);
    try std.testing.expectEqual(@as(?u64, null), benchmarkFrameHashes()[0]);
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());
}

test "benchmark hash and raw snapshot share one callback" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source = [_]u8{ 1, 2, 3, 0 };

    requestRawSnapshot();
    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expect(benchmarkFrameHashes()[0] != null);
}

test "benchmark hash cost is consumed once" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00010203;

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 1, 1, 4);
    _ = takeBenchmarkHashCostNs();
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());
}

test "resetBenchmarkFrameHashes clears values and pending work" {
    resetState();
    defer resetState();
    const old_fb_fd = framebuffer.fb_fd;
    const old_pixel_format = libretro.env_state.pixel_format;
    defer {
        framebuffer.fb_fd = old_fb_fd;
        libretro.env_state.pixel_format = old_pixel_format;
    }
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00010203;

    requestBenchmarkFrameHash(0);
    videoRefreshCallback(&source, 1, 1, 4);
    resetBenchmarkFrameHashes();

    try std.testing.expectEqual(@as([3]?u64, .{ null, null, null }), benchmarkFrameHashes());
    try std.testing.expectEqual(@as(u64, 0), takeBenchmarkHashCostNs());
}

test "one request captures packed RGB565 rows" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_RGB565;
    const source = [_]u8{ 1, 2, 3, 4, 99, 99, 5, 6, 7, 8, 88, 88 };

    requestRawSnapshot();
    videoRefreshCallback(&source, 2, 2, 6);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(video_state.RawCoreFormat.rgb565, osd_state.raw_core_format);
    try std.testing.expectEqual(@as(usize, 4), osd_state.raw_core_pitch);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6, 7, 8 }, osd_state.raw_core_buf[0..8]);
}

test "raw snapshot validation rejects malformed callback frames" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    const pixel: u32 = 0;
    const cases = .{
        .{ "null data", @as(?*const anyopaque, null), @as(c_uint, 1), @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "hardware sentinel", @as(?*const anyopaque, @ptrFromInt(std.math.maxInt(usize))), @as(c_uint, 1), @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "zero width", @as(?*const anyopaque, &pixel), @as(c_uint, 0), @as(c_uint, 1), @as(usize, 0), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "zero height", @as(?*const anyopaque, &pixel), @as(c_uint, 1), @as(c_uint, 0), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "unsupported format", @as(?*const anyopaque, &pixel), @as(c_uint, 1), @as(c_uint, 1), @as(usize, 4), @as(u32, 0xdead) },
        .{ "short pitch", @as(?*const anyopaque, &pixel), @as(c_uint, 2), @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "checked multiplication overflow", @as(?*const anyopaque, &pixel), @as(c_uint, 1), @as(c_uint, 2), std.math.maxInt(usize), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
        .{ "oversized dimensions", @as(?*const anyopaque, &pixel), device.config.screen_width * 4 + 1, @as(c_uint, 1), @as(usize, 4), libretro.RETRO_PIXEL_FORMAT_XRGB8888 },
    };
    inline for (cases) |case| {
        libretro.env_state.pixel_format = case[5];
        requestRawSnapshot();
        videoRefreshCallback(case[1], case[2], case[3], case[4]);
        try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
        try std.testing.expectEqual(@as(u64, 0), rawCaptureStats().count);
    }
}

test "raw snapshot capture still runs when presentation is suppressed" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    (&subject.TestAccess.flags.skip_frame).* = true;
    (&subject.TestAccess.flags.ff_suppress_present).* = true;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    requestRawSnapshot();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
}

test "two requests before a callback produce one raw copy" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    requestRawSnapshot();
    requestRawSnapshot();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
}

test "clearing a raw snapshot allows a later request to capture new bytes" {
    resetState();
    defer resetState();
    subject.TestAccess.test_now_ns.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const first: u32 = 0x00112233;
    const second: u32 = 0x00445566;

    requestRawSnapshot();
    videoRefreshCallback(&first, 1, 1, 4);
    clearRawSnapshot();
    requestRawSnapshot();
    videoRefreshCallback(&second, 1, 1, 4);

    try std.testing.expectEqual(@as(u64, 2), rawCaptureStats().count);
    try std.testing.expectEqualSlices(u8, &.{ 0x66, 0x55, 0x44, 0x00 }, osd_state.raw_core_buf[0..4]);
}

test "raw snapshot stats subtract saturates after counter reset" {
    try std.testing.expectEqual(RawCaptureStats{ .count = 3, .total_ns = 7 }, RawCaptureStats.subtract(.{ .count = 8, .total_ns = 20 }, .{ .count = 5, .total_ns = 13 }));
    try std.testing.expectEqual(RawCaptureStats{ .count = 0, .total_ns = 0 }, RawCaptureStats.subtract(.{ .count = 1, .total_ns = 2 }, .{ .count = 5, .total_ns = 9 }));
}

test "raw snapshot rejects a packed result larger than its destination" {
    resetState();
    defer resetState();
    const pixel: u8 = 0;
    requestRawSnapshot();
    const frame = SoftwareFrame{
        .bytes = @ptrCast(&pixel),
        .width = 1,
        .height = 1,
        .pitch = 1,
        .bytes_per_pixel = video_state.BUF_SIZE + 1,
        .format = .xrgb8888,
    };

    try std.testing.expect(!captureRawCoreFrame(frame));
    try std.testing.expectEqual(video_state.RawSnapshotState.empty, osd_state.raw_snapshot_state);
}

test "raw capture window reset preserves lifetime statistics" {
    const old_raw_capture_count = (&subject.TestAccess.perf.raw_capture_count).*;
    const old_raw_capture_ns_total = (&subject.TestAccess.perf.raw_capture_ns_total).*;
    const old_raw_capture_lifetime = subject.TestAccess.raw_capture_lifetime.*;
    defer {
        (&subject.TestAccess.perf.raw_capture_count).* = old_raw_capture_count;
        (&subject.TestAccess.perf.raw_capture_ns_total).* = old_raw_capture_ns_total;
        subject.TestAccess.raw_capture_lifetime.* = old_raw_capture_lifetime;
    }

    (&subject.TestAccess.perf.raw_capture_count).* = 4;
    (&subject.TestAccess.perf.raw_capture_ns_total).* = 19;
    subject.TestAccess.raw_capture_lifetime.* = .{ .count = 9, .total_ns = 31 };
    resetRawCaptureWindow();

    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_count).*);
    try std.testing.expectEqual(@as(u64, 0), (&subject.TestAccess.perf.raw_capture_ns_total).*);
    try std.testing.expectEqual(RawCaptureStats{ .count = 9, .total_ns = 31 }, rawCaptureStats());
}

test "requested capture timing records one positive copy interval" {
    resetState();
    defer resetState();
    const old_test_now_ns = subject.TestAccess.test_now_ns.*;
    const old_test_now_ns_sequence = subject.TestAccess.test_now_ns_sequence.*;
    const old_test_now_ns_sequence_index = subject.TestAccess.test_now_ns_sequence_index.*;
    defer {
        subject.TestAccess.test_now_ns.* = old_test_now_ns;
        subject.TestAccess.test_now_ns_sequence.* = old_test_now_ns_sequence;
        subject.TestAccess.test_now_ns_sequence_index.* = old_test_now_ns_sequence_index;
    }

    const timestamps = [_]u64{ 10, 25 };
    subject.TestAccess.test_now_ns.* = null;
    subject.TestAccess.test_now_ns_sequence.* = &timestamps;
    subject.TestAccess.test_now_ns_sequence_index.* = 0;
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const source: u32 = 0x00112233;

    requestRawSnapshot();
    videoRefreshCallback(&source, 1, 1, 4);

    try std.testing.expectEqual(@as(u64, 1), rawCaptureStats().count);
    try std.testing.expectEqual(@as(u64, 15), rawCaptureStats().total_ns);
}

test "swapped native software fallback preserves pixels hidden by the original inset" {
    resetState();
    defer resetState();
    framebuffer.fb_fd = -1;
    libretro.env_state.pixel_format = libretro.RETRO_PIXEL_FORMAT_XRGB8888;
    const top = try std.testing.allocator.alloc(u32, 256 * 192);
    defer std.testing.allocator.free(top);
    const bottom = try std.testing.allocator.alloc(u32, 256 * 192);
    defer std.testing.allocator.free(bottom);
    @memset(top, 0xff112233);
    @memset(bottom, 0xff445566);
    top[150 * 256 + 200] = 0xffabcdef;
    const native: libretro.DsNativeFrame = .{ .version = 1, .top = top.ptr, .bottom = bottom.ptr };
    subject.toggleDsScreens();
    requestRawSnapshot();
    try std.testing.expect(subject.presentNativeDs(&native));
    try std.testing.expect(rawSnapshotReady());
    try std.testing.expectEqual(@as(u32, 0xff445566), std.mem.readInt(u32, osd_state.raw_core_buf[0..4], .little));
    const offset = (342 * 512 + 456) * 4;
    try std.testing.expectEqual(@as(u32, 0xff7891ab), std.mem.readInt(u32, osd_state.raw_core_buf[offset..][0..4], .little));
    try std.testing.expectEqual(@as(u32, 0xffabcdef), top[150 * 256 + 200]);
    try std.testing.expectEqual(@as(u32, 0xff445566), bottom[0]);
    subject.toggleDsScreens();
    try std.testing.expect(subject.presentNativeDs(&native));
    subject.toggleDsScreens();
    resetState();
    try std.testing.expect(subject.presentNativeDs(&native));
}
