const std = @import("std");
const pcm = @import("brick/pcm.zig");

test "ALSA structs and requests match the 64-bit kernel ABI" {
    try std.testing.expectEqual(@as(usize, 608), @sizeOf(pcm.HwParams));
    try std.testing.expectEqual(@as(usize, 136), @sizeOf(pcm.SwParams));
    try std.testing.expectEqual(@as(usize, 24), @sizeOf(pcm.XferI));
    try std.testing.expectEqual(@as(u32, 0xc2604111), pcm.HW_PARAMS);
    try std.testing.expectEqual(@as(u32, 0xc0884113), pcm.SW_PARAMS);
    try std.testing.expectEqual(@as(u32, 0x4140), pcm.PREPARE);
    try std.testing.expectEqual(@as(u32, 0x4143), pcm.DROP);
    try std.testing.expectEqual(@as(u32, 0x80084121), pcm.DELAY);
    try std.testing.expectEqual(@as(u32, 0x40184150), pcm.WRITEI_FRAMES);
}

fn expectInterval(expected: [3]u32, got: pcm.Interval) !void {
    try std.testing.expectEqual(expected, [3]u32{ got.min, got.max, got.flags });
}

test "hw params pin stereo S16 48 kHz with four 512-frame periods" {
    var p: pcm.HwParams = undefined;
    pcm.initHwParams(&p, .{});
    try std.testing.expectEqual([8]u32{ 8, 0, 0, 0, 0, 0, 0, 0 }, p.masks[0]);
    try std.testing.expectEqual(@as(u32, 4), p.masks[1][0]);
    try std.testing.expectEqual(@as(u32, 1), p.masks[2][0]);
    try expectInterval(.{ 2, 2, 4 }, p.intervals[2]);
    try expectInterval(.{ 48000, 48000, 4 }, p.intervals[3]);
    try expectInterval(.{ 512, 512, 4 }, p.intervals[5]);
    try expectInterval(.{ 4, 4, 4 }, p.intervals[7]);
    try expectInterval(.{ 2048, 2048, 4 }, p.intervals[9]);
    try expectInterval(.{ 0, std.math.maxInt(u32), 0 }, p.intervals[4]);
    try std.testing.expectEqual(std.math.maxInt(u32), p.rmask);
}

test "sw params start after two periods and stop at the buffer" {
    const s = pcm.initSwParams(.{});
    try std.testing.expectEqual(@as(c_ulong, 1024), s.start_threshold);
    try std.testing.expectEqual(@as(c_ulong, 2048), s.stop_threshold);
    try std.testing.expectEqual(@as(c_ulong, 512), s.avail_min);
    try std.testing.expectEqual(@as(c_ulong, 0), s.boundary % 2048);
    try std.testing.expect(s.boundary * 2 > std.math.maxInt(c_long) - 2048);
}

test "mono upmix duplicates each sample" {
    var dst: [6]i16 = undefined;
    pcm.upmixMono(&.{ 1, -2, 3 }, &dst);
    try std.testing.expectEqualSlices(i16, &.{ 1, 1, -2, -2, 3, 3 }, &dst);
}

test "backlog over target sleeps for the excess" {
    try std.testing.expectEqual(@as(u64, 25_000), pcm.excessSleepUs(2400, 1200, 48000));
    try std.testing.expectEqual(@as(u64, 0), pcm.excessSleepUs(1000, 1200, 48000));
    try std.testing.expectEqual(@as(u64, 100_000), pcm.excessSleepUs(48000, 0, 48000));
}

const FakeIoctl = struct {
    var requests: [8]u32 = undefined;
    var count: usize = 0;
    var writes: u32 = 0;
    var always_fail = false;

    fn reset(fail: bool) void {
        count = 0;
        writes = 0;
        always_fail = fail;
    }

    fn call(_: i32, request: u32, _: usize) isize {
        requests[count] = request;
        count += 1;
        if (request != pcm.WRITEI_FRAMES) return 0;
        writes += 1;
        if (always_fail or writes == 1) return -@as(isize, @intFromEnum(std.os.linux.E.PIPE));
        return 0;
    }
};

test "writer recovers from an underrun with one prepare" {
    const samples = [_]i16{0} ** 8;
    const expected = [_]u32{ pcm.WRITEI_FRAMES, pcm.PREPARE, pcm.WRITEI_FRAMES };

    FakeIoctl.reset(false);
    try std.testing.expect(pcm.writeFrames(3, &FakeIoctl.call, &samples, 4));
    try std.testing.expectEqualSlices(u32, &expected, FakeIoctl.requests[0..FakeIoctl.count]);

    FakeIoctl.reset(true);
    try std.testing.expect(!pcm.writeFrames(3, &FakeIoctl.call, &samples, 4));
    try std.testing.expectEqualSlices(u32, &expected, FakeIoctl.requests[0..FakeIoctl.count]);
}

const SuspendedIoctl = struct {
    var requests: [8]u32 = undefined;
    var count: usize = 0;
    var writes: u32 = 0;
    var resume_rc: isize = 0;

    fn call(_: i32, request: u32, _: usize) isize {
        requests[count] = request;
        count += 1;
        if (request == pcm.RESUME) return resume_rc;
        if (request != pcm.WRITEI_FRAMES) return 0;
        writes += 1;
        if (writes == 1) return -@as(isize, @intFromEnum(std.os.linux.E.STRPIPE));
        return 0;
    }
};

test "writer resumes a stream the system suspend left suspended" {
    const samples = [_]i16{0} ** 8;
    SuspendedIoctl.count = 0;
    SuspendedIoctl.writes = 0;
    SuspendedIoctl.resume_rc = 0;
    try std.testing.expect(pcm.writeFrames(3, &SuspendedIoctl.call, &samples, 4));
    try std.testing.expectEqualSlices(u32, &.{ pcm.WRITEI_FRAMES, pcm.RESUME, pcm.WRITEI_FRAMES }, SuspendedIoctl.requests[0..SuspendedIoctl.count]);
}

test "writer prepares a suspended stream the codec cannot resume" {
    const samples = [_]i16{0} ** 8;
    SuspendedIoctl.count = 0;
    SuspendedIoctl.writes = 0;
    SuspendedIoctl.resume_rc = -@as(isize, @intFromEnum(std.os.linux.E.NOSYS));
    try std.testing.expect(pcm.writeFrames(3, &SuspendedIoctl.call, &samples, 4));
    try std.testing.expectEqualSlices(u32, &.{ pcm.WRITEI_FRAMES, pcm.RESUME, pcm.PREPARE, pcm.WRITEI_FRAMES }, SuspendedIoctl.requests[0..SuspendedIoctl.count]);
}

test "pcm opens without waiting on a busy device, then writes block" {
    try std.testing.expect(pcm.open_flags.NONBLOCK);
    try std.testing.expect(pcm.open_flags.ACCMODE == .WRONLY);
    const nonblock: u32 = @bitCast(std.os.linux.O{ .NONBLOCK = true });
    const flags: usize = nonblock | 1;
    try std.testing.expectEqual(@as(usize, 1), pcm.blockingStatusFlags(flags));
}
