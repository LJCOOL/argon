//! Scripts backend state for host tests.

const std = @import("std");

/// Provides brightness state and counters.
pub const brightness = struct {
    /// Counts backend discovery reads.
    pub var discovery_reads: u32 = 0;
    /// Counts backend discovery writes.
    pub var discovery_writes: u32 = 0;
    /// Counts debounced persistence writes.
    pub var persistence_writes: u32 = 0;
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
        discovery_writes += 1;
    }

    /// Reads scripted bytes; preserves missing-file errors.
    pub fn readPersist(buf: *[8]u8) error{ FileNotFound, IO }!usize {
        discovery_reads += 1;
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
        persistence_writes += 1;
    }
};

/// Provides volume state and counters.
pub const volume = struct {
    /// Counts backend discovery reads.
    pub var discovery_reads: u32 = 0;
    /// Counts backend discovery writes.
    pub var discovery_writes: u32 = 0;
    /// Counts debounced persistence writes.
    pub var persistence_writes: u32 = 0;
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
        discovery_writes += 1;
    }

    /// Reads scripted bytes; preserves missing-file errors.
    pub fn readPersist(buf: *[16]u8) error{ FileNotFound, IO }!usize {
        discovery_reads += 1;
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
        persistence_writes += 1;
    }
};

/// Provides scripted audio mute state.
pub const audio = struct {
    /// Counts mute discovery reads and writes.
    pub var discovery_reads: u32 = 0;
    /// Counts mute writes.
    pub var discovery_writes: u32 = 0;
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
        discovery_writes += 1;
    }
};

/// Records RGB light writes.
pub const lights = struct {
    /// Matches the Brick driver limit.
    pub const scale_max: u32 = 60;
    /// Leaves accents unchanged.
    pub const gamma: f32 = 1.0;
    /// Stores the most recent colour.
    pub var last_rgb: u24 = 0;
    /// Stores the most recent scale.
    pub var last_scale: u32 = 0;
    /// Counts successful writes.
    pub var write_calls: u32 = 0;
    /// Forces writes to return `error.IO`.
    pub var scripted_err: ?anyerror = null;

    /// Records colour and scale or returns scripted `error.IO`.
    pub fn write(rgb: u24, scale: u32) error{IO}!void {
        if (scripted_err) |_| return error.IO;
        last_rgb = rgb;
        last_scale = scale;
        write_calls += 1;
    }
};

/// Clears scripted state, counters, and bytes.
pub fn reset() void {
    brightness.duty = 0;
    brightness.discovery_reads = 0;
    brightness.discovery_writes = 0;
    brightness.persistence_writes = 0;
    brightness.duty_calls = 0;
    brightness.tmpfs_calls = 0;
    brightness.scripted_err = null;
    brightness.mirror_err = null;
    brightness.persist_len = 0;

    volume.pct = 0;
    volume.discovery_reads = 0;
    volume.discovery_writes = 0;
    volume.persistence_writes = 0;
    volume.tmpfs_calls = 0;
    volume.set_calls = 0;
    volume.scripted_err = null;
    volume.mirror_err = null;
    volume.persist_len = 0;

    audio.mute_flag = false;
    audio.discovery_reads = 0;
    audio.discovery_writes = 0;
    audio.calls = 0;
    audio.scripted_err = null;

    lights.last_rgb = 0;
    lights.last_scale = 0;
    lights.write_calls = 0;
    lights.scripted_err = null;
}
