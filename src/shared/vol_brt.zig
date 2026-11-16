//! Coordinates volume and brightness across backends.

const std = @import("std");
const clock = @import("clock");
const log = @import("log");

/// Theme-accent RGB lights, rescaled with every applied brightness.
pub const lights = @import("lights.zig");

/// Stores the active USB audio handle.
pub var usb_audio_card: i32 = -1;

/// Stores speaker volume in ten steps.
pub var vol_speaker: u8 = 2;

/// Stores headphone volume in ten steps.
pub var vol_headphone: u8 = 2;

/// Stores the last volume-change timestamp.
pub var vol_last_change_ns: i64 = 0;

/// Indicates a volume write remains pending.
pub var vol_pending_write: bool = false;

/// Stores brightness in ten steps.
pub var br_level: u8 = 5;

/// Stores the last brightness-change timestamp.
pub var br_last_change_ns: i64 = 0;

/// Indicates a brightness write remains pending.
pub var br_pending_write: bool = false;

/// Reports whether a control request changed the authoritative state.
pub const Adjustment = union(enum) {
    /// Indicates that the requested adjustment was already at its rail.
    unchanged,
    /// Indicates that the authoritative control changed to this percentage.
    changed: u8,
    /// Indicates that the primary backend rejected the adjustment.
    failed,
};

/// Returns the active volume as a percentage.
pub fn currentVolumePercent() u8 {
    return (if (usb_audio_card >= 0) vol_headphone else vol_speaker) * 10;
}

/// Returns the current brightness as a percentage.
pub fn currentBrightnessPercent() u8 {
    return br_level * 10;
}

fn logAdjustmentFailure(operation: []const u8, err: anyerror) void {
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "vol_brt: {s} failed ({s})", .{ operation, @errorName(err) }) catch "vol_brt: adjustment failed";
    log.err(msg);
}

fn logMirrorFailure(control: []const u8, err: anyerror) void {
    var buf: [128]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "vol_brt: {s} tmpfs mirror failed ({s})", .{ control, @errorName(err) }) catch "vol_brt: tmpfs mirror failed";
    log.err(msg);
}

/// Converts brightness steps into duty units.
pub fn brLevelToDutyCycle(level: u8) u32 {
    if (level == 0) return 6;
    return @as(u32, level) * 10;
}

/// Parses persisted brightness, or returns null.
pub fn parseBrightnessPersist(content: []const u8) ?u8 {
    const trimmed = std.mem.trim(u8, content, " \t\r\n");
    const val = std.fmt.parseInt(u32, trimmed, 10) catch return null;
    if (val > 10) return null;
    return @intCast(val);
}

/// Loads brightness and logs backend errors.
pub fn loadBrightnessPersist() void {
    Brt.loadBrightnessPersist() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: loadBrightnessPersist failed ({s})", .{@errorName(e)}) catch "vol_brt: loadBrightnessPersist failed";
        log.err(msg);
    };
}

/// Applies brightness through the backend.
pub fn applyCurrentBrightness() void {
    Brt.applyCurrentBrightness() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: applyCurrentBrightness failed ({s})", .{@errorName(e)}) catch "vol_brt: applyCurrentBrightness failed";
        log.err(msg);
    };
}

/// Persists debounced brightness through backend.
pub fn checkBrightnessPersist() void {
    Brt.checkBrightnessPersist() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: checkBrightnessPersist failed ({s})", .{@errorName(e)}) catch "vol_brt: checkBrightnessPersist failed";
        log.err(msg);
    };
}

/// Adjusts brightness, clamps rails, persists later.
pub fn adjustBrightness(delta: i32) Adjustment {
    return Brt.adjustBrightness(delta);
}

/// Adjusts volume, clamps rails, persists later.
pub fn adjustVolume(delta: i32) Adjustment {
    return Brt.adjustVolume(delta);
}

/// Stores persisted speaker and headphone values.
pub const VolumePersist = struct {
    /// Stores speaker volume steps.
    spk: u8,
    /// Stores headphone volume steps.
    hp: u8,
};

