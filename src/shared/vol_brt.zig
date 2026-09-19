//! Coordinates volume and brightness across backends.

const std = @import("std");
const log = @import("log");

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
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(.MONOTONIC, &ts);
    return @as(i64, ts.sec) * 1_000_000_000 + @as(i64, ts.nsec);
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

const testing = @import("std").testing;

const TestBackend = @import("backend");
const SeamCtl = module(TestBackend);

const FailingBackend = struct {
    /// Provides failing brightness operations for tests.
    pub const brightness = struct {
        /// Always returns `error.IO`.
        pub fn setDutyCycle(_: u32) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writeTmpfs(_: u32) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn readPersist(_: *[8]u8) error{ FileNotFound, IO }!usize {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writePersist(_: []const u8) error{IO}!void {
            return error.IO;
        }
    };
    /// Provides failing volume operations for tests.
    pub const volume = struct {
        /// Applies the authoritative volume level.
        pub fn setVolume(_: u8) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writeTmpfs(_: u8) error{IO}!void {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn readPersist(_: *[16]u8) error{ FileNotFound, IO }!usize {
            return error.IO;
        }
        /// Always returns `error.IO`.
        pub fn writePersist(_: []const u8) error{IO}!void {
            return error.IO;
        }
    };
    /// Provides failing audio operations for tests.
    pub const audio = struct {
        /// Always returns `error.IO`.
        pub fn writeMuteGpio(_: bool) error{IO}!void {
            return error.IO;
        }
    };
};

test "adjustVolume(-1) with speaker at 0 clamps at 0 — real backend behavior" {
    TestBackend.reset();
    vol_speaker = 0;
    vol_headphone = 0;
    usb_audio_card = -1;
    vol_last_change_ns = 0;
    vol_pending_write = false;
    try testing.expectEqual(Adjustment.unchanged, adjustVolume(-1));
    try testing.expectEqual(@as(u8, 0), vol_speaker);
    try testing.expect(!vol_pending_write);
    try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
    try testing.expectEqual(@as(u8, 0), TestBackend.volume.pct);
}

test "adjustVolume(1) with speaker at 10 stays at rail without pending write — real backend behavior" {
    TestBackend.reset();
    vol_speaker = 10;
    vol_headphone = 10;
    usb_audio_card = -1;
    vol_last_change_ns = 0;
    vol_pending_write = false;
    try testing.expectEqual(Adjustment.unchanged, adjustVolume(1));
    try testing.expectEqual(@as(u8, 10), vol_speaker);
    try testing.expect(!vol_pending_write);
    try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
    try testing.expectEqual(@as(u8, 0), TestBackend.volume.pct);
}

test "adjustBrightness(-1) with level 0 clamps at 0 — real backend behavior" {
    TestBackend.reset();
    br_level = 0;
    br_last_change_ns = 0;
    br_pending_write = false;
    try testing.expectEqual(Adjustment.unchanged, adjustBrightness(-1));
    try testing.expectEqual(@as(u8, 0), br_level);
    try testing.expect(!br_pending_write);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty);
}

test "adjustBrightness(1) with level 10 stays at rail without pending write — real backend behavior" {
    TestBackend.reset();
    br_level = 10;
    br_last_change_ns = 0;
    br_pending_write = false;
    try testing.expectEqual(Adjustment.unchanged, adjustBrightness(1));
    try testing.expectEqual(@as(u8, 10), br_level);
    try testing.expect(!br_pending_write);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
    try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty);
}

test "adjustBrightness(1) from 5 arms pending and reaches the backend" {
    TestBackend.reset();
    br_level = 5;
    br_last_change_ns = 0;
    br_pending_write = false;
    _ = adjustBrightness(1);
    try testing.expectEqual(@as(u8, 6), br_level);
    try testing.expect(br_pending_write);
    try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
    try testing.expectEqual(@as(u32, 1), TestBackend.brightness.tmpfs_calls);
}

test "adjustments report authoritative changes and getters" {
    TestBackend.reset();
    vol_speaker = 2;
    br_level = 5;
    usb_audio_card = -1;
    try testing.expectEqual(@as(u8, 20), currentVolumePercent());
    try testing.expectEqual(@as(u8, 50), currentBrightnessPercent());
    try testing.expectEqual(Adjustment{ .changed = 30 }, adjustVolume(1));
    try testing.expectEqual(Adjustment{ .changed = 60 }, adjustBrightness(1));
    try testing.expectEqual(Adjustment.unchanged, adjustVolume(0));
}

