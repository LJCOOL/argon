//! Owns dynamically loaded MI audio.
const std = @import("std");

const c = @cImport({
    @cInclude("dlfcn.h");
    @cInclude("unistd.h");
});

/// Receives optional device diagnostics.
pub var logFn: ?*const fn (msg: []const u8) void = null;

fn logMsg(msg: []const u8) void {
    if (logFn) |f| f(msg);
}
fn logFmt(comptime fmt: []const u8, args: anytype) void {
    if (logFn) |f| {
        var b: [256]u8 = undefined;
        const m = std.fmt.bufPrint(&b, fmt, args) catch return;
        f(m);
    }
}

const I2sConfig = extern struct {
    eFmt: i32 = 0,
    eMclk: i32 = 0,
    bSyncClock: u8 = 0,
    _pad: [3]u8 = .{ 0, 0, 0 },
};

const AudioAttr = extern struct {
    eSamplerate: i32 = 0,
    eBitwidth: i32 = 0,
    eWorkmode: i32 = 0,
    eSoundmode: i32 = 0,
    u32FrmNum: u32 = 0,
    u32PtNumPerFrm: u32 = 0,
    u32CodecChnCnt: u32 = 0,
    u32ChnCnt: u32 = 0,
    WorkModeSetting: I2sConfig = .{},
};

const AudioFrame = extern struct {
    eBitwidth: i32 = 0,
    eSoundmode: i32 = 0,
    apVirAddr: [16]?*anyopaque = .{null} ** 16,
    u64TimeStamp: u64 = 0,
    u32Seq: u32 = 0,
    u32Len: u32 = 0,
    au32PoolId: [2]u32 = .{ 0, 0 },
    apSrcPcmVirAddr: [16]?*anyopaque = .{null} ** 16,
    u32SrcPcmLen: u32 = 0,
};

const ChnState = extern struct {
    u32ChnTotalNum: u32 = 0,
    u32ChnFreeNum: u32 = 0,
    u32ChnBusyNum: u32 = 0,
};

comptime {
    std.debug.assert(@sizeOf(AudioAttr) == 0x2c);
    std.debug.assert(@offsetOf(AudioFrame, "u64TimeStamp") == 0x48);
    std.debug.assert(@offsetOf(AudioFrame, "u32Len") == 0x54);
    std.debug.assert(@offsetOf(AudioFrame, "u32SrcPcmLen") == 0xa0);
    std.debug.assert(@offsetOf(ChnState, "u32ChnBusyNum") == 0x08);
}

const FnSetPubAttr = *const fn (dev: i32, attr: *const AudioAttr) callconv(.c) i32;
const FnEnable = *const fn (dev: i32) callconv(.c) i32;
const FnEnableChn = *const fn (dev: i32, chn: i32) callconv(.c) i32;
const FnSendFrame = *const fn (dev: i32, chn: i32, data: *const AudioFrame, timeout_ms: i32) callconv(.c) i32;
const FnQueryChnStat = *const fn (dev: i32, chn: i32, stat: *ChnState) callconv(.c) i32;
const FnSetVolume = *const fn (dev: i32, db: i32) callconv(.c) i32;
const FnClearChnBuf = *const fn (dev: i32, chn: i32) callconv(.c) i32;
const FnDisableChn = *const fn (dev: i32, chn: i32) callconv(.c) i32;
const FnDisable = *const fn (dev: i32) callconv(.c) i32;
const FnMiSysInit = *const fn (soc_id: u16) callconv(.c) i32;
const FnSetMute = *const fn (dev: i32, mute: i32) callconv(.c) i32;

var lib: ?*anyopaque = null;
var loaded: bool = false;
var f_setpubattr: FnSetPubAttr = undefined;
var f_enable: FnEnable = undefined;
var f_enablechn: FnEnableChn = undefined;
var f_sendframe: FnSendFrame = undefined;
var f_querychnstat: FnQueryChnStat = undefined;
var f_setvolume: ?FnSetVolume = null;
var f_clearchnbuf: ?FnClearChnBuf = null;
var f_disablechn: ?FnDisableChn = null;
var f_disable: ?FnDisable = null;
var f_mi_sys_init: ?FnMiSysInit = null;
var f_setmute: ?FnSetMute = null;

/// Reports whether audio output is active.
pub var active: bool = false;

const DEV: i32 = 0;
const CHN: i32 = 0;

var byte_rate: u32 = 48000 * 2;
var sound_mode: i32 = 0;
var target_busy_bytes: u32 = 0;

fn dlsymReq(comptime T: type, name: [*:0]const u8) ?T {
    const p = c.dlsym(lib, name) orelse {
        logFmt("mi_ao: dlsym({s}) failed", .{name});
        return null;
    };
    return @as(T, @ptrCast(@alignCast(p)));
}