/// Parses persisted volume, or returns null.
pub fn parseVolumePersist(content: []const u8) ?VolumePersist {
    const nl1 = std.mem.indexOfScalar(u8, content, '\n') orelse return null;
    const line1 = std.mem.trim(u8, content[0..nl1], " \t\r");
    const spk_pct = std.fmt.parseInt(u32, line1, 10) catch return null;
    if (spk_pct > 100) return null;

    if (nl1 + 1 >= content.len) return null;
    const rest = content[nl1 + 1 ..];
    const nl2 = std.mem.indexOfScalar(u8, rest, '\n') orelse rest.len;
    const line2 = std.mem.trim(u8, rest[0..nl2], " \t\r");
    const hp_pct = std.fmt.parseInt(u32, line2, 10) catch return null;
    if (hp_pct > 100) return null;

    return .{ .spk = @intCast(spk_pct / 10), .hp = @intCast(hp_pct / 10) };
}

/// Loads volume and logs backend errors.
pub fn loadVolumePersist() void {
    Brt.loadVolumePersist() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: loadVolumePersist failed ({s})", .{@errorName(e)}) catch "vol_brt: loadVolumePersist failed";
        log.err(msg);
    };
}

/// Persists debounced volume through backend.
pub fn checkVolumePersist() void {
    Brt.checkVolumePersist() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: checkVolumePersist failed ({s})", .{@errorName(e)}) catch "vol_brt: checkVolumePersist failed";
        log.err(msg);
    };
}

/// Returns monotonic time in nanoseconds.
pub fn currentMonoNs() i64 {
    return clock.monotonicNsSigned();
}

/// Reports whether debounce window elapsed.
pub fn debounceElapsed(last_change_ns: i64, now_ns: i64) bool {
    return now_ns - last_change_ns >= 500_000_000;
}

/// Selects headphone or speaker through backend.
pub fn setHeadphone(headphones: bool) void {
    Brt.setHeadphone(headphones) catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: setHeadphone failed ({s})", .{@errorName(e)}) catch "vol_brt: setHeadphone failed";
        log.err(msg);
    };
}

/// Refreshes active volume in tmpfs.
pub fn refreshVolumeTmpfs() void {
    Brt.refreshVolumeTmpfs() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: refreshVolumeTmpfs failed ({s})", .{@errorName(e)}) catch "vol_brt: refreshVolumeTmpfs failed";
        log.err(msg);
    };
}

/// Refreshes brightness in tmpfs.
pub fn refreshBrightnessTmpfs() void {
    Brt.refreshBrightnessTmpfs() catch |e| {
        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "vol_brt: refreshBrightnessTmpfs failed ({s})", .{@errorName(e)}) catch "vol_brt: refreshBrightnessTmpfs failed";
        log.err(msg);
    };
}