test "adjustment result cases remain authoritative" {
    const Case = enum { success, lower_rail, upper_rail, primary_failure, mirror_failure };
    const cases = [_]Case{ .success, .lower_rail, .upper_rail, .primary_failure, .mirror_failure };
    for (cases) |case| {
        TestBackend.reset();
        vol_speaker = 5;
        br_level = 5;
        usb_audio_card = -1;
        switch (case) {
            .success => {
                try testing.expectEqual(Adjustment{ .changed = 60 }, adjustBrightness(1));
                try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 1), TestBackend.brightness.tmpfs_calls);
            },
            .lower_rail => {
                vol_speaker = 0;
                try testing.expectEqual(Adjustment.unchanged, adjustVolume(-1));
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.set_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
            },
            .upper_rail => {
                br_level = 10;
                try testing.expectEqual(Adjustment.unchanged, adjustBrightness(1));
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
            },
            .primary_failure => {
                TestBackend.volume.scripted_err = error.IO;
                TestBackend.brightness.scripted_err = error.IO;
                try testing.expectEqual(Adjustment.failed, adjustVolume(1));
                try testing.expectEqual(Adjustment.failed, adjustBrightness(1));
                try testing.expectEqual(@as(u8, 50), currentVolumePercent());
                try testing.expectEqual(@as(u8, 50), currentBrightnessPercent());
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.set_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
            },
            .mirror_failure => {
                TestBackend.volume.mirror_err = error.IO;
                TestBackend.brightness.mirror_err = error.IO;
                try testing.expectEqual(Adjustment{ .changed = 60 }, adjustVolume(1));
                try testing.expectEqual(Adjustment{ .changed = 60 }, adjustBrightness(1));
                try testing.expectEqual(@as(u32, 1), TestBackend.volume.set_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.volume.tmpfs_calls);
                try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
                try testing.expectEqual(@as(u32, 0), TestBackend.brightness.tmpfs_calls);
            },
        }
    }
}

test "brLevelToDutyCycle maps rails and interior values" {
    try testing.expectEqual(@as(u32, 6), brLevelToDutyCycle(0));
    try testing.expectEqual(@as(u32, 50), brLevelToDutyCycle(5));
    try testing.expectEqual(@as(u32, 100), brLevelToDutyCycle(10));
}

test "debounceElapsed below 500ms window is false" {
    const t: i64 = 1_000_000_000;
    try testing.expect(!debounceElapsed(t, t + 499_999_999));
}

test "debounceElapsed at exactly 500ms window is true" {
    const t: i64 = 1_000_000_000;
    try testing.expect(debounceElapsed(t, t + 500_000_000));
}

test "parseVolumePersist parses two-line format scaled to steps" {
    const parsed = parseVolumePersist("50\n80\n");
    try testing.expect(parsed != null);
    try testing.expectEqual(@as(u8, 5), parsed.?.spk);
    try testing.expectEqual(@as(u8, 8), parsed.?.hp);
}

test "parseVolumePersist rejects out-of-range speaker percent" {
    try testing.expect(parseVolumePersist("101\n80\n") == null);
}

test "parseVolumePersist rejects partial file" {
    try testing.expect(parseVolumePersist("50\n") == null);
}

test "parseVolumePersist rejects garbage" {
    try testing.expect(parseVolumePersist("garbage\n") == null);
}

test "parseBrightnessPersist parses single int" {
    try testing.expectEqual(@as(u8, 5), parseBrightnessPersist("5\n").?);
}

test "parseBrightnessPersist rejects out-of-range level" {
    try testing.expect(parseBrightnessPersist("11\n") == null);
}

test "parseBrightnessPersist rejects garbage" {
    try testing.expect(parseBrightnessPersist("garbage") == null);
}

test "setHeadphone(false) with speaker output is idempotent" {
    TestBackend.reset();
    usb_audio_card = -1;
    vol_speaker = 3;
    vol_headphone = 3;
    setHeadphone(false);
    try testing.expectEqual(@as(i32, -1), usb_audio_card);
}

test "setHeadphone(true) switches to headphone output" {
    TestBackend.reset();
    usb_audio_card = -1;
    vol_speaker = 3;
    vol_headphone = 7;
    setHeadphone(true);
    try testing.expectEqual(@as(i32, 1), usb_audio_card);
}

