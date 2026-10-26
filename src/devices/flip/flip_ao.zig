//! Owns dynamically loaded MI audio.
const std = @import("std");

const c = @cImport({
    @cInclude("dlfcn.h");
    @cInclude("unistd.h");
});

/// Receives optional device diagnostics; assign once on the main thread before any audio thread starts.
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

/// Holds dlopen handles and resolved symbols.
/// The prime thread fills it in `loadLibs`; later readers rely on joining that thread.
const Loader = struct {
    lib: ?*anyopaque = null,
    loaded: bool = false,
    f_setpubattr: FnSetPubAttr = undefined,
    f_enable: FnEnable = undefined,
    f_enablechn: FnEnableChn = undefined,
    f_sendframe: FnSendFrame = undefined,
    f_querychnstat: FnQueryChnStat = undefined,
    f_setvolume: ?FnSetVolume = null,
    f_clearchnbuf: ?FnClearChnBuf = null,
    f_disablechn: ?FnDisableChn = null,
    f_disable: ?FnDisable = null,
    f_mi_sys_init: ?FnMiSysInit = null,
    f_setmute: ?FnSetMute = null,
};

/// The device interface is stateless free functions backed by one dlopen handle, so one process singleton remains.
var loader: Loader = .{};

/// Reports whether audio output is active.
/// The main thread writes it; the writer thread reads it with acquire ordering.
pub var active: std.atomic.Value(bool) = std.atomic.Value(bool).init(false);

const DEV: i32 = 0;
const CHN: i32 = 0;

/// Holds one send session's settings and statistics.
/// `beginSend` writes settings before the writer starts; only the writer touches statistics.
const Stream = struct {
    byte_rate: u32 = 48000 * 2,
    sound_mode: i32 = 0,
    target_busy_bytes: u32 = 0,
    snd_frame: AudioFrame = .{},
    send_calls: u32 = 0,
    busy_max: u32 = 0,
    slept_us_total: u64 = 0,
};

/// Process singleton for the same reason as `loader`.
var stream: Stream = .{};