/// Builds stateful controls around backend.
pub fn module(comptime Backend: type) type {
    return struct {
        /// Adjusts brightness and propagates errors.
        pub fn adjustBrightness(delta: i32) Adjustment {
            const old: i32 = @intCast(br_level);
            const new: u8 = @intCast(std.math.clamp(old + delta, 0, 10));
            if (new == br_level) return .unchanged;
            Backend.brightness.setDutyCycle(brLevelToDutyCycle(new)) catch |e| {
                logAdjustmentFailure("adjustBrightness", e);
                return .failed;
            };
            lights.setBrightnessDuty(brLevelToDutyCycle(new));
            br_level = new;
            br_last_change_ns = currentMonoNs();
            br_pending_write = true;
            Backend.brightness.writeTmpfs(brLevelToDutyCycle(br_level)) catch |e| {
                logMirrorFailure("brightness", e);
            };
            return .{ .changed = br_level * 10 };
        }

        /// Adjusts volume and propagates errors.
        pub fn adjustVolume(delta: i32) Adjustment {
            const is_headphone = usb_audio_card >= 0;
            const old_step: i32 = if (is_headphone) @intCast(vol_headphone) else @intCast(vol_speaker);
            const new_step_raw = old_step + delta;
            const new_step: u8 = @intCast(std.math.clamp(new_step_raw, 0, 10));
            if (new_step == old_step) return .unchanged;
            Backend.volume.setVolume(new_step * 10) catch |e| {
                logAdjustmentFailure("adjustVolume", e);
                return .failed;
            };
            if (is_headphone) {
                vol_headphone = new_step;
            } else {
                vol_speaker = new_step;
            }
            vol_last_change_ns = currentMonoNs();
            vol_pending_write = true;
            Backend.volume.writeTmpfs(new_step * 10) catch |e| {
                logMirrorFailure("volume", e);
            };
            return .{ .changed = new_step * 10 };
        }

        /// Persists pending brightness after debounce.
        pub fn checkBrightnessPersist() !void {
            if (!br_pending_write) return;
            if (!debounceElapsed(br_last_change_ns, currentMonoNs())) return;

            var content_buf: [8]u8 = undefined;
            const content = std.fmt.bufPrint(&content_buf, "{d}\n", .{br_level}) catch unreachable;

            try Backend.brightness.writePersist(content);
            br_pending_write = false;
        }

        /// Persists pending volume after debounce.
        pub fn checkVolumePersist() !void {
            if (!vol_pending_write) return;
            if (!debounceElapsed(vol_last_change_ns, currentMonoNs())) return;

            var content_buf: [16]u8 = undefined;
            const content = std.fmt.bufPrint(&content_buf, "{d}\n{d}\n", .{
                @as(u32, vol_speaker) * 10,
                @as(u32, vol_headphone) * 10,
            }) catch unreachable;

            try Backend.volume.writePersist(content);
            vol_pending_write = false;
        }

        /// Loads brightness, preserving absent defaults.
        pub fn loadBrightnessPersist() !void {
            var buf: [8]u8 = undefined;
            const n = Backend.brightness.readPersist(&buf) catch |e| switch (e) {
                error.FileNotFound => {
                    log.warn("vol_brt: brightness persist read failed, keeping defaults (error.FileNotFound)");
                    return;
                },
                else => return e,
            };
            if (n > 0) br_level = parseBrightnessPersist(buf[0..n]) orelse return;
        }

        /// Loads volume, preserving absent defaults.
        pub fn loadVolumePersist() !void {
            var buf: [16]u8 = undefined;
            const n = Backend.volume.readPersist(&buf) catch |e| switch (e) {
                error.FileNotFound => {
                    log.warn("vol_brt: volume persist read failed, keeping defaults (error.FileNotFound)");
                    return;
                },
                else => return e,
            };
            if (n > 0) {
                const parsed = parseVolumePersist(buf[0..n]) orelse return;
                vol_speaker = parsed.spk;
                vol_headphone = parsed.hp;
            }
        }

        /// Switches output and writes active volume.
        pub fn setHeadphone(headphones: bool) !void {
            if ((headphones and usb_audio_card >= 0) or (!headphones and usb_audio_card < 0)) return;
            try Backend.volume.writeTmpfs(if (headphones) vol_headphone * 10 else vol_speaker * 10);
            usb_audio_card = if (headphones) 1 else -1;
        }

        /// Applies brightness through the selected backend.
        pub fn applyCurrentBrightness() !void {
            try Backend.brightness.setDutyCycle(brLevelToDutyCycle(br_level));
            lights.setBrightnessDuty(brLevelToDutyCycle(br_level));
        }

        /// Writes active volume to backend tmpfs.
        pub fn refreshVolumeTmpfs() !void {
            try Backend.volume.writeTmpfs(if (usb_audio_card >= 0) vol_headphone * 10 else vol_speaker * 10);
        }

        /// Writes brightness to backend tmpfs.
        pub fn refreshBrightnessTmpfs() !void {
            try Backend.brightness.writeTmpfs(brLevelToDutyCycle(br_level));
        }
    };
}

const Brt = module(@import("backend"));