test "module(FailingBackend) propagates error.IO (SEAM-03 contract)" {
    const FCtl = module(FailingBackend);
    try testing.expectEqual(Adjustment.failed, FCtl.adjustBrightness(1));
    try testing.expectEqual(Adjustment.failed, FCtl.adjustVolume(1));

    vol_pending_write = true;
    br_pending_write = true;
    vol_last_change_ns = currentMonoNs() - 1_000_000_000;
    br_last_change_ns = currentMonoNs() - 1_000_000_000;
    try testing.expectError(error.IO, FCtl.checkVolumePersist());
    try testing.expectError(error.IO, FCtl.checkBrightnessPersist());

    usb_audio_card = -1;
    try testing.expectError(error.IO, FCtl.loadVolumePersist());
    try testing.expectError(error.IO, FCtl.setHeadphone(true));
    try testing.expectError(error.IO, FCtl.applyCurrentBrightness());
    try testing.expectError(error.IO, FCtl.refreshVolumeTmpfs());
    try testing.expectError(error.IO, FCtl.refreshBrightnessTmpfs());
}

test "module(TestBackend) drives in-memory backend (SEAM-05 wiring)" {
    br_level = 5;
    br_pending_write = false;
    TestBackend.reset();
    try testing.expectEqual(Adjustment{ .changed = 60 }, SeamCtl.adjustBrightness(1));
    try testing.expectEqual(@as(u8, 6), br_level);
    try testing.expectEqual(@as(u32, 1), TestBackend.brightness.duty_calls);
}

test "debounced persistence writes after the delay" {
    TestBackend.reset();
    br_level = 7;
    br_pending_write = true;
    br_last_change_ns = currentMonoNs() - 500_000_000;

    try SeamCtl.checkBrightnessPersist();

    var buf: [8]u8 = undefined;
    const n = try TestBackend.brightness.readPersist(&buf);
    try testing.expectEqualStrings("7\n", buf[0..n]);
    try testing.expect(!br_pending_write);
}

test "module(TestBackend) loadBrightnessPersist restores persisted br_level (CR-01)" {
    br_level = 5;
    TestBackend.reset();
    try TestBackend.brightness.writePersist("7\n");
    try SeamCtl.loadBrightnessPersist();
    try testing.expectEqual(@as(u8, 7), br_level);
}

test "module(TestBackend) loadBrightnessPersist keeps defaults on FileNotFound (CR-01)" {
    br_level = 5;
    TestBackend.reset();
    TestBackend.brightness.scripted_err = error.FileNotFound;
    try SeamCtl.loadBrightnessPersist();
    try testing.expectEqual(@as(u8, 5), br_level);
}

test "module(TestBackend) loadBrightnessPersist propagates scripted error.IO (SEAM-03, CR-01)" {
    br_level = 5;
    TestBackend.reset();
    TestBackend.brightness.scripted_err = error.IO;
    try testing.expectError(error.IO, SeamCtl.loadBrightnessPersist());
}

test "module(FailingBackend) loadBrightnessPersist propagates error.IO (SEAM-03, CR-01)" {
    const FCtl = module(FailingBackend);
    br_level = 5;
    try testing.expectError(error.IO, FCtl.loadBrightnessPersist());
}

test "module(TestBackend) loadVolumePersist restores persisted volume (CR-01 symmetry)" {
    vol_speaker = 2;
    vol_headphone = 2;
    TestBackend.reset();
    try TestBackend.volume.writePersist("50\n80\n");
    try SeamCtl.loadVolumePersist();
    try testing.expectEqual(@as(u8, 5), vol_speaker);
    try testing.expectEqual(@as(u8, 8), vol_headphone);
}

test "module(TestBackend) loadVolumePersist keeps defaults on FileNotFound (CR-01 symmetry)" {
    vol_speaker = 2;
    vol_headphone = 2;
    TestBackend.reset();
    TestBackend.volume.scripted_err = error.FileNotFound;
    try SeamCtl.loadVolumePersist();
    try testing.expectEqual(@as(u8, 2), vol_speaker);
    try testing.expectEqual(@as(u8, 2), vol_headphone);
}

test "module(TestBackend) loadVolumePersist propagates scripted error.IO (SEAM-03, CR-01 symmetry)" {
    vol_speaker = 2;
    vol_headphone = 2;
    TestBackend.reset();
    TestBackend.volume.scripted_err = error.IO;
    try testing.expectError(error.IO, SeamCtl.loadVolumePersist());
}

test "module(FailingBackend) loadVolumePersist propagates error.IO (SEAM-03, CR-01 symmetry)" {
    const FCtl = module(FailingBackend);
    vol_speaker = 2;
    vol_headphone = 2;
    try testing.expectError(error.IO, FCtl.loadVolumePersist());
}

test "currentMonoNs is >= 0 on host (pinned CRT clock export)" {
    try testing.expect(currentMonoNs() >= 0);
}