fn preloadGlobal(path: [*:0]const u8) ?*anyopaque {
    const h = c.dlopen(path, c.RTLD_NOW | c.RTLD_GLOBAL);
    if (h == null) {
        const err = c.dlerror();
        const errs: []const u8 = if (err != null) err[0..std.mem.len(err)] else "(null)";
        logFmt("mi_ao: preload {s} failed: {s}", .{ path, errs });
    } else {
        logFmt("mi_ao: preloaded {s}", .{path});
    }
    return h;
}

/// Loads required libraries and symbols.
pub fn loadLibs() bool {
    if (loaded) return true;
    _ = preloadGlobal("/config/lib/libcam_os_wrapper.so");
    _ = preloadGlobal("/config/lib/libcam_fs_wrapper.so");
    _ = preloadGlobal("/config/lib/libmi_common.so");
    const sys_h = preloadGlobal("/config/lib/libmi_sys.so");
    if (sys_h) |h| {
        if (c.dlsym(h, "MI_SYS_Init")) |p| f_mi_sys_init = @ptrCast(@alignCast(p));
    }

    lib = c.dlopen("/config/lib/libmi_ao.so", c.RTLD_NOW | c.RTLD_GLOBAL);
    if (lib == null) {
        const err = c.dlerror();
        const errs: []const u8 = if (err != null) err[0..std.mem.len(err)] else "(null)";
        logFmt("mi_ao: dlopen libmi_ao.so failed: {s}", .{errs});
        return false;
    }
    f_setpubattr = dlsymReq(FnSetPubAttr, "MI_AO_SetPubAttr") orelse return false;
    f_enable = dlsymReq(FnEnable, "MI_AO_Enable") orelse return false;
    f_enablechn = dlsymReq(FnEnableChn, "MI_AO_EnableChn") orelse return false;
    f_sendframe = dlsymReq(FnSendFrame, "MI_AO_SendFrame") orelse return false;
    f_querychnstat = dlsymReq(FnQueryChnStat, "MI_AO_QueryChnStat") orelse return false;
    if (c.dlsym(lib, "MI_AO_SetVolume")) |p| f_setvolume = @ptrCast(@alignCast(p));
    if (c.dlsym(lib, "MI_AO_ClearChnBuf")) |p| f_clearchnbuf = @ptrCast(@alignCast(p));
    if (c.dlsym(lib, "MI_AO_DisableChn")) |p| f_disablechn = @ptrCast(@alignCast(p));
    if (c.dlsym(lib, "MI_AO_Disable")) |p| f_disable = @ptrCast(@alignCast(p));
    if (c.dlsym(lib, "MI_AO_SetMute")) |p| f_setmute = @ptrCast(@alignCast(p));

    if (f_mi_sys_init) |fsi| {
        logFmt("mi_ao: MI_SYS_Init={d}", .{fsi(0)});
    } else {
        logMsg("mi_ao: MI_SYS_Init not found (continuing)");
    }
    loaded = true;
    return true;
}

/// Selects mono or interleaved stereo sample layout.
pub const Channels = enum { mono, stereo };

/// Fixed count of periods the device ring holds.
const ring_periods: u32 = 4;

/// Period sizing in samples per period and ring period count.
pub const Periods = struct { pt_num: u32, frm_num: u32 };

/// Converts a latency target to device periods.
/// The ring holds four periods; each is latency / 4 samples rounded down to a power of two.
/// Example: 48000 Hz at 43 ms yields 516 samples, rounded to 512 x 4.
pub fn periodsForLatency(sample_rate: u32, latency_ms: u32) Periods {
    const total: u64 = @as(u64, sample_rate) * latency_ms / 1000;
    const per_period: u32 = @intCast(@max(total / ring_periods, 1));
    return .{ .pt_num = std.math.floorPowerOfTwo(u32, per_period), .frm_num = ring_periods };
}

test "periodsForLatency maps 48 kHz 43 ms to 512 by 4" {
    const p = periodsForLatency(48000, 43);
    try std.testing.expectEqual(@as(u32, 512), p.pt_num);
    try std.testing.expectEqual(@as(u32, 4), p.frm_num);
}

