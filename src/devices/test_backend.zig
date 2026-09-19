//! Scripts backend state for host tests.

const std = @import("std");

/// Provides brightness state and counters.
pub const brightness = struct {
    /// Stores the most recent duty-cycle value.
    pub var duty: u32 = 0;
    /// Counts successful duty-cycle calls.
    pub var duty_calls: u32 = 0;
    /// Counts successful transient writes.
    pub var tmpfs_calls: u32 = 0;
    /// Forces operations to return `error.IO`.
    pub var scripted_err: ?anyerror = null;
    /// Forces compatibility mirror writes to return `error.IO`.
    pub var mirror_err: ?anyerror = null;

    var persist: [8]u8 = undefined;
    var persist_len: usize = 0;

    /// Records duty or returns scripted `error.IO`.
    pub fn setDutyCycle(duty_value: u32) error{IO}!void {
        if (scripted_err) |_| return error.IO;
        brightness.duty = duty_value;
        duty_calls += 1;
    }

    /// Records transient duty or returns `error.IO`.
    pub fn writeTmpfs(duty_value: u32) error{IO}!void {
        if (mirror_err) |_| return error.IO;
        if (scripted_err) |_| return error.IO;
        brightness.duty = duty_value;
        tmpfs_calls += 1;
    }

    /// Reads scripted bytes; preserves missing-file errors.
    pub fn readPersist(buf: *[8]u8) error{ FileNotFound, IO }!usize {
        if (scripted_err) |e| {
            return switch (e) {
                error.FileNotFound => error.FileNotFound,
                error.IO => error.IO,
                else => error.IO,
            };
        }
        if (persist_len == 0) return 0;
        @memcpy(buf[0..persist_len], persist[0..persist_len]);
        return persist_len;
    }

    /// Stores eight bytes or returns `error.IO`.
    pub fn writePersist(bytes: []const u8) error{IO}!void {
        if (scripted_err) |_| return error.IO;
        persist_len = @min(bytes.len, persist.len);
        @memcpy(persist[0..persist_len], bytes[0..persist_len]);
    }
};

/// Provides volume state and counters.
pub const volume = struct {
    /// Stores the most recent volume percentage.
    pub var pct: u8 = 0;
    /// Counts successful authoritative volume writes.
    pub var set_calls: u32 = 0;
    /// Counts successful transient writes.
    pub var tmpfs_calls: u32 = 0;
    /// Forces operations to return `error.IO`.
    pub var scripted_err: ?anyerror = null;
    /// Forces compatibility mirror writes to return `error.IO`.
    pub var mirror_err: ?anyerror = null;

    var persist: [16]u8 = undefined;
    var persist_len: usize = 0;

    /// Records volume or returns scripted `error.IO`.
    pub fn setVolume(pct_value: u8) error{IO}!void {
        if (scripted_err) |_| return error.IO;
        volume.pct = pct_value;
        set_calls += 1;
    }

    /// Records volume mirror or returns scripted `error.IO`.
    pub fn writeTmpfs(pct_value: u8) error{IO}!void {
        if (mirror_err) |_| return error.IO;
        if (scripted_err) |_| return error.IO;
        volume.pct = pct_value;
        tmpfs_calls += 1;
    }

    /// Reads scripted bytes; preserves missing-file errors.
    pub fn readPersist(buf: *[16]u8) error{ FileNotFound, IO }!usize {
        if (scripted_err) |e| {
            return switch (e) {
                error.FileNotFound => error.FileNotFound,
                error.IO => error.IO,
                else => error.IO,
            };
        }
        if (persist_len == 0) return 0;
        @memcpy(buf[0..persist_len], persist[0..persist_len]);
        return persist_len;
    }

    /// Stores sixteen bytes or returns `error.IO`.
    pub fn writePersist(bytes: []const u8) error{IO}!void {
        if (scripted_err) |_| return error.IO;
        persist_len = @min(bytes.len, persist.len);
        @memcpy(persist[0..persist_len], bytes[0..persist_len]);
    }
};

/// Provides scripted audio mute state.
pub const audio = struct {
    /// Stores the most recent mute state.
    pub var mute_flag: bool = false;
    /// Counts successful mute calls.
    pub var calls: u32 = 0;
    /// Forces operations to return `error.IO`.
    pub var scripted_err: ?anyerror = null;

    /// Records mute or returns scripted `error.IO`.
    pub fn writeMuteGpio(muted: bool) error{IO}!void {
        if (scripted_err) |_| return error.IO;
        mute_flag = muted;
        calls += 1;
    }
};

/// Clears scripted state, counters, and bytes.
pub fn reset() void {
    brightness.duty = 0;
    brightness.duty_calls = 0;
    brightness.tmpfs_calls = 0;
    brightness.scripted_err = null;
    brightness.mirror_err = null;
    brightness.persist_len = 0;

    volume.pct = 0;
    volume.tmpfs_calls = 0;
    volume.set_calls = 0;
    volume.scripted_err = null;
    volume.mirror_err = null;
    volume.persist_len = 0;

    audio.mute_flag = false;
    audio.calls = 0;
    audio.scripted_err = null;
}
