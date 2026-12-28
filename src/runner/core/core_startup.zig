//! Logs core startup milestones and configures libretro controller ports.
const std = @import("std");
const libretro = @import("libretro");
const audio = @import("../audio/root.zig");
const argonrun_log = @import("runner_log");
const monotonicNs = @import("clock").monotonicNs;

/// Logs the label with milliseconds elapsed since the session started.
pub fn logSince(comptime label: []const u8, run_start_ns: u64) void {
    const ms = (monotonicNs() - run_start_ns) / 1_000_000;
    var buf: [64]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, label ++ " +{d} ms", .{ms}) catch label;
    argonrun_log.info(msg);
}

/// Routes port zero to a joypad and disables the other ports.
pub fn configurePorts(fns: *const libretro.CoreFns) void {
    if (fns.retro_set_controller_port_device) |set_port| {
        set_port(0, libretro.RETRO_DEVICE_JOYPAD);
        for (1..4) |port| {
            set_port(@intCast(port), libretro.RETRO_DEVICE_NONE);
        }
        argonrun_log.info("runner: ports configured: 0=JOYPAD 1-3=NONE");
    } else {
        argonrun_log.warn("runner: core does not export retro_set_controller_port_device — port isolation skipped");
    }
}

/// Logs the core frame rate and audio sample rate.
pub fn logAvInfo(av_info: libretro.c.retro_system_av_info) void {
    var av_buf: [128]u8 = undefined;
    const av_msg = std.fmt.bufPrint(&av_buf, "runner: AV info: fps={d:.2} sample_rate={d}", .{ av_info.timing.fps, @as(u32, @intFromFloat(av_info.timing.sample_rate)) }) catch "runner: AV info: (format failed)";
    argonrun_log.info(av_msg);
}

/// Starts audio for the sample rate and logs the prime-join and total startup time.
pub fn startAudio(state: *audio.State, sample_rate: f64, run_start_ns: u64) void {
    const prime_join_start_ns = monotonicNs();
    audio.startGame(state, @intFromFloat(sample_rate));
    const prime_join_ms = (monotonicNs() - prime_join_start_ns) / 1_000_000;
    var pj_buf: [80]u8 = undefined;
    const pj_msg = std.fmt.bufPrint(&pj_buf, "runner: startGame (incl. prime join) +{d} ms total +{d} ms", .{ prime_join_ms, (monotonicNs() - run_start_ns) / 1_000_000 }) catch "runner: startGame done";
    argonrun_log.info(pj_msg);
}