fn dlsymReq(comptime T: type, name: [*:0]const u8) ?T {
    const p = c.dlsym(loader.lib, name) orelse {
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
    if (loader.loaded) return true;
    _ = preloadGlobal("/config/lib/libcam_os_wrapper.so");
    _ = preloadGlobal("/config/lib/libcam_fs_wrapper.so");
    _ = preloadGlobal("/config/lib/libmi_common.so");
    const sys_h = preloadGlobal("/config/lib/libmi_sys.so");
    if (sys_h) |h| {
        if (c.dlsym(h, "MI_SYS_Init")) |p| loader.f_mi_sys_init = @ptrCast(@alignCast(p));
    }

    loader.lib = c.dlopen("/config/lib/libmi_ao.so", c.RTLD_NOW | c.RTLD_GLOBAL);
    if (loader.lib == null) {
        const err = c.dlerror();
        const errs: []const u8 = if (err != null) err[0..std.mem.len(err)] else "(null)";
        logFmt("mi_ao: dlopen libmi_ao.so failed: {s}", .{errs});
        return false;
    }
    loader.f_setpubattr = dlsymReq(FnSetPubAttr, "MI_AO_SetPubAttr") orelse return false;
    loader.f_enable = dlsymReq(FnEnable, "MI_AO_Enable") orelse return false;
    loader.f_enablechn = dlsymReq(FnEnableChn, "MI_AO_EnableChn") orelse return false;
    loader.f_sendframe = dlsymReq(FnSendFrame, "MI_AO_SendFrame") orelse return false;
    loader.f_querychnstat = dlsymReq(FnQueryChnStat, "MI_AO_QueryChnStat") orelse return false;
    if (c.dlsym(loader.lib, "MI_AO_SetVolume")) |p| loader.f_setvolume = @ptrCast(@alignCast(p));
    if (c.dlsym(loader.lib, "MI_AO_ClearChnBuf")) |p| loader.f_clearchnbuf = @ptrCast(@alignCast(p));
    if (c.dlsym(loader.lib, "MI_AO_DisableChn")) |p| loader.f_disablechn = @ptrCast(@alignCast(p));
    if (c.dlsym(loader.lib, "MI_AO_Disable")) |p| loader.f_disable = @ptrCast(@alignCast(p));
    if (c.dlsym(loader.lib, "MI_AO_SetMute")) |p| loader.f_setmute = @ptrCast(@alignCast(p));

    if (loader.f_mi_sys_init) |fsi| {
        logFmt("mi_ao: MI_SYS_Init={d}", .{fsi(0)});
    } else {
        logMsg("mi_ao: MI_SYS_Init not found (continuing)");
    }
    loader.loaded = true;
    return true;
}

/// Selects mono or interleaved stereo sample layout.
pub const Channels = enum { mono, stereo };

const audio_periods = @import("audio_periods");

/// Configures the device for a rate, layout, and latency target, and reports success.
pub fn prime(sample_rate: u32, channels: Channels, latency_ms: u32) bool {
    if (!loadLibs()) return false;
    const mono = channels == .mono;
    const periods = audio_periods.periodsForLatency(sample_rate, latency_ms);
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
    const rc_attr = loader.f_setpubattr(DEV, &attr);
    const rc_en = loader.f_enable(DEV);
    const rc_chn = loader.f_enablechn(DEV, CHN);
    logFmt("mi_ao: prime SetPubAttr={d} Enable={d} EnableChn={d} (rate={d} mono={} pt={d} frm={d})", .{ rc_attr, rc_en, rc_chn, sample_rate, mono, pt_num, frm_num });
    if (rc_attr != 0 or rc_en != 0 or rc_chn != 0) {
        logMsg("mi_ao: prime failed");
        return false;
    }
    if (loader.f_setvolume) |fv| _ = fv(DEV, 0);
    return true;
}

/// Sends frames and bounds backlog; inactive output sleeps for the frames' duration. Reports send success.
pub fn sendAndLimit(buf: [*]const i16, frames: u32) bool {
    const channels: u32 = if (stream.sound_mode == 0) 1 else 2;
    if (!active.load(.acquire)) {
        const us = audio_periods.pacingUs(@as(u64, frames) * channels * 2, stream.byte_rate);
        if (us != 0) _ = c.usleep(@intCast(us));
        return true;
    }
    stream.snd_frame.eBitwidth = 0;
    stream.snd_frame.eSoundmode = stream.sound_mode;
    @memset(stream.snd_frame.apVirAddr[0..], null);
    stream.snd_frame.apVirAddr[0] = @ptrCast(@constCast(buf));
    stream.snd_frame.u32Len = frames * channels * 2;
    const send_rc = loader.f_sendframe(DEV, CHN, &stream.snd_frame, 0);

    var st: ChnState = .{};
    if (loader.f_querychnstat(DEV, CHN, &st) == 0) {
        if (st.u32ChnBusyNum > stream.busy_max) stream.busy_max = st.u32ChnBusyNum;
        if (st.u32ChnBusyNum > stream.target_busy_bytes) {
            const excess = st.u32ChnBusyNum - stream.target_busy_bytes;
            const us: u64 = @as(u64, excess) * 1_000_000 / stream.byte_rate;
            _ = c.usleep(@intCast(@min(us, 100_000)));
            stream.slept_us_total += us;
        }
    }
    stream.send_calls += 1;
    if (stream.send_calls % 256 == 0) {
        const busy_ms = @as(u64, stream.busy_max) * 1000 / stream.byte_rate;
        logFmt("mi_ao: stats sends={d} busy_max={d} (~{d}ms if bytes) target_bytes={d} slept_us={d}", .{ stream.send_calls, stream.busy_max, busy_ms, stream.target_busy_bytes, stream.slept_us_total });
        stream.busy_max = 0;
        stream.slept_us_total = 0;
    }
    return send_rc == 0;
}

/// Mutes, drains, and disables owned output.
pub fn endOwn() void {
    if (!active.load(.acquire)) return;
    if (loader.f_setmute) |fm| _ = fm(DEV, 1);
    if (loader.f_clearchnbuf) |fc| _ = fc(DEV, CHN);
    if (loader.f_disablechn) |fd| _ = fd(DEV, CHN);
    if (loader.f_disable) |fd| _ = fd(DEV);
    active.store(false, .release);
}

/// Reports whether device libraries loaded.
pub fn isLoaded() bool {
    return loader.loaded;
}

/// Applies mute when the symbol exists.
pub fn setMute(dev: i32, muted: bool) void {
    if (loader.f_setmute) |fm| _ = fm(dev, if (muted) 1 else 0);
}

/// Applies decibel volume when available.
pub fn setVolume(dev: i32, db: i32) void {
    if (loader.f_setvolume) |fv| _ = fv(dev, db);
}

/// Starts shared output without reinitializing libraries.
pub fn beginSend(sample_rate: u32, channels: Channels, target_ms: u32) void {
    const mono = channels == .mono;
    stream.sound_mode = if (mono) 0 else 1;
    const channel_count: u32 = if (mono) 1 else 2;
    stream.byte_rate = sample_rate * channel_count * 2;
    stream.target_busy_bytes = stream.byte_rate * target_ms / 1000;
    active.store(true, .release);
}

/// Clears shared output and deactivates.
pub fn stopSend() void {
    if (!active.load(.acquire)) return;
    if (loader.f_clearchnbuf) |fc| _ = fc(DEV, CHN);
    active.store(false, .release);
}