/// Configures the device for a rate, layout, and latency target, and reports success.
pub fn prime(sample_rate: u32, channels: Channels, latency_ms: u32) bool {
    if (!loadLibs()) return false;
    const mono = channels == .mono;
    const periods = periodsForLatency(sample_rate, latency_ms);
    const pt_num = periods.pt_num;
    const frm_num = periods.frm_num;
    var attr: AudioAttr = .{
        .eSamplerate = @intCast(sample_rate),
        .eBitwidth = 0,
        .eWorkmode = 0,
        .eSoundmode = if (mono) 0 else 1,
        .u32FrmNum = frm_num,
        .u32PtNumPerFrm = pt_num,
        .u32CodecChnCnt = 1,
        .u32ChnCnt = 1,
    };
    const rc_attr = f_setpubattr(DEV, &attr);
    const rc_en = f_enable(DEV);
    const rc_chn = f_enablechn(DEV, CHN);
    logFmt("mi_ao: prime SetPubAttr={d} Enable={d} EnableChn={d} (rate={d} mono={} pt={d} frm={d})", .{ rc_attr, rc_en, rc_chn, sample_rate, mono, pt_num, frm_num });
    if (rc_attr != 0 or rc_en != 0 or rc_chn != 0) {
        logMsg("mi_ao: prime failed");
        return false;
    }
    if (f_setvolume) |fv| _ = fv(DEV, 0);
    return true;
}

/// Starts owned output with busy target.
pub fn beginOwn(sample_rate: u32, channels: Channels, latency_ms: u32, target_ms: u32) bool {
    if (!prime(sample_rate, channels, latency_ms)) return false;
    const mono = channels == .mono;
    sound_mode = if (mono) 0 else 1;
    const channel_count: u32 = if (mono) 1 else 2;
    byte_rate = sample_rate * channel_count * 2;
    target_busy_bytes = byte_rate * target_ms / 1000;
    active = true;
    return true;
}

var snd_frame: AudioFrame = .{};
var send_calls: u32 = 0;
var busy_max: u32 = 0;
var slept_us_total: u64 = 0;

/// Sends frames, bounds device backlog, and reports whether the hardware send succeeded.
pub fn sendAndLimit(buf: [*]const i16, frames: u32) bool {
    if (!active) return true;
    const channels: u32 = if (sound_mode == 0) 1 else 2;
    snd_frame.eBitwidth = 0;
    snd_frame.eSoundmode = sound_mode;
    @memset(snd_frame.apVirAddr[0..], null);
    snd_frame.apVirAddr[0] = @ptrCast(@constCast(buf));
    snd_frame.u32Len = frames * channels * 2;
    const send_rc = f_sendframe(DEV, CHN, &snd_frame, 0);

    var st: ChnState = .{};
    if (f_querychnstat(DEV, CHN, &st) == 0) {
        if (st.u32ChnBusyNum > busy_max) busy_max = st.u32ChnBusyNum;
        if (st.u32ChnBusyNum > target_busy_bytes) {
            const excess = st.u32ChnBusyNum - target_busy_bytes;
            const us: u64 = @as(u64, excess) * 1_000_000 / byte_rate;
            _ = c.usleep(@intCast(@min(us, 100_000)));
            slept_us_total += us;
        }
    }
    send_calls += 1;
    if (send_calls % 256 == 0) {
        const busy_ms = @as(u64, busy_max) * 1000 / byte_rate;
        logFmt("mi_ao: stats sends={d} busy_max={d} (~{d}ms if bytes) target_bytes={d} slept_us={d}", .{ send_calls, busy_max, busy_ms, target_busy_bytes, slept_us_total });
        busy_max = 0;
        slept_us_total = 0;
    }
    return send_rc == 0;
}

/// Mutes, drains, and disables owned output.
pub fn endOwn() void {
    if (!active) return;
    if (f_setmute) |fm| _ = fm(DEV, 1);
    if (f_clearchnbuf) |fc| _ = fc(DEV, CHN);
    if (f_disablechn) |fd| _ = fd(DEV, CHN);
    if (f_disable) |fd| _ = fd(DEV);
    active = false;
}

/// Reports whether device libraries loaded.
pub fn isLoaded() bool {
    return loaded;
}

/// Applies mute when the symbol exists.
pub fn setMute(dev: i32, muted: bool) void {
    if (f_setmute) |fm| _ = fm(dev, if (muted) 1 else 0);
}

/// Applies decibel volume when available.
pub fn setVolume(dev: i32, db: i32) void {
    if (f_setvolume) |fv| _ = fv(dev, db);
}

/// Starts shared output without reinitializing libraries.
pub fn beginSend(sample_rate: u32, channels: Channels, target_ms: u32) void {
    const mono = channels == .mono;
    sound_mode = if (mono) 0 else 1;
    const channel_count: u32 = if (mono) 1 else 2;
    byte_rate = sample_rate * channel_count * 2;
    target_busy_bytes = byte_rate * target_ms / 1000;
    active = true;
}

/// Clears shared output and deactivates.
pub fn stopSend() void {
    if (!active) return;
    if (f_clearchnbuf) |fc| _ = fc(DEV, CHN);
    active = false;
}
