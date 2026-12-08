//! Drives an ALSA playback device through kernel PCM ioctls.

const std = @import("std");
const linux = std.os.linux;
const IOCTL = linux.IOCTL;

/// Mirrors `struct snd_interval`; flags bit 2 marks an integer interval.
pub const Interval = extern struct { min: u32, max: u32, flags: u32 };

const interval_integer = 1 << 2;

/// Mirrors `struct snd_pcm_hw_params`.
pub const HwParams = extern struct {
    flags: u32,
    masks: [3][8]u32,
    mres: [5][8]u32,
    intervals: [12]Interval,
    ires: [9]Interval,
    rmask: u32,
    cmask: u32,
    info: u32,
    msbits: u32,
    rate_num: u32,
    rate_den: u32,
    fifo_size: c_ulong,
    reserved: [64]u8,
};

/// Mirrors `struct snd_pcm_sw_params`.
pub const SwParams = extern struct {
    tstamp_mode: i32,
    period_step: u32,
    sleep_min: u32,
    avail_min: c_ulong,
    xfer_align: c_ulong,
    start_threshold: c_ulong,
    stop_threshold: c_ulong,
    silence_threshold: c_ulong,
    silence_size: c_ulong,
    boundary: c_ulong,
    proto: u32,
    tstamp_type: u32,
    reserved: [56]u8,
};

/// Mirrors `struct snd_xferi`.
pub const XferI = extern struct { result: isize, buf: ?*const anyopaque, frames: c_ulong };

/// Applies hardware parameters.
pub const HW_PARAMS: u32 = IOCTL.IOWR('A', 0x11, HwParams);
/// Applies software parameters.
pub const SW_PARAMS: u32 = IOCTL.IOWR('A', 0x13, SwParams);
/// Prepares the stream to start, including after an underrun.
pub const PREPARE: u32 = IOCTL.IO('A', 0x40);
pub const RESUME: u32 = IOCTL.IO('A', 0x47);
/// Stops the stream and discards queued frames.
pub const DROP: u32 = IOCTL.IO('A', 0x43);
/// Reads the frames queued ahead of the speaker.
pub const DELAY: u32 = IOCTL.IOR('A', 0x21, c_long);
/// Writes interleaved frames.
pub const WRITEI_FRAMES: u32 = IOCTL.IOW('A', 0x50, XferI);

comptime {
    if (@sizeOf(usize) == 8) {
        std.debug.assert(HW_PARAMS == 0xc2604111);
        std.debug.assert(SW_PARAMS == 0xc0884113);
        std.debug.assert(PREPARE == 0x4140);
        std.debug.assert(RESUME == 0x4147);
        std.debug.assert(DROP == 0x4143);
        std.debug.assert(DELAY == 0x80084121);
        std.debug.assert(WRITEI_FRAMES == 0x40184150);
    }
}

/// Describes the stream the hardware runs.
pub const Config = struct { rate: u32 = 48000, channels: u32 = 2, period_frames: u32 = 512, periods: u32 = 4 };

const param_access = 0;
const param_format = 1;
const param_subformat = 2;
const access_rw_interleaved = 3;
const format_s16_le = 2;
const subformat_std = 0;

const param_sample_bits = 8;
const param_frame_bits = 9;
const param_channels = 10;
const param_rate = 11;
const param_period_size = 13;
const param_periods = 15;
const param_buffer_size = 17;

fn setMask(p: *HwParams, param: usize, bit: u5) void {
    p.masks[param] = @splat(0);
    p.masks[param][0] = @as(u32, 1) << bit;
}

fn setInterval(p: *HwParams, param: usize, value: u32) void {
    p.intervals[param - param_sample_bits] = .{ .min = value, .max = value, .flags = interval_integer };
}

/// Fills `p` with a request for exactly the stream `c` describes.
pub fn initHwParams(p: *HwParams, c: Config) void {
    p.* = std.mem.zeroes(HwParams);
    for (&p.masks) |*mask| mask.* = @splat(std.math.maxInt(u32));
    for (&p.intervals) |*interval| interval.* = .{ .min = 0, .max = std.math.maxInt(u32), .flags = 0 };
    setMask(p, param_access, access_rw_interleaved);
    setMask(p, param_format, format_s16_le);
    setMask(p, param_subformat, subformat_std);
    setInterval(p, param_sample_bits, 16);
    setInterval(p, param_frame_bits, 16 * c.channels);
    setInterval(p, param_channels, c.channels);
    setInterval(p, param_rate, c.rate);
    setInterval(p, param_period_size, c.period_frames);
    setInterval(p, param_periods, c.periods);
    setInterval(p, param_buffer_size, c.period_frames * c.periods);
    p.rmask = std.math.maxInt(u32);
    p.cmask = 0;
    p.info = std.math.maxInt(u32);
}

/// Builds software parameters: start after two periods, stop when the buffer runs dry.
pub fn initSwParams(c: Config) SwParams {
    const buffer: c_ulong = c.period_frames * c.periods;
    var boundary = buffer;
    while (boundary * 2 <= std.math.maxInt(c_long) - buffer) boundary *= 2;
    var s = std.mem.zeroes(SwParams);
    s.period_step = 1;
    s.avail_min = c.period_frames;
    s.start_threshold = 2 * @as(c_ulong, c.period_frames);
    s.stop_threshold = buffer;
    s.boundary = boundary;
    return s;
}

/// Writes each mono sample of `src` twice into `dst`, which holds `2 * src.len` samples.
pub fn upmixMono(src: []const i16, dst: []i16) void {
    std.debug.assert(dst.len == 2 * src.len);
    for (src, 0..) |sample, i| {
        dst[2 * i] = sample;
        dst[2 * i + 1] = sample;
    }
}

/// Returns how long to sleep so the queued frames fall back to `target_frames`, capped at 100 ms.
pub fn excessSleepUs(delay_frames: i64, target_frames: u32, rate: u32) u64 {
    if (delay_frames <= target_frames) return 0;
    const excess: u64 = @intCast(delay_frames - target_frames);
    return @min(excess * 1_000_000 / rate, 100_000);
}

/// Opens the playback device without sleeping when another process holds it.
pub const open_flags: linux.O = .{ .ACCMODE = .WRONLY, .NONBLOCK = true, .CLOEXEC = true };

/// Clears `O_NONBLOCK` from file status flags, so writes block once the device is open.
pub fn blockingStatusFlags(flags: usize) usize {
    const nonblock: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    return flags & ~@as(usize, nonblock);
}

/// Issues an ioctl and returns the raw result (negative errno on failure).
pub const Ioctl = *const fn (fd: i32, request: u32, arg: usize) isize;

fn isUnderrun(rc: isize) bool {
    return rc == -@as(isize, @intFromEnum(linux.E.PIPE)) or rc == -@as(isize, @intFromEnum(linux.E.BADFD));
}

/// Writes `frames` interleaved frames, preparing once and retrying once after an underrun.
pub fn writeFrames(fd: i32, ioctl: Ioctl, interleaved: []const i16, frames: u32) bool {
    var xfer: XferI = .{ .result = 0, .buf = interleaved.ptr, .frames = frames };
    var rc = ioctl(fd, WRITEI_FRAMES, @intFromPtr(&xfer));
    if (rc == -@as(isize, @intFromEnum(linux.E.STRPIPE))) {
        // A system suspend leaves the stream SUSPENDED; resume it, or start over when the codec cannot.
        if (ioctl(fd, RESUME, 0) < 0) _ = ioctl(fd, PREPARE, 0);
        xfer.result = 0;
        rc = ioctl(fd, WRITEI_FRAMES, @intFromPtr(&xfer));
    } else if (isUnderrun(rc)) {
        _ = ioctl(fd, PREPARE, 0);
        xfer.result = 0;
        rc = ioctl(fd, WRITEI_FRAMES, @intFromPtr(&xfer));
    }
    return rc >= 0;
}
